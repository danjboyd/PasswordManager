//! A vault file and the files for other servers beside it, as one.
//!
//! Each server gets a file of its own, with its own user ID and keys, so that
//! no two servers can tell that they have the same person. The main file holds
//! a random key for each of the others, sealed under its user key, and so
//! opens them all.

use super::{
    Listed, Locked, SETTING_LABEL, STRETCHED, Session, Undo, UserId, reseal_copy, sync::Link,
};
use crate::copy::PassphraseBox;
use crate::db::{Reads, Tx};
use crate::{Error, Result, seal};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use vault_crypto::keys::KemSecret;
use vault_crypto::passphrase::Cost;
use vault_crypto::{Key32, LockedBuf, rng};
use vault_model::entry::Kind;
use vault_model::{Blob, Entry, EntryId, Summary, Value, VaultId, field};
use vault_verify::{Header, Item};

const SERVERS: &str = "servers";
const SERVERS_LABEL: &str = "vault/servers/v1";
/// Each other file's local key, while the hardware holds a key: a filling
/// extension has no memory for stretching theirs.
const LOCALS: &str = "locals";
/// Set when this person doesn't want a server list in their vault.
pub(super) const ALONE: &str = "servers-stay-here";
/// More servers than anyone has, and few enough to open at once.
pub const MOST_SERVERS: usize = 16;

/// Which server's file: 16 random bytes, or zeros for the main one.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct Place(pub [u8; 16]);

impl Place {
    /// The main file.
    pub const MAIN: Self = Self([0; 16]);
}

/// What the main file knows about another one.
#[derive(Debug)]
struct Known {
    place: Place,
    key: Key32,
    name: String,
    /// Whether its file was ever finished.
    made: bool,
}

/// Another server's file.
#[derive(Debug)]
struct Other {
    known: Known,
    session: Result<Session>,
}

/// Where to make a file for another server, and its passphrase.
#[derive(Debug)]
pub struct Slot {
    /// Which one it is.
    pub place: Place,
    /// Its file.
    pub path: PathBuf,
    /// Its passphrase, for which [`Cost::MINIMUM`] is enough: it's random.
    pub key: Key32,
}

/// A server, for a list of them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Server {
    /// Its file.
    pub place: Place,
    /// What this person calls it. Empty for the main one unless it was named.
    pub name: String,
    /// Its address, or nothing for a vault that isn't connected.
    pub address: Option<String>,
    /// Why its file doesn't open, in plain words.
    pub problem: Option<String>,
}

/// A server this person uses on another computer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Elsewhere {
    /// The entry that says so.
    pub id: EntryId,
    /// What this person calls it.
    pub name: String,
    /// Its address.
    pub address: String,
    /// Its certificate's fingerprint, or nothing.
    pub pin: Vec<u8>,
}

/// An entry that moved, and how to move it back.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Moved {
    /// Adding it where it is now.
    pub added: Undo,
    /// Deleting it where it was.
    pub deleted: Undo,
}

/// A main vault with those of other servers.
#[derive(Debug)]
pub struct Together {
    /// The main file, or nothing for a saved copy.
    path: Option<PathBuf>,
    main: Session,
    others: Vec<Other>,
}

/// The key for the list of files. It comes from the user key, so the list
/// outlives a forgotten passphrase, and a removed device can't read a new one.
fn list_key(user: UserId, user_key: &KemSecret) -> Result<LockedBuf> {
    Ok(vault_crypto::derive(
        user_key.expose_seed(),
        SERVERS_LABEL,
        &[&user.0],
        32,
    )?)
}

fn read_list(db: &impl Reads, user: UserId, user_key: &KemSecret) -> Result<Vec<Known>> {
    let Some(sealed) = db.meta(SERVERS)? else {
        return Ok(Vec::new());
    };
    let key = list_key(user, user_key)?;
    let list = vault_crypto::open(key.as_slice(), SERVERS_LABEL.as_bytes(), &sealed)?;
    let v = Value::decode(&seal::locked_blob(list))?;
    let read = |v: &Value| {
        let [place, key, name, made] = v.as_array()? else {
            return None;
        };
        Some(Known {
            place: Place(place.as_bytes()?.try_into().ok()?),
            key: Key32::from_slice(key.as_bytes()?).ok()?,
            name: name.as_text()?.to_owned(),
            made: made.as_uint()? == 1,
        })
    };
    v.as_array()
        .and_then(|all| all.iter().map(read).collect())
        .ok_or(Error::Damaged(vault_verify::Fault::Malformed))
}

