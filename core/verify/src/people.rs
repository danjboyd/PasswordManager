//! A person: a signed list of the devices that may act for them.

use crate::{Fault, Hash, NO_HASH, Result, VERSION, check_signature, short};
use std::collections::BTreeMap;
use vault_crypto::keys::{KEM_PUBLIC_LEN, check_public};
use vault_crypto::{DUAL_PUBLIC_LEN, sha512_256};
use vault_model::cbor::Fields;
use vault_model::{Blob, DeviceId, UserId, Value};

/// The label a user statement is signed with.
pub const USER_LABEL: &str = "vault/user/v1";

/// The label a recovery code signs, when it's made, whose it is.
pub const CODE_LABEL: &str = "vault/recovery-code/v1";

/// What a recovery code signs: the person, and the statement before the one
/// that adds it, which stands for all before that.
#[must_use]
pub fn code_message(user: UserId, previous: &Hash) -> Vec<u8> {
    [&user.0[..], previous].concat()
}

/// What a device entry stands for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeviceType {
    /// An installation of the app.
    App,
    /// A printed recovery code.
    Recovery,
}

/// A device's public half.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    /// Its ID, which its keys decide.
    pub id: DeviceId,
    /// Ed25519 and ML-DSA-65 public keys.
    pub signing: Vec<u8>,
    /// X-Wing public key.
    pub opening: Vec<u8>,
    /// What it is.
    pub kind: DeviceType,
    /// Its name, sealed so the server can't read it.
    pub name: Vec<u8>,
    /// For a recovery code: its own signature of [`code_message`]. Whoever has
    /// only the code can tell by it that a list is really this person's. A code
    /// that another device had to add again has none.
    pub vouched: Option<Vec<u8>>,
}

impl Device {
    /// The ID that belongs to a pair of public keys.
    #[must_use]
    pub fn id_for(signing: &[u8], opening: &[u8]) -> DeviceId {
        DeviceId(short(&sha512_256(&[b"vault/device/v1", signing, opening])))
    }

    fn to_value(&self) -> Value {
        let mut m = BTreeMap::from([
            (1, Value::bytes(&self.id.0)),
            (2, Value::bytes(&self.signing)),
            (3, Value::bytes(&self.opening)),
            (
                4,
                Value::Uint(match self.kind {
                    DeviceType::App => 1,
                    DeviceType::Recovery => 2,
                }),
            ),
            (5, Value::bytes(&self.name)),
        ]);
        if let Some(v) = &self.vouched {
            m.insert(6, Value::bytes(v));
        }
        Value::Map(m)
    }

    fn from_value(v: Value) -> Result<Self> {
        let mut m = Fields::from_value(v)?;
        let d = Self {
            id: DeviceId(m.array(1)?),
            signing: m.bytes(2)?,
            opening: m.bytes(3)?,
            kind: match m.uint(4)? {
                1 => DeviceType::App,
                2 => DeviceType::Recovery,
                _ => return Err(Fault::Malformed),
            },
            name: m.bytes(5)?,
            vouched: if m.0.contains_key(&6) {
                Some(m.bytes(6)?)
            } else {
                None
            },
        };
        m.done()?;
        if d.signing.len() != DUAL_PUBLIC_LEN
            || d.opening.len() != KEM_PUBLIC_LEN
            || d.id != Self::id_for(&d.signing, &d.opening)
            || d.name.len() > 1024
        {
            return Err(Fault::Malformed);
        }
        check_public(&d.opening)?;
        Ok(d)
    }
}

/// One signed step in a person's list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UserStatement {
    /// Its place, from 1.
    pub number: u64,
    /// The hash of the one before.
    pub previous: Hash,
    /// The device that signed it.
    pub author: DeviceId,
    /// Random bytes from the first statement, repeated in each.
    pub nonce: [u8; 16],
    /// Devices this adds.
    pub added: Vec<Device>,
    /// Devices this removes, rising.
    pub removed: Vec<DeviceId>,
    /// The user key's number afterwards.
    pub key_number: u64,
    /// The user key's public half.
    pub key_public: Vec<u8>,
    /// The user key sealed to devices, by rising device ID.
    pub wraps: BTreeMap<DeviceId, Vec<u8>>,
    /// When a removal makes a new user key: the names of the devices that
    /// stay, sealed again under it, by rising device ID.
    pub names: BTreeMap<DeviceId, Vec<u8>>,
}

