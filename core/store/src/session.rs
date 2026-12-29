//! An open vault file: listing, reading, changing, undoing and checking.

mod held;
pub mod pin;
pub mod relay;
pub mod send;
pub mod shared;
pub mod sync;
pub mod together;

use crate::copy::{Copy, CopyKey, CopyVault, PassphraseBox, seal_user_key};
use crate::db::{Db, Reads, Tx};
use crate::keyring::{self, Signed, VaultKeys};
use crate::onetime::{self, Moves};
use crate::{Error, Result, now, seal};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use vault_crypto::keys::{DeviceKeys, KemSecret};
use vault_crypto::passphrase::{Cost, RECOVERY_LEN, from_code, stretch, to_code};
use vault_crypto::{Key32, rng};
use vault_model::entry::{Change, Dot, Editor, Kind, imported};
use vault_model::merge::{Merged, merge, merge_summaries};
use vault_model::{
    Blob, DeviceId, Entry, EntryId, RevisionId, Summary, UserId, Value, VaultId, field,
};
use vault_verify::vault::People;
use vault_verify::{Chain, Device, DeviceType, Fault, Header, Item, UserLog, VaultLog};

/// Deleted entries stay in Recently deleted this long.
pub const KEEP_DELETED: u64 = 30 * 24 * 60 * 60;
/// What replaced revisions held is kept this long.
pub const KEEP_REPLACED: u64 = 90 * 24 * 60 * 60;

const LOCAL_KEY_LABEL: &[u8] = b"vault/local-key/v1";
const DEVICE_LABEL: &[u8] = b"vault/device-keys/v1";
const SETTING_LABEL: &[u8] = b"vault/setting/v1";
const STRETCHED: &str = "stretched";

#[derive(Debug)]
struct VaultState {
    /// The log, moved on past our own unsent items.
    log: VaultLog,
    keys: VaultKeys,
}

#[derive(Debug)]
struct Head {
    header: Header,
    summary: Summary,
}

#[derive(Debug)]
struct EntryState {
    vault: VaultId,
    heads: Vec<Head>,
    together: Combined,
}

/// What an entry's current versions come to. Nearly always there's one version,
/// and keeping it twice would cost the filling extension memory it hasn't got.
#[derive(Debug)]
enum Combined {
    /// The same as the first version.
    First,
    /// Several versions, put together.
    Several(Summary),
    /// Deleted forever.
    Gone,
}

impl EntryState {
    fn new(vault: VaultId, heads: Vec<Head>) -> Self {
        let summaries: Vec<&Summary> = heads.iter().map(|h| &h.summary).collect();
        let together = match merge_summaries(&summaries) {
            Merged::Here(s) if summaries.first() == Some(&&s) => Combined::First,
            Merged::Here(s) => Combined::Several(s),
            Merged::Gone => Combined::Gone,
        };
        Self {
            vault,
            heads,
            together,
        }
    }

    /// Nothing, once deleted forever.
    fn merged(&self) -> Option<&Summary> {
        match &self.together {
            Combined::First => self.heads.first().map(|h| &h.summary),
            Combined::Several(s) => Some(s),
            Combined::Gone => None,
        }
    }
}

/// A row for the list.
#[derive(Debug, Clone, Copy)]
pub struct Listed<'a> {
    /// The entry.
    pub id: EntryId,
    /// Its vault.
    pub vault: VaultId,
    /// What the list shows and searches.
    pub summary: &'a Summary,
}

fn by_title(rows: &mut [Listed<'_>]) {
    rows.sort_by_cached_key(|l| {
        (
            Blob::from(l.summary.text(field::TITLE).to_lowercase().into_bytes()),
            l.id,
        )
    });
}

/// An entry to import.
#[derive(Debug, Clone)]
pub struct Draft {
    /// Its ID, which must be the same each time the same thing is imported.
    pub id: EntryId,
    /// Its fields: number, when set, and value.
    pub fields: Vec<(u64, u64, Value)>,
    /// Earlier passwords and when they were set, oldest first.
    pub earlier: Vec<(u64, Value)>,
    /// When it last changed.
    pub changed: u64,
}

/// An entry's ID, the revisions this one replaces, and its new contents.
type Written = (EntryId, Vec<RevisionId>, Entry);

/// A change that can be undone.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Undo {
    /// The entry it changed.
    pub entry: EntryId,
    /// The revision that changed it.
    pub revision: RevisionId,
}

/// What [`Session::check`] found.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Report {
    /// Entries, including deleted ones.
    pub entries: usize,
    /// Revisions whose signatures and hashes were checked.
    pub revisions: usize,
    /// Statements about people, devices, members and keys.
    pub statements: usize,
    /// What's wrong, in plain words. Empty when all is well.
    pub problems: Vec<String>,
}

/// A vault file that is open but locked.
#[derive(Debug)]
pub struct Locked {
    db: Db,
    user: UserId,
    slot: PassphraseBox,
}

/// An unlocked vault. Dropping it wipes its keys and everything it opened.
#[derive(Debug)]
pub struct Session {
    db: Db,
    local: Option<Key32>,
    device: Option<(DeviceId, DeviceKeys)>,
    user: UserId,
    user_key: KemSecret,
    people: People,
    vaults: BTreeMap<VaultId, VaultState>,
    entries: BTreeMap<EntryId, EntryState>,
    unreadable: Vec<EntryId>,
    /// Vaults whose keys don't open. Their contents are out of reach.
    closed: Vec<VaultId>,
    /// Shared vaults that didn't sync last time, and why.
    stopped: BTreeMap<VaultId, String>,
    /// Shared vaults this person is no longer in, by the server's word.
    left: BTreeSet<VaultId>,
    /// When each vault was first seen here, counted in times that any came.
    arrived: BTreeMap<VaultId, u64>,
    /// Whether a fault may only mean that something new is on its way.
    patient: bool,
    /// Proof of who we are, for 15 minutes.
    token: Option<sync::Token>,
}

/// Everything a session keeps open.
struct State {
    people: People,
    vaults: BTreeMap<VaultId, VaultState>,
    entries: BTreeMap<EntryId, EntryState>,
    unreadable: Vec<EntryId>,
    /// How many of those are in vaults that are this person's alone.
    unreadable_own: usize,
    closed: Vec<VaultId>,
}

/// Whether this person made a vault and nobody else could ever write in it.
/// Something wrong there stops everything, as only the server can have done it.
fn is_alone(log: &VaultLog, user: UserId) -> bool {
    let recovery = Some(&vault_verify::Role::Recovery);
    log.creator == Some(user)
        && log
            .ever
            .iter()
            .all(|u| *u == user || log.members.get(u) == recovery)
}

/// Whether new entries may go into a vault unasked. A name is for sharing.
fn is_private(log: &VaultLog, user: UserId) -> bool {
    is_alone(log, user) && log.name.is_none()
}

