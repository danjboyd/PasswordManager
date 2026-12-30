//! A small server for testing the iPhone and Mac apps on machines that the real
//! one doesn't run on. It answers on this computer only, keeps everything in
//! memory, and has a few invented people in it who do as they're told:
//!
//!   small-server PORT
//!   GET /lab/invitation        an invitation
//!   GET /lab/person            Bo's code, to let him into a vault. With ?Cy, Cy's
//!   GET /lab/family?CODE       Bo shares a vault called Family with CODE
//!   GET /lab/rescue            the company lets Cy into that vault
//!   GET /lab/sees              the titles of what Bo can read
//!   GET /lab/vaults            the vaults that Cy is in
//!   GET /lab/expire            everyone must sign in to their work account
//!   GET /lab/sick              it's out of order, and with /lab/well no longer
//!   GET /lab/page              a page on another computer waits for a password
//!   GET /lab/shown             what that page got
//!
//! With a second port it also answers there with TLS and a certificate of its own:
//!
//!   GET /lab/secure            an invitation to that
//!   GET /lab/new-certificate   it has another one from now on. Says its fingerprint
//!   GET /lab/passed            how many questions got through there
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic
)]
#[path = "../../store/tests/support/mod.rs"]
mod support;

use rustls::pki_types::PrivateKeyDer;
use rustls::{ServerConfig, ServerConnection, StreamOwned};
use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use support::lab::{Lab, add};
use vault_model::cbor::Fields;
use vault_model::{Blob, Value};
use vault_send::Page;
use vault_store::session::sync::Wire;
use vault_store::{Session, company};
use vault_verify::Role;

struct Request {
    method: String,
    path: String,
    token: Option<[u8; 32]>,
    body: Vec<u8>,
}

struct Answer {
    status: u16,
    kind: &'static str,
    /// Where to send a browser.
    to: Option<String>,
    body: Vec<u8>,
}

struct Send {
    key: Vec<u8>,
    sealed: Option<Vec<u8>>,
}

struct Small {
    at: String,
    secure: Option<Secure>,
    lab: Lab,
    people: BTreeMap<&'static str, Session>,
    /// The Family made last: each test makes its own.
    family: Option<vault_model::VaultId>,
    expired: bool,
    sick: bool,
    sends: BTreeMap<String, Send>,
    page: Option<(Page, vault_send::Code)>,
}

/// Where it answers with TLS, with which certificate, and that one's fingerprint.
struct Secure {
    at: String,
    has: Arc<Mutex<(Arc<ServerConfig>, String)>>,
}

fn certificate() -> (Arc<ServerConfig>, String) {
    let made = rcgen::generate_simple_self_signed(vec!["localhost".into()]).unwrap();
    let cert = made.cert.der().clone();
    let print = aws_lc_rs::digest::digest(&aws_lc_rs::digest::SHA256, &cert);
    let key = PrivateKeyDer::try_from(made.signing_key.serialize_der()).unwrap();
    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let config = ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .unwrap();
    (Arc::new(config), hex(print.as_ref()))
}

/// How many questions came over TLS.
static PASSED: AtomicU64 = AtomicU64::new(0);

/// One question and its answer, which ends when the other side closes.
fn pass_on(s: TcpStream, config: Arc<ServerConfig>, to: &str) -> std::io::Result<()> {
    let line = ServerConnection::new(config).map_err(std::io::Error::other)?;
    let mut s = StreamOwned::new(line, s);
    let (mut head, mut byte) = (Vec::new(), [0]);
    while !head.ends_with(b"\r\n\r\n") {
        s.read_exact(&mut byte)?;
        head.extend(byte);
    }
    let length = String::from_utf8_lossy(&head)
        .to_lowercase()
        .lines()
        .find_map(|l| l.strip_prefix("content-length:")?.trim().parse().ok())
        .unwrap_or(0);
    let mut body = vec![0; length];
    s.read_exact(&mut body)?;
    PASSED.fetch_add(1, Ordering::SeqCst);
    let mut there = TcpStream::connect(to)?;
    there.write_all(&head)?;
    there.write_all(&body)?;
    let mut some = [0; 16384];
    loop {
        let n = there.read(&mut some)?;
        if n == 0 {
            s.conn.send_close_notify();
            return s.flush();
        }
        s.write_all(&some[..n])?;
        s.flush()?;
    }
}

