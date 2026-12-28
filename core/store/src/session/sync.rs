//! Sending changes to a server and fetching others'. Nothing the server says
//! is believed until it's checked, and nothing is kept until all of it is.
//! See `format/SERVER.md`.

use super::*;
use std::time::{Duration, SystemTime};
use vault_model::cbor::Fields;
use vault_verify::session::{JOIN_LABEL, SESSION_LABEL, join_message, session_message};
use vault_verify::vault::VAULT_LABEL;
use vault_verify::{Hash, Role, Shelf, StatementType, UserStatement, VaultStatement, append};
use zeroize::Zeroizing;

/// Most items in one request.
pub const PAGE: usize = 100;
const PAGE_BYTES: usize = 8 * 1024 * 1024;
const LINK: &str = "server";
/// Until the first sync: how far each vault went when this device was let in.
pub(super) const HEADS: &str = "heads";
/// More changes to one person's devices than anyone makes in a lifetime.
const MOST_DEVICE_CHANGES: u64 = 100_000;

/// A server's answer.
#[derive(Clone)]
pub struct Reply {
    /// The HTTP status.
    pub status: u16,
    /// CBOR.
    pub body: Vec<u8>,
}

impl core::fmt::Debug for Reply {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        // Not the body, which can hold a token.
        write!(f, "Reply {}", self.status)
    }
}

/// A way to reach a server.
pub trait Wire {
    /// Send one request and wait for the answer. `path` starts with `/v1`.
    ///
    /// # Errors
    /// [`Error::Offline`].
    fn send(
        &mut self,
        method: &str,
        path: &str,
        token: Option<&[u8; 32]>,
        body: Option<&Value>,
    ) -> Result<Reply>;
}

/// The server a vault file belongs to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Link {
    /// Its address, such as `https://passwords.home.example`.
    pub address: String,
    /// Its ID. Signatures name it, so no other server can use them.
    pub id: [u8; 16],
    /// SHA-256 of the only certificate to trust, or empty for the usual rules.
    pub pin: Vec<u8>,
}

/// What syncing did.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Synced {
    /// Changes sent.
    pub sent: usize,
    /// Changes fetched.
    pub fetched: usize,
}

struct Page {
    base: Option<Hash>,
    end: u64,
    items: Vec<(Hash, Item)>,
}

pub(super) fn bad() -> Error {
    Error::BadServer(Fault::Malformed)
}

/// What a check of the server's data found is the server's fault, not the file's.
fn blame(e: Error) -> Error {
    match e {
        Error::Damaged(f) => Error::BadServer(f),
        e => e,
    }
}

fn blamed<T>(r: vault_verify::Result<T>) -> Result<T> {
    r.map_err(Error::BadServer)
}

fn field32(m: &mut Fields, key: u64) -> Result<Option<Hash>> {
    if m.0.contains_key(&key) {
        m.array(key).map(Some).map_err(|_| bad())
    } else {
        Ok(None)
    }
}

pub(crate) fn unhex(text: &str) -> Option<Vec<u8>> {
    let pairs = text.as_bytes().chunks(2);
    pairs
        .map(|p| u8::from_str_radix(core::str::from_utf8(p).ok()?, 16).ok())
        .collect()
}

pub(crate) fn hex(b: &[u8]) -> String {
    use core::fmt::Write;
    b.iter().fold(String::new(), |mut s, b| {
        let _ = write!(s, "{b:02x}");
        s
    })
}

/// Send a request, and turn a refusal into an error.
pub(crate) fn call(
    wire: &mut dyn Wire,
    method: &str,
    path: &str,
    token: Option<&[u8; 32]>,
    body: Option<Value>,
) -> Result<Fields> {
    let reply = wire.send(method, path, token, body.as_ref())?;
    let read = |b: Vec<u8>| Fields::decode(&Blob::from(b)).map_err(|_| bad());
    if reply.status == 200 {
        return read(reply.body);
    }
    // Something between us and the server may answer in its own words.
    let code = read(reply.body)
        .ok()
        .and_then(|mut m| m.take(1).ok()?.as_text().map(str::to_owned))
        .filter(|c| c.len() <= 40 && c.chars().all(|c| c.is_ascii_lowercase() || c == '-'))
        .unwrap_or_else(|| format!("status-{}", reply.status));
    // The server's own trouble isn't a no. What waits goes when it's well.
    // That a person's space is full (507) is a no.
    if matches!(reply.status, 500 | 502..=504) && code != "not-set-up" && code != "busy" {
        return Err(Error::Offline(format!(
            "it answers, but something is wrong there ({code})"
        )));
    }
    Err(Error::Refused(code))
}

fn signed_list(list: &[Signed]) -> Value {
    Value::Array(
        list.iter()
            .map(|(s, sig)| Value::Array(vec![Value::bytes(s), Value::bytes(sig)]))
            .collect(),
    )
}

pub(crate) fn read_signed(m: &mut Fields, key: u64) -> Result<Vec<Signed>> {
    m.list(key)
        .map_err(|_| bad())?
        .iter()
        .map(|v| {
            let [s, sig] = v.as_array()? else {
                return None;
            };
            Some((s.as_bytes()?.to_vec(), sig.as_bytes()?.to_vec()))
        })
        .collect::<Option<_>>()
        .ok_or_else(bad)
}

fn get_page(
    wire: &mut dyn Wire,
    token: &[u8; 32],
    vault: VaultId,
    after: u64,
    limit: usize,
) -> Result<Page> {
    let path = format!(
        "/v1/vaults/{}/log?after={after}&limit={limit}",
        hex(&vault.0)
    );
    let mut m = call(wire, "GET", &path, Some(token), None)?;
    let mut items = Vec::new();
    for v in m.list(1).map_err(|_| bad())? {
        let Value::Array(v) = v else {
            return Err(bad());
        };
        let Ok([hash, item]) = <[Value; 2]>::try_from(v) else {
            return Err(bad());
        };
        let hash = hash
            .as_bytes()
            .and_then(|h| h.try_into().ok())
            .ok_or_else(bad)?;
        items.push((hash, blamed(Item::from_value(item))?));
    }
    Ok(Page {
        base: field32(&mut m, 3)?,
        end: m.uint(2).map_err(|_| bad())?,
        items,
    })
}

/// The numbered part of a vault, as stored here.
struct Stored<'a, 'b>(&'a Tx<'b>, VaultId);

impl Shelf for Stored<'_, '_> {
    fn hash_at(&self, number: u64) -> vault_verify::Result<Option<Hash>> {
        self.0.hash_at(self.1, number).map_err(|_| Fault::Internal)
    }

    fn entry_of(&self, r: RevisionId) -> vault_verify::Result<Option<EntryId>> {
        self.0.entry_of(self.1, r).map_err(|_| Fault::Internal)
    }
}

/// Everything one fetch needs.
struct Pull<'a, 'b> {
    tx: &'a Tx<'b>,
    wire: &'a mut dyn Wire,
    token: &'a [u8; 32],
    people: &'a People,
    own: DeviceId,
    keys: &'a DeviceKeys,
    /// Whether an owner has confirmed that the server was restored.
    confirmed: bool,
    user: UserId,
}