/// Where a vault's log stands: with the changes not yet sent, or without them.
fn read_log(db: &impl Reads, id: VaultId, people: &People, unsent: bool) -> Result<VaultLog> {
    let mut log = VaultLog::empty(id);
    for row in db.statements(id)? {
        if unsent || row.number.is_some() {
            log.apply(&row.item, people, false)?;
            let restored = matches!(&row.item, Item::Statement { statement, .. }
                if vault_verify::VaultStatement::decode(statement)?.restored.is_some());
            if restored {
                // One not sent yet will come after all there is.
                log.restored_at = row.number.unwrap_or(u64::MAX);
            }
        }
    }
    (log.number, log.hash) = db.log_end(id)?;
    for bytes in db.last_headers(id, unsent)? {
        let h = Header::decode(&bytes)?;
        let same = db.hash_at(id, h.seen_number)? == Some(h.seen_hash);
        log.chains.insert(
            h.author,
            Chain {
                count: h.count,
                last: Header::hash(&bytes),
                seen: if same { h.seen_number } else { 0 },
            },
        );
    }
    Ok(log)
}

impl State {
    fn read(db: &impl Reads, user: UserId, user_key: &KemSecret) -> Result<Self> {
        let mut s = Self {
            people: load_people(db)?,
            vaults: BTreeMap::new(),
            entries: BTreeMap::new(),
            unreadable: Vec::new(),
            unreadable_own: 0,
            closed: Vec::new(),
        };
        // This person's own vaults first: an entry's ID counts where it's met
        // first, so that nobody can put an entry of theirs over one of ours.
        let mut logs = Vec::new();
        for id in db.vaults()? {
            let log = read_log(db, id, &s.people, true)?;
            logs.push((!is_alone(&log, user), id, log));
        }
        logs.sort_by_key(|(shared, id, _)| (*shared, *id));
        for (shared, id, log) in logs {
            match s.read_vault(db, id, log, user, user_key) {
                Err(Error::Damaged(_) | Error::Crypto(_) | Error::WrongKey | Error::NotFound)
                    if shared =>
                {
                    s.closed.push(id);
                }
                done => done?,
            }
            if !shared {
                s.unreadable_own = s.unreadable.len();
            }
        }
        Ok(s)
    }

    fn read_vault(
        &mut self,
        db: &impl Reads,
        id: VaultId,
        log: VaultLog,
        user: UserId,
        user_key: &KemSecret,
    ) -> Result<()> {
        let keys = keyring::open_vault_keys(&log, user, user_key)?;
        // Keys sealed to an earlier user key could be a removed device's work.
        let current = self.people.get(&user).map(|p| p.key_number);
        if log.keys.get(&user).map(|(_, k)| k.user_key_number) != current {
            return Err(Fault::KeyNumber.into());
        }
        let mut heads: BTreeMap<EntryId, Vec<Head>> = BTreeMap::new();
        db.each_head(id, |header, summary| {
            let header = Header::decode(header)?;
            let opened = keys
                .get(header.key_number)
                .ok_or(Error::Damaged(Fault::KeyNumber))
                .and_then(|key| seal::open_summary(&header, key, summary));
            match opened {
                Ok(summary) => heads
                    .entry(header.entry)
                    .or_default()
                    .push(Head { header, summary }),
                // One broken entry mustn't hide the others. `check` names it.
                Err(_) => self.unreadable.push(header.entry),
            }
            Ok(())
        })?;
        for (entry, heads) in heads {
            if !self.unreadable.contains(&entry) {
                self.entries
                    .entry(entry)
                    .or_insert_with(|| EntryState::new(id, heads));
            }
        }
        self.vaults.insert(id, VaultState { log, keys });
        Ok(())
    }
}

fn context(label: &[u8], user: UserId) -> Vec<u8> {
    [label, &user.0].concat()
}

fn load_people(db: &impl Reads) -> Result<People> {
    let mut lists: BTreeMap<UserId, Vec<Signed>> = BTreeMap::new();
    for (user, s, sig) in db.user_items()? {
        lists.entry(UserId(user)).or_default().push((s, sig));
    }
    let mut people = People::new();
    for (user, list) in lists {
        let log = UserLog::replay(list.iter().map(|(s, sig)| (&s[..], &sig[..])))?;
        if log.id != user {
            return Err(Fault::Forged.into());
        }
        people.insert(user, log);
    }
    Ok(people)
}

/// A recovery code as typed, turned into its bytes.
///
/// # Errors
/// [`Error::WrongKey`] if it isn't a recovery code.
pub fn read_recovery_code(text: &str) -> Result<vault_crypto::LockedBuf> {
    from_code(text, RECOVERY_LEN).map_err(|_| Error::WrongKey)
}

/// Write the parts of a new or replaced passphrase.
fn store_passphrase(
    tx: &Tx<'_>,
    user: UserId,
    user_key: &KemSecret,
    local: &Key32,
    passphrase: &[u8],
    cost: Cost,
) -> Result<PassphraseBox> {
    let salt = rng::array();
    let stretched = stretch(passphrase, &salt, cost)?;
    let slot = PassphraseBox {
        salt,
        cost,
        sealed: vault_crypto::seal(
            stretched.as_slice(),
            &context(LOCAL_KEY_LABEL, user),
            local.expose(),
        )?,
    };
    tx.set_meta("passphrase", &slot.to_value().encode())?;
    // Kept so that a later saved copy can open with the same passphrase.
    let aad = [SETTING_LABEL, STRETCHED.as_bytes()].concat();
    let kept = vault_crypto::seal(local.expose(), &aad, stretched.as_slice())?;
    tx.set_setting(STRETCHED, Some(&kept))?;
    let copy = PassphraseBox {
        sealed: seal_user_key(stretched.as_slice(), user, user_key)?,
        ..slot.clone()
    };
    tx.set_meta("copy", &copy.to_value().encode())?;
    Ok(slot)
}

/// The box that opens a saved copy holds the user key, so it follows a new one.
fn reseal_copy(tx: &Tx<'_>, local: &Key32, user: UserId, user_key: &KemSecret) -> Result<()> {
    let Some(v) = tx.meta("copy")? else {
        return Ok(());
    };
    let old = PassphraseBox::from_value(&Value::decode(&Blob::from(v))?)?;
    let aad = [SETTING_LABEL, STRETCHED.as_bytes()].concat();
    let kept = tx.setting(STRETCHED)?.ok_or(Error::NotAVault)?;
    let stretched = vault_crypto::open(local.expose(), &aad, &kept)?;
    let copy = PassphraseBox {
        sealed: seal_user_key(stretched.as_slice(), user, user_key)?,
        ..old
    };
    tx.set_meta("copy", &copy.to_value().encode())
}

fn put_setting(tx: &Tx<'_>, local: &Key32, key: &str, value: &[u8]) -> Result<()> {
    if value.is_empty() {
        return tx.set_setting(key, None);
    }
    let aad = [SETTING_LABEL, key.as_bytes()].concat();
    let sealed = vault_crypto::seal(local.expose(), &aad, value)?;
    tx.set_setting(key, Some(&sealed))
}

