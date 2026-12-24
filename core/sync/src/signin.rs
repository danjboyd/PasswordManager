//! Signing in with a work account. A browser does the signing in, and hands
//! this program a code on an address that only this computer can reach. See
//! `format/SERVER.md`, section 2.

use crate::{address, offline};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::time::{Duration, Instant};
use vault_store::{Error, Result};
use zeroize::Zeroizing;

/// What the browser shows at the end.
const PAGE: &str = "<!doctype html><meta charset=utf-8><title>Vault</title>\
<p style=\"font:18px sans-serif;margin:3em\">";
/// The longest request a browser could need to send us.
const LONGEST: usize = 16 * 1024;

/// A sign-in under way in a browser.
pub struct SignIn {
    listener: TcpListener,
    state: String,
    secret: Zeroizing<String>,
    url: String,
}

/// What a finished sign-in gives. It works once, within two minutes.
pub struct SignedIn {
    /// The server's code.
    pub code: String,
    /// The secret without which the code is worth nothing.
    pub secret: Zeroizing<String>,
}

impl core::fmt::Debug for SignIn {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("SignIn")
    }
}

impl core::fmt::Debug for SignedIn {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("SignedIn")
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn random<const N: usize>() -> Result<Zeroizing<[u8; N]>> {
    let mut b = Zeroizing::new([0; N]);
    aws_lc_rs::rand::fill(b.as_mut())
        .map_err(|_| offline("this computer has no random numbers"))?;
    Ok(b)
}

impl SignIn {
    /// Get ready. Open [`SignIn::url`] in a browser next, then wait.
    ///
    /// # Errors
    /// [`Error::Offline`] if the address is wrong or nothing here can listen.
    pub fn start(at: &str) -> Result<Self> {
        let at = address(at).map_err(|e| offline(e.0))?;
        let listener = TcpListener::bind(("127.0.0.1", 0)).map_err(|e| offline(e.to_string()))?;
        let port = listener
            .local_addr()
            .and_then(|a| listener.set_nonblocking(true).map(|()| a.port()))
            .map_err(|e| offline(e.to_string()))?;
        let secret = Zeroizing::new(hex(random::<32>()?.as_ref()));
        let digest = aws_lc_rs::digest::digest(&aws_lc_rs::digest::SHA256, secret.as_bytes());
        let state = hex(random::<16>()?.as_ref());
        Ok(Self {
            url: format!(
                "{at}/v1/sign-in?challenge={}&state={state}&port={port}",
                hex(digest.as_ref())
            ),
            listener,
            state,
            secret,
        })
    }

    /// The page to open. It holds nothing secret.
    #[must_use]
    pub fn url(&self) -> &str {
        &self.url
    }

    /// Wait for the browser to come back, for as long as `go_on` says so. It's
    /// asked several times a second.
    ///
    /// # Errors
    /// [`Error::Refused`] with `sign-in-` and a reason if the provider or the
    /// server said no, or with `sign-in-stopped` if `go_on` did.
    pub fn wait(self, go_on: &mut dyn FnMut() -> bool) -> Result<SignedIn> {
        while go_on() {
            let Ok((stream, _)) = self.listener.accept() else {
                std::thread::sleep(Duration::from_millis(100));
                continue;
            };
            match self.answer(stream) {
                Some(Ok(code)) => {
                    return Ok(SignedIn {
                        code,
                        secret: self.secret,
                    });
                }
                Some(Err(why)) => return Err(Error::Refused(format!("sign-in-{why}"))),
                // Any page can send a browser here. Only ours knows the state.
                None => {}
            }
        }
        Err(Error::Refused("sign-in-stopped".into()))
    }