impl Pull<'_, '_> {
    /// Whether this person owns a vault, as far as it's known here.
    fn owns(&self, id: VaultId) -> Result<bool> {
        let log = read_log(self.tx, id, self.people, false)?;
        Ok(log.members.get(&self.user) == Some(&Role::Owner))
    }

    /// Bring one vault up to date, and see that it opens.
    fn one(&mut self, id: VaultId, known: bool, user_key: &KemSecret) -> Result<usize> {
        let fetched = if known {
            self.vault(id)?
        } else {
            let log = read_log(self.tx, id, self.people, false)?;
            self.diverged(id, &log, 0)?;
            0
        };
        self.rewrite(id, self.user, user_key)?;
        let log = read_log(self.tx, id, self.people, true)?;
        // The list of devices was fetched first, so it can't be the newer one.
        let current = self.people.get(&self.user).map(|p| p.key_number);
        if log.keys.get(&self.user).map(|(_, k)| k.user_key_number) != current {
            return Err(Error::BadServer(Fault::KeyNumber));
        }
        keyring::open_vault_keys(&log, self.user, user_key).map_err(blame)?;
        Ok(fetched)
    }

    /// Fetch one vault's new items. Returns how many weren't ours.
    fn vault(&mut self, id: VaultId) -> Result<usize> {
        let mut log = read_log(self.tx, id, self.people, false)?;
        let mut fetched = 0usize;
        let mut settled = false;
        // The newest user key each member's copy of the keys was ever sealed to.
        let mut reached: BTreeMap<UserId, u64> = BTreeMap::new();
        for row in self.tx.statements(id)? {
            if let Item::Statement { statement, .. } = &row.item {
                for (u, k) in VaultStatement::decode(statement)?.keys {
                    let n = reached.entry(u).or_default();
                    *n = k.user_key_number.max(*n);
                }
            }
        }
        // People whose removed devices let someone in or out, until a device
        // they still have comes after it.
        let mut doubted: BTreeMap<UserId, u64> = BTreeMap::new();
        loop {
            let page = get_page(self.wire, self.token, id, log.number, PAGE)?;
            if page.base != Some(log.hash) || page.end < log.number {
                if settled {
                    return Err(Error::BadServer(Fault::LogHash));
                }
                settled = true;
                if !self.diverged(id, &log, page.end)? {
                    return Ok(fetched);
                }
                log = read_log(self.tx, id, self.people, false)?;
                continue;
            }
            if page.items.is_empty() && log.number < page.end {
                return Err(bad());
            }
            for (hash, item) in &page.items {
                let members = log.members.clone();
                let place = blamed(append(&mut log, self.people, item, &Stored(self.tx, id)))?;
                if place.1 != *hash {
                    return Err(Error::BadServer(Fault::LogHash));
                }
                match self.tx.find(id, item)? {
                    Some(row) => self.tx.set_place(row, place.0, &place.1)?,
                    None => {
                        let (device, seen) = author_of(item)?;
                        for u in members.keys().chain(log.members.keys()) {
                            let Some(p) = self.people.get(u) else {
                                continue;
                            };
                            if p.devices.contains_key(&device)
                                && doubted.get(u).is_some_and(|n| seen.is_none_or(|s| s >= *n))
                            {
                                doubted.remove(u);
                            }
                            let Some((_, removed)) = p.removed.get(&device) else {
                                continue;
                            };
                            // Whatever it wrote before its removal is here.
                            if reached.get(u).is_some_and(|n| n >= removed) {
                                return Err(Error::BadServer(Fault::NotAllowed));
                            }
                            if members != log.members {
                                doubted.insert(*u, place.0);
                            }
                        }
                        self.tx.add_item(id, item, Some(place)).map_err(blame)?;
                        fetched = fetched.saturating_add(1);
                    }
                }
            }
            if log.number >= page.end {
                return if doubted.is_empty() {
                    Ok(fetched)
                } else {
                    Err(Error::BadServer(Fault::NotAllowed))
                };
            }
        }
    }

    /// The server's log isn't an extension of ours. That's only right if it was
    /// restored from a backup and an owner has said so. Returns whether there
    /// is more to fetch.
    fn diverged(&mut self, id: VaultId, log: &VaultLog, end: u64) -> Result<bool> {
        // Log hashes chain, so they agree up to some number and never after it.
        let (mut low, mut high) = (0u64, end.min(log.number));
        while low < high {
            let mid = low
                .midpoint(high.saturating_add(1))
                .max(low.saturating_add(1));
            let theirs = get_page(self.wire, self.token, id, mid, 0)?.base;
            if theirs.is_some() && theirs == self.tx.hash_at(id, mid)? {
                low = mid;
            } else {
                high = mid.saturating_sub(1);
            }
        }
        if low < end {
            // Someone confirmed it already, or the server is lying.
            let next = get_page(self.wire, self.token, id, low, 1)?.items;
            let point = next.first().and_then(|(_, item)| match item {
                Item::Statement { statement, .. } => {
                    VaultStatement::decode(statement).ok()?.restored
                }
                Item::Revision { .. } => None,
            });
            let hash = self.tx.hash_at(id, low)?.ok_or(Fault::LogHash)?;
            // A removed device mustn't be able to undo its own removal.
            let current = |(_, item): &(Hash, Item)| {
                let device = author_of(item).map(|(d, _)| d);
                device.is_ok_and(|d| self.people.values().any(|p| p.devices.contains_key(&d)))
            };
            if point.is_some() && !next.first().is_some_and(current) {
                return Err(Error::BadServer(Fault::NotAllowed));
            }
            if point != Some((low, hash)) {
                return Err(Error::BadServer(Fault::LogHash));
            }
            self.tx.unplace(id, low)?;
            return Ok(true);
        }
        // In a shared vault, one of its owners has to say so.
        if !self.confirmed || log.members.get(&self.user) != Some(&Role::Owner) {
            return Err(Error::Restored(log.number.saturating_sub(low)));
        }
        self.confirm(id, low)?;
        Ok(false)
    }

    /// Sign that the log stands up to `n`, and queue what the server lost.
    fn confirm(&mut self, id: VaultId, n: u64) -> Result<()> {
        // With nothing left, the vault's first statement goes back first.
        let first = self.tx.hash_at(id, 1)?.ok_or(Fault::LogHash)?;
        let point = if n == 0 {
            (1, first)
        } else {
            (n, self.tx.hash_at(id, n)?.ok_or(Fault::LogHash)?)
        };
        self.tx.unplace(id, n)?;
        let mut queue: Vec<i64> = self.tx.unsent(id)?.iter().map(|r| r.id).collect();
        // As the log stood at that point.
        let mut log = VaultLog::empty(id);
        for row in self.tx.all(id)? {
            if row.number.is_some() || (n == 0 && log.key_number == 0) {
                log.apply(&row.item, self.people, true)?;
            }
        }
        let s = VaultStatement {
            kind: StatementType::Restored,
            vault: id,
            previous: log.last_statement,
            author: self.own,
            key_number: log.key_number,
            key_check: log.key_check,
            members: log.members.clone(),
            keys: BTreeMap::new(),
            nonce: None,
            restored: Some(point),
            name: log.name.clone(),
        };
        let statement = s.encode();
        let signature = self.keys.sign.sign(VAULT_LABEL, &statement)?.encode();
        let item = Item::Statement {
            statement,
            signature,
        };
        log.apply(&item, self.people, true)?;
        let row = self.tx.add_item(id, &item, None)?;
        queue.insert(usize::from(n == 0), row);
        self.tx.reorder(&queue)
    }