fn store_device(tx: &Tx<'_>, user: UserId, local: &Key32, device: &DeviceKeys) -> Result<()> {
    let seeds = device.to_seeds()?;
    let sealed = vault_crypto::seal(
        local.expose(),
        &context(DEVICE_LABEL, user),
        seeds.as_slice(),
    )?;
    tx.set_meta("user", &user.0)?;
    tx.set_meta("device", &sealed)
}

fn store_user_item(tx: &Tx<'_>, log: &UserLog, signed: &Signed) -> Result<()> {
    tx.add_user_item(&log.id.0, log.count, &signed.0, &signed.1)
}

impl Locked {
    /// Open a vault file.
    ///
    /// # Errors
    /// [`Error::NotFound`], [`Error::InUse`] or [`Error::NotAVault`].
    pub fn open(path: &Path) -> Result<Self> {
        Self::from_db(Db::open(path)?)
    }

    fn from_db(db: Db) -> Result<Self> {
        let user = db.meta("user")?.ok_or(Error::NotAVault)?;
        let slot = db.meta("passphrase")?.ok_or(Error::NotAVault)?;
        Ok(Self {
            user: UserId::try_from(&user[..])?,
            slot: PassphraseBox::from_value(&Value::decode(&slot.into())?)?,
            db,
        })
    }

    /// Unlock with this device's passphrase. If it's wrong, the locked vault
    /// comes back with the error.
    ///
    /// # Errors
    /// [`Error::WrongKey`], or anything wrong with the file.
    #[allow(clippy::result_large_err)]
    pub fn unlock(self, passphrase: &[u8]) -> core::result::Result<Session, (Self, Error)> {
        let local = || -> Result<Key32> {
            let stretched = stretch(passphrase, &self.slot.salt, self.slot.cost)?;
            let local = vault_crypto::open(
                stretched.as_slice(),
                &context(LOCAL_KEY_LABEL, self.user),
                &self.slot.sealed,
            )
            .map_err(|_| Error::WrongKey)?;
            Ok(Key32::from_slice(local.as_slice())?)
        };
        match local() {
            Ok(local) => self.load(local),
            Err(e) => Err((self, e)),
        }
    }

    /// The rest, once the local key is known.
    #[allow(clippy::result_large_err)]
    fn load(self, local: Key32) -> core::result::Result<Session, (Self, Error)> {
        let device = || -> Result<DeviceKeys> {
            let sealed = self.db.meta("device")?.ok_or(Error::NotAVault)?;
            let seeds =
                vault_crypto::open(local.expose(), &context(DEVICE_LABEL, self.user), &sealed)?;
            Ok(DeviceKeys::from_seeds(seeds.as_slice())?)
        };
        match device() {
            Ok(device) => {
                let Self { db, user, slot } = self;
                Session::load(db, user, Some(local), device)
                    .map_err(|(db, e)| (Self { db, user, slot }, e))
            }
            Err(e) => Err((self, e)),
        }
    }

    /// Get back in with the recovery code. This makes new keys for this
    /// device, adds them to the person's list, and sets a new passphrase.
    /// Settings sealed under the old one are lost; entries are not.
    ///
    /// # Errors
    /// [`Error::WrongKey`], or anything wrong with the file.
    #[allow(clippy::result_large_err)]
    pub fn recover(
        mut self,
        code: &[u8],
        passphrase: &[u8],
        device_name: &str,
        cost: Cost,
    ) -> core::result::Result<Session, (Self, Error)> {
        let user = self.user;
        let done = load_people(&self.db).and_then(|people| {
            let log = people.get(&user).ok_or(Error::NotAVault)?;
            let tx = self.db.begin()?;
            let keys = enlist(&tx, log, code, passphrase, device_name, cost)?;
            tx.commit()?;
            Ok(keys)
        });
        match done {
            Ok((local, device)) => {
                let Self { db, user, slot } = self;
                Session::load(db, user, Some(local), device)
                    .map_err(|(db, e)| (Self { db, user, slot }, e))
            }
            Err(e) => Err((self, e)),
        }
    }
}

const KEPT_LABEL: &str = "vault/kept/v1";
/// Settings that outlive a forgotten passphrase.
const KEPT: [&str; 4] = [shared::SEEN, shared::LEFT, shared::ARRIVED, together::ALONE];

/// Where one of them is, and what it's sealed with.
fn kept_place(name: &str) -> (String, Vec<u8>) {
    (
        format!("kept-{name}"),
        [KEPT_LABEL, name].concat().into_bytes(),
    )
}

fn kept_key(user: UserId, user_key: &KemSecret) -> Result<vault_crypto::LockedBuf> {
    let seed = user_key.expose_seed();
    Ok(vault_crypto::derive(seed, KEPT_LABEL, &[&user.0], 32)?)
}

/// Whether this recovery code has signed whom it's for.
fn vouches(log: &UserLog, code: DeviceId) -> bool {
    log.devices.get(&code).is_some_and(|d| d.vouched.is_some())
}

/// Use a recovery code to add a new device to a person.
fn enlist(
    tx: &Tx<'_>,
    log: &UserLog,
    code: &[u8],
    passphrase: &[u8],
    device_name: &str,
    cost: Cost,
) -> Result<(Key32, DeviceKeys)> {
    let recovery = DeviceKeys::from_recovery_code(code)?;
    let user_key = keyring::open_user_key(log, &recovery)?;
    // Its public half is in the file for all to see, so anyone could make a
    // vault that it opens. Only the code itself can say whose it is.
    if !vouches(log, keyring::device_id(&recovery)?) {
        return Err(Error::Unvouched);
    }
    let device = DeviceKeys::generate()?;
    let described = keyring::describe(&device, DeviceType::App, device_name, &user_key)?;
    let (signed, log) = keyring::add_device(log, &recovery, &user_key, described)?;
    let local = Key32::generate()?;
    tx.clear_settings()?;
    tx.set_meta(pin::SLOT, &[])?;
    tx.set_meta(held::SLOT, &[])?;
    store_user_item(tx, &log, &signed)?;
    store_device(tx, log.id, &local, &device)?;
    store_passphrase(tx, log.id, &user_key, &local, passphrase, cost)?;
    Ok((local, device))
}

/// Fill an empty database from a saved copy, checking everything in it.
fn fill(tx: &Tx<'_>, copy: &Copy, log: &UserLog) -> Result<()> {
    let mut people = People::from([(log.id, log.clone())]);
    tx.set_meta("user", &log.id.0)?;
    let others = copy.others.iter().map(|list| {
        let log = UserLog::replay(list.iter().map(|(s, sig)| (&s[..], &sig[..])))?;
        Ok((log, list))
    });
    let own = core::iter::once(Ok((log.clone(), &copy.statements)));
    for one in own.chain(others) {
        let (log, list): (UserLog, &Vec<Signed>) = one.map_err(|f: Fault| Error::from(f))?;
        for (n, (s, sig)) in (1u64..).zip(list) {
            tx.add_user_item(&log.id.0, n, s, sig)?;
        }
        people.insert(log.id, log);
    }
    for v in &copy.vaults {
        let mut state = VaultLog::empty(v.id);
        for item in &v.log {
            state.apply(item, &people, true)?;
            tx.add_item(v.id, item, Some((state.number, state.hash)))?;
        }
        for item in &v.unsent {
            state.apply(item, &people, false)?;
            tx.add_item(v.id, item, None)?;
        }
    }
    Ok(())
}

