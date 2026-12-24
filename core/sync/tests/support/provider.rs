//! A stand-in for a company's sign-in: an OpenID Connect provider that knows
//! one person at a time and lets them in without asking.

use super::{message, tls};
use aws_lc_rs::digest::{SHA256, digest};
use aws_lc_rs::rsa::{KeyPair, KeySize};
use aws_lc_rs::signature::{KeyPair as _, RSA_PKCS1_SHA256};
use rustls::{ServerConnection, StreamOwned};
use std::collections::HashMap;
use std::io::Write;
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

pub const CLIENT: &str = "vault-test";

/// What it says next.
#[derive(Clone)]
pub struct Says {
    pub person: String,
    pub email: String,
    /// As it goes in JSON, so it may hold escapes.
    pub username: String,
    pub verified: bool,
    pub audience: String,
    pub nonce: Option<String>,
    /// Seconds from now until its token runs out.
    pub lasts: i64,
    /// Sign with a key that it doesn't publish.
    pub forged: bool,
    /// Refuse instead.
    pub refuses: bool,
}

pub struct Provider {
    pub issuer: String,
    /// Its certificate, in PEM.
    pub pem: String,
    pub says: Arc<Mutex<Says>>,
}

pub fn base64(bytes: &[u8], url: bool) -> String {
    let letters: Vec<char> = ('A'..='Z')
        .chain('a'..='z')
        .chain('0'..='9')
        .chain(if url { ['-', '_'] } else { ['+', '/'] })
        .collect();
    let mut s = String::new();
    for three in bytes.chunks(3) {
        let n = three.iter().fold(0u32, |n, b| n << 8 | u32::from(*b)) << (8 * (3 - three.len()));
        for i in 0..=three.len() {
            s.push(letters[(n >> (18 - 6 * i) & 63) as usize]);
        }
        if !url {
            s.push_str(&"="[..].repeat(3 - three.len()));
        }
    }
    s
}

fn fields(s: &str) -> HashMap<String, String> {
    s.split('&')
        .filter_map(|p| p.split_once('='))
        .map(|(k, v)| {
            let mut out = Vec::new();
            let mut b = v.bytes();
            while let Some(c) = b.next() {
                out.push(match c {
                    b'%' => {
                        let two = [b.next().unwrap(), b.next().unwrap()];
                        u8::from_str_radix(std::str::from_utf8(&two).unwrap(), 16).unwrap()
                    }
                    b'+' => b' ',
                    c => c,
                });
            }
            (k.to_owned(), String::from_utf8(out).unwrap())
        })
        .collect()
}

impl Provider {
    pub fn start() -> Self {
        let (config, cert) = tls();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let issuer = format!(
            "https://localhost:{}",
            listener.local_addr().unwrap().port()
        );
        let says = Arc::new(Mutex::new(Says {
            person: "person-1".into(),
            email: "ada@company.example".into(),
            username: "ada".into(),
            verified: true,
            audience: CLIENT.into(),
            nonce: None,
            lasts: 300,
            forged: false,
            refuses: false,
        }));
        let lines: Vec<String> = base64(&cert, false)
            .as_bytes()
            .chunks(64)
            .map(|l| String::from_utf8(l.to_vec()).unwrap())
            .collect();
        let pem = format!(
            "-----BEGIN CERTIFICATE-----\n{}\n-----END CERTIFICATE-----\n",
            lines.join("\n")
        );
        let make = || KeyPair::generate(KeySize::Rsa2048).unwrap();
        let keys = Arc::new((make(), make()));
        let waiting = Arc::new(Mutex::new(HashMap::new()));
        let (at, says2) = (issuer.clone(), says.clone());
        std::thread::spawn(move || {
            for client in listener.incoming() {
                let conn = ServerConnection::new(config.clone()).unwrap();
                let mut client = StreamOwned::new(conn, client.unwrap());
                let (at, says) = (at.clone(), says2.clone());
                let (keys, waiting) = (keys.clone(), waiting.clone());
                std::thread::spawn(move || {
                    let Some(m) = message(&mut client) else {
                        return;
                    };
                    let m = String::from_utf8(m).unwrap();
                    let path = m.split(' ').nth(1).unwrap();
                    let body = m.split_once("\r\n\r\n").unwrap().1;
                    let s = says.lock().unwrap().clone();
                    let reply = answer(&at, path, body, &s, &keys, &waiting);
                    client.write_all(reply.as_bytes()).unwrap();
                    client.conn.send_close_notify();
                    let _ = client.flush();
                });
            }
        });
        Self { issuer, pem, says }
    }
    pub fn now(&self, change: impl FnOnce(&mut Says)) {
        change(&mut self.says.lock().unwrap());
    }
}