    /// Changes made under a vault key that has moved on are sealed and signed
    /// again. Those after them follow, because each names the one before.
    fn rewrite(&self, id: VaultId, user: UserId, user_key: &KemSecret) -> Result<()> {
        let rows = self.tx.unsent(id)?;
        if rows.is_empty() {
            return Ok(());
        }
        let mut log = read_log(self.tx, id, self.people, false)?;
        let mut renamed: BTreeMap<RevisionId, RevisionId> = BTreeMap::new();
        for row in rows {
            let Item::Revision { header, parts, .. } = &row.item else {
                log.apply(&row.item, self.people, false)?;
                continue;
            };
            let old = Header::decode(header)?;
            let moved = old.parents.iter().any(|p| renamed.contains_key(p));
            if old.author == self.own {
                if old.key_number == log.key_number && renamed.is_empty() {
                    log.apply(&row.item, self.people, false)?;
                    continue;
                }
            } else if !moved {
                // Another device's change, such as this computer's own before it
                // was opened with the recovery code. It goes as it is if it still
                // can. If not, this device puts it forward under its own name.
                match log.apply(&row.item, self.people, false) {
                    Ok(()) => continue,
                    Err(Fault::KeyNumber | Fault::Chain | Fault::NotAllowed) => {}
                    Err(f) => return Err(f.into()),
                }
            }
            let chain = log.chains.get(&self.own).copied().unwrap_or_default();
            let mut parents: Vec<RevisionId> = old
                .parents
                .iter()
                .map(|p| *renamed.get(p).unwrap_or(p))
                .collect();
            parents.sort_unstable();
            let new = Header {
                revision: RevisionId(rng::array()),
                author: self.own,
                parents,
                key_number: log.key_number,
                count: chain.count.saturating_add(1),
                previous: chain.last,
                seen_number: log.number,
                seen_hash: log.hash,
                ..old.clone()
            };
            renamed.insert(old.revision, new.revision);
            let item = if let Some((summary, secrets)) = parts {
                let keys = keyring::open_vault_keys(&log, user, user_key)?;
                let key = |n| keys.get(n).ok_or(Error::Damaged(Fault::KeyNumber));
                let entry = open_with(&old, key(old.key_number)?, summary, secrets)?;
                seal::seal_revision(new, &entry, key(log.key_number)?, &self.keys.sign)?
            } else {
                // Its contents were dropped when a later change replaced it.
                seal::sign_header(&new, &self.keys.sign)?
            };
            log.apply(&item, self.people, false)?;
            self.tx.rewrite(row.id, &item)?;
        }
        Ok(())
    }
}

impl Session {
    /// The server this vault belongs to, if any.
    ///
    /// # Errors
    /// [`Error::Damaged`].
    pub fn link(&self) -> Result<Option<Link>> {
        if self.local.is_none() {
            return Ok(None);
        }
        let Some(v) = self.setting(LINK)? else {
            return Ok(None);
        };
        let mut m = Fields::decode(&Blob::from(v.as_slice()))?;
        let address = m.take(1)?;
        Ok(Some(Link {
            address: address.as_text().ok_or(Fault::Malformed)?.to_owned(),
            id: m.array(2)?,
            pin: m.bytes(3)?,
        }))
    }

    pub(crate) fn set_link(&mut self, link: Option<&Link>) -> Result<()> {
        self.token = None;
        let v = link.map(|l| {
            Value::Map(BTreeMap::from([
                (1, Value::text(&l.address)),
                (2, Value::bytes(&l.id)),
                (3, Value::bytes(&l.pin)),
            ]))
            .encode()
        });
        self.set_setting(LINK, &v.unwrap_or_default())
    }

    /// Whether any change waits to be sent.
    ///
    /// # Errors
    /// If the file can't be read.
    pub fn unsent(&self) -> Result<usize> {
        self.vaults.keys().try_fold(0usize, |n, v| {
            Ok(n.saturating_add(self.db.unsent(*v)?.len()))
        })
    }

    /// Use an invitation to connect this vault to a server. Nothing is sent
    /// but the list of this person's devices; [`Session::sync`] does the rest.
    ///
    /// # Errors
    /// [`Error::Exists`] if it has a server, or whatever the server refused.
    pub fn join(
        &mut self,
        wire: &mut dyn Wire,
        address: &str,
        pin: &[u8],
        invitation: &str,
    ) -> Result<()> {
        self.join_with(wire, address, pin, invitation, None)
    }

    /// As [`Session::join`], with the code and secret from signing in to a work
    /// account instead of an invitation.
    ///
    /// # Errors
    /// As [`Session::join`]. [`Error::Refused`] with `linked` if that account
    /// already goes with another vault on that server.
    pub fn join_signed_in(
        &mut self,
        wire: &mut dyn Wire,
        address: &str,
        pin: &[u8],
        code: &str,
        secret: &str,
    ) -> Result<()> {
        self.join_with(wire, address, pin, code, Some(secret))
    }

    fn join_with(
        &mut self,
        wire: &mut dyn Wire,
        address: &str,
        pin: &[u8],
        code: &str,
        secret: Option<&str>,
    ) -> Result<()> {
        if self.link()?.is_some() {
            return Err(Error::Exists);
        }
        let code = short_code(code)?;
        let link = meet(wire, address, pin)?;
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let message = join_message(&link.id, self.user, *own, code.as_slice());
        let mut body = BTreeMap::from([
            (1, Value::bytes(code.as_slice())),
            (2, signed_list(&self.own_statements()?)),
            (3, Value::bytes(&own.0)),
            (
                4,
                Value::bytes(&keys.sign.sign(JOIN_LABEL, &message)?.encode()),
            ),
        ]);
        if let Some(s) = secret {
            body.insert(5, Value::bytes(s.as_bytes()));
        }
        call(wire, "POST", "/v1/join", None, Some(Value::Map(body)))?;
        self.set_link(Some(&link))
    }

    /// Tell the server that this person has just signed in to their work
    /// account again, which it asks for now and then.
    ///
    /// # Errors
    /// [`Error::Refused`] with `linked` if it was another account.
    pub fn signed_in_again(&mut self, wire: &mut dyn Wire, code: &str, secret: &str) -> Result<()> {
        let code = short_code(code)?;
        let link = self.link()?.ok_or(Error::NoServer)?;
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let proof = Some((code.as_slice(), secret));
        let (token, _) = open_session(wire, &link.id, *own, keys, proof)?;
        self.token = Some(Token::new(token));
        Ok(())
    }

