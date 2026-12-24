//! The saved copy: one encrypted file with everything in it.
//! See `format/FORMAT.md`, section 9.

use crate::keyring::{Signed, open_user_key};
use crate::{Error, Result};
use vault_crypto::keys::{DeviceKeys, KemSecret};
use vault_crypto::mac::{MAC_LEN, hmac_sha512};
use vault_crypto::passphrase::{Cost, SALT_LEN, stretch};
use vault_crypto::{ct_eq, derive, open, seal};
use vault_model::cbor::Fields;
use vault_model::{Blob, UserId, Value, VaultId};
use vault_verify::{Fault, Item, UserLog};

const MAGIC: &[u8; 10] = b"VAULTCOPY\x01";
const PASSPHRASE_LABEL: &[u8] = b"vault/copy-passphrase/v1";

/// A passphrase's salt and cost, and something sealed under it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PassphraseBox {
    /// The salt.
    pub salt: [u8; SALT_LEN],
    /// The cost.
    pub cost: Cost,
    /// The sealed key.
    pub sealed: Vec<u8>,
}

impl PassphraseBox {
    /// As a value inside a larger structure.
    #[must_use]
    pub fn to_value(&self) -> Value {
        Value::Array(vec![
            Value::bytes(&self.salt),
            Value::Uint(self.cost.memory_kib.into()),
            Value::Uint(self.cost.passes.into()),
            Value::Uint(self.cost.lanes.into()),
            Value::bytes(&self.sealed),
        ])
    }

    /// Read one.
    ///
    /// # Errors
    /// [`Error::Damaged`].
    pub fn from_value(v: &Value) -> Result<Self> {
        let read = || {
            let [salt, m, p, l, sealed] = v.as_array()? else {
                return None;
            };
            let n = |v: &Value| u32::try_from(v.as_uint()?).ok();
            Some(Self {
                salt: salt.as_bytes()?.try_into().ok()?,
                cost: Cost {
                    memory_kib: n(m)?,
                    passes: n(p)?,
                    lanes: n(l)?,
                },
                sealed: sealed.as_bytes()?.to_vec(),
            })
        };
        read().ok_or_else(|| Fault::Malformed.into())
    }
}

fn passphrase_context(user: UserId) -> Vec<u8> {
    [PASSPHRASE_LABEL, &user.0].concat()
}

/// Seal the user key under an already stretched passphrase.
///
/// # Errors
/// If cryptography fails.
pub fn seal_user_key(stretched: &[u8], user: UserId, user_key: &KemSecret) -> Result<Vec<u8>> {
    Ok(seal(
        stretched,
        &passphrase_context(user),
        user_key.expose_seed(),
    )?)
}

/// One vault in a copy.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopyVault {
    /// The vault.
    pub id: VaultId,
    /// Its log, from number 1.
    pub log: Vec<Item>,
    /// Changes no server has seen.
    pub unsent: Vec<Item>,
}

/// A saved copy, still sealed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Copy {
    /// The person's statements.
    pub statements: Vec<Signed>,
    /// Their vaults.
    pub vaults: Vec<CopyVault>,
    /// The user key under a passphrase, if there is one.
    pub passphrase: Option<PassphraseBox>,
    /// When it was made.
    pub time: u64,
    /// The statements of others in shared vaults, a list for each.
    pub others: Vec<Vec<Signed>>,
}

