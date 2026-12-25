//! Send to computer, from the side of the device that has the password.

use super::Session;
use super::sync::{Wire, bad, call, hex};
use crate::{Error, Result};
use std::collections::BTreeMap;
use vault_model::{EntryId, Value, field};
use vault_send::Code;

/// A page that's ready for a password, whose key was checked against its code.
#[derive(Debug)]
pub struct Waiting {
    code: Code,
    key: Vec<u8>,
}

impl Waiting {
    /// The words that the page shows too.
    #[must_use]
    pub fn words(&self) -> String {
        self.code.words()
    }

    /// The address of the page, as the code gave it.
    #[must_use]
    pub fn address(&self) -> &str {
        &self.code.address
    }
}

fn told(e: vault_send::Error) -> Error {
    match e {
        vault_send::Error::WrongKey => Error::Refused("send-key".into()),
        vault_send::Error::TooLarge => Error::TooLarge,
        vault_send::Error::Crypto(e) => Error::Crypto(e),
        _ => bad(),
    }
}

/// The page's own address, if the server gives it one apart from its own.
fn page_of(wire: &mut dyn Wire) -> Result<Option<String>> {
    let mut m = call(wire, "GET", "/v1/server", None, None)?;
    Ok(m.0.remove(&7).and_then(|p| p.as_text().map(str::to_owned)))
}

impl Session {
    /// The address of the server that has this vault's page, such as
    /// `https://passwords.example`. The page itself is at `/get` there.
    ///
    /// # Errors
    /// [`Error::NoServer`], or when the server can't be reached.
    pub fn send_page(&mut self, wire: &mut dyn Wire) -> Result<String> {
        let link = self.link()?.ok_or(Error::NoServer)?;
        Ok(page_of(wire)?.unwrap_or(link.address))
    }

    /// Look at what a code from a server's page leads to. Nothing is sent.
    ///
    /// # Errors
    /// [`Error::Refused`] with `send-elsewhere` if the code is from another
    /// server than this vault's, `send-key` if the server gave a false key, or
    /// `not-found` if the page has waited too long.
    pub fn look_at_send(&mut self, wire: &mut dyn Wire, code: &Code) -> Result<Waiting> {
        let link = self.link()?.ok_or(Error::NoServer)?;
        // A browser leaves the usual port out of the page's address.
        let plain = |a: &str| a.strip_suffix(":443").unwrap_or(a).to_ascii_lowercase();
        if plain(&link.address) != plain(&code.address) {
            // Where the rest is behind a VPN, the page has an address of its own.
            if page_of(wire)?.is_none_or(|p| plain(&p) != plain(&code.address)) {
                return Err(Error::Refused("send-elsewhere".into()));
            }
        }
        let mut m = self.ask(wire, "GET", code, None)?;
        let key = m.bytes(1).map_err(|_| bad())?;
        code.check(&key).map_err(told)?;
        let code = code.clone();
        Ok(Waiting { code, key })
    }

    /// Send an entry's username and password there, and nothing else of it.
    ///
    /// # Errors
    /// [`Error::NotFound`] if it has no password. [`Error::Refused`] with
    /// `send-choice` if devices disagree about the password.
    pub fn send_to(&mut self, wire: &mut dyn Wire, to: &Waiting, id: EntryId) -> Result<()> {
        let entry = self.entry(id)?;
        if entry.secrets.choices(field::PASSWORD).len() > 1 {
            return Err(Error::Refused("send-choice".into()));
        }
        let password = entry.secrets.get(field::PASSWORD).and_then(Value::as_text);
        let password = password.filter(|p| !p.is_empty()).ok_or(Error::NotFound)?;
        let username = entry.summary.text(field::USERNAME);
        let sealed = to
            .code
            .seal(&to.key, username.as_bytes(), password.as_bytes())
            .map_err(told)?;
        let body = Value::Map(BTreeMap::from([(1, Value::bytes(&sealed))]));
        self.ask(wire, "PUT", &to.code, Some(body)).map(drop)
    }

    /// Ask as this device, signing in again if the session has ended.
    fn ask(
        &mut self,
        wire: &mut dyn Wire,
        method: &str,
        code: &Code,
        body: Option<Value>,
    ) -> Result<vault_model::cbor::Fields> {
        let path = format!("/v1/sends/{}", hex(&code.id));
        let token = self.sign_in(wire)?;
        match call(wire, method, &path, Some(&token), body.clone()) {
            Err(Error::Refused(c)) if c == "auth" => {
                self.token = None;
                let token = self.sign_in(wire)?;
                call(wire, method, &path, Some(&token), body)
            }
            other => other,
        }
    }
}