    /// Go on with the same server after it moved: to a new machine that has
    /// another certificate, or to another address. A person must have compared
    /// `pin`, since a server's name for itself is no secret and proves nothing.
    ///
    /// Without a `pin`, any certificate will do that this computer trusts, also
    /// one that a network put in between. `public` says that a person agreed to
    /// that for a server that had its own.
    ///
    /// # Errors
    /// [`Error::NoServer`]. [`Error::Refused`] with `another-server` if it isn't
    /// the one this vault uses, or `own-certificate` if nobody agreed to do
    /// without one, and then nothing changes. Or as any request.
    pub fn server_moved(
        &mut self,
        wire: &mut dyn Wire,
        address: &str,
        pin: &[u8],
        public: bool,
    ) -> Result<()> {
        let old = self.link()?.ok_or(Error::NoServer)?;
        if pin.is_empty() && !old.pin.is_empty() && !public {
            return Err(Error::Refused("own-certificate".into()));
        }
        let new = meet(wire, address, pin)?;
        if new.id != old.id {
            return Err(Error::Refused("another-server".into()));
        }
        self.set_link(Some(&new))
    }

    /// Connect again after opening this vault with the recovery code, which
    /// makes this a new device that the server doesn't know. The code signs in
    /// and adds it. If the list there has changed meanwhile, the devices added
    /// here are added again at its end.
    ///
    /// `confirmed` is as in [`Session::sync_restored`].
    ///
    /// # Errors
    /// [`Error::Exists`] if it has a server. [`Error::Refused`] with `auth` if
    /// the server doesn't know this recovery code. [`Error::Diverged`] if a
    /// device was removed here while the list there changed too. Otherwise as
    /// [`Session::sync`]. This vault is unchanged after any of them, unless
    /// only the sending at the end failed.
    pub fn reconnect(
        &mut self,
        wire: &mut dyn Wire,
        address: &str,
        pin: &[u8],
        code: &[u8],
        confirmed: bool,
    ) -> Result<Synced> {
        if self.link()?.is_some() {
            return Err(Error::Exists);
        }
        let recovery = DeviceKeys::from_recovery_code(code)?;
        let recovery_id = keyring::device_id(&recovery)?;
        if !self.person()?.devices.contains_key(&recovery_id) {
            return Err(Error::WrongKey);
        }
        let link = meet(wire, address, pin)?;
        let pass = token(wire, &link.id, recovery_id, &recovery)?;
        let enough = &mut |l: &UserLog| l.count < MOST_DEVICE_CHANGES;
        let (_, theirs) = whole_list(wire, &pass, self.user, enough)?;
        let had = theirs.len();
        let (log, list) = self.join_lists(theirs, &recovery)?;
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        if !log.devices.contains_key(own) {
            return Err(Error::Removed);
        }
        if let Some(new) = list.get(had..).filter(|n| !n.is_empty()) {
            let body = Value::Map(BTreeMap::from([
                (1, signed_list(new)),
                (2, Value::Array(Vec::new())),
            ]));
            let path = format!("/v1/users/{}/log", hex(&self.user.0));
            call(wire, "POST", &path, Some(&pass), Some(body))?;
        }
        let own_token = token(wire, &link.id, *own, keys)?;
        let fetched = self.pull_as(wire, &own_token, confirmed, Some((log, list)))?;
        self.set_link(Some(&link))?;
        self.token = Some(Token::new(own_token));
        let mut done = self.sync(wire)?;
        done.fetched = done.fetched.saturating_add(fetched);
        Ok(done)
    }

    /// Start a vault file on a new computer from the server alone, with the
    /// recovery code, for someone who has lost their computers. The lost ones
    /// can still open everything until they're removed.
    ///
    /// `work` is the code and secret from a work account's sign-in, for when the
    /// server asks for one with [`Error::Refused`] and `sign-in`.
    ///
    /// # Errors
    /// [`Error::Refused`] with `auth` if the server doesn't know the code,
    /// [`Error::Unvouched`] if the list it gives isn't one the code has signed,
    /// [`Error::Removed`] if the code was removed, [`Error::Exists`] if there's a
    /// file already, or as [`Session::sync`]. Sync afterwards.
    #[allow(clippy::too_many_arguments)]
    pub fn from_server(
        path: &std::path::Path,
        wire: &mut dyn Wire,
        address: &str,
        pin: &[u8],
        code: &[u8],
        work: Option<(&str, &str)>,
        name: &str,
        passphrase: &[u8],
        cost: impl FnOnce() -> Result<Cost>,
    ) -> Result<Self> {
        if path.exists() {
            return Err(Error::Exists);
        }
        let recovery = DeviceKeys::from_recovery_code(code)?;
        let id = keyring::device_id(&recovery)?;
        let link = meet(wire, address, pin)?;
        let typed = work.map(|(c, _)| short_code(c)).transpose()?;
        let proof = typed
            .as_ref()
            .zip(work)
            .map(|(c, (_, s))| (c.as_slice(), s));
        let (pass, user) = open_session(wire, &link.id, id, &recovery, proof)?;
        let user = user.ok_or_else(bad)?;
        let enough = &mut |l: &UserLog| l.count < MOST_DEVICE_CHANGES;
        let (log, mut list) = whole_list(wire, &pass, user, enough)?;
        let own = log.devices.get(&id).ok_or(Error::Removed)?;
        if log.id != user || own.vouched.is_none() {
            return Err(Error::Unvouched);
        }
        let user_key = keyring::open_user_key(&log, &recovery).map_err(blame)?;
        let keys = DeviceKeys::generate()?;
        let new = keyring::describe(&keys, vault_verify::DeviceType::App, name, &user_key)?;
        let (signed, log) = keyring::add_device(&log, &recovery, &user_key, new)?;
        let cost = cost()?;
        let body = Value::Map(BTreeMap::from([
            (1, signed_list(core::slice::from_ref(&signed))),
            (2, Value::Array(Vec::new())),
        ]));
        let at = format!("/v1/users/{}/log", hex(&user.0));
        call(wire, "POST", &at, Some(&pass), Some(body))?;
        list.push(signed);
        let heads = Value::Array(Vec::new()).encode();
        let mut s = Self::create_paired(path, &log, &list, &keys, passphrase, cost, &heads)?;
        s.set_link(Some(&link))?;
        Ok(s)
    }