fn write_list<'a>(
    tx: &Tx<'_>,
    user: UserId,
    user_key: &KemSecret,
    all: impl Iterator<Item = &'a Known>,
) -> Result<()> {
    let list = all
        .map(|k| {
            Ok(Value::Array(vec![
                Value::bytes(&k.place.0),
                Value::Bytes(seal::secret_blob(k.key.expose())?),
                Value::text(&k.name),
                Value::Uint(k.made.into()),
            ]))
        })
        .collect::<Result<Vec<_>>>()?;
    let list = zeroize::Zeroizing::new(Value::Array(list).encode());
    let key = list_key(user, user_key)?;
    let sealed = vault_crypto::seal(key.as_slice(), SERVERS_LABEL.as_bytes(), &list)?;
    tx.set_meta(SERVERS, &sealed)
}

/// Everything sealed under a user key follows a new one.
pub(super) fn follow_user_key(
    tx: &Tx<'_>,
    local: &Key32,
    user: UserId,
    old: &KemSecret,
    new: &KemSecret,
) -> Result<()> {
    reseal_copy(tx, local, user, new)?;
    if tx.meta(SERVERS)?.is_some() {
        write_list(tx, user, new, read_list(tx, user, old)?.iter())?;
    }
    let (from, to) = (super::kept_key(user, old)?, super::kept_key(user, new)?);
    for name in super::KEPT {
        let (at, aad) = super::kept_place(name);
        if let Some(v) = tx.meta(&at)?.filter(|v| !v.is_empty()) {
            let plain = vault_crypto::open(from.as_slice(), &aad, &v)?;
            tx.set_meta(
                &at,
                &vault_crypto::seal(to.as_slice(), &aad, plain.as_slice())?,
            )?;
        }
    }
    Ok(())
}

impl Session {
    /// Make this file's saved copies open with the main file's passphrase.
    /// Its own is random, and nobody knows it.
    fn copies_like(&mut self, main: &Self) -> Result<()> {
        let read = |s: &Self| -> Result<PassphraseBox> {
            let v = s.db.meta("copy")?.ok_or(Error::NotAVault)?;
            PassphraseBox::from_value(&Value::decode(&Blob::from(v))?)
        };
        let (own, mains) = (read(self)?, read(main)?);
        if own.salt == mains.salt {
            return Ok(());
        }
        let stretched = main.setting(STRETCHED)?.ok_or(Error::NotAVault)?;
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let aad = [SETTING_LABEL, STRETCHED.as_bytes()].concat();
        let kept = vault_crypto::seal(local.expose(), &aad, stretched.as_slice())?;
        let tx = self.db.begin()?;
        tx.set_setting(STRETCHED, Some(&kept))?;
        tx.set_meta("copy", &mains.to_value().encode())?;
        reseal_copy(&tx, local, self.user, &self.user_key)?;
        tx.commit()
    }

    /// The other files' local keys.
    fn locals(&self) -> Result<Vec<(Place, Key32)>> {
        let Some(list) = self.setting(LOCALS)? else {
            return Ok(Vec::new());
        };
        let v = Value::decode(&seal::locked_blob(list))?;
        let read = |v: &Value| {
            let [place, local] = v.as_array()? else {
                return None;
            };
            Some((
                Place(place.as_bytes()?.try_into().ok()?),
                Key32::from_slice(local.as_bytes()?).ok()?,
            ))
        };
        v.as_array()
            .and_then(|all| all.iter().map(read).collect())
            .ok_or(Error::Damaged(vault_verify::Fault::Malformed))
    }

    /// Whether an entry is here, and not deleted forever.
    fn has_live(&self, id: EntryId) -> bool {
        let e = self.entries.get(&id).and_then(super::EntryState::merged);
        e.is_some_and(|s| s.purged.is_none())
    }

