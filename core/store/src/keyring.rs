//! Making people, devices and vaults, and opening the keys sealed to them.
//! See `format/FORMAT.md`, sections 6 and 7.

use crate::{Error, Result};
use std::collections::BTreeMap;
use vault_crypto::keys::{DeviceKeys, KemSecret, seal_to};
use vault_crypto::{
    DualSigningKey, Key32, LockedBuf, derive, key_check, locked, open_unlocked, rng, seal,
};
use vault_model::{DeviceId, UserId, VaultId};
use vault_verify::people::{self, USER_LABEL};
use vault_verify::vault::{self, KEY_CHECK_LABEL, KeyWrap, VAULT_LABEL};
use vault_verify::{
    Device, DeviceType, Fault, Item, NO_HASH, Role, StatementType, UserLog, UserStatement,
    VaultLog, VaultStatement,
};

/// A signed statement: its bytes and its signature.
pub type Signed = (Vec<u8>, Vec<u8>);

fn name_key(user_key: &KemSecret) -> Result<LockedBuf> {
    Ok(derive(
        user_key.expose_seed(),
        "vault/device-name/v1",
        &[],
        32,
    )?)
}

/// The public half of a device, with its name sealed under the user key.
///
/// # Errors
/// If cryptography fails.
pub fn describe(
    keys: &DeviceKeys,
    kind: DeviceType,
    name: &str,
    user_key: &KemSecret,
) -> Result<Device> {
    let signing = keys.sign.public().encode();
    let opening = keys.kem.public()?;
    describe_public(signing, opening, kind, name, user_key)
}

/// [`describe`], for a device whose private keys are elsewhere.
///
/// # Errors
/// If cryptography fails.
pub fn describe_public(
    signing: Vec<u8>,
    opening: Vec<u8>,
    kind: DeviceType,
    name: &str,
    user_key: &KemSecret,
) -> Result<Device> {
    let id = Device::id_for(&signing, &opening);
    let name: String = name.chars().take(80).collect();
    let name = seal(name_key(user_key)?.as_slice(), &id.0, name.as_bytes())?;
    Ok(Device {
        id,
        signing,
        opening,
        kind,
        name,
        vouched: None,
    })
}

/// Have a new recovery code vouch for the person it's for, as they are now.
///
/// # Errors
/// If cryptography fails.
pub fn vouch(code: &mut Device, keys: &DeviceKeys, log: &UserLog) -> Result<()> {
    let message = people::code_message(log.id, &log.last);
    code.vouched = Some(keys.sign.sign(people::CODE_LABEL, &message)?.encode());
    Ok(())
}

/// The ID a device's keys give it.
///
/// # Errors
/// If the keys are unusable.
pub fn device_id(keys: &DeviceKeys) -> Result<DeviceId> {
    Ok(Device::id_for(
        &keys.sign.public().encode(),
        &keys.kem.public()?,
    ))
}

/// A device's name, for people who hold the user key.
///
/// # Errors
/// If the name was sealed under another key.
pub fn device_name(device: &Device, user_key: &KemSecret) -> Result<String> {
    let plain = open_unlocked(name_key(user_key)?.as_slice(), &device.id.0, &device.name)?;
    Ok(String::from_utf8_lossy(&plain).into_owned())
}

fn sign_statement(s: &UserStatement, signer: &DualSigningKey) -> Result<Signed> {
    let bytes = s.encode();
    let signature = signer.sign(USER_LABEL, &bytes)?.encode();
    Ok((bytes, signature))
}

fn wrap_user_key(
    nonce: &[u8; 16],
    number: u64,
    device: &Device,
    user_key: &KemSecret,
) -> Result<Vec<u8>> {
    let context = people::wrap_context(nonce, number, device.id);
    Ok(seal_to(&device.opening, &context, user_key.expose_seed())?)
}