    /// The server's list of this person's devices, followed by what only the
    /// list here has.
    fn join_lists(
        &self,
        theirs: Vec<Signed>,
        recovery: &DeviceKeys,
    ) -> Result<(UserLog, Vec<Signed>)> {
        let ours = self.own_statements()?;
        let replay = |l: &[Signed]| UserLog::replay(l.iter().map(|(s, g)| (&s[..], &g[..])));
        let mut log = blamed(replay(&theirs))?;
        if log.id != self.user {
            return Err(Error::BadServer(Fault::Forged));
        }
        let same = ours.iter().zip(&theirs).take_while(|(a, b)| a == b).count();
        let extra = ours.get(same..).unwrap_or_default();
        if same == theirs.len() {
            return Ok((replay(&ours)?, ours));
        }
        let mut added = Vec::new();
        for (s, _) in extra {
            let s = UserStatement::decode(s)?;
            // Dropping a removal in silence would let that device back in.
            if !s.removed.is_empty() {
                return Err(Error::Diverged);
            }
            added.extend(s.added);
        }
        let mut list = theirs;
        let user_key = keyring::open_user_key(&log, recovery).map_err(blame)?;
        for d in added {
            if log.devices.contains_key(&d.id) || log.removed.contains_key(&d.id) {
                continue;
            }
            let name = keyring::device_name(&d, &self.user_key)?;
            let d = keyring::describe_public(d.signing, d.opening, d.kind, &name, &user_key)?;
            let (signed, next) = keyring::add_device(&log, recovery, &user_key, d)?;
            list.push(signed);
            log = next;
        }
        Ok((log, list))
    }

    fn own_statements(&self) -> Result<Vec<Signed>> {
        Ok(self
            .db
            .user_items()?
            .into_iter()
            .filter(|(u, _, _)| *u == self.user.0)
            .map(|(_, s, sig)| (s, sig))
            .collect())
    }

    /// Prove to the server which device this is, for 15 minutes.
    pub(super) fn sign_in(&mut self, wire: &mut dyn Wire) -> Result<[u8; 32]> {
        // Whoever only reads the file couldn't write down what was sent.
        if self.db.only_reads()? {
            return Err(Error::ReadOnly);
        }
        if let Some(t) = self
            .token
            .as_ref()
            .filter(|t| t.is_fresh(SystemTime::now()))
        {
            return Ok(*t.0);
        }
        let link = self.link()?.ok_or(Error::NoServer)?;
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let token = token(wire, &link.id, *own, keys)?;
        self.token = Some(Token::new(token));
        Ok(token)
    }

    /// Fetch what's new, then send what's waiting.
    ///
    /// # Errors
    /// [`Error::Offline`] and [`Error::Refused`] mean try again later.
    /// [`Error::BadServer`], [`Error::Restored`] and [`Error::Removed`] mean
    /// syncing has stopped until someone does something. The vault here is
    /// unchanged and still works.
    pub fn sync(&mut self, wire: &mut dyn Wire) -> Result<Synced> {
        let mut done = Synced::default();
        self.sync_with(wire, false, &mut done).map(|()| done)
    }

    /// As [`Session::sync`], after an owner has said that the server was
    /// restored from a backup. Sends back what it lost.
    ///
    /// # Errors
    /// As [`Session::sync`].
    pub fn sync_restored(&mut self, wire: &mut dyn Wire) -> Result<Synced> {
        let mut done = Synced::default();
        self.sync_with(wire, true, &mut done).map(|()| done)
    }

    pub(super) fn sync_with(
        &mut self,
        wire: &mut dyn Wire,
        confirmed: bool,
        done: &mut Synced,
    ) -> Result<()> {
        let mut renewed = false;
        let mut tries = 0u32;
        loop {
            let token = self.sign_in(wire)?;
            // A new device's change may arrive just after our list of devices.
            self.patient = tries == 0;
            let step = self.pull(wire, &token, confirmed).and_then(|n| {
                done.fetched = done.fetched.saturating_add(n);
                // New keys come first, so that nothing is written under old ones.
                Ok(self.renew_keys(wire)? && self.push(wire, &token, &mut done.sent)?)
            });
            tries = tries.saturating_add(1);
            match step {
                Ok(true) => return Ok(()),
                // Someone else wrote meanwhile, or the vault key moved on.
                Ok(false) if tries < 8 => {}
                Ok(false) => return Err(Error::Refused("busy".into())),
                Err(Error::BadServer(Fault::NotAllowed | Fault::KeyNumber)) if tries < 2 => {}
                Err(Error::Refused(code)) if code == "auth" && !renewed => {
                    renewed = true;
                    self.token = None;
                }
                Err(e) => return Err(e),
            }
        }
    }

    fn pull(&mut self, wire: &mut dyn Wire, token: &[u8; 32], confirmed: bool) -> Result<usize> {
        self.pull_as(wire, token, confirmed, None)
    }