    /// The same, in a vault that's this person's alone.
    fn has_own(&self, id: EntryId) -> bool {
        self.has_live(id)
            && self
                .entries
                .get(&id)
                .and_then(|e| self.vaults.get(&e.vault))
                .is_some_and(|v| super::is_alone(&v.log, self.user))
    }

    /// Whether nobody would miss this file: it was started and never used.
    fn is_unused(&self) -> bool {
        self.entries.is_empty() && self.link().is_ok_and(|l| l.is_none())
    }
}

impl From<Session> for Together {
    /// A vault by itself, such as a saved copy.
    fn from(main: Session) -> Self {
        Self {
            path: None,
            main,
            others: Vec::new(),
        }
    }
}

impl Together {
    /// Open the other servers' files too. One that can't be opened doesn't
    /// keep the rest from opening: [`Together::servers`] says why.
    ///
    /// # Errors
    /// If the main file can't be read.
    pub fn new(path: &Path, main: Session) -> Result<Self> {
        let mut all = Self {
            path: Some(path.to_owned()),
            others: Vec::new(),
            main,
        };
        let known = read_list(&all.main.db, all.main.user, &all.main.user_key)?;
        let mut changed = false;
        for mut known in known {
            let file = all.file(known.place)?;
            let session = Locked::open(&file)
                .and_then(|l| l.unlock(known.key.expose()).map_err(|(_, e)| e))
                .and_then(|mut s| s.copies_like(&all.main).map(|()| s));
            let unused = match &session {
                Ok(s) => s.is_unused(),
                Err(Error::NotFound) => !known.made,
                Err(_) => false,
            };
            if unused {
                // Something stopped it from ever being connected.
                drop(session);
                crate::db::remove(&file);
                changed = true;
            } else {
                // Stopped after it was connected and before it was written down.
                changed |= session.is_ok() && !known.made;
                known.made |= session.is_ok();
                all.others.push(Other { known, session });
            }
        }
        if changed {
            all.save()?;
        } else {
            all.keep_locals()?;
        }
        Ok(all)
    }

    /// Open a vault to read it with the key that the hardware held, though the
    /// app may have it open. It changes nothing, and stretches nothing: that
    /// would take more memory than a filling extension may use.
    ///
    /// # Errors
    /// [`Error::WrongKey`] for an old key, [`Error::InUse`] if something was
    /// being written just now, or anything wrong with the main file.
    pub fn open_to_read(path: &Path, key: &[u8]) -> Result<Self> {
        let main = Locked::open_to_read(path)?
            .unlock_with_held(key)
            .map_err(|(_, e)| e)?;
        let known = read_list(&main.db, main.user, &main.user_key)?;
        let locals = main.locals()?;
        main.db.done()?;
        let mut all = Self {
            path: Some(path.to_owned()),
            others: Vec::new(),
            main,
        };
        for known in known {
            let local = locals.iter().find(|(p, _)| *p == known.place);
            let session = local.ok_or(Error::InUse).and_then(|(_, local)| {
                let s = Locked::open_to_read(&all.file(known.place)?)?
                    .unlock_with_local(local.expose())
                    .map_err(|(_, e)| e)?;
                s.db.done()?;
                Ok(s)
            });
            all.others.push(Other { known, session });
        }
        Ok(all)
    }

    /// Make a new key for this device's hardware to hold. It opens every file.
    ///
    /// # Errors
    /// [`Error::ReadOnly`], or if it can't be written.
    pub fn hold(&mut self) -> Result<LockedBuf> {
        let key = self.main.hold()?;
        self.keep_locals()?;
        Ok(key)
    }

    /// Go back to the passphrase alone.
    ///
    /// # Errors
    /// If it can't be written.
    pub fn let_go(&mut self) -> Result<()> {
        self.main.let_go()?;
        self.main.set_setting(LOCALS, &[])
    }