impl Session {
    /// Start a new vault file, for someone with no other devices.
    ///
    /// # Errors
    /// [`Error::Exists`], or if the file can't be written.
    pub fn create(path: &Path, passphrase: &[u8], device_name: &str, cost: Cost) -> Result<Self> {
        let device = DeviceKeys::generate()?;
        let (signed, log, user_key) = keyring::create_user(&device, DeviceType::App, device_name)?;
        let (first, vault, _) = keyring::create_vault(&log, &device, None)?;
        let local = Key32::generate()?;
        let db = Db::create(path, |tx| {
            store_user_item(tx, &log, &signed)?;
            store_device(tx, log.id, &local, &device)?;
            store_passphrase(tx, log.id, &user_key, &local, passphrase, cost)?;
            tx.add_item(vault, &first, None).map(drop)
        })?;
        Self::load(db, log.id, Some(local), device).map_err(|(_, e)| e)
    }

    /// Start a file on a device that was just added to a person. It has no
    /// vaults until it syncs.
    pub(crate) fn create_paired(
        path: &Path,
        log: &UserLog,
        statements: &[Signed],
        device: &DeviceKeys,
        passphrase: &[u8],
        cost: Cost,
        heads: &[u8],
    ) -> Result<Self> {
        let user_key = keyring::open_user_key(log, device)?;
        let local = Key32::generate()?;
        let device = DeviceKeys::from_seeds(device.to_seeds()?.as_slice())?;
        let db = Db::create(path, |tx| {
            for (n, (s, sig)) in (1u64..).zip(statements) {
                tx.add_user_item(&log.id.0, n, s, sig)?;
            }
            store_device(tx, log.id, &local, &device)?;
            store_passphrase(tx, log.id, &user_key, &local, passphrase, cost)?;
            let aad = [SETTING_LABEL, sync::HEADS.as_bytes()].concat();
            let heads = vault_crypto::seal(local.expose(), &aad, heads)?;
            tx.set_setting(sync::HEADS, Some(&heads))
        })?;
        Self::load(db, log.id, Some(local), device).map_err(|(_, e)| e)
    }

    /// Read a saved copy without changing anything on disk.
    ///
    /// # Errors
    /// [`Error::WrongKey`], [`Error::NotAVault`] or [`Error::Damaged`].
    pub fn open_copy(file: &[u8], key: &CopyKey<'_>) -> Result<Self> {
        let (copy, log, user_key) = Copy::open(file, key)?;
        let db = Db::in_memory(|tx| fill(tx, &copy, &log))?;
        Self::with_user_key(db, log.id, None, None, user_key).map_err(|(_, e)| e)
    }

    /// Turn a saved copy back into a vault file on this device, with the
    /// recovery code.
    ///
    /// # Errors
    /// [`Error::Exists`], [`Error::WrongKey`] or [`Error::Damaged`].
    pub fn restore_copy(
        path: &Path,
        file: &[u8],
        code: &[u8],
        passphrase: &[u8],
        device_name: &str,
        cost: Cost,
    ) -> Result<Self> {
        let (copy, log, _) = Copy::open(file, &CopyKey::Recovery(code))?;
        let mut keys = None;
        let db = Db::create(path, |tx| {
            fill(tx, &copy, &log)?;
            keys = Some(enlist(tx, &log, code, passphrase, device_name, cost)?);
            Ok(())
        })?;
        let (local, device) = keys.ok_or(Error::NotFound)?;
        Self::load(db, log.id, Some(local), device).map_err(|(_, e)| e)
    }

    #[allow(clippy::result_large_err)]
    pub(crate) fn load(
        db: Db,
        user: UserId,
        local: Option<Key32>,
        device: DeviceKeys,
    ) -> core::result::Result<Self, (Db, Error)> {
        let keys = || -> Result<(DeviceId, KemSecret)> {
            let people = load_people(&db)?;
            let log = people.get(&user).ok_or(Error::NotAVault)?;
            Ok((
                keyring::device_id(&device)?,
                keyring::open_user_key(log, &device)?,
            ))
        };
        match keys() {
            Ok((id, user_key)) => {
                Self::with_user_key(db, user, local, Some((id, device)), user_key)
            }
            Err(e) => Err((db, e)),
        }
    }

    #[allow(clippy::result_large_err)]
    fn with_user_key(
        db: Db,
        user: UserId,
        local: Option<Key32>,
        device: Option<(DeviceId, DeviceKeys)>,
        user_key: KemSecret,
    ) -> core::result::Result<Self, (Db, Error)> {
        let mut s = Self {
            db,
            local,
            device,
            user,
            user_key,
            people: People::new(),
            vaults: BTreeMap::new(),
            entries: BTreeMap::new(),
            unreadable: Vec::new(),
            closed: Vec::new(),
            stopped: BTreeMap::new(),
            left: BTreeSet::new(),
            arrived: BTreeMap::new(),
            patient: false,
            token: None,
        };
        s.left = s.read_left();
        s.arrived = s.read_arrived();
        match s.reload() {
            Ok(()) => Ok(s),
            Err(e) => Err((s.db, e)),
        }
    }

    /// Read everything from the file again.
    fn reload(&mut self) -> Result<()> {
        let state = State::read(&self.db, self.user, &self.user_key)?;
        self.set_state(state);
        self.note_arrivals()
    }

    fn set_state(&mut self, state: State) {
        self.people = state.people;
        self.vaults = state.vaults;
        self.entries = state.entries;
        self.unreadable = state.unreadable;
        self.closed = state.closed;
    }

    /// Lock: wipe every key and everything opened, and keep the file.
    ///
    /// # Errors
    /// [`Error::ReadOnly`] for a saved copy, which has no passphrase of its own.
    pub fn lock(self) -> Result<Locked> {
        if self.local.is_none() {
            return Err(Error::ReadOnly);
        }
        let Self { db, .. } = self;
        Locked::from_db(db)
    }

    // ---- Reading -------------------------------------------------------