    /// Fetch everything new. `list` replaces this person's list first.
    fn pull_as(
        &mut self,
        wire: &mut dyn Wire,
        token: &[u8; 32],
        confirmed: bool,
        list: Option<(UserLog, Vec<Signed>)>,
    ) -> Result<usize> {
        let heads = match self.setting(HEADS)? {
            Some(v) => Value::decode(&Blob::from(v.as_slice()))?,
            None => Value::Null,
        };
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let tx = self.db.begin()?;
        let mut people = self.people.clone();
        let replaced = list.is_some();
        if let Some((log, list)) = list {
            tx.clear_user(&self.user.0)?;
            for (n, (s, sig)) in (1u64..).zip(&list) {
                tx.add_user_item(&self.user.0, n, s, sig)?;
            }
            people.insert(self.user, log);
        }
        let mine = people.get(&self.user).ok_or(Error::NotFound)?.clone();

        // The list of devices first: it says whose changes to accept.
        let path = |n: u64| format!("/v1/users/{}/log?after={n}", hex(&self.user.0));
        let mut m = call(wire, "GET", &path(mine.count), Some(token), None)?;
        let mut count = m.uint(2).map_err(|_| bad())?;
        if count >= mine.count {
            if field32(&mut m, 3)? != Some(mine.last) {
                return Err(Error::BadServer(Fault::Chain));
            }
            let mut log = mine.clone();
            loop {
                let page = read_signed(&mut m, 1)?;
                for signed in &page {
                    log = blamed(log.after(&signed.0, &signed.1))?;
                    store_user_item(&tx, &log, signed)?;
                }
                if log.count >= count {
                    break;
                }
                if page.is_empty() {
                    return Err(bad());
                }
                m = call(wire, "GET", &path(log.count), Some(token), None)?;
                count = m.uint(2).map_err(|_| bad())?;
            }
            people.insert(self.user, log);
        }
        let log = people.get(&self.user).ok_or(Error::NotFound)?;
        if !log.devices.contains_key(own) {
            return Err(Error::Removed);
        }
        let new_key = if log.key_number == mine.key_number && !replaced {
            None
        } else {
            let key = keyring::open_user_key(log, keys).map_err(blame)?;
            super::together::follow_user_key(&tx, local, self.user, &self.user_key, &key)?;
            Some(key)
        };
        let user_key = new_key.as_ref().unwrap_or(&self.user_key);
        if new_key.is_some() && !replaced {
            // Vaults no server has seen can't have had new keys from elsewhere.
            for id in tx.vaults()? {
                let state = self.vaults.get(&id);
                if let Some(state) = state.filter(|v| v.log.number == 0) {
                    let mut all = keyring::open_vault_keys(&state.log, self.user, &self.user_key)?;
                    let new = keyring::Edit::NewKey;
                    let item = keyring::change_vault(&state.log, &mut all, &people, keys, new)?;
                    tx.add_item(id, &item, None)?;
                }
            }
        }

        let mut m = call(wire, "GET", "/v1/vaults", Some(token), None)?;
        let mut vaults: BTreeSet<VaultId> = tx.vaults()?.into_iter().collect();
        let listed = vault_ids(&mut m, 1)?;
        // The server says so. It could as well say nothing and hide the vault.
        let mut left = vault_ids(&mut m, 3)?;
        left.retain(|v| vaults.contains(v) && !listed.contains(v));
        vaults.extend(&listed);
        // Everyone else's list of devices, where the server has more of it.
        for v in m.list(2).map_err(|_| bad())? {
            let [user, count] = v.as_array().ok_or_else(bad)? else {
                return Err(bad());
            };
            let user = UserId::try_from(user.as_bytes().ok_or_else(bad)?).map_err(|_| bad())?;
            let count = count.as_uint().ok_or_else(bad)?;
            let have = people.get(&user);
            if user == self.user || have.is_some_and(|h| h.count >= count) {
                continue;
            }
            let path = format!("/v1/users/{}/log", hex(&user.0));
            match follow(wire, token, &path, have) {
                Ok((log, new)) if log.id == user => {
                    let first = log.count.saturating_sub(new.len() as u64);
                    for (n, (s, sig)) in (first.saturating_add(1)..).zip(&new) {
                        tx.add_user_item(&user.0, n, s, sig)?;
                    }
                    people.insert(user, log);
                }
                // A bad list stops the vaults that need it, and no others.
                Ok(_) | Err(Error::BadServer(_)) => {}
                Err(Error::Refused(c)) if c == "not-found" => {}
                Err(e) => return Err(e),
            }
        }
        let mut pull = Pull {
            tx: &tx,
            wire,
            token,
            people: &people,
            own: *own,
            keys,
            confirmed,
            user: self.user,
        };
        let mut fetched = 0usize;
        let mut stopped = BTreeMap::new();
        for id in vaults {
            // A vault of ours the server has never had is only sent.
            let known = listed.contains(&id);
            if left.contains(&id) || (!known && tx.log_end(id)?.0 == 0) {
                continue;
            }
            let mut strict = false;
            let done = tx.attempt(|| {
                let done = pull.one(id, known, user_key);
                strict = is_strict(&tx, id, &people, self.user);
                done
            })?;
            match done {
                Ok(n) => fetched = fetched.saturating_add(n),
                Err(e) if strict || !is_local(&e) => return Err(e),
                Err(Error::BadServer(f @ (Fault::NotAllowed | Fault::KeyNumber)))
                    if self.patient =>
                {
                    return Err(Error::BadServer(f));
                }
                // An owner is asked about a restored server, as usual.
                Err(Error::Restored(n)) if !confirmed && pull.owns(id)? => {
                    return Err(Error::Restored(n));
                }
                Err(e) => drop(stopped.insert(id, e.to_string())),
            }
        }

        let state = State::read(&tx, self.user, user_key).map_err(blame)?;
        // Every current version must have come with contents that open. In a
        // shared vault another member can spoil an entry, so it's only named.
        let mut own = state.unreadable.iter().take(state.unreadable_own);
        if own.any(|e| !self.unreadable.contains(e)) {
            return Err(Error::BadServer(Fault::Forged));
        }
        for (id, e) in &state.entries {
            if e.merged().is_none() {
                tx.drop_contents(Some((e.vault, *id)), u64::from(u32::MAX))?;
            }
        }
        // What the device that let this one in had, the server must have too.
        for v in heads.as_array().unwrap_or_default() {
            let [id, n, hash] = v.as_array().ok_or(Fault::Malformed)? else {
                return Err(Fault::Malformed.into());
            };
            let id = VaultId::try_from(id.as_bytes().ok_or(Fault::Malformed)?)?;
            let n = n.as_uint().ok_or(Fault::Malformed)?;
            if !stopped.contains_key(&id)
                && tx.hash_at(id, n)?.as_ref().map(|h| &h[..]) != hash.as_bytes()
            {
                return Err(Error::BadServer(Fault::LogHash));
            }
        }
        if heads != Value::Null {
            tx.set_setting(HEADS, None)?;
        }
        tx.commit()?;
        self.set_state(state);
        self.stopped = stopped;
        // What's kept below is sealed under it.
        if let Some(key) = new_key {
            self.user_key = key;
        }
        self.note_arrivals()?;
        self.keep_left(left)?;
        Ok(fetched)
    }

    /// Send what's waiting. Returns whether everything now has its number.
    fn push(&mut self, wire: &mut dyn Wire, token: &[u8; 32], sent: &mut usize) -> Result<bool> {
        let user = hex(&self.user.0);
        let path = format!("/v1/users/{user}/log?after=0&limit=0");
        let mut m = call(wire, "GET", &path, Some(token), None)?;
        let count = usize::try_from(m.uint(2).map_err(|_| bad())?).map_err(|_| bad())?;
        let mine = self.own_statements()?;
        if let Some(missing) = mine.get(count..).filter(|m| !m.is_empty()) {
            let body = Value::Map(BTreeMap::from([
                (1, signed_list(missing)),
                (2, Value::Array(Vec::new())),
            ]));
            let path = format!("/v1/users/{user}/log");
            call(wire, "POST", &path, Some(token), Some(body))?;
        }
        let vaults: Vec<VaultId> = self.vaults.keys().copied().collect();
        for id in vaults {
            if self.left.contains(&id) || self.stopped.contains_key(&id) {
                continue;
            }
            match self.push_vault(wire, token, id, sent) {
                Ok(true) => {}
                Err(e) if is_local(&e) && !self.is_own(id) => {
                    self.stopped.insert(id, e.to_string());
                }
                other => return other,
            }
        }
        Ok(true)
    }

    fn push_vault(
        &mut self,
        wire: &mut dyn Wire,
        token: &[u8; 32],
        id: VaultId,
        sent: &mut usize,
    ) -> Result<bool> {
        {
            loop {
                let batch = batch(self.db.unsent(id)?);
                if batch.is_empty() {
                    break;
                }
                let items = batch.iter().map(|r| r.item.to_value()).collect();
                let body = Value::Map(BTreeMap::from([(1, Value::Array(items))]));
                let path = format!("/v1/vaults/{}/log", hex(&id.0));
                let mut m = call(wire, "POST", &path, Some(token), Some(body))?;
                let places = m.list(1).map_err(|_| bad())?;
                let stopped = m.take(2).ok();
                *sent = sent.saturating_add(places.len());
                if !self.settle(id, &batch, &places)? {
                    return Ok(false);
                }
                if let Some(code) = stopped {
                    return match code.as_text() {
                        Some("key-number") => Ok(false),
                        Some(c) => Err(Error::Refused(c.chars().take(40).collect())),
                        None => Err(bad()),
                    };
                }
                if places.len() != batch.len() {
                    return Err(bad());
                }
            }
        }
        Ok(true)
    }

