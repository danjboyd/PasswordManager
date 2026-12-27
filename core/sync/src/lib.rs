//! Reaches a server over HTTPS. See `format/SERVER.md`, section 1.

pub mod signin;
mod tls;

use std::io::{BufRead, BufReader, Read};
use std::sync::Arc;
use std::time::Duration;
use tls::{Seen, Tls};
use ureq::unversioned::resolver::DefaultResolver;
use ureq::unversioned::transport::{Connector, TcpConnector};
use vault_model::Value;
use vault_store::session::sync::{Reply, Wire};
use vault_store::{Error, Result};

/// The largest answer a server may give.
const MOST: u64 = 32 * 1024 * 1024;
/// The longest line in a notice.
const LONGEST: u64 = 64 * 1024;
/// The server says something every 15 seconds. After this long, it's gone.
const QUIET: Duration = Duration::from_secs(40);

fn offline(why: impl Into<String>) -> Error {
    Error::Offline(why.into())
}

/// What's wrong with something a person typed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Mistyped(pub &'static str);

impl core::fmt::Display for Mistyped {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str(self.0)
    }
}

impl std::error::Error for Mistyped {}

/// Check an address and put it in one form: `https://host` or
/// `https://host:port`. Only this computer may be reached without encryption.
///
/// # Errors
/// [`Mistyped`], saying what's wrong with it.
pub fn address(text: &str) -> core::result::Result<String, Mistyped> {
    let text = text.trim().trim_end_matches('/');
    let full = if text.contains("://") {
        text.to_owned()
    } else {
        format!("https://{text}")
    };
    let wrong = || Mistyped("that isn't a server address, such as https://passwords.example");
    let uri: ureq::http::Uri = full.parse().map_err(|_| wrong())?;
    let host = uri.host().filter(|h| !h.is_empty()).ok_or_else(wrong)?;
    let here = ["localhost", "127.0.0.1", "[::1]"].contains(&host);
    let plain = uri.path_and_query().is_none_or(|p| p.as_str() == "/");
    let name = uri.authority().ok_or_else(wrong)?.as_str();
    if !plain || name.contains('@') || full.contains('#') {
        return Err(wrong());
    }
    match uri.scheme_str() {
        Some("https") => Ok(format!("https://{}", name.to_lowercase())),
        Some("http") if here => Ok(format!("http://{name}")),
        Some("http") => Err(Mistyped("the address must start with https://")),
        _ => Err(wrong()),
    }
}

/// An invitation: `https://address#CODE`, with `.` and the certificate's
/// fingerprint after it when the certificate is the server's own. Browsers and
/// proxies never pass on what follows `#`.
#[derive(Clone, PartialEq, Eq)]
pub struct Invitation {
    /// The server's address.
    pub address: String,
    /// The code that works once.
    pub code: String,
    /// The certificate to trust, or empty for the usual rules.
    pub pin: Vec<u8>,
}

impl core::fmt::Debug for Invitation {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Invitation").finish_non_exhaustive()
    }
}

impl Invitation {
    /// Read one.
    ///
    /// # Errors
    /// [`Mistyped`], saying what's wrong with it.
    pub fn read(text: &str) -> core::result::Result<Self, Mistyped> {
        let wrong = || Mistyped("that isn't an invitation. It looks like https://address#CODE");
        let (at, rest) = text.trim().split_once('#').ok_or_else(wrong)?;
        let (code, pin) = rest.split_once('.').unwrap_or((rest, ""));
        let pin = if pin.is_empty() {
            Vec::new()
        } else {
            unhex(pin).filter(|p| p.len() == 32).ok_or_else(wrong)?
        };
        Ok(Self {
            address: address(at)?,
            code: code.to_owned(),
            pin,
        })
    }
}

fn unhex(text: &str) -> Option<Vec<u8>> {
    if !text.is_ascii() {
        return None;
    }
    text.as_bytes()
        .chunks(2)
        .map(|two| {
            u8::from_str_radix(core::str::from_utf8(two).ok().filter(|t| t.len() == 2)?, 16).ok()
        })
        .collect()
}

/// A connection to one server. It's kept open between requests, and shared
/// with its clones.
#[derive(Debug, Clone)]
pub struct Https {
    address: String,
    agent: ureq::Agent,
    seen: Arc<Seen>,
    /// Whether it must show one certificate and no other.
    pinned: bool,
}

impl Https {
    /// Get ready to reach a server. `pin` is the SHA-256 of the only
    /// certificate to trust, or empty for the computer's usual rules.
    ///
    /// # Errors
    /// [`Error::Offline`] if the address is wrong.
    pub fn new(at: &str, pin: &[u8]) -> Result<Self> {
        let config = ureq::Agent::config_builder()
            .http_status_as_error(false)
            .max_redirects(0)
            .max_redirects_will_error(false)
            .user_agent("Vault")
            // Whatever the environment says: the way to a server is direct.
            .proxy(None)
            .timeout_connect(Some(Duration::from_secs(10)))
            .timeout_global(Some(Duration::from_secs(120)))
            .build();
        let seen = Arc::new(Seen::default());
        let tls = Tls::new(pin, &seen).map_err(|e| offline(e.to_string()))?;
        Ok(Self {
            address: address(at).map_err(|e| offline(e.0))?,
            agent: ureq::Agent::with_parts(
                config,
                ().chain(TcpConnector::default()).chain(tls),
                DefaultResolver::default(),
            ),
            seen,
            pinned: !pin.is_empty(),
        })
    }