    fn keep_locals(&mut self) -> Result<()> {
        if self.main.local.is_none() || !self.main.is_held()? {
            return Ok(());
        }
        let mut all = Vec::new();
        for o in &self.others {
            let local = o.session.as_ref().ok().and_then(|s| s.local.as_ref());
            if let Some(local) = local {
                all.push(Value::Array(vec![
                    Value::bytes(&o.known.place.0),
                    Value::Bytes(seal::secret_blob(local.expose())?),
                ]));
            }
        }
        let new = zeroize::Zeroizing::new(match all.is_empty() {
            true => Vec::new(),
            false => Value::Array(all).encode(),
        });
        let old = self.main.setting(LOCALS)?;
        if old.as_ref().map_or(&[][..], LockedBuf::as_slice) == new.as_slice() {
            return Ok(());
        }
        self.main.set_setting(LOCALS, &new)
    }

    fn file(&self, place: Place) -> Result<PathBuf> {
        let path = self.path.as_ref().ok_or(Error::ReadOnly)?;
        let mut name = path.file_stem().unwrap_or_default().to_owned();
        name.push("-");
        name.push(super::sync::hex(&place.0));
        if let Some(e) = path.extension() {
            name.push(".");
            name.push(e);
        }
        Ok(path.with_file_name(name))
    }

    fn save(&mut self) -> Result<()> {
        let all = self.others.iter().map(|o| &o.known);
        let tx = self.main.db.begin()?;
        write_list(&tx, self.main.user, &self.main.user_key, all)?;
        tx.commit()?;
        self.keep_locals()
    }

    // ---- Which file ----------------------------------------------------

    /// The main vault.
    #[must_use]
    pub const fn main(&self) -> &Session {
        &self.main
    }

    /// The main vault, to change it.
    pub const fn main_mut(&mut self) -> &mut Session {
        &mut self.main
    }

    /// Every file that's open, the main one first.
    pub fn all(&self) -> impl Iterator<Item = (Place, &Session)> {
        let others = self
            .others
            .iter()
            .filter_map(|o| Some((o.known.place, o.session.as_ref().ok()?)));
        core::iter::once((Place::MAIN, &self.main)).chain(others)
    }

    /// The same, to change them.
    pub fn all_mut(&mut self) -> impl Iterator<Item = (Place, &mut Session)> {
        let others = self
            .others
            .iter_mut()
            .filter_map(|o| Some((o.known.place, o.session.as_mut().ok()?)));
        core::iter::once((Place::MAIN, &mut self.main)).chain(others)
    }

    fn first(&self, which: impl Fn(&Session) -> bool) -> Result<Place> {
        self.all()
            .find(|(_, s)| which(s))
            .map(|(p, _)| p)
            .ok_or(Error::NotFound)
    }

    /// One server's file.
    ///
    /// # Errors
    /// [`Error::NotFound`] if it isn't open.
    pub fn at(&self, place: Place) -> Result<&Session> {
        let mut all = self.all();
        all.find(|(p, _)| *p == place)
            .map(|(_, s)| s)
            .ok_or(Error::NotFound)
    }

    /// The same, to change it.
    ///
    /// # Errors
    /// As [`Together::at`].
    pub fn at_mut(&mut self, place: Place) -> Result<&mut Session> {
        let mut all = self.all_mut();
        all.find(|(p, _)| *p == place)
            .map(|(_, s)| s)
            .ok_or(Error::NotFound)
    }

    /// Which file has an entry. Only someone who means harm gives an entry of
    /// theirs the ID of one on another server. So this person's own vaults
    /// count first, in every file. Between two shared vaults nobody can say
    /// which is meant, and what's typed for one could reach the other's people.
    ///
    /// # Errors
    /// [`Error::NotFound`], or [`Error::Refused`] with `twice` for an entry
    /// that's in shared vaults on two servers.
    pub fn place_of(&self, id: EntryId) -> Result<Place> {
        if let Ok(own) = self.first(|s| s.has_own(id)) {
            return Ok(own);
        }
        let mut all = self.all().filter(|(_, s)| s.has_live(id));
        match (all.next(), all.next()) {
            (Some((p, _)), None) => Ok(p),
            (Some(_), Some(_)) => Err(Error::Refused("twice".into())),
            // Deleted forever, everywhere.
            (None, _) => self.first(|s| s.entries.contains_key(&id)),
        }
    }

    /// Which file has a vault.
    ///
    /// # Errors
    /// [`Error::NotFound`].
    pub fn place_of_vault(&self, id: VaultId) -> Result<Place> {
        self.first(|s| s.vaults.contains_key(&id))
    }

