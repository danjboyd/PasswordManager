//! A vault's log: who belongs, which key is current, and every device's chain.

use crate::item::{check_header, check_parts};
use crate::{Fault, Hash, Header, Item, NO_HASH, Result, UserLog, VERSION, check_signature, short};
use std::collections::{BTreeMap, BTreeSet};
use vault_crypto::sha512_256;
use vault_model::cbor::Fields;
use vault_model::{Blob, DeviceId, UserId, Value, VaultId};

/// The label a vault statement is signed with.
pub const VAULT_LABEL: &str = "vault/vault/v1";
/// The label of a vault key's check value.
pub const KEY_CHECK_LABEL: &str = "vault/vault-key/v1";

/// What someone may do in a vault.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    /// May change entries, members and keys.
    Owner,
    /// May change entries, and give the vault a new key.
    Member,
    /// May let someone in who has lost everything. Changes no entries.
    Recovery,
}

/// What a statement does.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StatementType {
    /// Creates the vault.
    Create,
    /// Changes members or keys.
    Change,
    /// Confirms that the server was restored from a backup.
    Restored,
    /// Company recovery lets one person in as an owner.
    Recovered,
}

/// The current vault keys, sealed to one person.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeyWrap {
    /// Which of the person's user keys opens it.
    pub user_key_number: u64,
    /// The sealed keys: every vault key so far, in order.
    pub sealed: Vec<u8>,
}

/// One signed statement about a vault.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VaultStatement {
    /// What it does.
    pub kind: StatementType,
    /// The vault.
    pub vault: VaultId,
    /// The hash of the previous statement about this vault.
    pub previous: Hash,
    /// The device that signed it.
    pub author: DeviceId,
    /// The vault key's number afterwards.
    pub key_number: u64,
    /// Shows that everyone was given the same key.
    pub key_check: Hash,
    /// Everyone in the vault afterwards.
    pub members: BTreeMap<UserId, Role>,
    /// New or changed wrapped keys.
    pub keys: BTreeMap<UserId, KeyWrap>,
    /// Random bytes, when creating.
    pub nonce: Option<[u8; 16]>,
    /// The log number and hash that still stand, after a restore.
    pub restored: Option<(u64, Hash)>,
    /// The vault's name afterwards, if it has one.
    pub name: Option<Name>,
}

/// A vault's name, sealed under one of its keys: that key's number, and the
/// sealed text.
pub type Name = (u64, Vec<u8>);

/// What a vault's name is sealed under.
#[must_use]
pub fn name_context(vault: VaultId, key_number: u64) -> Vec<u8> {
    [&vault.0[..], &key_number.to_be_bytes()].concat()
}

/// The ID of a vault created with these values.
#[must_use]
pub fn vault_id(nonce: &[u8; 16], author: DeviceId, key_check: &Hash) -> VaultId {
    VaultId(short(&sha512_256(&[
        b"vault/vault-id/v1",
        nonce,
        &author.0,
        key_check,
    ])))
}

/// What vault keys are sealed under, for one person.
#[must_use]
pub fn wrap_context(vault: VaultId, key_number: u64, user: UserId) -> Vec<u8> {
    [
        &b"vault/wrap-vault-keys/v1"[..],
        &vault.0,
        &key_number.to_be_bytes(),
        &user.0,
    ]
    .concat()
}

impl VaultStatement {
    /// The bytes that are signed and hashed.
    #[must_use]
    pub fn encode(&self) -> Vec<u8> {
        let members = self
            .members
            .iter()
            .map(|(u, r)| {
                let r = match r {
                    Role::Owner => 1,
                    Role::Member => 2,
                    Role::Recovery => 3,
                };
                Value::Array(vec![Value::bytes(&u.0), Value::Uint(r)])
            })
            .collect();
        let keys = self
            .keys
            .iter()
            .map(|(u, k)| {
                Value::Array(vec![
                    Value::bytes(&u.0),
                    Value::Uint(k.user_key_number),
                    Value::bytes(&k.sealed),
                ])
            })
            .collect();
        let mut m = BTreeMap::from([
            (1, Value::Uint(VERSION)),
            (
                2,
                Value::Uint(match self.kind {
                    StatementType::Create => 1,
                    StatementType::Change => 2,
                    StatementType::Restored => 3,
                    StatementType::Recovered => 4,
                }),
            ),
            (3, Value::bytes(&self.vault.0)),
            (4, Value::bytes(&self.previous)),
            (5, Value::bytes(&self.author.0)),
            (6, Value::Uint(self.key_number)),
            (7, Value::bytes(&self.key_check)),
            (8, Value::Array(members)),
            (9, Value::Array(keys)),
        ]);
        if let Some(n) = &self.nonce {
            m.insert(10, Value::bytes(n));
        }
        if let Some((n, h)) = &self.restored {
            m.insert(11, Value::Array(vec![Value::Uint(*n), Value::bytes(h)]));
        }
        if let Some((n, sealed)) = &self.name {
            m.insert(
                12,
                Value::Array(vec![Value::Uint(*n), Value::bytes(sealed)]),
            );
        }
        Value::Map(m).encode()
    }

