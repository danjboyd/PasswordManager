//! One item of a vault's log, and the header of a revision.

use crate::{Fault, Hash, Result, VERSION, check_signature};
use std::collections::BTreeMap;
use vault_crypto::sha512_256;
use vault_model::cbor::Fields;
use vault_model::{Blob, DeviceId, EntryId, RevisionId, Value, VaultId};

/// The label a revision header is signed with.
pub const REVISION_LABEL: &str = "vault/revision/v1";
/// A revision may replace at most this many others.
pub const MAX_PARENTS: usize = 64;

/// What the server can read about a change.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Header {
    /// The vault.
    pub vault: VaultId,
    /// The entry.
    pub entry: EntryId,
    /// This revision.
    pub revision: RevisionId,
    /// The revisions this one replaces, rising.
    pub parents: Vec<RevisionId>,
    /// Which vault key opens it.
    pub key_number: u64,
    /// The device that made it.
    pub author: DeviceId,
    /// How many revisions the author has made in this vault, this one included.
    pub count: u64,
    /// The hash of the author's previous header.
    pub previous: Hash,
    /// The last log number the author had seen.
    pub seen_number: u64,
    /// The log hash at that number.
    pub seen_hash: Hash,
    /// Hash and size of the sealed summary.
    pub summary: (Hash, u64),
    /// Hash and size of the sealed secrets.
    pub secrets: (Hash, u64),
}

impl Header {
    /// The bytes that are signed and hashed.
    #[must_use]
    pub fn encode(&self) -> Vec<u8> {
        let parents = self.parents.iter().map(|p| Value::bytes(&p.0)).collect();
        Value::Map(BTreeMap::from([
            (1, Value::Uint(VERSION)),
            (2, Value::bytes(&self.vault.0)),
            (3, Value::bytes(&self.entry.0)),
            (4, Value::bytes(&self.revision.0)),
            (5, Value::Array(parents)),
            (6, Value::Uint(self.key_number)),
            (7, Value::bytes(&self.author.0)),
            (8, Value::Uint(self.count)),
            (9, Value::bytes(&self.previous)),
            (10, Value::Uint(self.seen_number)),
            (11, Value::bytes(&self.seen_hash)),
            (12, Value::bytes(&self.summary.0)),
            (13, Value::Uint(self.summary.1)),
            (14, Value::bytes(&self.secrets.0)),
            (15, Value::Uint(self.secrets.1)),
        ]))
        .encode()
    }

    /// Read a header.
    ///
    /// # Errors
    /// [`Fault::Malformed`].
    pub fn decode(bytes: &[u8]) -> Result<Self> {
        let mut m = Fields::decode(&Blob::from(bytes))?;
        if m.uint(1)? != VERSION {
            return Err(Fault::Malformed);
        }
        let mut parents = Vec::new();
        for p in m.list(5)? {
            let p = RevisionId::try_from(p.as_bytes().ok_or(Fault::Malformed)?)?;
            if parents.last().is_some_and(|last| *last >= p) || parents.len() == MAX_PARENTS {
                return Err(Fault::Malformed);
            }
            parents.push(p);
        }
        let h = Self {
            vault: VaultId(m.array(2)?),
            entry: EntryId(m.array(3)?),
            revision: RevisionId(m.array(4)?),
            parents,
            key_number: m.uint(6)?,
            author: DeviceId(m.array(7)?),
            count: m.uint(8)?,
            previous: m.array(9)?,
            seen_number: m.uint(10)?,
            seen_hash: m.array(11)?,
            summary: (m.array(12)?, m.uint(13)?),
            secrets: (m.array(14)?, m.uint(15)?),
        };
        m.done()?;
        if h.key_number == 0 || h.count == 0 || h.parents.contains(&h.revision) {
            return Err(Fault::Malformed);
        }
        Ok(h)
    }

    /// The hash of encoded header bytes. It leaves out the signature.
    #[must_use]
    pub fn hash(bytes: &[u8]) -> Hash {
        sha512_256(&[b"vault/header/v1", bytes])
    }
}

/// Something in a vault's log.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Item {
    /// One change to one entry.
    Revision {
        /// The encoded [`Header`].
        header: Vec<u8>,
        /// Its signature.
        signature: Vec<u8>,
        /// Sealed summary and secrets, unless the server has dropped them.
        parts: Option<(Vec<u8>, Vec<u8>)>,
    },
    /// A change of members or keys.
    Statement {
        /// The encoded [`crate::VaultStatement`].
        statement: Vec<u8>,
        /// Its signature.
        signature: Vec<u8>,
    },
}

impl Item {
    /// This item as a value inside a larger structure.
    #[must_use]
    pub fn to_value(&self) -> Value {
        let mut m = BTreeMap::new();
        match self {
            Self::Revision {
                header,
                signature,
                parts,
            } => {
                m.insert(1, Value::bytes(header));
                m.insert(2, Value::bytes(signature));
                if let Some((summary, secrets)) = parts {
                    m.insert(3, Value::bytes(summary));
                    m.insert(4, Value::bytes(secrets));
                }
            }
            Self::Statement {
                statement,
                signature,
            } => {
                m.insert(2, Value::bytes(signature));
                m.insert(5, Value::bytes(statement));
            }
        }
        Value::Map(m)
    }

    /// Read an item. This checks its shape, not its signature.
    ///
    /// # Errors
    /// [`Fault::Malformed`].
    pub fn from_value(v: Value) -> Result<Self> {
        let mut m = Fields::from_value(v)?;
        let signature = m.bytes(2)?;
        let item = if m.0.contains_key(&5) {
            Self::Statement {
                statement: m.bytes(5)?,
                signature,
            }
        } else {
            let header = m.bytes(1)?;
            let parts = if m.0.is_empty() {
                None
            } else {
                Some((m.bytes(3)?, m.bytes(4)?))
            };
            Self::Revision {
                header,
                signature,
                parts,
            }
        };
        m.done()?;
        Ok(item)
    }

    /// The hash that goes into the log hash.
    #[must_use]
    pub fn hash(&self) -> Hash {
        match self {
            Self::Revision { header, .. } => Header::hash(header),
            Self::Statement { statement, .. } => crate::VaultStatement::hash(statement),
        }
    }
}

/// Check that a revision's contents are the ones its header names.
///
/// # Errors
/// [`Fault::Forged`].
pub fn check_parts(header: &Header, summary: &[u8], secrets: &[u8]) -> Result<()> {
    let matches = |(hash, size): &(Hash, u64), part: &[u8]| {
        *size == part.len() as u64 && *hash == sha512_256(&[part])
    };
    if matches(&header.summary, summary) && matches(&header.secrets, secrets) {
        Ok(())
    } else {
        Err(Fault::Forged)
    }
}

/// Check a header's signature.
///
/// # Errors
/// [`Fault::Forged`].
pub fn check_header(header: &[u8], signature: &[u8], signing_key: &[u8]) -> Result<()> {
    check_signature(signing_key, REVISION_LABEL, header, signature)
}