/// What was asked, by the code that was given for it.
type Waiting = Mutex<HashMap<String, HashMap<String, String>>>;

fn answer(
    at: &str,
    path: &str,
    body: &str,
    says: &Says,
    keys: &(KeyPair, KeyPair),
    waiting: &Waiting,
) -> String {
    let json = |s: String| {
        format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\
             Connection: close\r\n\r\n{s}",
            s.len()
        )
    };
    let no = "HTTP/1.1 400 No\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_owned();
    let (path, query) = path.split_once('?').unwrap_or((path, ""));
    match path {
        "/.well-known/openid-configuration" => json(format!(
            r#"{{"issuer":"{at}","authorization_endpoint":"{at}/authorize","token_endpoint":"{at}/token","jwks_uri":"{at}/keys"}}"#
        )),
        "/authorize" => {
            let q = fields(query);
            let back = format!("{}?state={}", q["redirect_uri"], q["state"]);
            assert_eq!(q["code_challenge_method"], "S256");
            let code = base64(digest(&SHA256, q["state"].as_bytes()).as_ref(), true);
            let more = if says.refuses {
                "error=access_denied&error_description=secret-words".into()
            } else {
                format!("code={code}")
            };
            waiting.lock().unwrap().insert(code, q);
            format!(
                "HTTP/1.1 302 Found\r\nLocation: {back}&{more}\r\nContent-Length: 0\r\n\
                 Connection: close\r\n\r\n"
            )
        }
        "/token" => {
            let f = fields(body);
            let Some(q) = waiting.lock().unwrap().remove(&f["code"]) else {
                return no;
            };
            let proof = base64(
                digest(&SHA256, f["code_verifier"].as_bytes()).as_ref(),
                true,
            );
            if proof != q["code_challenge"]
                || f["redirect_uri"] != q["redirect_uri"]
                || f["client_id"] != CLIENT
            {
                return no;
            }
            let now = i64::try_from(vault_store::now()).unwrap();
            let head = base64(br#"{"alg":"RS256","typ":"JWT","kid":"k1"}"#, true);
            let claims = format!(
                r#"{{"iss":"{at}","sub":"{}","aud":"{}","nonce":"{}","iat":{},"exp":{},"email":"{}","preferred_username":"{}","email_verified":{}}}"#,
                says.person,
                says.audience,
                says.nonce.as_ref().unwrap_or(&q["nonce"]),
                now + says.lasts.min(0) - 600,
                now + says.lasts,
                says.email,
                says.username,
                says.verified
            );
            let text = format!("{head}.{}", base64(claims.as_bytes(), true));
            let key = if says.forged { &keys.1 } else { &keys.0 };
            let mut signature = vec![0; key.public_modulus_len()];
            let random = aws_lc_rs::rand::SystemRandom::new();
            key.sign(&RSA_PKCS1_SHA256, &random, text.as_bytes(), &mut signature)
                .unwrap();
            json(format!(
                r#"{{"token_type":"Bearer","access_token":"unused","id_token":"{text}.{}"}}"#,
                base64(&signature, true)
            ))
        }
        "/keys" => {
            let public = keys.0.public_key();
            let n = base64(public.modulus().big_endian_without_leading_zero(), true);
            let e = base64(public.exponent().big_endian_without_leading_zero(), true);
            json(format!(
                r#"{{"keys":[{{"kty":"RSA","use":"sig","alg":"RS256","kid":"k1","n":"{n}","e":"{e}"}}]}}"#
            ))
        }
        _ => no,
    }
}