fn words(text: impl Into<String>) -> Answer {
    Answer {
        status: 200,
        kind: "text/plain; charset=utf-8",
        to: None,
        body: text.into().into_bytes(),
    }
}

fn cbor(status: u16, m: impl IntoIterator<Item = (u64, Value)>) -> Answer {
    let body = Value::Map(m.into_iter().collect()).encode();
    Answer {
        status,
        kind: "application/cbor",
        to: None,
        body: body.to_vec(),
    }
}

fn no(status: u16, code: &str) -> Answer {
    cbor(status, [(1, Value::text(code))])
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

impl Small {
    fn person(&mut self, name: &'static str) -> &mut Session {
        let lab = &self.lab;
        self.people
            .entry(name)
            .or_insert_with(|| lab.person(name, &format!("{name}'s computer")))
    }

    fn lab(&mut self, what: &str, more: &str) -> Answer {
        let mut line = self.lab.line();
        match what {
            "invitation" => {
                let code = self.lab.server.borrow_mut().invite();
                words(format!("{}#{code}", self.at))
            }
            "secure" => {
                let Some(s) = &self.secure else {
                    return no(404, "not-found");
                };
                let code = self.lab.server.borrow_mut().invite();
                words(format!("{}#{code}.{}", s.at, s.has.lock().unwrap().1))
            }
            "new-certificate" => {
                let Some(s) = &self.secure else {
                    return no(404, "not-found");
                };
                let new = certificate();
                let print = new.1.clone();
                *s.has.lock().unwrap() = new;
                words(print)
            }
            "person" if more == "Cy" => words(self.person("Cy").person_code()),
            "person" => words(self.person("Bo").person_code()),
            "family" => {
                let bo = self.person("Bo");
                let v = bo.new_vault("Family").unwrap();
                for (name, password) in [("Streaming", "invented 1"), ("Door", "invented 2")] {
                    let id = add(bo, name, password);
                    bo.move_entry(id, v).unwrap();
                }
                bo.sync(&mut line).unwrap();
                bo.share(&mut line, v, more, Role::Owner, "Anna").unwrap();
                self.family = Some(v);
                words("shared")
            }
            "rescue" => {
                let v = self.family.expect("no Family yet");
                let code = self.lab.server.borrow_mut().invite();
                let (mut company, _) = company::start(&mut line, &self.at, &[], &code, 3).unwrap();
                let who = company.person_code();
                let bo = self.person("Bo");
                bo.share(&mut line, v, &who, Role::Recovery, "Company")
                    .unwrap();
                let cy = self.person("Cy").person_code();
                company.rescue(&mut line, v, &cy).unwrap();
                words("Cy is in")
            }
            // The code of a company that nobody has let into a vault yet.
            "company" => {
                let code = self.lab.server.borrow_mut().invite();
                let (company, _) = company::start(&mut line, &self.at, &[], &code, 3).unwrap();
                words(company.person_code())
            }
            "sees" => {
                let bo = self.person("Bo");
                bo.sync(&mut line).unwrap();
                let all = bo.list();
                let all: Vec<_> = all
                    .iter()
                    .map(|l| l.summary.text(vault_model::field::TITLE))
                    .collect();
                words(all.join("\n"))
            }
            "vaults" => {
                let cy = self.person("Cy");
                cy.sync(&mut line).unwrap();
                let all: Vec<_> = cy.vaults().into_iter().filter_map(|v| v.name).collect();
                words(all.join("\n"))
            }
            "passed" => words(PASSED.load(Ordering::SeqCst).to_string()),
            "expire" => {
                self.expired = true;
                self.lab.server.borrow_mut().tokens.clear();
                words("sign in again")
            }
            "sick" | "well" => {
                self.sick = what == "sick";
                words(what)
            }
            "page" => {
                let page = Page::new().unwrap();
                let id: [u8; 16] = vault_crypto::rng::array();
                let send = Send {
                    key: page.key().to_vec(),
                    sealed: None,
                };
                self.sends.insert(hex(&id), send);
                let code = page.code(&self.at, id);
                let text = format!("{}/get#{}\n{}", self.at, code.text(), code.words());
                self.page = Some((page, code));
                words(text)
            }
            "shown" => {
                let (page, code) = self.page.take().expect("no page waits");
                let sealed = self.sends.remove(&hex(&code.id)).and_then(|s| s.sealed);
                match sealed.and_then(|s| page.open(&code, &s).ok()) {
                    Some(s) => words(format!("{}\n{}", s.username(), s.password())),
                    None => words("nothing"),
                }
            }
            _ => no(404, "not-found"),
        }
    }

    fn answer(&mut self, r: &Request) -> Answer {
        let (path, query) = r.path.split_once('?').unwrap_or((&r.path, ""));
        if let Some(what) = path.strip_prefix("/lab/") {
            return self.lab(what, query);
        }
        if self.sick {
            return no(502, "bad-gateway");
        }
        if path == "/v1/sign-in" {
            // Whoever comes here is somebody at the company.
            let code = self.lab.server.borrow_mut().invite();
            let part = |n: &str| {
                let found = query
                    .split('&')
                    .find_map(|p| p.strip_prefix(n)?.strip_prefix('='));
                found.unwrap_or_default().to_owned()
            };
            let to = format!(
                "http://127.0.0.1:{}/?state={}&code={code}",
                part("port"),
                part("state")
            );
            return Answer {
                status: 302,
                kind: "text/plain",
                to: Some(to),
                body: Vec::new(),
            };
        }
        let body =
            (!r.body.is_empty()).then(|| Value::decode(&Blob::from(r.body.clone())).unwrap());
        let mut fields = body.clone().map(|b| Fields::from_value(b).unwrap());
        if let Some(id) = path.strip_prefix("/v1/sends/") {
            let known = r
                .token
                .is_some_and(|t| self.lab.server.borrow().tokens.contains_key(&t));
            let Some(s) = self.sends.get_mut(id) else {
                return no(404, "not-found");
            };
            return match r.method.as_str() {
                "GET" if known => cbor(200, [(1, Value::bytes(&s.key))]),
                "PUT" if known && s.sealed.is_none() => {
                    s.sealed = Some(fields.as_mut().unwrap().bytes(1).unwrap());
                    cbor(200, [])
                }
                _ => no(404, "not-found"),
            };
        }
        if r.method == "POST" && path == "/v1/session" && self.expired {
            if fields.as_mut().unwrap().0.contains_key(&4) {
                self.expired = false;
            } else {
                return no(401, "sign-in");
            }
        }
        let reply = self
            .lab
            .line()
            .send(&r.method, &r.path, r.token.as_ref(), body.as_ref());
        let reply = reply.unwrap();
        if path == "/v1/server" {
            let mut m = Fields::decode(&Blob::from(reply.body.to_vec())).unwrap();
            m.0.insert(3, Value::text("Small server"));
            m.0.insert(6, Value::Uint(1));
            return cbor(200, m.0);
        }
        Answer {
            status: reply.status,
            kind: "application/cbor",
            to: None,
            body: reply.body.to_vec(),
        }
    }
}

fn read(s: &TcpStream) -> Option<Request> {
    let mut r = BufReader::new(s);
    let mut line = String::new();
    r.read_line(&mut line).ok().filter(|n| *n > 0)?;
    let mut first = line.split(' ');
    let (method, path) = (first.next()?.to_owned(), first.next()?.to_owned());
    let (mut len, mut token) = (0, None);
    loop {
        let mut h = String::new();
        r.read_line(&mut h).ok().filter(|n| *n > 0)?;
        let Some((name, value)) = h.trim().split_once(": ") else {
            break;
        };
        match name.to_lowercase().as_str() {
            "content-length" => len = value.parse().ok()?,
            "authorization" => {
                let t = value.strip_prefix("Bearer ")?;
                let b: Option<Vec<u8>> = (0..t.len() / 2)
                    .map(|i| u8::from_str_radix(t.get(2 * i..2 * i + 2)?, 16).ok())
                    .collect();
                token = b?.try_into().ok();
            }
            _ => {}
        }
    }
    let mut body = vec![0; len];
    r.read_exact(&mut body).ok()?;
    Some(Request {
        method,
        path,
        token,
        body,
    })
}

/// Say when something changed, until whoever listens has gone.
fn notices(mut s: TcpStream, changes: &AtomicU64) -> std::io::Result<()> {
    write!(
        s,
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n: hello\n\n"
    )?;
    let (mut seen, mut said) = (changes.load(Ordering::SeqCst), Instant::now());
    loop {
        std::thread::sleep(Duration::from_millis(100));
        let now = changes.load(Ordering::SeqCst);
        if now != seen {
            write!(s, "data: {{}}\n\n")?;
            (seen, said) = (now, Instant::now());
        } else if said.elapsed() > Duration::from_secs(10) {
            write!(s, ": still here\n\n")?;
            said = Instant::now();
        }
    }
}

fn serve(s: TcpStream, ask: &Sender<(Request, Sender<Answer>)>, changes: &AtomicU64) {
    let Some(r) = read(&s) else { return };
    if r.path == "/v1/notices" {
        let _ = notices(s, changes);
        return;
    }
    let (tell, told) = channel();
    let changing = r.method != "GET" && r.path.ends_with("/log") || r.path.starts_with("/lab/");
    ask.send((r, tell)).unwrap();
    let a = told.recv().unwrap_or_else(|_| no(503, "unavailable"));
    if changing {
        changes.fetch_add(1, Ordering::SeqCst);
    }
    let to =
        a.to.map(|t| format!("Location: {t}\r\n"))
            .unwrap_or_default();
    let head = format!(
        "HTTP/1.1 {} Answer\r\nContent-Type: {}\r\n{to}Content-Length: {}\r\nConnection: close\r\n\r\n",
        a.status,
        a.kind,
        a.body.len()
    );
    let mut s = s;
    let _ = s
        .write_all(head.as_bytes())
        .and_then(|()| s.write_all(&a.body));
}

/// Everyone who comes to this port. Windows looks for "localhost" at ::1 first,
/// and takes two seconds to give up when nobody is there.
fn comers(port: &str) -> impl Iterator<Item = TcpStream> + use<> {
    let (tell, came) = channel();
    let four = TcpListener::bind(format!("127.0.0.1:{port}")).unwrap();
    for listener in [Some(four), TcpListener::bind(format!("[::1]:{port}")).ok()] {
        let (Some(listener), tell) = (listener, tell.clone()) else {
            continue;
        };
        std::thread::spawn(move || {
            for s in listener.incoming().flatten() {
                let _ = tell.send(s);
            }
        });
    }
    came.into_iter()
}

fn main() {
    let port = std::env::args().nth(1).expect("give a port");
    let all = comers(&port);
    let secure = std::env::args().nth(2).map(|own| {
        let has = Arc::new(Mutex::new(certificate()));
        let (now, to) = (has.clone(), format!("127.0.0.1:{port}"));
        let all = comers(&own);
        std::thread::spawn(move || {
            for s in all {
                let (config, to) = (now.lock().unwrap().0.clone(), to.clone());
                std::thread::spawn(move || pass_on(s, config, &to));
            }
        });
        Secure {
            at: format!("https://localhost:{own}"),
            has,
        }
    });
    let mut small = Small {
        at: format!("http://localhost:{port}"),
        secure,
        lab: Lab::new(),
        people: BTreeMap::new(),
        family: None,
        expired: false,
        sick: false,
        sends: BTreeMap::new(),
        page: None,
    };
    let (ask, asked) = channel::<(Request, Sender<Answer>)>();
    let changes = Arc::new(AtomicU64::new(0));
    std::thread::spawn(move || {
        for s in all {
            let (ask, changes) = (ask.clone(), changes.clone());
            std::thread::spawn(move || serve(s, &ask, &changes));
        }
    });
    println!("ready");
    for (r, tell) in asked {
        // One bad request mustn't end it: whoever sent it hears nothing back.
        let a = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| small.answer(&r)));
        if let Ok(a) = a {
            let _ = tell.send(a);
        }
    }
}