/// What opens a saved copy.
#[derive(Debug)]
pub enum CopyKey<'a> {
    /// The passphrase of the computer that made it.
    Passphrase(&'a [u8]),
    /// The recovery code's 20 bytes.
    Recovery(&'a [u8]),
}

fn mac_key(user_key: &KemSecret) -> Result<vault_crypto::LockedBuf> {
    Ok(derive(
        user_key.expose_seed(),
        "vault/copy-mac/v1",
        &[],
        64,
    )?)
}

fn signed_value(list: &[Signed]) -> Value {
    Value::Array(
        list.iter()
            .map(|(s, sig)| Value::Array(vec![Value::bytes(s), Value::bytes(sig)]))
            .collect(),
    )
}

fn signed_list(list: &[Value]) -> Result<Vec<Signed>> {
    list.iter()
        .map(|v| {
            let [s, sig] = v.as_array()? else {
                return None;
            };
            Some((s.as_bytes()?.to_vec(), sig.as_bytes()?.to_vec()))
        })
        .collect::<Option<_>>()
        .ok_or_else(|| Fault::Malformed.into())
}

impl Copy {
    /// Write the file.
    ///
    /// # Errors
    /// If cryptography fails.
    pub fn encode(&self, user_key: &KemSecret) -> Result<Vec<u8>> {
        let items = |v: &[Item]| Value::Array(v.iter().map(Item::to_value).collect());
        let mut m = std::collections::BTreeMap::from([
            (1, signed_value(&self.statements)),
            (
                2,
                Value::Array(
                    self.vaults
                        .iter()
                        .map(|v| {
                            Value::Array(vec![
                                Value::bytes(&v.id.0),
                                items(&v.log),
                                items(&v.unsent),
                            ])
                        })
                        .collect(),
                ),
            ),
            (4, Value::Uint(self.time)),
        ]);
        if let Some(p) = &self.passphrase {
            m.insert(3, p.to_value());
        }
        if !self.others.is_empty() {
            let all = self.others.iter().map(|l| signed_value(l)).collect();
            m.insert(5, Value::Array(all));
        }
        let mut out = MAGIC.to_vec();
        Value::Map(m).write(&mut out);
        let mac = hmac_sha512(mac_key(user_key)?.as_slice(), &[&out]);
        out.extend_from_slice(&mac);
        Ok(out)
    }

    /// Read a file's shape. Nothing is trusted until [`Copy::open`].
    ///
    /// # Errors
    /// [`Error::NotAVault`] or [`Error::Damaged`].
    pub fn decode(file: &[u8]) -> Result<Self> {
        let body = file.strip_prefix(MAGIC).ok_or(Error::NotAVault)?;
        let len = body.len().checked_sub(MAC_LEN).ok_or(Fault::Malformed)?;
        let (body, _) = body.split_at_checked(len).ok_or(Fault::Malformed)?;
        let mut m = Fields::decode(&Blob::from(body))?;
        let bad = Fault::Malformed;
        let statements = signed_list(&m.list(1)?)?;
        let mut others = Vec::new();
        if m.0.contains_key(&5) {
            for l in m.list(5)? {
                others.push(signed_list(l.as_array().ok_or(bad)?)?);
            }
        }
        let mut vaults = Vec::new();
        for v in m.list(2)? {
            let Value::Array(v) = v else {
                return Err(bad.into());
            };
            let Ok([id, Value::Array(log), Value::Array(unsent)]) = <[Value; 3]>::try_from(v)
            else {
                return Err(bad.into());
            };
            let read = |v: Vec<Value>| {
                v.into_iter()
                    .map(Item::from_value)
                    .collect::<vault_verify::Result<Vec<_>>>()
            };
            vaults.push(CopyVault {
                id: VaultId::try_from(id.as_bytes().ok_or(bad)?)?,
                log: read(log)?,
                unsent: read(unsent)?,
            });
        }
        let passphrase = match m.0.remove(&3) {
            Some(v) => Some(PassphraseBox::from_value(&v)?),
            None => None,
        };
        let time = m.uint(4)?;
        m.done()?;
        Ok(Self {
            statements,
            vaults,
            passphrase,
            time,
            others,
        })
    }

    /// Open the user key, and check that nothing in the file has changed.
    ///
    /// # Errors
    /// [`Error::WrongKey`] or [`Error::Damaged`].
    pub fn open(file: &[u8], key: &CopyKey<'_>) -> Result<(Self, UserLog, KemSecret)> {
        let copy = Self::decode(file)?;
        let log = UserLog::replay(copy.statements.iter().map(|(s, sig)| (&s[..], &sig[..])))?;
        let user_key = match key {
            CopyKey::Passphrase(p) => {
                let slot = copy.passphrase.as_ref().ok_or(Error::WrongKey)?;
                let stretched = stretch(p, &slot.salt, slot.cost)?;
                let context = passphrase_context(log.id);
                let seed = open(stretched.as_slice(), &context, &slot.sealed)
                    .map_err(|_| Error::WrongKey)?;
                KemSecret::from_seed(seed.as_slice())?
            }
            CopyKey::Recovery(code) => open_user_key(&log, &DeviceKeys::from_recovery_code(code)?)?,
        };
        let (body, mac) = file
            .split_at_checked(file.len().saturating_sub(MAC_LEN))
            .ok_or(Fault::Malformed)?;
        if !ct_eq(mac, &hmac_sha512(mac_key(&user_key)?.as_slice(), &[body])) {
            return Err(Fault::Forged.into());
        }
        Ok((copy, log, user_key))
    }
}