    /// The file with an entry.
    ///
    /// # Errors
    /// [`Error::NotFound`].
    pub fn with(&self, id: EntryId) -> Result<&Session> {
        self.at(self.place_of(id)?)
    }

    /// The same, to change it.
    ///
    /// # Errors
    /// [`Error::NotFound`].
    pub fn with_mut(&mut self, id: EntryId) -> Result<&mut Session> {
        self.at_mut(self.place_of(id)?)
    }

    /// The file with a vault, to change it.
    ///
    /// # Errors
    /// [`Error::NotFound`].
    pub fn with_vault(&mut self, id: VaultId) -> Result<&mut Session> {
        self.at_mut(self.place_of_vault(id)?)
    }

    // ---- Entries -------------------------------------------------------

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
        if self.others.is_empty() {
            return self.main.listed(deleted);
        }
        let mut out: Vec<Listed<'_>> = Vec::new();
        for (place, s) in self.all() {
            let rows = s.listed(deleted).into_iter();
            // One in two shared vaults is there twice, so that neither hides.
            out.extend(rows.filter(|l| self.place_of(l.id).map_or(true, |p| p == place)));
        }
        super::by_title(&mut out);
        out
    }

    /// Open one entry with its secrets.
    ///
    /// # Errors
    /// As [`Session::entry`].
    pub fn entry(&self, id: EntryId) -> Result<Entry> {
        self.with(id)?.entry(id)
    }

    /// What the list shows of an entry.
    ///
    /// # Errors
    /// As [`Session::summary`].
    pub fn summary(&self, id: EntryId) -> Result<&Summary> {
        self.with(id)?.summary(id)
    }

    /// Undo a change.
    ///
    /// # Errors
    /// As [`Session::undo`].
    pub fn undo(&mut self, undo: &Undo) -> Result<Undo> {
        self.with_mut(undo.entry)?.undo(undo)
    }

    /// Move an entry to another vault, on this server or another. It's added
    /// there before it's deleted here. Its earlier passwords stay behind, for
    /// 30 days, in the vault it came from.
    ///
    /// # Errors
    /// As [`Session::add`]. [`Error::Exists`] if it's there already.
    pub fn move_entry(&mut self, id: EntryId, to: VaultId) -> Result<Moved> {
        let from = self.with(id)?;
        if from.entries.get(&id).is_some_and(|e| e.vault == to) {
            return Err(Error::Exists);
        }
        let taken = from.take(id)?;
        let there = self.with_vault(to)?;
        let added = there.put(to, taken)?;
        let deleted = self.with_mut(id)?.delete(id)?;
        Ok(Moved { added, deleted })
    }

    /// Move an entry back. What was changed in it since stays in Recently
    /// deleted where it went.
    ///
    /// # Errors
    /// As [`Session::undo`].
    pub fn move_back(&mut self, moved: &Moved) -> Result<()> {
        let there = self.with(moved.added.entry)?;
        let seen = there.was_read(&moved.added)?;
        let same = there.is_latest(&moved.added);
        let here = self.with_mut(moved.deleted.entry)?;
        here.undo(&moved.deleted)?;
        if seen {
            here.remember_seen(&[moved.deleted.entry])?;
        }
        let there = self.with_mut(moved.added.entry)?;
        if same {
            there.purge(moved.added.entry)
        } else {
            there.delete(moved.added.entry).map(drop)
        }
    }

    // ---- Servers -------------------------------------------------------

    /// Every server, the main vault's first.
    #[must_use]
    pub fn servers(&self) -> Vec<Server> {
        let address = |s: &Session| s.link().ok().flatten().map(|l| l.address);
        let mut out = vec![Server {
            place: Place::MAIN,
            name: self.main_name(),
            address: address(&self.main),
            problem: None,
        }];
        out.extend(self.others.iter().map(|o| Server {
            place: o.known.place,
            name: o.known.name.clone(),
            address: o.session.as_ref().ok().and_then(address),
            problem: o.session.as_ref().err().map(ToString::to_string),
        }));
        out
    }

    fn main_name(&self) -> String {
        let name = self.main.setting(MAIN_NAME).ok().flatten();
        name.and_then(|n| Some(core::str::from_utf8(n.as_slice()).ok()?.to_owned()))
            .unwrap_or_default()
    }

    /// Call a server something else.
    ///
    /// # Errors
    /// [`Error::Exists`] if another has that name, [`Error::Refused`] with
    /// `name` if it isn't one, or [`Error::NotFound`].
    pub fn rename(&mut self, place: Place, name: &str) -> Result<()> {
        let name = self.free_name(name, Some(place))?;
        if place == Place::MAIN {
            return self.main.set_setting(MAIN_NAME, name.as_bytes());
        }
        let mut all = self.others.iter_mut();
        let one = all.find(|o| o.known.place == place);
        one.ok_or(Error::NotFound)?.known.name = name;
        self.save()?;
        self.tell(place)
    }

    fn free_name(&self, name: &str, but: Option<Place>) -> Result<String> {
        let name = name.trim();
        if name.is_empty() || name.chars().count() > 80 || name.chars().any(char::is_control) {
            return Err(Error::Refused("name".into()));
        }
        let same =
            |s: &Server| Some(s.place) != but && s.name.to_lowercase() == name.to_lowercase();
        if self.servers().iter().any(same) {
            return Err(Error::Exists);
        }
        Ok(name.to_owned())
    }

    /// Set aside a place for another server's file. Make the file there, then
    /// give it to [`Together::fill`], or call [`Together::forget`].
    ///
    /// # Errors
    /// As [`Together::rename`], or [`Error::TooLarge`] with too many.
    pub fn reserve(&mut self, name: &str) -> Result<Slot> {
        let name = self.free_name(name, None)?;
        if self.others.len() >= MOST_SERVERS {
            return Err(Error::TooLarge);
        }
        let known = Known {
            place: Place(rng::array()),
            key: Key32::generate()?,
            name,
            made: false,
        };
        let place = known.place;
        // The list first: a file whose key is nowhere would be lost.
        self.others.push(Other {
            known,
            session: Err(Error::NotFound),
        });
        if let Err(e) = self.save() {
            self.others.pop();
            return Err(e);
        }
        self.slot(place)
    }

    /// The slot that was set aside, for making its file later.
    ///
    /// # Errors
    /// [`Error::NotFound`] if it was forgotten, or [`Error::Exists`] if it's
    /// in use.
    pub fn slot(&self, place: Place) -> Result<Slot> {
        let one = self.others.iter().find(|o| o.known.place == place);
        let one = one.ok_or(Error::NotFound)?;
        if one.known.made {
            return Err(Error::Exists);
        }
        Ok(Slot {
            place,
            path: self.file(place)?,
            key: Key32::from_slice(one.known.key.expose())?,
        })
    }

    /// Take in a file that was made for a [`Slot`].
    ///
    /// # Errors
    /// [`Error::NotFound`] if that slot was forgotten meanwhile.
    pub fn fill(&mut self, place: Place, mut session: Session) -> Result<()> {
        session.copies_like(&self.main)?;
        let mut all = self.others.iter_mut();
        let one = all.find(|o| o.known.place == place);
        let one = one.ok_or(Error::NotFound)?;
        one.known.made = true;
        one.session = Ok(session);
        self.save()?;
        self.tell(place)
    }

    /// Start an empty vault for another server, to join it with.
    ///
    /// # Errors
    /// As [`Together::reserve`] and [`Session::create`].
    pub fn start(&mut self, name: &str, device_name: &str) -> Result<Place> {
        let slot = self.reserve(name)?;
        let made = Session::create(&slot.path, slot.key.expose(), device_name, Cost::MINIMUM)
            .and_then(|s| self.fill(slot.place, s));
        if let Err(e) = made {
            self.forget(slot.place)?;
            return Err(e);
        }
        Ok(slot.place)
    }

    /// Stop using a server here: its key goes, and its file.
    ///
    /// # Errors
    /// [`Error::NotFound`], or if the list can't be written.
    pub fn forget(&mut self, place: Place) -> Result<()> {
        let file = self.file(place)?;
        let at = self.others.iter().position(|o| o.known.place == place);
        let one = self.others.remove(at.ok_or(Error::NotFound)?);
        if let Err(e) = self.save() {
            self.others.push(one);
            return Err(e);
        }
        drop(one);
        crate::db::remove(&file);
        Ok(())
    }

    /// Why leaving a server would lose something: `unsent` for changes it
    /// doesn't have yet, or `alone` if no other computer and no recovery code
    /// could open what's there.
    ///
    /// # Errors
    /// [`Error::NotFound`], or if its file can't be read.
    pub fn loss(&self, place: Place) -> Result<Option<&'static str>> {
        let Ok(s) = self.at(place) else {
            let known = self.others.iter().any(|o| o.known.place == place);
            // Whatever is in it can't be opened anyway, but might be mended.
            return known.then_some(Some("closed")).ok_or(Error::NotFound);
        };
        if s.listed(false).is_empty() && s.listed(true).is_empty() {
            return Ok(None);
        }
        if s.link()?.is_none() || s.unsent()? > 0 {
            return Ok(Some("unsent"));
        }
        let own = s.device_id();
        let alone = s.devices()?.iter().all(|(d, _)| Some(d.id) == own);
        Ok(alone.then_some("alone"))
    }

    /// Replace the passphrase that opens everything here.
    ///
    /// # Errors
    /// As [`Session::set_passphrase`].
    pub fn set_passphrase(&mut self, passphrase: &[u8], cost: Cost) -> Result<()> {
        self.main.set_passphrase(passphrase, cost)?;
        for o in &mut self.others {
            // One that fails is done when it's next opened.
            if let Ok(s) = &mut o.session {
                let _ = s.copies_like(&self.main);
            }
        }
        Ok(())
    }

    // ---- On every computer ---------------------------------------------

    /// Whether this person's other computers hear about servers.
    #[must_use]
    pub fn brings_servers(&self) -> bool {
        !matches!(self.main.kept(ALONE), Ok(Some(_)))
    }

    /// Keep the list of servers in the vault, so that a new computer knows
    /// them, or take it out.
    ///
    /// # Errors
    /// As [`Session::edit`].
    pub fn bring_servers(&mut self, bring: bool) -> Result<()> {
        self.main.set_kept(ALONE, if bring { &[] } else { b"1" })?;
        if !bring {
            let all: Vec<EntryId> = self.main.server_list().iter().map(|e| e.id).collect();
            return all.into_iter().try_for_each(|id| self.main.purge(id));
        }
        let all: Vec<Place> = self.others.iter().map(|o| o.known.place).collect();
        all.into_iter().try_for_each(|p| self.tell(p))
    }

    /// Tell this person's other computers about a server.
    ///
    /// # Errors
    /// As [`Session::edit`].
    pub fn tell(&mut self, place: Place) -> Result<()> {
        if place == Place::MAIN || !self.brings_servers() {
            return Ok(());
        }
        let Some(link) = self
            .at(place)
            .ok()
            .map(Session::link)
            .transpose()?
            .flatten()
        else {
            return Ok(());
        };
        let known = self.others.iter().find(|o| o.known.place == place);
        let name = known.ok_or(Error::NotFound)?.known.name.clone();
        self.main.list_server(&name, &link)
    }

    /// As [`Session::server_moved`], and say so to this person's other
    /// computers if they hear about this server.
    ///
    /// # Errors
    /// As [`Session::server_moved`].
    pub fn server_moved(
        &mut self,
        place: Place,
        wire: &mut dyn super::sync::Wire,
        address: &str,
        pin: &[u8],
        public: bool,
    ) -> Result<()> {
        let s = self.at_mut(place)?;
        let old = s.link()?.ok_or(Error::NoServer)?;
        s.server_moved(wire, address, pin, public)?;
        if place != Place::MAIN
            && let Some(link) = self.at(place)?.link()?
        {
            self.main.relist_server(&old.address, &link)?;
        }
        Ok(())
    }

    /// Servers this person uses on other computers, and not here.
    #[must_use]
    pub fn elsewhere(&self) -> Vec<Elsewhere> {
        let here: BTreeSet<String> = self
            .servers()
            .into_iter()
            .filter_map(|s| s.address)
            .collect();
        let mut all = self.main.server_list();
        all.retain(|e| !here.contains(&e.address));
        all
    }

    /// Take a server off that list, on every computer.
    ///
    /// # Errors
    /// As [`Session::purge`], or [`Error::NotFound`] if it isn't on it.
    pub fn drop_elsewhere(&mut self, id: EntryId) -> Result<()> {
        if !self.main.server_list().iter().any(|e| e.id == id) {
            return Err(Error::NotFound);
        }
        self.main.purge(id)
    }
}