    /// Reach a server for the first time, to pair with it. A certificate that
    /// the usual rules refuse is used all the same, and its fingerprint is
    /// returned. That's safe only because the other computer's answer must
    /// name the same certificate, and is bound to the code.
    ///
    /// # Errors
    /// [`Error::Offline`].
    pub fn meet(at: &str) -> Result<(Self, Vec<u8>)> {
        let mut usual = Self::new(at, &[])?;
        match usual.send("GET", "/v1/server", None, None) {
            Ok(_) => Ok((usual, Vec::new())),
            Err(e) => match usual.seen.refused() {
                Some(pin) => Ok((Self::new(at, &pin)?, pin.to_vec())),
                None => Err(e),
            },
        }
    }

    fn request(
        &self,
        method: &str,
        path: &str,
        token: Option<&[u8; 32]>,
    ) -> Result<ureq::http::request::Builder> {
        let mut request = ureq::http::Request::builder()
            .method(method)
            .uri(format!("{}{path}", self.address));
        if let Some(t) = token {
            let mut line = zeroize::Zeroizing::new(String::from("Bearer "));
            for b in t {
                line.push_str(&format!("{b:02x}"));
            }
            let mut value =
                ureq::http::HeaderValue::from_str(&line).map_err(|e| offline(e.to_string()))?;
            value.set_sensitive(true);
            request = request.header("Authorization", value);
        }
        Ok(request)
    }

    fn explain(&self, e: &ureq::Error) -> Error {
        match self.seen.refused() {
            Some(_) if self.pinned => offline("it has another certificate than before"),
            Some(_) => offline("its certificate isn't one this vault trusts"),
            None => offline(e.to_string()),
        }
    }

    /// Wait for the server to say that something changed. Sync once after
    /// this returns, since notices from before it are lost, and then after each.
    ///
    /// # Errors
    /// [`Error::Offline`], or [`Error::Refused`] with `auth` if the token has run out.
    pub fn notices(&self, token: &[u8; 32]) -> Result<Notices> {
        let request = self
            .request("GET", "/v1/notices", Some(token))?
            .header("Accept", "text/event-stream")
            .body(())
            .map_err(|e| offline(e.to_string()))?;
        let request = self
            .agent
            .configure_request(request)
            .timeout_global(None)
            .timeout_recv_response(Some(Duration::from_secs(20)))
            .timeout_per_read(Some(QUIET))
            .build();
        self.seen.clear();
        let reply = self.agent.run(request).map_err(|e| self.explain(&e))?;
        let events = reply
            .headers()
            .get("Content-Type")
            .is_some_and(|t| t.as_bytes().starts_with(b"text/event-stream"));
        match reply.status().as_u16() {
            200 if events => Ok(Notices(BufReader::new(reply.into_body().into_reader()))),
            401 => Err(Error::Refused("auth".into())),
            n => Err(Error::Refused(format!("status-{n}"))),
        }
    }

    /// The address, in its one form.
    #[must_use]
    pub fn address(&self) -> &str {
        &self.address
    }
}

/// A connection on which the server says when something changed.
pub struct Notices(BufReader<ureq::BodyReader<'static>>);

impl core::fmt::Debug for Notices {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("Notices")
    }
}

impl Notices {
    /// Wait. `true` means something changed. `false` means nothing has, and
    /// comes every 15 seconds, so that the caller can see whether to go on.
    ///
    /// # Errors
    /// [`Error::Offline`] once the connection is gone. Make a new one.
    pub fn wait(&mut self) -> Result<bool> {
        // What a notice says doesn't matter: nothing the server says is
        // believed until syncing has checked it.
        let mut changed = false;
        for _ in 0..100 {
            let mut line = Vec::new();
            let n = (&mut self.0)
                .take(LONGEST)
                .read_until(b'\n', &mut line)
                .map_err(|e| offline(e.to_string()))?;
            match line.as_slice() {
                _ if n == 0 || n as u64 == LONGEST => return Err(offline("the server hung up")),
                b"\n" | b"\r\n" => return Ok(changed),
                l => changed |= l.starts_with(b"data:"),
            }
        }
        // Nothing ours says takes this many lines.
        Err(offline("the server wouldn't stop talking"))
    }
}

impl Wire for Https {
    fn send(
        &mut self,
        method: &str,
        path: &str,
        token: Option<&[u8; 32]>,
        body: Option<&Value>,
    ) -> Result<Reply> {
        let request = self
            .request(method, path, token)?
            .header("Accept", "application/cbor");
        self.seen.clear();
        let sent = match body {
            Some(b) => request
                .header("Content-Type", "application/cbor")
                .body(b.encode())
                .map_err(ureq::Error::from)
                .and_then(|r| self.agent.run(r)),
            None => request
                .body(())
                .map_err(ureq::Error::from)
                .and_then(|r| self.agent.run(r)),
        };
        let mut reply = sent.map_err(|e| self.explain(&e))?;
        let status = reply.status().as_u16();
        let mut body = Vec::new();
        reply
            .body_mut()
            .as_reader()
            .take(MOST.saturating_add(1))
            .read_to_end(&mut body)
            .map_err(|e| offline(e.to_string()))?;
        if body.len() as u64 > MOST {
            return Err(Error::BadServer(vault_store::Fault::Malformed));
        }
        Ok(Reply { status, body })
    }
}