    /// Read a statement.
    ///
    /// # Errors
    /// [`Fault::Malformed`].
    pub fn decode(bytes: &[u8]) -> Result<Self> {
        let bad = Fault::Malformed;
        let mut m = Fields::decode(&Blob::from(bytes))?;
        if m.uint(1)? != VERSION {
            return Err(bad);
        }
        let mut members = BTreeMap::new();
        for v in m.list(8)? {
            let [u, r] = v.as_array().ok_or(bad)? else {
                return Err(bad);
            };
            let u = UserId::try_from(u.as_bytes().ok_or(bad)?)?;
            let r = match r.as_uint() {
                Some(1) => Role::Owner,
                Some(2) => Role::Member,
                Some(3) => Role::Recovery,
                _ => return Err(bad),
            };
            if members.last_key_value().is_some_and(|(last, _)| *last >= u) {
                return Err(bad);
            }
            members.insert(u, r);
        }
        let mut keys = BTreeMap::new();
        for v in m.list(9)? {
            let [u, n, k] = v.as_array().ok_or(bad)? else {
                return Err(bad);
            };
            let u = UserId::try_from(u.as_bytes().ok_or(bad)?)?;
            if keys.last_key_value().is_some_and(|(last, _)| *last >= u) {
                return Err(bad);
            }
            let wrap = KeyWrap {
                user_key_number: n.as_uint().ok_or(bad)?,
                sealed: k.as_bytes().ok_or(bad)?.to_vec(),
            };
            keys.insert(u, wrap);
        }
        let kind = match m.uint(2)? {
            1 => StatementType::Create,
            2 => StatementType::Change,
            3 => StatementType::Restored,
            4 => StatementType::Recovered,
            _ => return Err(bad),
        };
        let nonce = if kind == StatementType::Create {
            Some(m.array(10)?)
        } else {
            None
        };
        let restored = if kind == StatementType::Restored {
            let v = m.list(11)?;
            let [n, h] = v.as_slice() else {
                return Err(bad);
            };
            let h = h.as_bytes().and_then(|h| h.try_into().ok()).ok_or(bad)?;
            Some((n.as_uint().ok_or(bad)?, h))
        } else {
            None
        };
        let name = if m.0.contains_key(&12) {
            let v = m.list(12)?;
            let [n, sealed] = v.as_slice() else {
                return Err(bad);
            };
            Some((
                n.as_uint().ok_or(bad)?,
                sealed.as_bytes().ok_or(bad)?.to_vec(),
            ))
        } else {
            None
        };
        let s = Self {
            kind,
            vault: VaultId(m.array(3)?),
            previous: m.array(4)?,
            author: DeviceId(m.array(5)?),
            key_number: m.uint(6)?,
            key_check: m.array(7)?,
            members,
            keys,
            nonce,
            restored,
            name,
        };
        m.done()?;
        Ok(s)
    }

    /// The hash the next statement names, and that goes into the log hash.
    #[must_use]
    pub fn hash(bytes: &[u8]) -> Hash {
        sha512_256(&[b"vault/vault-statement/v1", bytes])
    }
}

/// The people whose devices may appear in a vault.
pub type People = BTreeMap<UserId, UserLog>;

/// A vault, as its log so far describes it. Everything but [`VaultLog::id`] is
/// empty until the statement that creates it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VaultLog {
    /// The vault.
    pub id: VaultId,
    /// Everyone in it.
    pub members: BTreeMap<UserId, Role>,
    /// The current vault key's number.
    pub key_number: u64,
    /// Its check value.
    pub key_check: Hash,
    /// The newest wrapped keys for each member, with the key number they reach.
    pub keys: BTreeMap<UserId, (u64, KeyWrap)>,
    /// The hash of the last statement.
    pub last_statement: Hash,
    /// The last log number.
    pub number: u64,
    /// The log hash there.
    pub hash: Hash,
    /// Each device's count of revisions, and the hash of its last header.
    pub chains: BTreeMap<DeviceId, (u64, Hash)>,
    /// The earliest number after which a restored server gave new numbers.
    pub restored: Option<u64>,
    /// Who created it.
    pub creator: Option<UserId>,
    /// Its sealed name.
    pub name: Option<Name>,
    /// Everyone who has ever been in it. Their devices signed parts of the log.
    pub ever: BTreeSet<UserId>,
    /// People whom company recovery let in.
    pub recovered: Vec<UserId>,
}