/// `[[device ID, bytes], …]`.
fn pairs(m: &BTreeMap<DeviceId, Vec<u8>>) -> Value {
    Value::Array(
        m.iter()
            .map(|(d, b)| Value::Array(vec![Value::bytes(&d.0), Value::bytes(b)]))
            .collect(),
    )
}

fn read_pairs(list: &[Value]) -> Result<BTreeMap<DeviceId, Vec<u8>>> {
    let mut m = BTreeMap::new();
    for v in list {
        let [d, b] = v.as_array().ok_or(Fault::Malformed)? else {
            return Err(Fault::Malformed);
        };
        let d = DeviceId::try_from(d.as_bytes().ok_or(Fault::Malformed)?)?;
        if m.last_key_value().is_some_and(|(last, _)| *last >= d) {
            return Err(Fault::Malformed);
        }
        m.insert(d, b.as_bytes().ok_or(Fault::Malformed)?.to_vec());
    }
    Ok(m)
}

impl UserStatement {
    /// The bytes that are signed and hashed.
    #[must_use]
    pub fn encode(&self) -> Vec<u8> {
        let mut m = BTreeMap::from([
            (1, Value::Uint(VERSION)),
            (2, Value::Uint(self.number)),
            (3, Value::bytes(&self.previous)),
            (4, Value::bytes(&self.author.0)),
            (5, Value::bytes(&self.nonce)),
            (
                6,
                Value::Array(self.added.iter().map(Device::to_value).collect()),
            ),
            (
                7,
                Value::Array(self.removed.iter().map(|d| Value::bytes(&d.0)).collect()),
            ),
            (8, Value::Uint(self.key_number)),
            (9, Value::bytes(&self.key_public)),
            (10, pairs(&self.wraps)),
        ]);
        if !self.names.is_empty() {
            m.insert(11, pairs(&self.names));
        }
        Value::Map(m).encode()
    }

    /// Read a statement.
    ///
    /// # Errors
    /// [`Fault::Malformed`].
    pub fn decode(bytes: &[u8]) -> Result<Self> {
        let mut m = Fields::decode(&Blob::from(bytes))?;
        if m.uint(1)? != VERSION {
            return Err(Fault::Malformed);
        }
        let mut removed = Vec::new();
        for d in m.list(7)? {
            let d = DeviceId::try_from(d.as_bytes().ok_or(Fault::Malformed)?)?;
            if removed.last().is_some_and(|last| *last >= d) {
                return Err(Fault::Malformed);
            }
            removed.push(d);
        }
        let names = if m.0.contains_key(&11) {
            let names = read_pairs(&m.list(11)?)?;
            if names.is_empty() || names.values().any(|n| n.len() > 1024) {
                return Err(Fault::Malformed);
            }
            names
        } else {
            BTreeMap::new()
        };
        let s = Self {
            number: m.uint(2)?,
            previous: m.array(3)?,
            author: DeviceId(m.array(4)?),
            nonce: m.array(5)?,
            added: m
                .list(6)?
                .into_iter()
                .map(Device::from_value)
                .collect::<Result<_>>()?,
            removed,
            key_number: m.uint(8)?,
            key_public: m.bytes(9)?,
            wraps: read_pairs(&m.list(10)?)?,
            names,
        };
        m.done()?;
        check_public(&s.key_public)?;
        Ok(s)
    }

    /// The hash the next statement names.
    #[must_use]
    pub fn hash(bytes: &[u8]) -> Hash {
        sha512_256(&[b"vault/user-statement/v1", bytes])
    }
}

/// What the user key is sealed under, for one device.
#[must_use]
pub fn wrap_context(nonce: &[u8; 16], key_number: u64, device: DeviceId) -> Vec<u8> {
    [
        &b"vault/wrap-user-key/v1"[..],
        nonce,
        &key_number.to_be_bytes(),
        &device.0,
    ]
    .concat()
}

/// A person, as their statements so far describe them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UserLog {
    /// The person's ID.
    pub id: UserId,
    /// Random bytes that tie wrapped keys to this person.
    pub nonce: [u8; 16],
    /// Devices that may act now.
    pub devices: BTreeMap<DeviceId, Device>,
    /// Devices that once could, and the number of the user key made when each
    /// was removed. Their old changes still count.
    pub removed: BTreeMap<DeviceId, (Device, u64)>,
    /// Which device let each one in.
    pub let_in: BTreeMap<DeviceId, DeviceId>,
    /// The user key's number.
    pub key_number: u64,
    /// The user key's public half.
    pub key_public: Vec<u8>,
    /// The current user key, sealed to each device.
    pub wraps: BTreeMap<DeviceId, Vec<u8>>,
    /// How many statements there are.
    pub count: u64,
    /// The hash of the last one.
    pub last: Hash,
}

