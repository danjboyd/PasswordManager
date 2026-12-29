//! Vaults that several people are in.

use super::sync::{Wire, call, follow, hex};
use super::*;
use crate::keyring::Edit;
use unicode_normalization::UnicodeNormalization;
use unicode_security::confusable_detection::skeleton;
use vault_model::cbor::Fields;
use vault_model::entry::Dot;
use vault_verify::{DeviceType, Role};

/// What people read out to each other is this much of a user ID: 100 bits.
const CODE_LETTERS: usize = 24;
pub(super) const LEFT: &str = "left";
const NAMES: &str = "names";
pub(super) const SEEN: &str = "seen";
/// When each vault was first seen here.
pub(super) const ARRIVED: &str = "arrived";

/// Someone in a vault.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Member {
    /// Their ID.
    pub id: UserId,
    /// What they may do.
    pub role: Role,
    /// What this person calls them. Only this device knows.
    pub name: Option<String>,
    /// Whether it's this person.
    pub me: bool,
    /// Whether company recovery let them in.
    pub recovered: bool,
}

/// A vault, for showing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VaultInfo {
    /// Its ID.
    pub id: VaultId,
    /// Its name. This person's private vault has none.
    pub name: Option<String>,
    /// Whether new entries go here unless told otherwise.
    pub private: bool,
    /// Everyone in it.
    pub members: Vec<Member>,
    /// Whether this person was removed from it.
    pub left: bool,
    /// Why it isn't syncing, if it isn't.
    pub stopped: Option<String>,
}

/// The code that stands for a person: 20 letters to read out or send.
#[must_use]
pub fn person_code(user: UserId) -> String {
    let mut text = to_code(&user.0);
    text.truncate(CODE_LETTERS);
    text
}

/// Find the person a code stands for. The code is part of a hash of their
/// first device's keys, so the server can't answer with anyone else.
///
/// # Errors
/// [`Error::Refused`] with `code` if it isn't a code, or `not-found`.
pub fn find_person(
    wire: &mut dyn Wire,
    token: &[u8; 32],
    code: &str,
) -> Result<(UserLog, Vec<Signed>)> {
    let bytes = vault_crypto::passphrase::read_short_code(code)
        .map_err(|_| Error::Refused("code".into()))?;
    let path = format!("/v1/people/{}/log", hex(bytes.as_slice()));
    let (log, list) = follow(wire, token, &path, None)?;
    let same = |c: &str| c.replace('-', "");
    if same(&person_code(log.id)) != same(&text_of(bytes.as_slice())) {
        return Err(Error::BadServer(Fault::Forged));
    }
    Ok((log, list))
}

fn text_of(code: &[u8]) -> String {
    let mut text = to_code(code);
    text.truncate(CODE_LETTERS);
    text
}

/// Which secret someone saw: a field, and the change that set it.
type Saw = (u64, Dot);

/// An entry's password, or else its newest secret.
fn main_secret(e: &Entry) -> Option<Saw> {
    let all = e.secrets.fields.iter();
    let all = all.flat_map(|(f, sets)| sets.iter().map(|s| (*f, s)));
    all.filter(|(_, s)| s.value != Value::Null)
        .max_by_key(|(f, s)| (*f == field::PASSWORD, s.dot))
        .map(|(f, s)| (f, s.dot))
}

/// Whether an entry still has what someone saw, or has it again after an undo.
fn still_has(e: &Entry, (f, dot): Saw) -> bool {
    let now = || e.secrets.fields.get(&f).into_iter().flatten();
    let past = e.secrets.history.iter().filter(|p| p.field == f);
    let saw = now().chain(past.map(|p| &p.set)).find(|s| s.dot == dot);
    saw.is_some_and(|saw| now().any(|s| s.value == saw.value))
}

/// Give the server a statement about a vault, before keeping it here.
fn post(wire: &mut dyn Wire, token: &[u8; 32], vault: VaultId, item: &Item) -> Result<()> {
    let body = Value::Map(BTreeMap::from([(1, Value::Array(vec![item.to_value()]))]));
    let path = format!("/v1/vaults/{}/log", hex(&vault.0));
    let mut m = call(wire, "POST", &path, Some(token), Some(body))?;
    match m.take(2) {
        Ok(code) => Err(Error::Refused(
            code.as_text()
                .unwrap_or("malformed")
                .chars()
                .take(40)
                .collect(),
        )),
        Err(_) => Ok(()),
    }
}