/// Create a person with one device.
///
/// # Errors
/// If cryptography fails.
pub fn create_user(
    keys: &DeviceKeys,
    kind: DeviceType,
    device_name: &str,
) -> Result<(Signed, UserLog, KemSecret)> {
    let user_key = KemSecret::generate()?;
    let nonce = rng::array();
    let device = describe(keys, kind, device_name, &user_key)?;
    let wrap = wrap_user_key(&nonce, 1, &device, &user_key)?;
    let s = UserStatement {
        number: 1,
        previous: NO_HASH,
        author: device.id,
        nonce,
        wraps: BTreeMap::from([(device.id, wrap)]),
        names: BTreeMap::new(),
        added: vec![device],
        removed: Vec::new(),
        key_number: 1,
        key_public: user_key.public()?,
    };
    let signed = sign_statement(&s, &keys.sign)?;
    let log = UserLog::start(&signed.0, &signed.1)?;
    Ok((signed, log, user_key))
}

/// Add a device, or a recovery code, to a person.
///
/// # Errors
/// If cryptography fails, or `signer` isn't one of the person's devices.
pub fn add_device(
    log: &UserLog,
    signer: &DeviceKeys,
    user_key: &KemSecret,
    device: Device,
) -> Result<(Signed, UserLog)> {
    let wrap = wrap_user_key(&log.nonce, log.key_number, &device, user_key)?;
    let s = UserStatement {
        number: log.count.saturating_add(1),
        previous: log.last,
        author: device_id(signer)?,
        nonce: log.nonce,
        wraps: BTreeMap::from([(device.id, wrap)]),
        names: BTreeMap::new(),
        added: vec![device],
        removed: Vec::new(),
        key_number: log.key_number,
        key_public: log.key_public.clone(),
    };
    let signed = sign_statement(&s, &signer.sign)?;
    let after = log.after(&signed.0, &signed.1)?;
    Ok((signed, after))
}

/// Remove devices, which makes a new user key and seals the other devices'
/// names again. `old_key` is the user key until now. The caller then gives that
/// person's vaults new keys too.
///
/// # Errors
/// If cryptography fails, or `signer` isn't one of the person's devices.
pub fn remove_devices(
    log: &UserLog,
    signer: &DeviceKeys,
    old_key: &KemSecret,
    remove: &[DeviceId],
) -> Result<(Signed, UserLog, KemSecret)> {
    let user_key = KemSecret::generate()?;
    let number = log.key_number.saturating_add(1);
    let mut removed = remove.to_vec();
    removed.sort_unstable();
    removed.dedup();
    let mut wraps = BTreeMap::new();
    let mut names = BTreeMap::new();
    let name_key = name_key(&user_key)?;
    for (id, d) in log.devices.iter().filter(|(id, _)| !removed.contains(id)) {
        wraps.insert(*id, wrap_user_key(&log.nonce, number, d, &user_key)?);
        // A name that doesn't open mustn't keep a lost device in.
        let name = device_name(d, old_key).unwrap_or_default();
        names.insert(*id, seal(name_key.as_slice(), &id.0, name.as_bytes())?);
    }
    let s = UserStatement {
        number: log.count.saturating_add(1),
        previous: log.last,
        author: device_id(signer)?,
        nonce: log.nonce,
        added: Vec::new(),
        removed,
        key_number: number,
        key_public: user_key.public()?,
        wraps,
        names,
    };
    let signed = sign_statement(&s, &signer.sign)?;
    let after = log.after(&signed.0, &signed.1)?;
    Ok((signed, after, user_key))
}

/// Open the user key with a device's keys, or the recovery code's.
///
/// # Errors
/// [`Error::WrongKey`] if these keys aren't on the person's list.
pub fn open_user_key(log: &UserLog, keys: &DeviceKeys) -> Result<KemSecret> {
    let id = device_id(keys)?;
    let wrap = log.wraps.get(&id).ok_or(Error::WrongKey)?;
    let context = people::wrap_context(&log.nonce, log.key_number, id);
    let user_key = KemSecret::from_seed(keys.kem.open(&context, wrap)?.as_slice())?;
    // The statement's author may have sealed something other than it claims.
    if user_key.public()? == log.key_public {
        Ok(user_key)
    } else {
        Err(Fault::Forged.into())
    }
}