impl UserLog {
    /// Start from a person's first statement.
    ///
    /// # Errors
    /// Any [`Fault`] in it.
    pub fn start(statement: &[u8], signature: &[u8]) -> Result<Self> {
        let s = UserStatement::decode(statement)?;
        let empty = Self {
            id: UserId(sha512_256(&[b"vault/user-id/v1", statement])),
            nonce: s.nonce,
            devices: BTreeMap::new(),
            removed: BTreeMap::new(),
            let_in: BTreeMap::new(),
            key_number: 0,
            key_public: Vec::new(),
            wraps: BTreeMap::new(),
            count: 0,
            last: NO_HASH,
        };
        empty.after(statement, signature)
    }

    /// Replay a whole list of `(statement, signature)`.
    ///
    /// # Errors
    /// Any [`Fault`] in it, including an empty list.
    pub fn replay<'a>(list: impl IntoIterator<Item = (&'a [u8], &'a [u8])>) -> Result<Self> {
        let mut log: Option<Self> = None;
        for (s, sig) in list {
            log = Some(match log {
                None => Self::start(s, sig)?,
                Some(l) => l.after(s, sig)?,
            });
        }
        log.ok_or(Fault::Chain)
    }

    /// The person after one more statement.
    ///
    /// # Errors
    /// Any [`Fault`] in it. `self` is not changed.
    pub fn after(&self, statement: &[u8], signature: &[u8]) -> Result<Self> {
        let s = UserStatement::decode(statement)?;
        let first = self.count == 0;
        if s.number != self.count.saturating_add(1)
            || s.previous != self.last
            || s.nonce != self.nonce
        {
            return Err(Fault::Chain);
        }
        let author = if first {
            s.added.iter().find(|d| d.id == s.author)
        } else {
            self.devices.get(&s.author)
        };
        let author = author.ok_or(Fault::NotAllowed)?;
        check_signature(&author.signing, USER_LABEL, statement, signature)?;

        let mut next = self.clone();
        for id in &s.removed {
            let d = next.devices.remove(id).ok_or(Fault::NotAllowed)?;
            next.removed.insert(*id, (d, s.key_number));
        }
        // A new user key can't open names sealed under the last one.
        let stay =
            |id: &&DeviceId| !s.removed.is_empty() && !first && next.devices.contains_key(*id);
        if !s.names.keys().eq(next.devices.keys().filter(stay)) {
            return Err(Fault::Malformed);
        }
        for (id, name) in s.names {
            if let Some(d) = next.devices.get_mut(&id) {
                d.name = name;
            }
        }
        for d in &s.added {
            if let Some(signature) = &d.vouched {
                // The first statement decides the ID, so nothing in it can name it.
                if first || d.kind != DeviceType::Recovery {
                    return Err(Fault::Malformed);
                }
                let message = code_message(self.id, &self.last);
                check_signature(&d.signing, CODE_LABEL, &message, signature)?;
            }
            next.let_in.insert(d.id, s.author);
            if next.removed.contains_key(&d.id) || next.devices.insert(d.id, d.clone()).is_some() {
                return Err(Fault::NotAllowed);
            }
        }
        if next.devices.is_empty() {
            return Err(Fault::NotAllowed);
        }
        let new_key = first || !s.removed.is_empty();
        let number = self.key_number.saturating_add(u64::from(new_key));
        if s.key_number != number || (s.key_public == self.key_public) == new_key {
            return Err(Fault::KeyNumber);
        }
        // Exactly the devices that need the key get it.
        let needs: Vec<DeviceId> = if new_key {
            next.devices.keys().copied().collect()
        } else {
            let mut v: Vec<_> = s.added.iter().map(|d| d.id).collect();
            v.sort_unstable();
            v
        };
        if !s.wraps.keys().eq(needs.iter()) {
            return Err(Fault::Malformed);
        }
        if new_key {
            next.wraps = s.wraps;
        } else {
            next.wraps.extend(s.wraps);
        }
        next.key_number = s.key_number;
        next.key_public = s.key_public;
        next.count = s.number;
        next.last = UserStatement::hash(statement);
        Ok(next)
    }
}
