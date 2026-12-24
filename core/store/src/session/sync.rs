//! Sending changes to a server and fetching others'. Nothing the server says
//! is believed until it's checked, and nothing is kept until all of it is.
//! See `format/SERVER.md`.

use super::*;
use vault_model::cbor::Fields;
use vault_verify::session::{JOIN_LABEL, SESSION_LABEL, join_message, session_message};
use vault_verify::vault::VAULT_LABEL;
use vault_verify::{Hash, Shelf, StatementType, VaultStatement, append};

/// Most items in one request.
pub const PAGE: usize = 100;
const PAGE_BYTES: usize = 8 * 1024 * 1024;
const LINK: &str = "server";

/// A server's answer.
#[derive(Debug, Clone)]
pub struct Reply {
    /// The HTTP status.
    pub status: u16,
    /// CBOR.
    pub body: Vec<u8>,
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

fn bad() -> Error {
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
}

impl Pull<'_, '_> {
    /// Fetch one vault's new items. Returns how many weren't ours.
    fn vault(&mut self, id: VaultId) -> Result<usize> {
        let mut log = read_log(self.tx, id, self.people, false)?;
        let mut fetched = 0usize;
        let mut settled = false;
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
                let place = blamed(append(&mut log, self.people, item, &Stored(self.tx, id)))?;
                if place.1 != *hash {
                    return Err(Error::BadServer(Fault::LogHash));
                }
                match self.tx.find(id, item)? {
                    Some(row) => self.tx.set_place(row, place.0, &place.1)?,
                    None => {
                        self.tx.add_item(id, item, Some(place)).map_err(blame)?;
                        fetched = fetched.saturating_add(1);
                    }
                }
            }
            if log.number >= page.end {
                return Ok(fetched);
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
            if point != Some((low, hash)) {
                return Err(Error::BadServer(Fault::LogHash));
            }
            self.tx.unplace(id, low)?;
            return Ok(true);
        }
        if !self.confirmed {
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
            if old.key_number == log.key_number && renamed.is_empty() || old.author != self.own {
                log.apply(&row.item, self.people, false)?;
                continue;
            }
            let (count, previous) = log
                .chains
                .get(&self.own)
                .copied()
                .unwrap_or((0, vault_verify::NO_HASH));
            let mut parents: Vec<RevisionId> = old
                .parents
                .iter()
                .map(|p| *renamed.get(p).unwrap_or(p))
                .collect();
            parents.sort_unstable();
            let new = Header {
                revision: RevisionId(rng::array()),
                parents,
                key_number: log.key_number,
                count: count.saturating_add(1),
                previous,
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
        if self.link()?.is_some() {
            return Err(Error::Exists);
        }
        let code = vault_crypto::passphrase::read_short_code(invitation)
            .map_err(|_| Error::Refused("code".into()))?;
        let mut m = call(wire, "GET", "/v1/server", None, None)?;
        let link = Link {
            address: address.to_owned(),
            id: m.array(2).map_err(|_| bad())?,
            pin: pin.to_vec(),
        };
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let message = join_message(&link.id, self.user, *own, code.as_slice());
        let body = Value::Map(BTreeMap::from([
            (1, Value::bytes(code.as_slice())),
            (2, signed_list(&self.own_statements()?)),
            (3, Value::bytes(&own.0)),
            (
                4,
                Value::bytes(&keys.sign.sign(JOIN_LABEL, &message)?.encode()),
            ),
        ]));
        call(wire, "POST", "/v1/join", None, Some(body))?;
        self.set_link(Some(&link))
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
    fn sign_in(&mut self, wire: &mut dyn Wire) -> Result<[u8; 32]> {
        if let Some(t) = self.token {
            return Ok(t);
        }
        let link = self.link()?.ok_or(Error::NoServer)?;
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let token = token(wire, &link.id, *own, keys)?;
        self.token = Some(token);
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
        self.sync_with(wire, false)
    }

    /// As [`Session::sync`], after an owner has said that the server was
    /// restored from a backup. Sends back what it lost.
    ///
    /// # Errors
    /// As [`Session::sync`].
    pub fn sync_restored(&mut self, wire: &mut dyn Wire) -> Result<Synced> {
        self.sync_with(wire, true)
    }

    fn sync_with(&mut self, wire: &mut dyn Wire, confirmed: bool) -> Result<Synced> {
        let mut done = Synced::default();
        let mut renewed = false;
        let mut tries = 0u32;
        loop {
            let token = self.sign_in(wire)?;
            let step = self.pull(wire, &token, confirmed).and_then(|n| {
                done.fetched = done.fetched.saturating_add(n);
                self.push(wire, &token, &mut done.sent)
            });
            tries = tries.saturating_add(1);
            match step {
                Ok(true) => return Ok(done),
                // Someone else wrote meanwhile, or the vault key moved on.
                Ok(false) if tries < 8 => {}
                Ok(false) => return Err(Error::Refused("busy".into())),
                // A new device's change may arrive just after our list of devices.
                Err(Error::BadServer(Fault::NotAllowed)) if tries < 2 => {}
                Err(Error::Refused(code)) if code == "auth" && !renewed => {
                    renewed = true;
                    self.token = None;
                }
                Err(e) => return Err(e),
            }
        }
    }

    fn pull(&mut self, wire: &mut dyn Wire, token: &[u8; 32], confirmed: bool) -> Result<usize> {
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let mine = self.people.get(&self.user).ok_or(Error::NotFound)?;
        let tx = self.db.begin()?;
        let mut people = self.people.clone();

        // The list of devices first: it says whose changes to accept.
        let path = |n: u64| format!("/v1/users/{}/log?after={n}", hex(&self.user.0));
        let mut m = call(wire, "GET", &path(mine.count), Some(token), None)?;
        let count = m.uint(2).map_err(|_| bad())?;
        if count >= mine.count {
            if field32(&mut m, 3)? != Some(mine.last) {
                return Err(Error::BadServer(Fault::Chain));
            }
            let mut log = mine.clone();
            for signed in read_signed(&mut m, 1)? {
                log = blamed(log.after(&signed.0, &signed.1))?;
                store_user_item(&tx, &log, &signed)?;
            }
            if log.count != count {
                return Err(bad());
            }
            people.insert(self.user, log);
        }
        let log = people.get(&self.user).ok_or(Error::NotFound)?;
        if !log.devices.contains_key(own) {
            return Err(Error::Removed);
        }
        let new_key = if log.key_number == mine.key_number {
            None
        } else {
            let key = keyring::open_user_key(log, keys).map_err(blame)?;
            reseal_copy(&tx, local, self.user, &key)?;
            Some(key)
        };
        let user_key = new_key.as_ref().unwrap_or(&self.user_key);

        let mut m = call(wire, "GET", "/v1/vaults", Some(token), None)?;
        let mut vaults: BTreeSet<VaultId> = self.vaults.keys().copied().collect();
        let listed: BTreeSet<VaultId> = m
            .list(1)
            .map_err(|_| bad())?
            .iter()
            .map(|v| VaultId::try_from(v.as_bytes().ok_or_else(bad)?).map_err(|_| bad()))
            .collect::<Result<_>>()?;
        vaults.extend(&listed);
        let mut pull = Pull {
            tx: &tx,
            wire,
            token,
            people: &people,
            own: *own,
            keys,
            confirmed,
        };
        let mut fetched = 0usize;
        for id in vaults {
            // A vault of ours the server has never had is only sent.
            let known = listed.contains(&id);
            if !known && tx.log_end(id)?.0 == 0 {
                continue;
            }
            if known {
                fetched = fetched.saturating_add(pull.vault(id)?);
            } else {
                let log = read_log(&tx, id, &people, false)?;
                pull.diverged(id, &log, 0)?;
            }
            pull.rewrite(id, self.user, user_key)?;
        }

        let state = State::read(&tx, self.user, user_key).map_err(blame)?;
        // Every current version must have come with contents that open.
        if state
            .unreadable
            .iter()
            .any(|e| !self.unreadable.contains(e))
        {
            return Err(Error::BadServer(Fault::Forged));
        }
        for (id, e) in &state.entries {
            if e.merged.is_none() {
                tx.drop_contents(Some(*id), u64::from(u32::MAX))?;
            }
        }
        tx.commit()?;
        self.set_state(state);
        if let Some(key) = new_key {
            self.user_key = key;
        }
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

    /// A session token, for requests made outside [`Session::sync`].
    ///
    /// # Errors
    /// As [`Session::sync`].
    pub fn token_for(&mut self, wire: &mut dyn Wire) -> Result<[u8; 32]> {
        self.sign_in(wire)
    }
}

/// Prove to a server which device this is.
pub(crate) fn token(
    wire: &mut dyn Wire,
    server: &[u8; 16],
    own: DeviceId,
    keys: &DeviceKeys,
) -> Result<[u8; 32]> {
    let id = Value::bytes(&own.0);
    let body = Value::Map(BTreeMap::from([(1, id.clone())]));
    let mut m = call(wire, "POST", "/v1/session/challenge", None, Some(body))?;
    let challenge: [u8; 32] = m.array(1).map_err(|_| bad())?;
    let message = session_message(server, &challenge, own);
    let signature = keys.sign.sign(SESSION_LABEL, &message)?.encode();
    let body = Value::Map(BTreeMap::from([
        (1, id),
        (2, Value::bytes(&challenge)),
        (3, Value::bytes(&signature)),
    ]));
    let mut m = call(wire, "POST", "/v1/session", None, Some(body))?;
    m.array(1).map_err(|_| bad())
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
