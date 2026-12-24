//! Vaults that several people are in.

use super::sync::{Wire, call, follow, hex};
use super::*;
use crate::keyring::Edit;
use vault_model::cbor::Fields;
use vault_verify::{DeviceType, Role};

/// What people read out to each other is this much of a user ID: 100 bits.
const CODE_LETTERS: usize = 24;
const LEFT: &str = "left";
const NAMES: &str = "names";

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

    /// Every vault this person is in, the private one first.
    #[must_use]
    pub fn vaults(&self) -> Vec<VaultInfo> {
        let names = self.names();
        let mut all: Vec<VaultInfo> = self
            .vaults
            .iter()
            .map(|(id, v)| VaultInfo {
                id: *id,
                name: keyring::vault_name(&v.log, &v.keys),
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
        if members.contains_key(&who.id) {
            return Err(Error::Exists);
        }
        if who.devices.values().all(|d| d.kind == DeviceType::Recovery) {
            return Err(Error::Refused("role".into()));
        }
        self.change_vault(wire, vault, Edit::Recover(&who))?;
        self.sync(wire)?;
        Ok(who.id)
    }

    /// Shut someone out of a vault. Returns the entries they could see, whose
    /// passwords should be changed.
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
        self.change_vault(wire, vault, Edit::Remove(user))?;
        self.sync(wire)?;
        Ok(self
            .list()
            .iter()
            .filter(|l| l.vault == vault)
            .map(|l| l.id)
            .collect())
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
        let from = self.entries.get(&id).ok_or(Error::NotFound)?.vault;
        if from == to {
            return Ok(id);
        }
        if self.needs_choice(id)? {
            return Err(Error::Refused("choice".into()));
        }
        if self.left.contains(&from) {
            return Err(Error::ReadOnly);
        }
        let entry = self.entry(id)?;
        // Another person's program may have written fields this one doesn't
        // know, so all are carried over but those the editor sets itself.
        let own = [field::CHANGED, field::DELETED, field::PASSWORD_CHANGED];
        let all = entry.summary.fields.iter().chain(&entry.secrets.fields);
        let fields: Vec<(u64, u64, Value)> = all
            .filter(|(f, _)| !own.contains(f))
            .filter_map(|(f, sets)| sets.first().map(|s| (*f, s.time, s.value.clone())))
            .collect();
        let new = self.add(to, |e| {
            for (f, time, value) in fields {
                e.at(time);
                e.set(f, value);
            }
            e.at(now());
        })?;
        self.delete(id)?;
        Ok(new.entry)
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

    pub(super) fn read_left(&self) -> BTreeSet<VaultId> {
        let read = || {
            let v = self.setting(LEFT).ok()??;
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
            self.set_setting(LEFT, if empty { &[] } else { &v })?;
            self.left = left;
        }
        Ok(())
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
