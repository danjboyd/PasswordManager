//! Adding a device to a person, with a code shown on one screen and typed on
//! the other. The server carries the messages but never sees the code.
//! See `format/SERVER.md`, section 4.

use crate::session::sync::{Link, Wire, call, hex};
use crate::{Error, Result, Session};
use std::collections::BTreeMap;
use std::path::Path;
use vault_crypto::keys::DeviceKeys;
use vault_crypto::mac::hmac_sha512;
use vault_crypto::passphrase::{Cost, read_short_code, short_code};
use vault_crypto::{LockedBuf, ct_eq, derive, open_unlocked, seal, sha512_256};
use vault_model::cbor::Fields;
use vault_model::{Blob, DeviceId, UserId, Value};
use vault_verify::{Device, Fault, UserLog};

fn bad() -> Error {
    Error::BadServer(Fault::Malformed)
}

/// The keys a pairing code gives.
struct Secret(LockedBuf);

impl Secret {
    fn read(code: &str) -> Result<Self> {
        read_short_code(code).map(Self).map_err(|_| Error::WrongKey)
    }

    fn key(&self, label: &str, len: usize) -> Result<LockedBuf> {
        Ok(derive(self.0.as_slice(), label, &[], len)?)
    }

    /// Where the server keeps this pairing. It says nothing about the code.
    fn path(&self) -> Result<String> {
        let id = self.key("vault/pairing-id/v1", 16)?;
        Ok(format!("/v1/pairings/{}", hex(id.as_slice())))
    }

    fn mac(&self, label: &str, message: &[u8]) -> Result<[u8; 64]> {
        Ok(hmac_sha512(self.key(label, 64)?.as_slice(), &[message]))
    }

    fn check(&self, label: &str, m: &mut Fields, at: u64) -> Result<Vec<u8>> {
        let message = m.bytes(at).map_err(|_| bad())?;
        let mac = m.bytes(at.saturating_add(1)).map_err(|_| bad())?;
        if ct_eq(&mac, &self.mac(label, &message)?) {
            Ok(message)
        } else {
            Err(Error::BadServer(Fault::Forged))
        }
    }

    fn signed(&self, label: &str, message: Vec<u8>) -> Result<Value> {
        let mac = self.mac(label, &message)?;
        Ok(Value::Map(BTreeMap::from([
            (1, Value::bytes(&message)),
            (2, Value::bytes(&mac)),
        ])))
    }
}

const OFFER: &str = "vault/pairing-offer/v1";
const ANSWER: &str = "vault/pairing-answer/v1";
const NAME: &str = "vault/pairing-name/v1";

/// The new device's side. Dropping it forgets its keys.
#[derive(Debug)]
pub struct Pairing {
    code: zeroize::Zeroizing<String>,
    keys: DeviceKeys,
    offer: vault_crypto::Hash,
    link: Link,
}

impl Pairing {
    /// Make keys and a code, and leave the public half with the server.
    ///
    /// # Errors
    /// [`Error::Offline`] or [`Error::Refused`].
    pub fn start(wire: &mut dyn Wire, address: &str, pin: &[u8], name: &str) -> Result<Self> {
        let mut m = call(wire, "GET", "/v1/server", None, None)?;
        let link = Link {
            address: address.to_owned(),
            id: m.array(2).map_err(|_| bad())?,
            pin: pin.to_vec(),
        };
        let code = short_code();
        let secret = Secret::read(&code)?;
        let keys = DeviceKeys::generate()?;
        let signing = keys.sign.public().encode();
        let opening = keys.kem.public()?;
        let id = Device::id_for(&signing, &opening);
        let name: String = name.chars().take(80).collect();
        let name = seal(secret.key(NAME, 32)?.as_slice(), &id.0, name.as_bytes())?;
        let offer = Value::Map(BTreeMap::from([
            (1, Value::Uint(1)),
            (2, Value::bytes(&signing)),
            (3, Value::bytes(&opening)),
            (4, Value::bytes(&name)),
            (5, Value::bytes(&link.id)),
        ]))
        .encode();
        let hash = sha512_256(&[&offer]);
        let body = secret.signed(OFFER, offer)?;
        call(wire, "POST", &secret.path()?, None, Some(body))?;
        Ok(Self {
            code,
            keys,
            offer: hash,
            link,
        })
    }

    /// The code to type on a computer that already has the vault.
    #[must_use]
    pub fn code(&self) -> &str {
        &self.code
    }

    /// See whether the other computer has answered. If so, make the vault file
    /// here; [`Session::sync`] then fetches everything.
    ///
    /// # Errors
    /// [`Error::BadServer`] if the answer isn't from the computer the code was
    /// typed on, or whatever is wrong with the file.
    pub fn finish(
        &self,
        wire: &mut dyn Wire,
        path: &Path,
        passphrase: &[u8],
        cost: Cost,
    ) -> Result<Option<Session>> {
        self.finish_with(wire, path, passphrase, || Ok(cost))
    }