/// An entry on its way to another vault.
pub(super) struct Taken {
    fields: Vec<(u64, u64, Value)>,
    /// Whether others could have read it.
    was_seen: bool,
}

/// Characters that show nothing. Some turn the text after them round.
const fn unseen(c: char) -> bool {
    c.is_control()
        || matches!(c, '\u{ad}' | '\u{34f}' | '\u{61c}' | '\u{115f}'..='\u{1160}'
            | '\u{17b4}'..='\u{17b5}' | '\u{180b}'..='\u{180f}' | '\u{200b}'..='\u{200f}'
            | '\u{2028}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{3164}'
            | '\u{fe00}'..='\u{fe0f}' | '\u{feff}' | '\u{ffa0}' | '\u{e0000}'..='\u{e0fff}'
            | '\u{2800}' | '\u{fff0}'..='\u{fffb}' | '\u{1bca0}'..='\u{1bca3}'
            | '\u{1d173}'..='\u{1d17a}')
}

/// A name that someone else may have chosen, fit to be shown. What joins
/// emoji stays.
pub(crate) fn readable(name: &str) -> String {
    let joins = |c| matches!(c, '\u{200d}' | '\u{fe0f}');
    let seen = name.chars().filter(|c| joins(*c) || !unseen(*c));
    seen.take(80).collect::<String>().trim().to_owned()
}

/// The same for names that a person would take for each other, in any alphabet
/// and however they're written.
fn look(name: &str) -> String {
    let seen = name.nfkc().filter(|c| !unseen(*c) && !c.is_whitespace());
    let small: String = seen.flat_map(char::to_lowercase).collect();
    skeleton(&small).collect()
}

/// Give a number to vaults that would look the same as another. Those this
/// person made keep their names, and after them the ones that were here first.
/// `rank` says which that is. Of several that came together, as on a new
/// computer, nobody can say which was first, so each gets a number.
fn tell_apart(all: &mut [VaultInfo], rank: impl Fn(VaultId) -> u64) {
    all.sort_by_key(|v| (!v.private, rank(v.id), v.id));
    let mut like: BTreeMap<(u64, String), u32> = BTreeMap::new();
    for v in all.iter().filter(|v| !v.private) {
        let n = like.entry((rank(v.id), look(v.name.as_deref().unwrap_or_default())));
        let n = n.or_default();
        *n = n.saturating_add(1);
    }
    // What the apps call one's own vault.
    let mut used = BTreeSet::from([look("private")]);
    for v in all.iter_mut().filter(|v| !v.private) {
        let Some(name) = v.name.clone().filter(|n| !look(n).is_empty()) else {
            v.name = None;
            continue;
        };
        let rank = rank(v.id);
        let alike = like.get(&(rank, look(&name))).copied().unwrap_or(0);
        let mut shown = name.clone();
        if rank > 0 && alike > 1 {
            shown.push_str(" (1)");
        }
        for n in 2_u32.. {
            if used.insert(look(&shown)) {
                break;
            }
            shown = format!("{name} ({n})");
        }
        v.name = Some(shown);
    }
}

impl Session {
    /// This person's ID.
    #[must_use]
    pub const fn user_id(&self) -> UserId {
        self.user
    }

    /// This person's code, for others to share vaults with them.
    #[must_use]
    pub fn person_code(&self) -> String {
        person_code(self.user)
    }

    /// Every vault this person is in, the private one first. Others choose the
    /// names of some, so no two are shown alike.
    #[must_use]
    pub fn vaults(&self) -> Vec<VaultInfo> {
        let names = self.names();
        let mut all: Vec<VaultInfo> = self
            .vaults
            .iter()
            .map(|(id, v)| VaultInfo {
                id: *id,
                name: keyring::vault_name(&v.log, &v.keys).map(|n| readable(&n)),
                private: is_private(&v.log, self.user),
                members: v
                    .log
                    .members
                    .iter()
                    .map(|(u, role)| Member {
                        id: *u,
                        role: *role,
                        name: names.get(u).cloned(),
                        me: *u == self.user,
                        recovered: v.log.recovered.contains(u),
                    })
                    .collect(),
                left: self.left.contains(id),
                stopped: self.stopped.get(id).cloned(),
            })
            .collect();
        // What this person made comes first, then what came first.
        let rank = |id| {
            let made = self.vaults.get(&id).and_then(|v| v.log.creator);
            if made == Some(self.user) {
                return 0;
            }
            self.arrived.get(&id).copied().unwrap_or(u64::MAX)
        };
        tell_apart(&mut all, rank);
        all.sort_by_key(|v| (!v.private, v.name.clone(), v.id));
        all
    }