/// Every key a vault has had, the first at index 0. They share one block of
/// locked memory: a block each would use up what a person may lock.
#[derive(Debug, Default)]
pub struct VaultKeys(Option<LockedBuf>);

impl VaultKeys {
    fn all(&self) -> &[u8] {
        self.0.as_ref().map_or(&[], LockedBuf::as_slice)
    }

    /// The key with this number, counted from 1.
    #[must_use]
    pub fn get(&self, number: u64) -> Option<&[u8]> {
        let i = usize::try_from(number.checked_sub(1)?).ok()?;
        self.all().as_chunks::<32>().0.get(i).map(|k| &k[..])
    }

    /// Forget the keys after this one.
    fn truncate(&mut self, number: u64) -> Result<()> {
        let end = usize::try_from(number.saturating_mul(32)).map_err(|_| Fault::KeyNumber)?;
        if let Some(kept) = self.all().get(..end).filter(|k| k.len() < self.all().len()) {
            let mut less = locked(end)?;
            less.as_mut_slice().copy_from_slice(kept);
            self.0 = Some(less);
        }
        Ok(())
    }

    /// Add a new key.
    ///
    /// # Errors
    /// If locked memory runs out.
    pub fn grow(&mut self) -> Result<()> {
        let old = self.all();
        let mut more = locked(old.len().saturating_add(32))?;
        let (first, last) = more.as_mut_slice().split_at_mut(old.len());
        first.copy_from_slice(old);
        last.copy_from_slice(Key32::generate()?.expose());
        self.0 = Some(more);
        Ok(())
    }
}

fn wrap_vault_keys(
    vault: VaultId,
    number: u64,
    keys: &VaultKeys,
    user: &UserLog,
) -> Result<KeyWrap> {
    let context = vault::wrap_context(vault, number, user.id);
    Ok(KeyWrap {
        user_key_number: user.key_number,
        sealed: seal_to(&user.key_public, &context, keys.all())?,
    })
}

/// Create a vault with one owner.
///
/// # Errors
/// If cryptography fails.
pub fn create_vault(
    owner: &UserLog,
    signer: &DeviceKeys,
    name: Option<&str>,
) -> Result<(Item, VaultId, VaultKeys)> {
    let mut keys = VaultKeys::default();
    keys.grow()?;
    let check = key_check(keys.get(1).ok_or(Error::NotFound)?, KEY_CHECK_LABEL)?;
    let nonce = rng::array();
    let author = device_id(signer)?;
    let id = vault::vault_id(&nonce, author, &check);
    let s = VaultStatement {
        kind: StatementType::Create,
        vault: id,
        previous: NO_HASH,
        author,
        key_number: 1,
        key_check: check,
        members: BTreeMap::from([(owner.id, Role::Owner)]),
        keys: BTreeMap::from([(owner.id, wrap_vault_keys(id, 1, &keys, owner)?)]),
        nonce: Some(nonce),
        restored: None,
        name: name.map(|n| seal_name(id, 1, &keys, n)).transpose()?,
    };
    Ok((sign_vault_statement(&s, signer)?, id, keys))
}