    /// Read one request and answer it: a code, a refusal, or nothing for us.
    fn answer(&self, mut s: TcpStream) -> Option<core::result::Result<String, String>> {
        let line = first_line(&mut s)?;
        let found = read(&line, &self.state);
        let (status, text) = match &found {
            Some(Ok(_)) => (
                "200 OK",
                "You're signed in. Close this and go back to Vault.",
            ),
            Some(Err(_)) => ("200 OK", "That didn't work. Go back to Vault to see why."),
            None => ("404 Not Found", "Nothing is here."),
        };
        let page = format!("{PAGE}{text}</p>");
        let _ = write!(
            s,
            "HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\n\
             Content-Length: {}\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n\
             Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\n\
             Connection: close\r\n\r\n{page}",
            page.len()
        );
        found
    }
}

/// The first line of a request, once all of its headers are here. A browser
/// that's sent an answer earlier may show an error instead.
fn first_line(s: &mut TcpStream) -> Option<String> {
    let end = Instant::now().checked_add(Duration::from_secs(3))?;
    s.set_nonblocking(false).ok()?;
    s.set_write_timeout(Some(Duration::from_secs(3))).ok()?;
    let mut all = Vec::new();
    let mut some = [0; 1024];
    while !all.windows(4).any(|w| w == b"\r\n\r\n") {
        let left = end.checked_duration_since(Instant::now())?;
        s.set_read_timeout(Some(left.max(Duration::from_millis(1))))
            .ok()?;
        let n = s.read(&mut some).ok().filter(|n| *n > 0)?;
        all.extend_from_slice(some.get(..n)?);
        if all.len() > LONGEST {
            return None;
        }
    }
    let line = all.split(|b| *b == b'\r').next()?;
    core::str::from_utf8(line).ok().map(str::to_owned)
}

/// Read `GET /?state=…&code=… HTTP/1.1`, if the state is right.
fn read(line: &str, state: &str) -> Option<core::result::Result<String, String>> {
    let query = line.strip_prefix("GET /?")?.split(' ').next()?;
    let value = |name: &str| {
        query
            .split('&')
            .find_map(|p| p.strip_prefix(name)?.strip_prefix('='))
            .filter(|v| v.len() <= 64)
    };
    if value("state") != Some(state) {
        return None;
    }
    let plain = |v: &str| {
        v.chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_".contains(c))
    };
    if let Some(code) = value("code").filter(|v| plain(v)) {
        return Some(Ok(code.to_owned()));
    }
    let why = value("error").filter(|v| plain(v)).unwrap_or("rejected");
    Some(Err(why.replace('_', "-")))
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::panic)]
mod tests {
    use super::*;

    fn ask(port: &str, what: &str) -> String {
        let mut s = TcpStream::connect(format!("127.0.0.1:{port}")).unwrap();
        write!(s, "GET {what} HTTP/1.1\r\nHost: x\r\n\r\n").unwrap();
        let mut all = String::new();
        s.read_to_string(&mut all).unwrap();
        all
    }

    #[test]
    fn only_the_right_state_is_heard() {
        let s = SignIn::start("https://vault.example").unwrap();
        let url = s.url().to_owned();
        let part = |n: &str| {
            let rest = url.split_once(&format!("{n}=")).unwrap().1;
            rest.split('&').next().unwrap().to_owned()
        };
        let (state, port) = (part("state"), part("port"));
        assert!(!url.contains(s.secret.as_str()));
        let asking = std::thread::spawn(move || {
            // One that says nothing, one that's gone, and three that lie.
            let silent = TcpStream::connect(format!("127.0.0.1:{port}")).unwrap();
            drop(TcpStream::connect(format!("127.0.0.1:{port}")).unwrap());
            for bad in ["/favicon.ico", "/?code=AAAA", "/?state=00&code=AAAA"] {
                assert!(ask(&port, bad).starts_with("HTTP/1.1 404"));
            }
            let good = ask(&port, &format!("/?state={state}&code=ABCD-0123"));
            assert!(good.contains("You're signed in"));
            drop(silent);
        });
        let got = s.wait(&mut || true).unwrap();
        assert_eq!(got.code, "ABCD-0123");
        asking.join().unwrap();
    }

    #[test]
    fn a_refusal_keeps_its_reason_and_nothing_strange() {
        let r = |l: &str| read(l, "55");
        assert_eq!(
            r("GET /?state=55&error=admission_denied HTTP/1.1"),
            Some(Err("admission-denied".into()))
        );
        assert_eq!(
            r("GET /?state=55&error=<b>&x=1 HTTP/1.1"),
            Some(Err("rejected".into()))
        );
        assert_eq!(r("POST /?state=55&code=A HTTP/1.1"), None);
        let s = SignIn::start("https://vault.example").unwrap();
        assert!(matches!(s.wait(&mut || false), Err(Error::Refused(_))));
    }
}