    /// Take the numbers the server gave, if nothing came between. Otherwise
    /// the next fetch does it.
    fn settle(&mut self, id: VaultId, batch: &[crate::db::Row], places: &[Value]) -> Result<bool> {
        let tx = self.db.begin()?;
        let mut log = read_log(&tx, id, &self.people, false)?;
        for (row, place) in batch.iter().zip(places) {
            let [n, hash] = place.as_array().ok_or_else(bad)? else {
                return Err(bad());
            };
            if n.as_uint() != log.number.checked_add(1) {
                tx.commit()?;
                return Ok(false);
            }
            let (n, ours) = append(&mut log, &self.people, &row.item, &Stored(&tx, id))?;
            if hash.as_bytes() != Some(&ours[..]) {
                return Err(Error::BadServer(Fault::LogHash));
            }
            tx.set_place(row.id, n, &ours)?;
        }
        tx.commit()?;
        if let Some(v) = self.vaults.get_mut(&id) {
            (v.log.number, v.log.hash) = (log.number, log.hash);
        }
        Ok(true)
    }

    /// Give the server a change to this person's devices, with the vault keys
    /// that go with it, before keeping it here. Both happen there or neither.
    pub(super) fn post_devices(
        &self,
        wire: &mut dyn Wire,
        token: &[u8; 32],
        signed: &Signed,
        items: &[(VaultId, Item)],
    ) -> Result<()> {
        let items = items
            .iter()
            .map(|(v, i)| Value::Array(vec![Value::bytes(&v.0), i.to_value()]))
            .collect();
        let body = Value::Map(BTreeMap::from([
            (1, signed_list(core::slice::from_ref(signed))),
            (2, Value::Array(items)),
        ]));
        let path = format!("/v1/users/{}/log", hex(&self.user.0));
        call(wire, "POST", &path, Some(token), Some(body)).map(drop)
    }

    /// Before a change to the list of devices: with a server, everything must
    /// be sent and fetched first.
    pub(super) fn ready_for_devices(
        &mut self,
        server: &mut Option<&mut dyn Wire>,
    ) -> Result<Option<[u8; 32]>> {
        if self.link()?.is_none() {
            return Ok(None);
        }
        let wire = server.as_deref_mut().ok_or(Error::NoServer)?;
        self.sync(wire)?;
        self.sign_in(wire).map(Some)
    }

    /// Add a device's public keys to this person's list, here and there.
    pub(crate) fn enroll(
        &mut self,
        wire: &mut dyn Wire,
        signing: &[u8],
        opening: &[u8],
        name: &str,
    ) -> Result<DeviceId> {
        let token = self
            .ready_for_devices(&mut Some(wire))?
            .ok_or(Error::NoServer)?;
        let (_, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let device = keyring::describe_public(
            signing.to_vec(),
            opening.to_vec(),
            DeviceType::App,
            name,
            &self.user_key,
        )?;
        let id = device.id;
        if self.person()?.devices.contains_key(&id) {
            return Ok(id);
        }
        let (signed, log) = keyring::add_device(self.person()?, keys, &self.user_key, device)?;
        self.post_devices(wire, &token, &signed, &[])?;
        let tx = self.db.begin()?;
        store_user_item(&tx, &log, &signed)?;
        tx.commit()?;
        self.people.insert(self.user, log);
        Ok(id)
    }

    /// Who this is, and how far their list of devices goes.
    pub(crate) fn standing(&self) -> Result<(UserId, u64, Hash)> {
        let p = self.person()?;
        Ok((p.id, p.count, p.last))
    }

    /// How far each vault goes, as `[[vault, number, log hash], …]`.
    pub(crate) fn heads(&self) -> Result<Value> {
        let mut all = Vec::new();
        for (id, v) in &self.vaults {
            if v.log.number > 0 && !self.left.contains(id) {
                all.push(Value::Array(vec![
                    Value::bytes(&id.0),
                    Value::Uint(v.log.number),
                    Value::bytes(&v.log.hash),
                ]));
            }
        }
        Ok(Value::Array(all))
    }

    /// The session token, if there is one. It may have run out.
    #[must_use]
    pub fn token(&self) -> Option<[u8; 32]> {
        self.token.as_ref().map(|t| *t.0)
    }

    /// A session token, for requests made outside [`Session::sync`].
    ///
    /// # Errors
    /// As [`Session::sync`].
    pub fn token_for(&mut self, wire: &mut dyn Wire) -> Result<[u8; 32]> {
        self.sign_in(wire)
    }
}

/// Follow a person's list of devices from where we have it, checking each step.
pub(super) fn follow(
    wire: &mut dyn Wire,
    token: &[u8; 32],
    path: &str,
    have: Option<&UserLog>,
) -> Result<(UserLog, Vec<Signed>)> {
    follow_with(wire, token, path, have, &mut |l| {
        l.count < MOST_DEVICE_CHANGES
    })
}

fn follow_with(
    wire: &mut dyn Wire,
    token: &[u8; 32],
    path: &str,
    have: Option<&UserLog>,
    see: &mut dyn FnMut(&UserLog) -> bool,
) -> Result<(UserLog, Vec<Signed>)> {
    let mut log = have.cloned();
    let mut new = Vec::new();
    loop {
        let (at, last) = log
            .as_ref()
            .map_or((0, vault_verify::NO_HASH), |l| (l.count, l.last));
        let mut m = call(
            wire,
            "GET",
            &format!("{path}?after={at}"),
            Some(token),
            None,
        )?;
        if field32(&mut m, 3)? != Some(last) {
            return Err(Error::BadServer(Fault::Chain));
        }
        let count = m.uint(2).map_err(|_| bad())?;
        for signed in read_signed(&mut m, 1)? {
            let next = blamed(match &log {
                Some(l) => l.after(&signed.0, &signed.1),
                None => UserLog::start(&signed.0, &signed.1),
            })?;
            if !see(&next) {
                return Err(Error::BadServer(Fault::Chain));
            }
            log = Some(next);
            new.push(signed);
        }
        match log {
            Some(l) if l.count >= count => return Ok((l, new)),
            Some(l) if l.count > at => log = Some(l),
            _ => return Err(bad()),
        }
    }
}

/// Which device signed an item, and for a revision what it had seen.
fn author_of(item: &Item) -> Result<(DeviceId, Option<u64>)> {
    Ok(match item {
        Item::Revision { header, .. } => {
            let h = blamed(Header::decode(header))?;
            (h.author, Some(h.seen_number))
        }
        Item::Statement { statement, .. } => {
            (blamed(VaultStatement::decode(statement))?.author, None)
        }
    })
}

fn vault_ids(m: &mut Fields, key: u64) -> Result<BTreeSet<VaultId>> {
    m.list(key)
        .map_err(|_| bad())?
        .iter()
        .map(|v| VaultId::try_from(v.as_bytes().ok_or_else(bad)?).map_err(|_| bad()))
        .collect()
}

/// Whether an error says something about one vault, not about the connection
/// or this computer.
fn is_local(e: &Error) -> bool {
    match e {
        Error::Refused(c) => [
            "chain",
            "not-allowed",
            "forged",
            "malformed",
            "log-hash",
            "not-found",
            "too-large",
        ]
        .contains(&c.as_str()),
        Error::BadServer(_)
        | Error::Damaged(_)
        | Error::Restored(_)
        | Error::Crypto(_)
        | Error::WrongKey
        | Error::NotFound
        | Error::Exists => true,
        _ => false,
    }
}

/// Whether a fault in this vault should stop all syncing: only this person has
/// ever been in it, so it can only be the server's doing.
fn is_strict(tx: &Tx<'_>, id: VaultId, people: &People, user: UserId) -> bool {
    read_log(tx, id, people, true).map_or(true, |log| log.creator.is_none() || is_alone(&log, user))
}

/// A person's whole list of devices. `see` is shown each step, and says whether
/// to go on.
pub(crate) fn whole_list(
    wire: &mut dyn Wire,
    token: &[u8; 32],
    user: UserId,
    see: &mut dyn FnMut(&UserLog) -> bool,
) -> Result<(UserLog, Vec<Signed>)> {
    let path = format!("/v1/users/{}/log", hex(&user.0));
    follow_with(wire, token, &path, None, see)
}

/// Ask a server who it is.
pub(crate) fn meet(wire: &mut dyn Wire, address: &str, pin: &[u8]) -> Result<Link> {
    let mut m = call(wire, "GET", "/v1/server", None, None)?;
    Ok(Link {
        address: address.to_owned(),
        id: m.array(2).map_err(|_| bad())?,
        pin: pin.to_vec(),
    })
}

/// The server ends a session after 15 minutes. It isn't used for the last few,
/// so that it can't end between two requests that belong together.
const FRESH: Duration = Duration::from_secs(12 * 60);

/// A session token, which is never printed and is wiped when dropped.
pub(super) struct Token(Zeroizing<[u8; 32]>, SystemTime);

impl Token {
    fn new(t: [u8; 32]) -> Self {
        Self(Zeroizing::new(t), SystemTime::now())
    }