const MAIN_NAME: &str = "server-name";

impl Session {
    /// The servers listed in this person's own vault.
    fn server_list(&self) -> Vec<Elsewhere> {
        let Ok(own) = self.default_vault() else {
            return Vec::new();
        };
        let live = self.entries.iter().filter_map(|(id, e)| {
            let s = e.merged().filter(|_| e.vault == own)?;
            (s.kind() == Kind::Server && !s.is_deleted()).then_some((*id, s))
        });
        live.filter_map(|(id, s)| {
            let entry = self.entry(id).ok()?;
            let pin = entry.secrets.get(field::TEXT).and_then(Value::as_text);
            Some(Elsewhere {
                id,
                name: s.text(field::TITLE).to_owned(),
                address: (*s.sites().first()?).to_owned(),
                pin: super::sync::unhex(pin.unwrap_or_default())?,
            })
        })
        .collect()
    }

    /// Put a server on that list, or bring it up to date there.
    fn list_server(&mut self, name: &str, link: &Link) -> Result<()> {
        let all = self.server_list();
        let same = all.iter().find(|e| e.address == link.address);
        if same.is_some_and(|e| e.name == name && e.pin == link.pin) {
            return Ok(());
        }
        let pin = super::sync::hex(&link.pin);
        let fill = |e: &mut vault_model::entry::Editor| {
            e.set_kind(Kind::Server);
            e.set_text(field::TITLE, name);
            e.set_sites(&[&link.address]);
            e.set_text(field::TEXT, &pin);
        };
        match same.map(|e| e.id) {
            Some(id) => self.edit(id, fill).map(drop),
            None => {
                let vault = self.default_vault()?;
                self.add(vault, fill).map(drop)
            }
        }
    }