/// A change to who is in a vault, or to its name.
#[derive(Debug, Clone, Copy)]
pub enum Edit<'a> {
    /// A new key for everyone in it.
    NewKey,
    /// Let someone in, or change what they may do.
    Let(&'a UserLog, Role),
    /// Shut someone out. Everyone else gets a new key.
    Remove(UserId),
    /// Another name.
    Rename(&'a str),
    /// As [`Edit::Let`] with [`Role::Owner`], by company recovery.
    Recover(&'a UserLog),
}

/// Make the statement that changes a vault. `keys` grows if it gets a new one.
///
/// # Errors
/// If cryptography fails, or a member's devices aren't known.
pub fn change_vault(
    log: &VaultLog,
    keys: &mut VaultKeys,
    people: &vault::People,
    signer: &DeviceKeys,
    edit: Edit<'_>,
) -> Result<Item> {
    let mut members = log.members.clone();
    let mut name = log.name.clone();
    let mut number = log.key_number;
    let mut key_check = log.key_check;
    let mut wraps = BTreeMap::new();
    // A key made for a change that then failed must not be left in the middle.
    keys.truncate(number)?;
    match edit {
        Edit::NewKey => {}
        Edit::Let(who, role) => {
            members.insert(who.id, role);
            wraps.insert(who.id, wrap_vault_keys(log.id, number, keys, who)?);
        }
        Edit::Recover(who) => {
            members.insert(who.id, Role::Owner);
            wraps.insert(who.id, wrap_vault_keys(log.id, number, keys, who)?);
        }
        Edit::Remove(who) => drop(members.remove(&who).ok_or(Error::NotFound)?),
        Edit::Rename(to) => name = Some(seal_name(log.id, number, keys, to)?),
    }
    if matches!(edit, Edit::NewKey | Edit::Remove(_)) {
        keys.grow()?;
        number = number.saturating_add(1);
        key_check = self::key_check(keys.get(number).ok_or(Error::NotFound)?, KEY_CHECK_LABEL)?;
        for user in members.keys() {
            let person = people.get(user).ok_or(Error::NotFound)?;
            wraps.insert(*user, wrap_vault_keys(log.id, number, keys, person)?);
        }
    }
    let s = VaultStatement {
        kind: if matches!(edit, Edit::Recover(_)) {
            StatementType::Recovered
        } else {
            StatementType::Change
        },
        vault: log.id,
        previous: log.last_statement,
        author: device_id(signer)?,
        key_number: number,
        key_check,
        members,
        keys: wraps,
        nonce: None,
        restored: None,
        name,
    };
    sign_vault_statement(&s, signer)
}

fn vault_name_key(keys: &VaultKeys, number: u64) -> Result<LockedBuf> {
    let key = keys.get(number).ok_or(Fault::KeyNumber)?;
    Ok(derive(key, "vault/vault-name/v1", &[], 32)?)
}

fn seal_name(id: VaultId, number: u64, keys: &VaultKeys, name: &str) -> Result<vault::Name> {
    let key = vault_name_key(keys, number)?;
    let context = vault::name_context(id, number);
    Ok((number, seal(key.as_slice(), &context, name.as_bytes())?))
}

/// A vault's name. Nothing if it has none or it doesn't open.
#[must_use]
pub fn vault_name(log: &VaultLog, keys: &VaultKeys) -> Option<String> {
    let (number, sealed) = log.name.as_ref()?;
    let key = vault_name_key(keys, *number).ok()?;
    let plain = vault_crypto::open(
        key.as_slice(),
        &vault::name_context(log.id, *number),
        sealed,
    );
    String::from_utf8(plain.ok()?.as_slice().to_vec()).ok()
}

fn sign_vault_statement(s: &VaultStatement, signer: &DeviceKeys) -> Result<Item> {
    let statement = s.encode();
    let signature = signer.sign.sign(VAULT_LABEL, &statement)?.encode();
    Ok(Item::Statement {
        statement,
        signature,
    })
}

/// Open the vault keys sealed to a person.
///
/// # Errors
/// [`Error::NotFound`] if they aren't a member, or [`Error::Damaged`].
pub fn open_vault_keys(log: &VaultLog, user: UserId, user_key: &KemSecret) -> Result<VaultKeys> {
    let (number, wrap) = log.keys.get(&user).ok_or(Error::NotFound)?;
    let context = vault::wrap_context(log.id, *number, user);
    let plain = user_key.open(&context, &wrap.sealed)?;
    if plain.len() as u64 != number.saturating_mul(32) {
        return Err(Fault::Malformed.into());
    }
    let keys = VaultKeys(Some(plain));
    let newest = keys.get(*number).ok_or(Fault::Malformed)?;
    if *number == log.key_number && key_check(newest, KEY_CHECK_LABEL)? != log.key_check {
        return Err(Fault::Forged.into());
    }
    Ok(keys)
}