    /// Whether it's young enough to use. The computer's clock may have been
    /// changed, or have run on while it slept. If in doubt, sign in again.
    fn is_fresh(&self, now: SystemTime) -> bool {
        now.duration_since(self.1).is_ok_and(|age| age < FRESH)
    }
}

#[cfg(test)]
#[test]
fn a_session_is_left_before_the_server_ends_it() {
    let t = Token::new([1; 32]);
    let minutes = |n: u64| Duration::from_secs(n * 60);
    assert!(t.is_fresh(t.1) && t.is_fresh(t.1 + minutes(11)));
    assert!(!t.is_fresh(t.1 + minutes(12)));
    // The clock was put back.
    assert!(!t.is_fresh(t.1 - minutes(1)));
}

impl core::fmt::Debug for Token {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("Token")
    }
}

fn short_code(typed: &str) -> Result<vault_crypto::LockedBuf> {
    vault_crypto::passphrase::read_short_code(typed).map_err(|_| Error::Refused("code".into()))
}

/// Prove to a server which device this is.
pub(crate) fn token(
    wire: &mut dyn Wire,
    server: &[u8; 16],
    own: DeviceId,
    keys: &DeviceKeys,
) -> Result<[u8; 32]> {
    Ok(open_session(wire, server, own, keys, None)?.0)
}

/// As [`token`], perhaps with the code and secret of a work account's sign-in.
/// Also gives whom the server says this device belongs to.
fn open_session(
    wire: &mut dyn Wire,
    server: &[u8; 16],
    own: DeviceId,
    keys: &DeviceKeys,
    work: Option<(&[u8], &str)>,
) -> Result<([u8; 32], Option<UserId>)> {
    let id = Value::bytes(&own.0);
    let body = Value::Map(BTreeMap::from([(1, id.clone())]));
    let mut m = call(wire, "POST", "/v1/session/challenge", None, Some(body))?;
    let challenge: [u8; 32] = m.array(1).map_err(|_| bad())?;
    let message = session_message(server, &challenge, own);
    let signature = keys.sign.sign(SESSION_LABEL, &message)?.encode();
    let mut body = BTreeMap::from([
        (1, id),
        (2, Value::bytes(&challenge)),
        (3, Value::bytes(&signature)),
    ]);
    if let Some((code, secret)) = work {
        body.insert(4, Value::bytes(code));
        body.insert(5, Value::bytes(secret.as_bytes()));
    }
    let mut m = call(wire, "POST", "/v1/session", None, Some(Value::Map(body)))?;
    Ok((
        m.array(1).map_err(|_| bad())?,
        field32(&mut m, 3)?.map(UserId),
    ))
}

/// The next items to send: up to a page, and never a change without contents
/// apart from the change that replaced it.
fn batch(rows: Vec<crate::db::Row>) -> Vec<crate::db::Row> {
    let mut out: Vec<crate::db::Row> = Vec::new();
    let mut bytes = 0usize;
    let mut bare: BTreeSet<RevisionId> = BTreeSet::new();
    for row in rows {
        if (out.len() >= PAGE || bytes >= PAGE_BYTES) && bare.is_empty() {
            break;
        }
        if let Item::Revision { header, parts, .. } = &row.item
            && let Ok(h) = Header::decode(header)
        {
            for p in &h.parents {
                bare.remove(p);
            }
            match parts {
                Some((a, b)) => bytes = bytes.saturating_add(a.len()).saturating_add(b.len()),
                None => drop(bare.insert(h.revision)),
            }
        }
        out.push(row);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Says(u16, &'static str);

    impl Wire for Says {
        fn send(
            &mut self,
            _: &str,
            _: &str,
            _: Option<&[u8; 32]>,
            _: Option<&Value>,
        ) -> Result<Reply> {
            let body = Value::Map([(1, Value::text(self.1))].into()).encode();
            Ok(Reply {
                status: self.0,
                body,
            })
        }
    }

    #[test]
    fn a_server_in_trouble_isnt_a_refusal() {
        let ask = |status, code| call(&mut Says(status, code), "GET", "/", None, None);
        assert!(matches!(ask(502, "bad-gateway"), Err(Error::Offline(_))));
        assert!(matches!(ask(503, "unavailable"), Err(Error::Offline(_))));
        assert!(matches!(ask(500, "Not Ours!"), Err(Error::Offline(_))));
        for (status, code) in [
            (507, "full"),
            (503, "busy"),
            (503, "not-set-up"),
            (403, "auth"),
        ] {
            assert!(matches!(ask(status, code), Err(Error::Refused(c)) if c == code));
        }
    }
}