    /// As [`Pairing::finish`], measuring the cost only once it's needed.
    ///
    /// # Errors
    /// As [`Pairing::finish`], or whatever `cost` returns.
    pub fn finish_with(
        &self,
        wire: &mut dyn Wire,
        path: &Path,
        passphrase: &[u8],
        cost: impl FnOnce() -> Result<Cost>,
    ) -> Result<Option<Session>> {
        let secret = Secret::read(&self.code)?;
        let mut m = call(wire, "GET", &secret.path()?, None, None)?;
        if !m.0.contains_key(&3) {
            return Ok(None);
        }
        let answer = secret.check(ANSWER, &mut m, 3)?;
        let mut a = Fields::decode(&Blob::from(answer)).map_err(|_| bad())?;
        let user = UserId(a.array(2).map_err(|_| bad())?);
        let offer: [u8; 32] = a.array(3).map_err(|_| bad())?;
        let server: [u8; 16] = a.array(4).map_err(|_| bad())?;
        let pin = a.bytes(5).map_err(|_| bad())?;
        let count = a.uint(6).map_err(|_| bad())?;
        let last: [u8; 32] = a.array(7).map_err(|_| bad())?;
        let version = a.uint(1).map_err(|_| bad())?;
        a.done().map_err(|_| bad())?;
        // The other computer must know the same server, by the same certificate.
        if version != 1 || offer != self.offer || server != self.link.id || pin != self.link.pin {
            return Err(Error::BadServer(Fault::Forged));
        }
        let device = crate::keyring::device_id(&self.keys)?;
        let token = crate::session::sync::token(wire, &self.link.id, device, &self.keys)?;
        let log_path = format!("/v1/users/{}/log?after=0", hex(&user.0));
        let mut m = call(wire, "GET", &log_path, Some(&token), None)?;
        let list = crate::session::sync::read_signed(&mut m, 1)?;
        let mut log: Option<UserLog> = None;
        let mut met = false;
        for (s, sig) in &list {
            let next = match &log {
                None => UserLog::start(s, sig),
                Some(l) => l.after(s, sig),
            }
            .map_err(Error::BadServer)?;
            met |= next.count == count && next.last == last;
            log = Some(next);
        }
        // It must be the person who answered, and no older a list than theirs.
        let log = log
            .filter(|l| l.id == user && met)
            .ok_or(Error::BadServer(Fault::Chain))?;
        if !log.devices.contains_key(&device) {
            return Err(Error::Removed);
        }
        let mut s = Session::create_paired(path, &log, &list, &self.keys, passphrase, cost()?)?;
        s.set_link(Some(&self.link))?;
        Ok(Some(s))
    }
}

/// A new device that asks to be added, as seen by a device already here.
#[derive(Debug)]
pub struct Asking {
    secret: Secret,
    offer: Vec<u8>,
    signing: Vec<u8>,
    opening: Vec<u8>,
    /// What it calls itself. Show it, and ask before [`Session::accept`].
    pub name: String,
}

impl core::fmt::Debug for Secret {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("Secret")
    }
}

impl Session {
    /// Look up the device showing this code.
    ///
    /// # Errors
    /// [`Error::WrongKey`] if it isn't a code, [`Error::Refused`] if the server
    /// has no such pairing, or [`Error::BadServer`] if it was tampered with.
    pub fn asking(&mut self, wire: &mut dyn Wire, code: &str) -> Result<Asking> {
        let link = self.link()?.ok_or(Error::NoServer)?;
        let secret = Secret::read(code)?;
        let mut m = call(wire, "GET", &secret.path()?, None, None)?;
        let offer = secret.check(OFFER, &mut m, 1)?;
        let mut o = Fields::decode(&Blob::from(&offer[..])).map_err(|_| bad())?;
        let version = o.uint(1).map_err(|_| bad())?;
        let signing = o.bytes(2).map_err(|_| bad())?;
        let opening = o.bytes(3).map_err(|_| bad())?;
        let name = o.bytes(4).map_err(|_| bad())?;
        let server: [u8; 16] = o.array(5).map_err(|_| bad())?;
        o.done().map_err(|_| bad())?;
        if version != 1 || server != link.id {
            return Err(Error::BadServer(Fault::Forged));
        }
        let id = Device::id_for(&signing, &opening);
        let name = open_unlocked(secret.key(NAME, 32)?.as_slice(), &id.0, &name)
            .map_err(|_| Error::BadServer(Fault::Forged))?;
        let name = String::from_utf8_lossy(&name)
            .chars()
            .filter(|c| !c.is_control())
            .collect();
        Ok(Asking {
            secret,
            offer,
            signing,
            opening,
            name,
        })
    }

    /// Add that device to this person, and tell it so. It can then read
    /// everything this device can.
    ///
    /// # Errors
    /// As [`Session::sync`].
    pub fn accept(&mut self, wire: &mut dyn Wire, asking: &Asking) -> Result<DeviceId> {
        let id = self.enroll(wire, &asking.signing, &asking.opening, &asking.name)?;
        let link = self.link()?.ok_or(Error::NoServer)?;
        let (user, count, last) = self.standing()?;
        let answer = Value::Map(BTreeMap::from([
            (1, Value::Uint(1)),
            (2, Value::bytes(&user.0)),
            (3, Value::bytes(&sha512_256(&[&asking.offer]))),
            (4, Value::bytes(&link.id)),
            (5, Value::bytes(&link.pin)),
            (6, Value::Uint(count)),
            (7, Value::bytes(&last)),
        ]))
        .encode();
        let body = asking.secret.signed(ANSWER, answer)?;
        let token = self.token_for(wire)?;
        call(
            wire,
            "PUT",
            &asking.secret.path()?,
            Some(&token),
            Some(body),
        )?;
        Ok(id)
    }
}