    /// Bring a server on that list up to date after it moved.
    fn relist_server(&mut self, was: &str, link: &Link) -> Result<()> {
        let all = self.server_list();
        let Some(e) = all.iter().find(|e| e.address == was) else {
            return Ok(());
        };
        let pin = super::sync::hex(&link.pin);
        self.edit(e.id, |e| {
            e.set_sites(&[&link.address]);
            e.set_text(field::TEXT, &pin);
        })
        .map(drop)
    }

    /// Whether a change is still an entry's newest.
    fn is_latest(&self, of: &Undo) -> bool {
        self.entries
            .get(&of.entry)
            .is_some_and(|e| matches!(&e.heads[..], [h] if h.header.revision == of.revision))
    }

    /// Whether anybody else could have read a change.
    fn was_read(&self, change: &Undo) -> Result<bool> {
        let vault = self
            .entries
            .get(&change.entry)
            .ok_or(Error::NotFound)?
            .vault;
        if !self.is_shared(vault) {
            return Ok(false);
        }
        for row in self.db.unsent(vault)? {
            if let Item::Revision { header, .. } = &row.item
                && Header::decode(header)?.revision == change.revision
            {
                return Ok(false);
            }
        }
        Ok(true)
    }
}

/// Something with entries to read: one vault file, or several together.
pub trait Entries {
    /// Every entry that isn't deleted, sorted by title.
    fn list(&self) -> Vec<Listed<'_>>;
    /// Open one entry with its secrets.
    ///
    /// # Errors
    /// As [`Session::entry`].
    fn entry(&self, id: EntryId) -> Result<Entry>;
}

impl Entries for Session {
    fn list(&self) -> Vec<Listed<'_>> {
        self.listed(false)
    }
    fn entry(&self, id: EntryId) -> Result<Entry> {
        Self::entry(self, id)
    }
}

impl Entries for Together {
    fn list(&self) -> Vec<Listed<'_>> {
        self.listed(false)
    }
    fn entry(&self, id: EntryId) -> Result<Entry> {
        Self::entry(self, id)
    }
}