    /// Every entry that isn't deleted, sorted by title.
    #[must_use]
    pub fn list(&self) -> Vec<Listed<'_>> {
        self.listed(false)
    }

    /// What's in Recently deleted.
    #[must_use]
    pub fn deleted(&self) -> Vec<Listed<'_>> {
        self.listed(true)
    }

    fn listed(&self, deleted: bool) -> Vec<Listed<'_>> {
        let mut out: Vec<Listed<'_>> = self
            .entries
            .iter()
            .filter_map(|(id, e)| {
                let summary = e.merged()?;
                // A list of servers isn't for this list.
                if summary.kind() == Kind::Server {
                    return None;
                }
                (summary.is_deleted() == deleted).then_some(Listed {
                    id: *id,
                    vault: e.vault,
                    summary,
                })
            })
            .collect();
        by_title(&mut out);
        out
    }

    /// Entries whose contents couldn't be opened.
    #[must_use]
    pub fn unreadable(&self) -> &[EntryId] {
        &self.unreadable
    }

    /// An entry's summary, deleted or not.
    ///
    /// # Errors
    /// [`Error::NotFound`].
    pub fn summary(&self, id: EntryId) -> Result<&Summary> {
        self.entries
            .get(&id)
            .and_then(EntryState::merged)
            .ok_or(Error::NotFound)
    }

    /// Open a whole entry, secrets included, in locked memory. Drop it soon.
    ///
    /// # Errors
    /// [`Error::NotFound`], or [`Error::Damaged`].
    pub fn entry(&self, id: EntryId) -> Result<Entry> {
        let state = self.entries.get(&id).ok_or(Error::NotFound)?;
        let revisions: Vec<RevisionId> = state.heads.iter().map(|h| h.header.revision).collect();
        match self.open_merged(state.vault, &revisions)? {
            Merged::Here(e) => Ok(e),
            Merged::Gone => Err(Error::NotFound),
        }
    }

    fn open_merged(&self, vault: VaultId, revisions: &[RevisionId]) -> Result<Merged<Entry>> {
        let opened = revisions
            .iter()
            .map(|r| self.open_revision(vault, *r))
            .collect::<Result<Vec<_>>>()?;
        Ok(merge(&opened.iter().collect::<Vec<_>>()))
    }

    fn open_revision(&self, vault: VaultId, id: RevisionId) -> Result<Entry> {
        let (header, parts) = self.db.revision(id)?;
        let (summary, secrets) = parts.ok_or(Error::NotFound)?;
        let h = Header::decode(&header)?;
        let state = self.vaults.get(&vault).ok_or(Error::NotFound)?;
        open_parts(&h, state, &summary, &secrets)
    }

    /// Whether devices set a password, card number or one-time code apart, so
    /// the user must say which one works.
    ///
    /// # Errors
    /// As [`Session::entry`].
    pub fn needs_choice(&self, id: EntryId) -> Result<bool> {
        let apart = self
            .summary(id)?
            .fields
            .get(&field::CHANGED)
            .is_some_and(|r| r.len() > 1);
        if !apart && self.entries.get(&id).is_some_and(|e| e.heads.len() == 1) {
            // One author wrote this version. Its password may still be undecided.
            let marks = self.summary(id)?.fields.get(&field::PASSWORD_CHANGED);
            if marks.is_none_or(|r| r.len() == 1) {
                return Ok(false);
            }
        }
        let e = self.entry(id)?;
        Ok(e.secrets
            .fields
            .keys()
            .any(|f| !e.secrets.choices(*f).is_empty()))
    }

    // ---- Changing ------------------------------------------------------

    /// The vault new entries go into: one that is this person's alone.
    ///
    /// # Errors
    /// [`Error::NotFound`] if there is none.
    pub fn default_vault(&self) -> Result<VaultId> {
        self.vaults
            .iter()
            .find(|(_, v)| is_private(&v.log, self.user))
            .map(|(id, _)| *id)
            .ok_or(Error::NotFound)
    }

    fn change(&self) -> Result<Change> {
        let (device, _) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        Ok(Change {
            device: *device,
            time: now(),
        })
    }

    /// Add an entry. `fill` sets its fields.
    ///
    /// # Errors
    /// [`Error::ReadOnly`], [`Error::TooLarge`], or if it can't be written.
    pub fn add(&mut self, vault: VaultId, fill: impl FnOnce(&mut Editor)) -> Result<Undo> {
        let mut editor = Entry::default().change(self.change()?, &[])?;
        fill(&mut editor);
        let entry = editor.save()?.ok_or(Error::NotFound)?;
        self.write(vault, EntryId(rng::array()), Vec::new(), &entry)
    }

    /// Add many entries at once: all of them or none. Entries whose IDs this
    /// vault has ever held are left alone, so importing twice adds nothing.
    /// Returns the ones added.
    ///
    /// # Errors
    /// As [`Session::add`].
    pub fn import(&mut self, vault: VaultId, drafts: Vec<Draft>) -> Result<Vec<EntryId>> {
        let mut changes: Vec<Written> = Vec::new();
        let mut ids = BTreeSet::new();
        for d in drafts {
            if self.entries.contains_key(&d.id)
                || self.unreadable.contains(&d.id)
                || !ids.insert(d.id)
            {
                continue;
            }
            let mut editor = imported(self.change()?, d.earlier)?;
            for (f, time, value) in d.fields {
                editor.at(time);
                editor.set(f, value);
            }
            editor.at(d.changed);
            if let Some(entry) = editor.save()? {
                changes.push((d.id, Vec::new(), entry));
            }
        }
        let added = self.write_all(vault, changes)?;
        Ok(added.into_iter().map(|u| u.entry).collect())
    }

    /// Whether an entry with this ID is here, or ever was.
    #[must_use]
    pub fn has_held(&self, id: EntryId) -> bool {
        self.entries.contains_key(&id) || self.unreadable.contains(&id)
    }

    /// The ID for something that's brought in, from what tells it apart. The
    /// same thing gets the same ID on every device of this person.
    ///
    /// # Errors
    /// [`Error::NotFound`] if the vault's keys aren't here.
    pub fn import_id(&self, vault: VaultId, from: &[u8]) -> Result<EntryId> {
        // The first key stays known when later ones follow.
        let state = self.vaults.get(&vault).ok_or(Error::NotFound)?;
        let key = state.keys.get(1).ok_or(Error::NotFound)?;
        let id = vault_crypto::derive(key, "vault/import-id/v1", &[&vault.0, from], 16)?;
        Ok(EntryId(
            id.as_slice()
                .first_chunk()
                .copied()
                .ok_or(Error::NotFound)?,
        ))
    }

    /// Change an entry. Nothing is written if nothing changed.
    ///
    /// # Errors
    /// As [`Session::add`], or [`Error::NotFound`].
    pub fn edit(&mut self, id: EntryId, change: impl FnOnce(&mut Editor)) -> Result<Option<Undo>> {
        let mut editor = self.editor(id)?;
        change(&mut editor);
        match editor.save()? {
            Some(e) => self.replace(id, &e).map(Some),
            None => Ok(None),
        }
    }

    /// The next code of an entry whose codes count. The count is stored before
    /// the code is given, so none is given twice.
    ///
    /// # Errors
    /// As [`Session::edit`], or [`Error::NotFound`] if it has no such code.
    pub fn next_code(&mut self, id: EntryId) -> Result<zeroize::Zeroizing<String>> {
        let r = onetime::recipe(&self.entry(id)?.secrets).ok_or(Error::NotFound)?;
        let Moves::Count(n) = r.moves else {
            return Err(Error::NotFound);
        };
        let next = onetime::used(&r.secret, n.saturating_add(1));
        self.edit(id, |e| e.set(field::CODE_COUNT, next))?;
        Ok(r.code_at(n))
    }

    /// Move an entry to Recently deleted.
    ///
    /// # Errors
    /// As [`Session::edit`].
    pub fn delete(&mut self, id: EntryId) -> Result<Undo> {
        let e = self.editor(id)?.delete()?;
        self.replace(id, &e)
    }

    /// Bring an entry back from Recently deleted.
    ///
    /// # Errors
    /// As [`Session::edit`].
    pub fn restore(&mut self, id: EntryId) -> Result<Undo> {
        let e = self.editor(id)?.restore()?;
        self.replace(id, &e)
    }

    /// Delete an entry forever. This can't be undone.
    ///
    /// # Errors
    /// As [`Session::edit`].
    pub fn purge(&mut self, id: EntryId) -> Result<()> {
        // The contents stay closed: they go anyway, and in a shared vault they
        // may be noise that someone sent.
        let state = self.entries.get(&id).ok_or(Error::NotFound)?;
        let summaries: Vec<&Summary> = state.heads.iter().map(|h| &h.summary).collect();
        let entry = Entry {
            summary: state.merged().cloned().ok_or(Error::NotFound)?,
            secrets: vault_model::Secrets::default(),
        };
        let e = entry.change(self.change()?, &summaries)?.purge();
        self.replace(id, &e).map(drop)
    }

    /// Undo a change. Later changes to other fields stay.
    ///
    /// # Errors
    /// As [`Session::edit`].
    pub fn undo(&mut self, undo: &Undo) -> Result<Undo> {
        let vault = self.entries.get(&undo.entry).ok_or(Error::NotFound)?.vault;
        let (header, _) = self.db.revision(undo.revision)?;
        let header = Header::decode(&header)?;
        if header.parents.is_empty() {
            return self.delete(undo.entry);
        }
        let Merged::Here(before) = self.open_merged(vault, &header.parents)? else {
            return Err(Error::NotFound);
        };
        let made = self.open_revision(vault, undo.revision)?;
        let dot = Dot {
            number: *made
                .summary
                .seen
                .0
                .get(&header.author)
                .ok_or(Fault::Malformed)?,
            device: header.author,
        };
        let mut editor = self.editor(undo.entry)?;
        let current = editor.entry().clone();
        let fields = |e: &Entry| {
            let mut all = e.summary.fields.clone();
            all.extend(e.secrets.fields.clone());
            all
        };
        let old = fields(&before);
        for (f, sets) in fields(&current) {
            if field::own(f) || sets.first().is_none_or(|s| s.dot != dot) {
                continue;
            }
            let was = old.get(&f).and_then(|r| r.first());
            editor.at(was.map_or_else(now, |s| s.time));
            editor.set(f, was.map_or(Value::Null, |s| s.value.clone()));
        }
        let e = if before.summary.is_deleted() {
            editor.at(before.summary.time(field::DELETED).unwrap_or_else(now));
            editor.delete()?
        } else {
            editor.at(before.summary.time(field::CHANGED).unwrap_or_else(now));
            editor.restore()?
        };
        self.replace(undo.entry, &e)
    }

    fn editor(&self, id: EntryId) -> Result<Editor> {
        let state = self.entries.get(&id).ok_or(Error::NotFound)?;
        let summaries: Vec<&Summary> = state.heads.iter().map(|h| &h.summary).collect();
        Ok(self.entry(id)?.change(self.change()?, &summaries)?)
    }

    fn replace(&mut self, id: EntryId, entry: &Entry) -> Result<Undo> {
        let state = self.entries.get(&id).ok_or(Error::NotFound)?;
        let mut parents: Vec<RevisionId> = state.heads.iter().map(|h| h.header.revision).collect();
        parents.sort_unstable();
        self.write(state.vault, id, parents, entry)
    }

    fn write(
        &mut self,
        vault: VaultId,
        id: EntryId,
        parents: Vec<RevisionId>,
        entry: &Entry,
    ) -> Result<Undo> {
        self.write_all(vault, vec![(id, parents, entry.clone())])?
            .pop()
            .ok_or(Error::NotFound)
    }

    /// Seal, sign and store changes, all together or not at all.
    fn write_all(&mut self, vault: VaultId, changes: Vec<Written>) -> Result<Vec<Undo>> {
        let (device, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let state = self.vaults.get(&vault).ok_or(Error::NotFound)?;
        if self.left.contains(&vault) {
            return Err(Error::ReadOnly);
        }
        let key = state
            .keys
            .get(state.log.key_number)
            .ok_or(Error::Damaged(Fault::KeyNumber))?;
        let mut log = state.log.clone();
        let mut done = Vec::new();
        let tx = self.db.begin()?;
        for (id, parents, entry) in changes {
            let chain = log.chains.get(device).copied().unwrap_or_default();
            let header = Header {
                vault,
                entry: id,
                revision: RevisionId(rng::array()),
                parents,
                key_number: log.key_number,
                author: *device,
                count: chain.count.saturating_add(1),
                previous: chain.last,
                seen_number: log.number,
                seen_hash: log.hash,
                summary: (vault_verify::NO_HASH, 0),
                secrets: (vault_verify::NO_HASH, 0),
            };
            let item = seal::seal_revision(header, &entry, key, &keys.sign)?;
            // Check our own work exactly as another device would.
            log.apply(&item, &self.people, false)?;
            let Item::Revision { header, .. } = &item else {
                return Err(Fault::Malformed.into());
            };
            let header = Header::decode(header)?;
            tx.add_item(vault, &item, None)?;
            if entry.summary.purged.is_some() {
                tx.drop_contents(Some((vault, id)), u64::from(u32::MAX))?;
            }
            done.push((header, entry.summary));
        }
        tx.commit()?;
        if let Some(state) = self.vaults.get_mut(&vault) {
            state.log = log;
        }
        Ok(done
            .into_iter()
            .map(|(header, summary)| {
                let undo = Undo {
                    entry: header.entry,
                    revision: header.revision,
                };
                let head = Head { header, summary };
                self.entries
                    .insert(undo.entry, EntryState::new(vault, vec![head]));
                undo
            })
            .collect())
    }

    /// Delete forever what has been in Recently deleted for 30 days, and drop
    /// what revisions held that were replaced 90 days ago. What can't be deleted
    /// waits for another time, such as an entry in a vault that's only read.
    ///
    /// # Errors
    /// As [`Session::edit`].
    pub fn tidy(&mut self) -> Result<usize> {
        let old: Vec<EntryId> = self
            .deleted()
            .iter()
            .filter(|l| {
                !self.left.contains(&l.vault)
                    && l.summary
                        .time(field::DELETED)
                        .is_some_and(|t| t.saturating_add(KEEP_DELETED) < now())
            })
            .map(|l| l.id)
            .collect();
        let gone = old.iter().filter(|id| self.purge(**id).is_ok()).count();
        let tx = self.db.begin()?;
        tx.drop_contents(None, now().saturating_sub(KEEP_REPLACED))?;
        tx.commit()?;
        Ok(gone)
    }

    // ---- This device ---------------------------------------------------

    /// Replace this device's passphrase.
    ///
    /// # Errors
    /// [`Error::ReadOnly`], or if it can't be written.
    pub fn set_passphrase(&mut self, passphrase: &[u8], cost: Cost) -> Result<()> {
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let tx = self.db.begin()?;
        store_passphrase(&tx, self.user, &self.user_key, local, passphrase, cost)?;
        tx.commit()
    }

    /// Whether a passphrase is this device's, for asking again.
    ///
    /// # Errors
    /// [`Error::ReadOnly`].
    pub fn is_passphrase(&self, passphrase: &[u8]) -> Result<bool> {
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let slot = self.db.meta("passphrase")?.ok_or(Error::NotAVault)?;
        let slot = PassphraseBox::from_value(&Value::decode(&slot.into())?)?;
        let stretched = stretch(passphrase, &slot.salt, slot.cost)?;
        let opened = vault_crypto::open(
            stretched.as_slice(),
            &context(LOCAL_KEY_LABEL, self.user),
            &slot.sealed,
        );
        Ok(opened.is_ok_and(|k| vault_crypto::ct_eq(k.as_slice(), local.expose())))
    }

    /// A sealed setting.
    ///
    /// # Errors
    /// [`Error::ReadOnly`] or [`Error::Damaged`].
    pub fn setting(&self, key: &str) -> Result<Option<vault_crypto::LockedBuf>> {
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let aad = [SETTING_LABEL, key.as_bytes()].concat();
        match self.db.setting(key)? {
            Some(v) => Ok(Some(vault_crypto::open(local.expose(), &aad, &v)?)),
            None => Ok(None),
        }
    }

    /// Store a setting, sealed, or remove it with nothing. The key's name isn't
    /// sealed, so it must say nothing about the user.
    ///
    /// # Errors
    /// [`Error::ReadOnly`], or if it can't be written.
    pub fn set_setting(&mut self, key: &str, value: &[u8]) -> Result<()> {
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let tx = self.db.begin()?;
        put_setting(&tx, local, key, value)?;
        tx.commit()
    }

    /// A setting that outlives a forgotten passphrase: it's sealed under a key
    /// made from the user key, like the list of servers.
    pub(crate) fn kept(&self, name: &str) -> Result<Option<vault_crypto::LockedBuf>> {
        let (at, aad) = kept_place(name);
        match self.db.meta(&at)? {
            Some(v) if v.is_empty() => Ok(None),
            Some(v) => {
                let key = kept_key(self.user, &self.user_key)?;
                Ok(Some(vault_crypto::open(key.as_slice(), &aad, &v)?))
            }
            // Where it was before December 27, 2026.
            None => self.setting(name),
        }
    }

    pub(crate) fn set_kept(&mut self, name: &str, value: &[u8]) -> Result<()> {
        if self.local.is_none() {
            return Err(Error::ReadOnly);
        }
        let (at, aad) = kept_place(name);
        let sealed = if value.is_empty() {
            Vec::new()
        } else {
            let key = kept_key(self.user, &self.user_key)?;
            vault_crypto::seal(key.as_slice(), &aad, value)?
        };
        let tx = self.db.begin()?;
        tx.set_meta(&at, &sealed)?;
        tx.set_setting(name, None)?;
        tx.commit()
    }

    fn person(&self) -> Result<&UserLog> {
        self.people.get(&self.user).ok_or(Error::NotFound)
    }

    /// This person's devices and recovery codes: `(device, name)`.
    ///
    /// # Errors
    /// [`Error::Damaged`].
    pub fn devices(&self) -> Result<Vec<(&Device, String)>> {
        Ok(self
            .person()?
            .devices
            .values()
            .map(|d| {
                let name = keyring::device_name(d, &self.user_key).unwrap_or_default();
                (d, name)
            })
            .collect())
    }

    /// Devices and recovery codes that a device let in, or those did in turn.
    /// Whoever removes a stolen one should look at these too.
    #[must_use]
    pub fn let_in_by(&self, id: DeviceId) -> Vec<DeviceId> {
        let Ok(p) = self.person() else {
            return Vec::new();
        };
        let from = |mut d: DeviceId| {
            // Each was let in by an earlier one, but the first by itself.
            for _ in 0..p.let_in.len() {
                match p.let_in.get(&d) {
                    Some(by) if *by == id && d != id => return true,
                    Some(by) if *by != d => d = *by,
                    _ => return false,
                }
            }
            false
        };
        p.devices.keys().copied().filter(|d| from(*d)).collect()
    }

    /// Which of them this device is. A saved copy is none of them.
    #[must_use]
    pub fn device_id(&self) -> Option<DeviceId> {
        self.device.as_ref().map(|(id, _)| *id)
    }

    /// Whether there is a recovery code that can bring everything back. One
    /// that was added again by [`Session::reconnect`] can't.
    #[must_use]
    pub fn has_recovery_code(&self) -> bool {
        self.person()
            .is_ok_and(|p| p.devices.values().any(|d| d.vouched.is_some()))
    }

    /// Make a recovery code to print. It isn't stored anywhere.
    ///
    /// # Errors
    /// [`Error::ReadOnly`], if it can't be written, or [`Error::NoServer`] if
    /// this vault has a server and it can't be told.
    pub fn add_recovery_code(
        &mut self,
        mut server: Option<&mut dyn sync::Wire>,
    ) -> Result<zeroize::Zeroizing<String>> {
        let token = self.ready_for_devices(&mut server)?;
        let (_, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let mut code = vault_crypto::locked(RECOVERY_LEN)?;
        rng::fill(code.as_mut_slice());
        let recovery = DeviceKeys::from_recovery_code(code.as_slice())?;
        let text = zeroize::Zeroizing::new(to_code(code.as_slice()));
        // The start of it tells two codes on paper apart. The name is
        // encrypted, and the other 140 bits are as good as 160.
        let name = format!("Recovery code {}…", text.get(..4).unwrap_or_default());
        let mut device = keyring::describe(&recovery, DeviceType::Recovery, &name, &self.user_key)?;
        keyring::vouch(&mut device, &recovery, self.person()?)?;
        let (signed, log) = keyring::add_device(self.person()?, keys, &self.user_key, device)?;
        if let Some((wire, token)) = server.zip(token) {
            self.post_devices(wire, &token, &signed, &[])?;
        }
        let tx = self.db.begin()?;
        store_user_item(&tx, &log, &signed)?;
        tx.commit()?;
        self.people.insert(self.user, log);
        Ok(text)
    }

    /// Remove devices or recovery codes. This person's vaults get new keys, so
    /// nothing written afterwards can be opened with the removed ones.
    ///
    /// # Errors
    /// As [`Session::add_recovery_code`].
    pub fn remove_devices(
        &mut self,
        ids: &[DeviceId],
        mut server: Option<&mut dyn sync::Wire>,
    ) -> Result<()> {
        let known: Vec<DeviceId> = self.person()?.devices.keys().copied().collect();
        let token = self.ready_for_devices(&mut server)?;
        if self.person()?.devices.keys().any(|d| !known.contains(d)) {
            return Err(Error::NewDevices);
        }
        let wire: Option<&mut dyn sync::Wire> = match &mut server {
            Some(w) => Some(&mut **w),
            None => None,
        };
        let done = self.try_remove(ids, wire.zip(token));
        if done.is_err() {
            // Forget the keys it made.
            self.reload()?;
        }
        done?;
        match (server, token) {
            (Some(wire), Some(_)) => self.sync(wire).map(drop),
            _ => Ok(()),
        }
    }

    fn try_remove(
        &mut self,
        ids: &[DeviceId],
        server: Option<(&mut dyn sync::Wire, [u8; 32])>,
    ) -> Result<()> {
        let (own, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        if ids.contains(own) {
            return Err(Error::ReadOnly);
        }
        let (signed, log, user_key) =
            keyring::remove_devices(self.person()?, keys, &self.user_key, ids)?;
        let mut people = self.people.clone();
        people.insert(self.user, log.clone());
        let mut statements = Vec::new();
        for (id, state) in &mut self.vaults {
            if !self.left.contains(id) && !self.stopped.contains_key(id) {
                let new = keyring::Edit::NewKey;
                let item = keyring::change_vault(&state.log, &mut state.keys, &people, keys, new)?;
                state.log.apply(&item, &people, false)?;
                statements.push((*id, item));
            }
        }
        if let Some((wire, token)) = server {
            self.post_devices(wire, &token, &signed, &statements)?;
        }
        let tx = self.db.begin()?;
        store_user_item(&tx, &log, &signed)?;
        for (vault, item) in &statements {
            tx.add_item(*vault, item, None)?;
        }
        together::follow_user_key(&tx, local, self.user, &self.user_key, &user_key)?;
        tx.commit()?;
        self.people = people;
        self.user_key = user_key;
        Ok(())
    }

    // ---- Copies and checks ----------------------------------------------

    /// One encrypted file with everything in it.
    ///
    /// # Errors
    /// If the vault can't be read.
    pub fn saved_copy(&self) -> Result<Vec<u8>> {
        let current: BTreeSet<RevisionId> = self
            .entries
            .values()
            .flat_map(|e| e.heads.iter().map(|h| h.header.revision))
            .collect();
        let mut vaults = Vec::new();
        for id in &self.db.vaults()? {
            let mut v = CopyVault {
                id: *id,
                log: Vec::new(),
                unsent: Vec::new(),
            };
            for row in self.db.all(*id)? {
                let mut item = row.item;
                if let Item::Revision { header, parts, .. } = &mut item
                    && !current.contains(&Header::decode(header)?.revision)
                    && !self.unreadable.contains(&Header::decode(header)?.entry)
                {
                    *parts = None;
                }
                match row.number {
                    Some(_) => v.log.push(item),
                    None => v.unsent.push(item),
                }
            }
            vaults.push(v);
        }
        let mut lists: BTreeMap<[u8; 32], Vec<Signed>> = BTreeMap::new();
        for (u, s, sig) in self.db.user_items()? {
            lists.entry(u).or_default().push((s, sig));
        }
        let statements = lists.remove(&self.user.0).unwrap_or_default();
        let passphrase = match self.db.meta("copy")? {
            Some(v) => Some(PassphraseBox::from_value(&Value::decode(&Blob::from(v))?)?),
            None => None,
        };
        Copy {
            statements,
            vaults,
            passphrase,
            time: now(),
            others: lists.into_values().collect(),
        }
        .encode(&self.user_key)
    }

    /// Check every signature, hash and chain, and open everything.
    ///
    /// # Errors
    /// Only if the file can't be read; what's wrong with it is in the report.
    pub fn check(&self) -> Result<Report> {
        let mut r = Report::default();
        if !self.db.is_sound()? {
            r.problems.push("The file itself is damaged.".into());
        }
        r.statements = self.db.user_items()?.len();
        if let Err(e) = load_people(&self.db) {
            r.problems.push(format!("The list of devices: {e}."));
        }
        for (id, state) in &self.vaults {
            let mut log = VaultLog::empty(*id);
            let mut seen: BTreeSet<EntryId> = BTreeSet::new();
            let mut heads: BTreeSet<RevisionId> = BTreeSet::new();
            for row in self.db.all(*id)? {
                let place = row
                    .number
                    .map_or_else(|| "a change not yet sent".into(), |n| format!("change {n}"));
                if let Err(e) = log.apply(&row.item, &self.people, row.number.is_some()) {
                    r.problems.push(format!("Vault {id}, {place}: {e}."));
                    break;
                }
                let Item::Revision { header, parts, .. } = &row.item else {
                    r.statements = r.statements.saturating_add(1);
                    continue;
                };
                r.revisions = r.revisions.saturating_add(1);
                let h = Header::decode(header)?;
                seen.insert(h.entry);
                if h.parents
                    .iter()
                    .any(|p| !heads.contains(p) && self.db.revision(*p).is_err())
                {
                    r.problems
                        .push(format!("Entry {}: an earlier version is missing.", h.entry));
                }
                h.parents.iter().for_each(|p| {
                    heads.remove(p);
                });
                heads.insert(h.revision);
                let opened = parts.as_ref().map(|(a, b)| open_parts(&h, state, a, b));
                if let Some(Err(e)) = opened {
                    r.problems.push(format!("Entry {}: {e}.", h.entry));
                }
            }
            r.entries = r.entries.saturating_add(seen.len());
            if (log.number, log.hash) != self.db.log_end(*id)? {
                r.problems.push(format!("Vault {id}: {}.", Fault::LogHash));
            }
            // Every current version must be here with its contents.
            self.db.each_head(*id, |header, _| {
                if !heads.remove(&Header::decode(header)?.revision) {
                    r.problems
                        .push(format!("Vault {id}: a replaced version is marked current."));
                }
                Ok(())
            })?;
            if !heads.is_empty() {
                r.problems.push(format!(
                    "Vault {id}: {} current versions are missing.",
                    heads.len()
                ));
            }
        }
        Ok(r)
    }
}

fn open_parts(h: &Header, state: &VaultState, summary: &[u8], secrets: &[u8]) -> Result<Entry> {
    let key = state
        .keys
        .get(h.key_number)
        .ok_or(Error::Damaged(Fault::KeyNumber))?;
    open_with(h, key, summary, secrets)
}

fn open_with(h: &Header, key: &[u8], summary: &[u8], secrets: &[u8]) -> Result<Entry> {
    vault_verify::item::check_parts(h, summary, secrets)?;
    let summary = seal::open_summary(h, key, summary)?;
    let secrets = seal::open_secrets(h, key, &summary.seen, secrets)?;
    Ok(Entry { summary, secrets })
}