impl VaultLog {
    /// A vault nothing is known about yet.
    #[must_use]
    pub fn empty(id: VaultId) -> Self {
        Self {
            id,
            members: BTreeMap::new(),
            key_number: 0,
            key_check: NO_HASH,
            keys: BTreeMap::new(),
            last_statement: NO_HASH,
            number: 0,
            hash: NO_HASH,
            chains: BTreeMap::new(),
            restored: None,
            creator: None,
            name: None,
            ever: BTreeSet::new(),
            recovered: Vec::new(),
        }
    }

    /// The log hash after one more item.
    #[must_use]
    pub fn next_hash(previous: &Hash, item: &Hash) -> Hash {
        sha512_256(&[b"vault/log/v1", previous, item])
    }

    fn author<'p>(
        &self,
        members: &BTreeMap<UserId, Role>,
        people: &'p People,
        device: DeviceId,
    ) -> Result<(UserId, Role, &'p [u8])> {
        // Anyone can put another person's device on their own list, so take the
        // person who may do most.
        let rank = |r: Role| match r {
            Role::Owner => 0,
            Role::Member => 1,
            Role::Recovery => 2,
        };
        let mut best: Option<(UserId, Role, &'p [u8])> = None;
        for (user, role) in members {
            let Some(log) = people.get(user) else {
                continue;
            };
            // A removed device counts until the vault's keys are sealed to the
            // user key that its removal made. It never holds a later one.
            let sealed_to = self.keys.get(user).map_or(0, |(_, k)| k.user_key_number);
            let found = log.devices.get(&device).or_else(|| {
                let (d, removed) = log.removed.get(&device)?;
                (sealed_to < *removed).then_some(d)
            });
            if let Some(d) = found
                && best.is_none_or(|(_, r, _)| rank(*role) < rank(r))
            {
                best = Some((*user, *role, &d.signing));
            }
        }
        best.ok_or(Fault::NotAllowed)
    }

    /// Check an item and move past it. `numbered` items take the next log
    /// number; others are changes of our own that the server doesn't have yet.
    ///
    /// # Errors
    /// Any [`Fault`]. `self` is then unchanged.
    pub fn apply(&mut self, item: &Item, people: &People, numbered: bool) -> Result<()> {
        match item {
            Item::Revision {
                header,
                signature,
                parts,
            } => {
                let h = Header::decode(header)?;
                if h.vault != self.id {
                    return Err(Fault::NotAllowed);
                }
                let (_, role, key) = self.author(&self.members, people, h.author)?;
                if role == Role::Recovery {
                    return Err(Fault::NotAllowed);
                }
                check_header(header, signature, key)?;
                if h.key_number != self.key_number {
                    return Err(Fault::KeyNumber);
                }
                let (count, last) = self.chains.get(&h.author).copied().unwrap_or((0, NO_HASH));
                if h.count != count.saturating_add(1) || h.previous != last {
                    return Err(Fault::Chain);
                }
                if let Some((summary, secrets)) = parts {
                    check_parts(&h, summary, secrets)?;
                }
                self.chains
                    .insert(h.author, (h.count, Header::hash(header)));
            }
            Item::Statement {
                statement,
                signature,
            } => self.apply_statement(statement, signature, people, numbered)?,
        }
        if numbered {
            self.number = self.number.saturating_add(1);
            self.hash = Self::next_hash(&self.hash, &item.hash());
        }
        Ok(())
    }

    /// Check that a change's author saw the same log as this one. `ours` is the
    /// log hash at the number the header names. After a restored server gave
    /// new numbers, older changes still name the lost ones.
    ///
    /// # Errors
    /// [`Fault::LogHash`].
    pub fn check_seen(&self, h: &Header, ours: Option<Hash>) -> Result<()> {
        let lost = self.restored.is_some_and(|n| h.seen_number > n);
        if lost || (h.seen_number <= self.number && ours == Some(h.seen_hash)) {
            Ok(())
        } else {
            Err(Fault::LogHash)
        }
    }

    /// Whether someone with this role may make this statement.
    fn may(&self, role: Role, s: &VaultStatement) -> bool {
        match (role, s.kind) {
            (_, StatementType::Recovered) => {
                let mut new = s
                    .members
                    .iter()
                    .filter(|(u, _)| !self.members.contains_key(u));
                let one = new.next().is_some_and(|(_, r)| *r == Role::Owner);
                let rest = self
                    .members
                    .iter()
                    .all(|(u, r)| s.members.get(u) == Some(r));
                role == Role::Recovery
                    && one
                    && new.next().is_none()
                    && rest
                    && s.key_number == self.key_number
                    && s.name == self.name
            }
            (Role::Owner, _) => true,
            // Someone who removes a device must be able to change the key.
            (Role::Member, StatementType::Change) => {
                s.key_number != self.key_number && s.members == self.members && s.name == self.name
            }
            _ => false,
        }
    }

    fn apply_statement(
        &mut self,
        bytes: &[u8],
        signature: &[u8],
        people: &People,
        numbered: bool,
    ) -> Result<()> {
        let s = VaultStatement::decode(bytes)?;
        let first = self.key_number == 0;
        if s.vault != self.id || s.previous != self.last_statement {
            return Err(Fault::Chain);
        }
        if first != (s.kind == StatementType::Create) {
            return Err(Fault::NotAllowed);
        }
        let before = if first { &s.members } else { &self.members };
        let (author, role, key) = self.author(before, people, s.author)?;
        check_signature(key, VAULT_LABEL, bytes, signature)?;
        if !self.may(role, &s) || !s.members.values().any(|r| *r == Role::Owner) {
            return Err(Fault::NotAllowed);
        }
        if let Some(nonce) = &s.nonce
            && self.id != vault_id(nonce, s.author, &s.key_check)
        {
            return Err(Fault::Forged);
        }
        let removes = self.members.keys().any(|u| !s.members.contains_key(u));
        let new_key = s.key_number != self.key_number;
        let number_ok =
            s.key_number == self.key_number || Some(s.key_number) == self.key_number.checked_add(1);
        if !number_ok || (removes && !new_key) || (s.key_check == self.key_check) == new_key {
            return Err(Fault::KeyNumber);
        }
        // A new key goes to everyone; otherwise new members must get theirs.
        let missing = s
            .members
            .keys()
            .any(|u| !s.keys.contains_key(u) && (new_key || !self.members.contains_key(u)));
        if missing || s.keys.keys().any(|u| !s.members.contains_key(u)) {
            return Err(Fault::Malformed);
        }
        if s.name
            .as_ref()
            .is_some_and(|(n, _)| *n == 0 || *n > s.key_number)
        {
            return Err(Fault::Malformed);
        }
        let same = s.members == self.members && s.name == self.name;
        if s.kind == StatementType::Restored && (new_key || !same) {
            return Err(Fault::NotAllowed);
        }
        // A lower number would let back in a device that its owner removed.
        let older = |(u, k): (&UserId, &KeyWrap)| {
            self.keys
                .get(u)
                .is_some_and(|(_, had)| k.user_key_number < had.user_key_number)
        };
        if s.keys.iter().any(older) {
            return Err(Fault::KeyNumber);
        }
        if let Some((n, hash)) = s.restored {
            // It names its own place, so it can't be used anywhere else.
            if numbered && (n, hash) != (self.number, self.hash) {
                return Err(Fault::LogHash);
            }
            self.restored = Some(self.restored.map_or(n, |r| r.min(n)));
        }
        self.keys.retain(|u, _| s.members.contains_key(u));
        for (u, k) in s.keys {
            self.keys.insert(u, (s.key_number, k));
        }
        match s.kind {
            StatementType::Create => self.creator = Some(author),
            StatementType::Recovered => self
                .recovered
                .extend(s.members.keys().filter(|u| !self.members.contains_key(u))),
            StatementType::Change | StatementType::Restored => {}
        }
        self.ever.extend(s.members.keys());
        self.members = s.members;
        self.name = s.name;
        self.key_number = s.key_number;
        self.key_check = s.key_check;
        // Statements the server lost still name the one before the restore, so a
        // restored statement doesn't become the one to name.
        if s.kind != StatementType::Restored {
            self.last_statement = VaultStatement::hash(bytes);
        }
        Ok(())
    }
}