    /// Vaults whose keys don't open here.
    #[must_use]
    pub fn closed(&self) -> &[VaultId] {
        &self.closed
    }

    /// Make a vault to share. This person owns it.
    ///
    /// # Errors
    /// [`Error::ReadOnly`], or if it can't be written.
    pub fn new_vault(&mut self, name: &str) -> Result<VaultId> {
        let (_, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let (item, id, _) = keyring::create_vault(self.person()?, keys, Some(name))?;
        let tx = self.db.begin()?;
        tx.add_item(id, &item, None)?;
        tx.commit()?;
        self.reload()?;
        Ok(id)
    }

    /// Let someone into a vault, or change what they may do there. `name` is
    /// what this person calls them.
    ///
    /// # Errors
    /// [`Error::ReadOnly`] if it's the private vault, or this person doesn't
    /// own it. [`Error::Refused`] with `code` or `not-found` if nobody has
    /// that code. Otherwise as [`Session::sync`].
    pub fn share(
        &mut self,
        wire: &mut dyn Wire,
        vault: VaultId,
        code: &str,
        role: Role,
        name: &str,
    ) -> Result<UserId> {
        self.begin_change(wire, vault)?;
        let log = &self.vaults.get(&vault).ok_or(Error::NotFound)?.log;
        // Whoever recovers a private vault doesn't take part in it.
        if role != Role::Recovery && is_private(log, self.user) {
            return Err(Error::ReadOnly);
        }
        let token = self.token_for(wire)?;
        let (who, list) = find_person(wire, &token, code)?;
        if who.id == self.user {
            return Err(Error::Exists);
        }
        // Company recovery is a person with nothing but a code. Anyone else
        // in that role would find it does nothing for them.
        if (role == Role::Recovery) != who.devices.values().all(|d| d.kind == DeviceType::Recovery)
        {
            return Err(Error::Refused("role".into()));
        }
        self.change_vault(wire, vault, Edit::Let(&who, role))?;
        drop(list);
        self.set_name(who.id, name)?;
        self.sync(wire)?;
        Ok(who.id)
    }

    /// As company recovery, let someone into a vault as an owner. Everyone in
    /// it can see that this happened.
    ///
    /// # Errors
    /// [`Error::ReadOnly`] if this isn't company recovery, or not in that
    /// vault. Otherwise as [`Session::share`].
    pub fn rescue(&mut self, wire: &mut dyn Wire, vault: VaultId, code: &str) -> Result<UserId> {
        self.sync(wire)?;
        if let Some(why) = self.stopped.get(&vault) {
            return Err(Error::Storage(why.clone()));
        }
        let log = &self.vaults.get(&vault).ok_or(Error::NotFound)?.log;
        if self.left.contains(&vault) || log.members.get(&self.user) != Some(&Role::Recovery) {
            return Err(Error::ReadOnly);
        }
        let members = log.members.clone();
        let token = self.token_for(wire)?;
        let (who, _) = find_person(wire, &token, code)?;
        if who.devices.values().all(|d| d.kind == DeviceType::Recovery) {
            return Err(Error::Refused("role".into()));
        }
        if members.contains_key(&who.id) {
            return Err(Error::Exists);
        }
        self.change_vault(wire, vault, Edit::Recover(&who))?;
        self.sync(wire)?;
        Ok(who.id)
    }

    /// Shut someone out of a vault. Returns the entries they could see, whose
    /// passwords should be changed. [`Session::seen`] has them until they are.
    ///
    /// # Errors
    /// As [`Session::share`].
    pub fn unshare(
        &mut self,
        wire: &mut dyn Wire,
        vault: VaultId,
        user: UserId,
    ) -> Result<Vec<EntryId>> {
        self.begin_change(wire, vault)?;
        let log = &self.vaults.get(&vault).ok_or(Error::NotFound)?.log;
        let could_read = log.members.get(&user) != Some(&Role::Recovery);
        self.change_vault(wire, vault, Edit::Remove(user))?;
        // They're out, whatever goes wrong from here.
        let synced = self.sync(wire);
        if !could_read {
            return synced.map(|_| Vec::new());
        }
        let all = self.list();
        let all = all.iter().filter(|l| l.vault == vault);
        let ids: Vec<EntryId> = all.map(|l| l.id).collect();
        self.remember_seen(&ids)?;
        synced.map(|_| ids)
    }

    /// Entries that someone who's no longer meant to could still know: they
    /// were removed from the vault, or it moved out of one with other people
    /// in it. Each stays until its secrets change, or until
    /// [`Session::forget_seen`]. Only this device knows.
    ///
    /// # Errors
    /// If one can't be opened.
    pub fn seen(&self) -> Result<Vec<EntryId>> {
        let mut found = Vec::new();
        let live: BTreeSet<EntryId> = self.list().iter().map(|l| l.id).collect();
        let seen = self.read_seen().into_iter();
        for (id, saw) in seen.filter(|(id, _)| live.contains(id)) {
            match self.entry(id) {
                Ok(e) if still_has(&e, saw) => found.push(id),
                Ok(_) | Err(Error::NotFound) => {}
                Err(e) => return Err(e),
            }
        }
        Ok(found)
    }

    /// Stop [`Session::seen`] from giving this one, because nothing in it can
    /// be changed, or needs to be.
    ///
    /// # Errors
    /// As [`Session::set_setting`].
    pub fn forget_seen(&mut self, id: EntryId) -> Result<()> {
        let mut seen = self.read_seen();
        seen.remove(&id);
        self.keep_seen(&seen)
    }

    pub(super) fn remember_seen(&mut self, ids: &[EntryId]) -> Result<()> {
        let mut seen = self.read_seen();
        for id in ids {
            // What doesn't open here can't be changed here either.
            if let Some(saw) = self.entry(*id).ok().as_ref().and_then(main_secret) {
                seen.insert(*id, saw);
            }
        }
        self.keep_seen(&seen)
    }

    fn keep_seen(&mut self, seen: &BTreeMap<EntryId, Saw>) -> Result<()> {
        // Those that were changed or deleted forever needn't be kept.
        let list: Vec<Value> = seen
            .iter()
            .filter(|(id, _)| self.entries.contains_key(id))
            .map(|(id, (f, dot))| {
                Value::Array(vec![
                    Value::bytes(&id.0),
                    Value::Uint(*f),
                    Value::Uint(dot.number),
                    Value::bytes(&dot.device.0),
                ])
            })
            .collect();
        let empty = list.is_empty();
        let v = Value::Array(list).encode();
        self.set_kept(SEEN, if empty { &[] } else { &v })
    }

    fn read_seen(&self) -> BTreeMap<EntryId, Saw> {
        let read = || {
            let v = self.kept(SEEN).ok()??;
            let v = Value::decode(&Blob::from(v.as_slice())).ok()?;
            let all = v.as_array()?.iter().filter_map(|v| {
                let [id, f, number, device] = v.as_array()? else {
                    return None;
                };
                let dot = Dot {
                    number: number.as_uint()?,
                    device: DeviceId::try_from(device.as_bytes()?).ok()?,
                };
                let id = EntryId::try_from(id.as_bytes()?).ok()?;
                Some((id, (f.as_uint()?, dot)))
            });
            Some(all.collect())
        };
        read().unwrap_or_default()
    }

    /// Give a shared vault another name.
    ///
    /// # Errors
    /// As [`Session::share`].
    pub fn rename_vault(&mut self, wire: &mut dyn Wire, vault: VaultId, name: &str) -> Result<()> {
        self.begin_change(wire, vault)?;
        self.change_vault(wire, vault, Edit::Rename(name))?;
        self.sync(wire).map(drop)
    }

    /// Move an entry to another vault. Its earlier passwords stay behind, for
    /// 30 days, in the vault it came from.
    ///
    /// # Errors
    /// As [`Session::add`].
    pub fn move_entry(&mut self, id: EntryId, to: VaultId) -> Result<EntryId> {
        if self.entries.get(&id).ok_or(Error::NotFound)?.vault == to {
            return Ok(id);
        }
        let taken = self.take(id)?;
        let new = self.put(to, taken)?;
        self.delete(id)?;
        Ok(new.entry)
    }

    /// What goes along when an entry moves. It isn't deleted yet.
    pub(super) fn take(&self, id: EntryId) -> Result<Taken> {
        let from = self.entries.get(&id).ok_or(Error::NotFound)?.vault;
        if self.needs_choice(id)? {
            return Err(Error::Refused("choice".into()));
        }
        if self.left.contains(&from) {
            return Err(Error::ReadOnly);
        }
        let entry = self.entry(id)?;
        // Another person's program may have written fields this one doesn't
        // know, so all are carried over but those the editor sets itself.
        let all = entry.summary.fields.iter().chain(&entry.secrets.fields);
        // Of two counts the higher one goes along, or a code would come twice.
        let used = onetime::recipe(&entry.secrets).and_then(|r| match r.moves {
            Moves::Count(n) => Some(onetime::used(&r.secret, n)),
            Moves::Time(_) => None,
        });
        Ok(Taken {
            fields: all
                .filter(|(f, _)| !field::own(**f))
                .filter_map(|(f, sets)| sets.first().map(|s| (*f, s)))
                .map(|(f, s)| match &used {
                    Some(n) if f == field::CODE_COUNT => (f, s.time, n.clone()),
                    _ => (f, s.time, s.value.clone()),
                })
                .collect(),
            was_seen: self.is_shared(from) || self.read_seen().contains_key(&id),
        })
    }

    /// Add an entry that was taken from another vault.
    pub(super) fn put(&mut self, to: VaultId, taken: Taken) -> Result<Undo> {
        let new = self.add(to, |e| {
            for (f, time, value) in taken.fields {
                e.at(time);
                e.set(f, value);
            }
            e.at(now());
        })?;
        if taken.was_seen {
            self.remember_seen(&[new.entry])?;
        }
        Ok(new)
    }

    /// Whether anybody else can read a vault.
    pub(super) fn is_shared(&self, vault: VaultId) -> bool {
        self.vaults.get(&vault).is_some_and(|v| {
            let mut all = v.log.members.iter();
            all.any(|(u, r)| *u != self.user && *r != Role::Recovery)
        })
    }

    /// Statements about members are only made on top of everything else.
    fn begin_change(&mut self, wire: &mut dyn Wire, vault: VaultId) -> Result<()> {
        if self.link()?.is_none() {
            return Err(Error::NoServer);
        }
        self.sync(wire)?;
        if let Some(why) = self.stopped.get(&vault) {
            return Err(Error::Storage(why.clone()));
        }
        let log = &self.vaults.get(&vault).ok_or(Error::NotFound)?.log;
        if self.left.contains(&vault) || log.members.get(&self.user) != Some(&Role::Owner) {
            return Err(Error::ReadOnly);
        }
        Ok(())
    }

    fn change_vault(&mut self, wire: &mut dyn Wire, vault: VaultId, edit: Edit<'_>) -> Result<()> {
        let token = self.token_for(wire)?;
        let (_, keys) = self.device.as_ref().ok_or(Error::ReadOnly)?;
        let state = self.vaults.get_mut(&vault).ok_or(Error::NotFound)?;
        let item = keyring::change_vault(&state.log, &mut state.keys, &self.people, keys, edit)?;
        // Our own mistakes should be found here, not by everyone else.
        state.log.clone().apply(&item, &self.people, false)?;
        post(wire, &token, vault, &item)
    }

    /// Someone who removed a device has a new user key. If a vault's keys are
    /// still sealed to the old one, that device could go on reading, so the
    /// vault gets a new key. Returns whether there was nothing to do.
    pub(super) fn renew_keys(&mut self, wire: &mut dyn Wire) -> Result<bool> {
        let stale: Vec<VaultId> = self
            .vaults
            .iter()
            .filter(|(id, v)| {
                let mine = v.log.members.get(&self.user);
                !self.left.contains(id)
                    && !self.stopped.contains_key(id)
                    && matches!(mine, Some(Role::Owner | Role::Member))
                    && v.log.keys.iter().any(|(u, (_, k))| {
                        self.people
                            .get(u)
                            .is_some_and(|p| p.key_number > k.user_key_number)
                    })
            })
            .map(|(id, _)| *id)
            .collect();
        for id in &stale {
            match self.change_vault(wire, *id, Edit::NewKey) {
                // If someone else did it first, the next fetch shows it.
                Ok(()) | Err(Error::Refused(_)) => {}
                Err(e) => return Err(e),
            }
        }
        Ok(stale.is_empty())
    }

    /// Whether only this person can write in a vault.
    pub(super) fn is_own(&self, id: VaultId) -> bool {
        self.vaults
            .get(&id)
            .is_none_or(|v| is_alone(&v.log, self.user))
    }

    /// When each vault was first seen here, counted in times that any came.
    pub(super) fn read_arrived(&self) -> BTreeMap<VaultId, u64> {
        let read = || {
            let v = self.kept(ARRIVED).ok()??;
            let v = Value::decode(&Blob::from(v.as_slice())).ok()?;
            let all = v.as_array()?.iter().filter_map(|v| {
                let [id, when] = v.as_array()? else {
                    return None;
                };
                Some((VaultId::try_from(id.as_bytes()?).ok()?, when.as_uint()?))
            });
            Some(all.collect())
        };
        read().unwrap_or_default()
    }

    /// Remember the vaults that weren't here before.
    pub(super) fn note_arrivals(&mut self) -> Result<()> {
        let new: Vec<VaultId> = self.vaults.keys().copied().collect();
        let new: Vec<VaultId> = new
            .into_iter()
            .filter(|v| !self.arrived.contains_key(v))
            .collect();
        if new.is_empty() {
            return Ok(());
        }
        let last = self.arrived.values().copied().max().unwrap_or(0);
        let now = last.saturating_add(1);
        self.arrived.extend(new.into_iter().map(|v| (v, now)));
        // A saved copy or a filling extension can't write it down.
        if self.local.is_none() || self.db.only_reads()? {
            return Ok(());
        }
        let all = self.arrived.iter();
        let all = all.map(|(v, n)| Value::Array(vec![Value::bytes(&v.0), Value::Uint(*n)]));
        let all = Value::Array(all.collect()).encode();
        self.set_kept(ARRIVED, &all)
    }

    pub(super) fn read_left(&self) -> BTreeSet<VaultId> {
        let read = || {
            let v = self.kept(LEFT).ok()??;
            let v = Value::decode(&Blob::from(v.as_slice())).ok()?;
            let ids = v.as_array()?.iter();
            Some(
                ids.filter_map(|v| VaultId::try_from(v.as_bytes()?).ok())
                    .collect(),
            )
        };
        read().unwrap_or_default()
    }

    pub(super) fn keep_left(&mut self, left: BTreeSet<VaultId>) -> Result<()> {
        if left != self.left {
            let ids = left.iter().map(|v| Value::bytes(&v.0)).collect();
            let empty = left.is_empty();
            let v = Value::Array(ids).encode();
            self.set_kept(LEFT, if empty { &[] } else { &v })?;
            self.left = left;
        }
        Ok(())
    }

    /// Who last changed an entry's password, or the entry if it has none, when
    /// that was somebody else. The name is empty for someone without one.
    #[must_use]
    pub fn changed_by(&self, id: EntryId) -> Option<String> {
        let summary = self.summary(id).ok()?;
        let of = |f| summary.fields.get(&f).and_then(|sets| sets.first());
        let device = of(field::PASSWORD_CHANGED)
            .or_else(|| of(field::CHANGED))?
            .dot
            .device;
        let (who, _) = self
            .people
            .iter()
            .find(|(_, p)| p.devices.contains_key(&device) || p.removed.contains_key(&device))?;
        (*who != self.user).then(|| self.names().remove(who).unwrap_or_default())
    }

    /// What this person calls others.
    fn names(&self) -> BTreeMap<UserId, String> {
        let read = || {
            let v = self.setting(NAMES).ok()??;
            let mut m = Fields::decode(&Blob::from(v.as_slice())).ok()?;
            let list = m.list(1).ok()?;
            Some(
                list.iter()
                    .filter_map(|v| {
                        let [u, n] = v.as_array()? else {
                            return None;
                        };
                        let u = UserId::try_from(u.as_bytes()?).ok()?;
                        Some((u, n.as_text()?.to_owned()))
                    })
                    .collect(),
            )
        };
        read().unwrap_or_default()
    }

    /// Remember what this person calls someone.
    ///
    /// # Errors
    /// As [`Session::set_setting`].
    pub fn set_name(&mut self, user: UserId, name: &str) -> Result<()> {
        let mut names = self.names();
        names.insert(user, name.chars().take(80).collect());
        let list = names
            .iter()
            .map(|(u, n)| Value::Array(vec![Value::bytes(&u.0), Value::text(n)]))
            .collect();
        let v = Value::Map(BTreeMap::from([(1, Value::Array(list))])).encode();
        self.set_setting(NAMES, &v)
    }
}
