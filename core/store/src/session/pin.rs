//! Unlocking with a PIN that this computer's security chip checks.
//! See `format/FORMAT.md`, section 10.
//!
//! The chip holds a random key and gives it only for the right PIN. After
//! wrong ones it stops answering, so a short PIN is enough. It forgets the key
//! whenever the computer starts, and then only the passphrase opens the vault.
//! The PIN is never the only way in, and nothing that opens the vault is in the
//! file.
//!
//! The chip can be told to start counting again by any program that may use it,
//! unless an administrator gave it a password against that. So the PIN is for
//! people at this computer, and not against programs that already run here.

use super::{LOCAL_KEY_LABEL, Locked, Session, context, put_setting};
use crate::db::Reads as _;
use crate::{Error, Result};
use vault_crypto::passphrase::{Cost, SALT_LEN, stretch};
use vault_crypto::{Key32, LockedBuf, rng};
use vault_model::{Blob, Value};
use vault_verify::Fault;

pub(super) const SLOT: &str = "pin";
/// The stretched PIN, among the sealed settings, to set it again after a restart.
const KEPT: &str = "pin";
const PIN_LABEL: &[u8] = b"vault/pin/v1";
/// The least characters in a PIN.
pub const SHORTEST: usize = 6;
/// After so many wrong ones in a row, only the passphrase will do.
pub const TRIES: u64 = 5;

/// Why the chip didn't give the key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChipError {
    /// The PIN is wrong.
    Wrong,
    /// It has seen too many wrong ones, here or from another program.
    Tired,
    /// It no longer knows the key, or isn't there.
    Gone,
}

/// A security chip. `core/pin` has the real one.
pub trait Chip {
    /// Something that changes when the computer restarts. It isn't secret.
    fn boot(&self) -> Vec<u8>;
    /// Have it keep `secret` until the restart, for whoever has `auth`. Gives
    /// what it needs to be handed back.
    ///
    /// # Errors
    /// [`ChipError::Gone`].
    fn keep(&mut self, auth: &[u8], secret: &[u8]) -> core::result::Result<Vec<u8>, ChipError>;
    /// Get it back.
    ///
    /// # Errors
    /// Any [`ChipError`].
    fn give(
        &mut self,
        auth: &[u8],
        kept: &[u8],
    ) -> core::result::Result<vault_crypto::LockedBuf, ChipError>;
}

struct Slot {
    salt: [u8; SALT_LEN],
    boot: Vec<u8>,
    /// Wrong ones since the last right one.
    wrong: u64,
    kept: Vec<u8>,
    /// The local key, under the chip's.
    sealed: Vec<u8>,
}

impl Slot {
    fn read(b: Vec<u8>) -> Result<Option<Self>> {
        if b.is_empty() {
            return Ok(None);
        }
        let v = Value::decode(&Blob::from(b))?;
        let read = || {
            let [salt, boot, wrong, kept, sealed] = v.as_array()? else {
                return None;
            };
            Some(Self {
                salt: salt.as_bytes()?.try_into().ok()?,
                boot: boot.as_bytes()?.to_vec(),
                wrong: wrong.as_uint()?,
                kept: kept.as_bytes()?.to_vec(),
                sealed: sealed.as_bytes()?.to_vec(),
            })
        };
        read().map(Some).ok_or_else(|| Fault::Malformed.into())
    }

    fn write(&self) -> Vec<u8> {
        Value::Array(vec![
            Value::bytes(&self.salt),
            Value::bytes(&self.boot),
            Value::Uint(self.wrong),
            Value::bytes(&self.kept),
            Value::bytes(&self.sealed),
        ])
        .encode()
    }
}

impl Locked {
    fn slot(&self) -> Result<Option<Slot>> {
        Slot::read(self.db.meta(SLOT)?.unwrap_or_default())
    }

    fn put_slot(&mut self, slot: Option<&Slot>) -> Result<()> {
        let tx = self.db.begin()?;
        tx.set_meta(SLOT, &slot.map(Slot::write).unwrap_or_default())?;
        tx.commit()
    }

    /// Whether there may be a PIN for it, before asking the chip.
    ///
    /// # Errors
    /// If the file can't be read.
    pub fn has_slot(&self) -> Result<bool> {
        Ok(self.slot()?.is_some())
    }

    /// Whether a PIN can open it now. After a restart it can't.
    ///
    /// # Errors
    /// If the file can't be read.
    pub fn takes_pin(&self, chip: &impl Chip) -> Result<bool> {
        Ok(self
            .slot()?
            .is_some_and(|s| s.boot == chip.boot() && s.wrong < TRIES))
    }

    fn local_by_pin(&mut self, pin: &[u8], chip: &mut impl Chip) -> Result<Key32> {
        let mut slot = self.slot()?.ok_or(Error::PinOver)?;
        if slot.boot != chip.boot() || slot.wrong >= TRIES {
            self.put_slot(None)?;
            return Err(Error::PinOver);
        }
        let auth = stretch(pin, &slot.salt, Cost::MINIMUM)?;
        // Counted first, so that stopping the program doesn't give a free try.
        slot.wrong += 1;
        self.put_slot(Some(&slot))?;
        match chip.give(auth.as_slice(), &slot.kept) {
            Ok(key) => {
                let aad = context(PIN_LABEL, self.user);
                let local = vault_crypto::open(key.as_slice(), &aad, &slot.sealed)?;
                slot.wrong = 0;
                self.put_slot(Some(&slot))?;
                Ok(Key32::from_slice(local.as_slice())?)
            }
            Err(ChipError::Wrong) if slot.wrong < TRIES => Err(Error::WrongKey),
            Err(_) => {
                self.put_slot(None)?;
                Err(Error::PinOver)
            }
        }
    }

    /// Unlock with the PIN. If it's wrong, the locked vault comes back with
    /// the error.
    ///
    /// # Errors
    /// [`Error::WrongKey`], [`Error::PinOver`] when only the passphrase will
    /// do, or anything wrong with the file.
    #[allow(clippy::result_large_err)]
    pub fn unlock_with_pin(
        mut self,
        pin: &[u8],
        chip: &mut impl Chip,
    ) -> core::result::Result<Session, (Self, Error)> {
        match self.local_by_pin(pin, chip) {
            Ok(local) => self.load(local),
            Err(e) => Err((self, e)),
        }
    }
}

impl Session {
    /// Whether this computer's vault has a PIN, though the chip may have
    /// forgotten it for now.
    ///
    /// # Errors
    /// [`Error::ReadOnly`] or [`Error::Damaged`].
    pub fn has_pin(&self) -> Result<bool> {
        Ok(self.setting(KEPT)?.is_some())
    }

    /// Set a PIN, in place of any other.
    ///
    /// # Errors
    /// [`Error::TooShort`], [`Error::NoChip`], or if it can't be written.
    pub fn set_pin(&mut self, pin: &[u8], chip: &mut impl Chip) -> Result<()> {
        if core::str::from_utf8(pin).map_or(0, |p| p.chars().count()) < SHORTEST {
            return Err(Error::TooShort);
        }
        let salt = rng::array();
        let auth = stretch(pin, &salt, Cost::MINIMUM)?;
        self.hand_over(&salt, &auth, chip)
    }

    /// Go back to the passphrase alone.
    ///
    /// # Errors
    /// [`Error::ReadOnly`], or if it can't be written.
    pub fn drop_pin(&mut self) -> Result<()> {
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let tx = self.db.begin()?;
        put_setting(&tx, local, KEPT, &[])?;
        tx.set_meta(SLOT, &[])?;
        tx.commit()
    }

    /// After unlocking with the passphrase: give the chip its key again if it
    /// forgot it, and forget the wrong tries.
    ///
    /// # Errors
    /// [`Error::NoChip`], or if it can't be written.
    pub fn renew_pin(&mut self, chip: &mut impl Chip) -> Result<()> {
        let Some(kept) = self.setting(KEPT)? else {
            return Ok(());
        };
        let (salt, auth) = kept
            .as_slice()
            .split_first_chunk::<SALT_LEN>()
            .ok_or(Fault::Malformed)?;
        let (salt, auth) = (
            *salt,
            LockedBuf::from_slice(auth).map_err(vault_crypto::Error::from)?,
        );
        self.hand_over(&salt, &auth, chip)
    }

    fn hand_over(
        &mut self,
        salt: &[u8; SALT_LEN],
        auth: &LockedBuf,
        chip: &mut impl Chip,
    ) -> Result<()> {
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let key = Key32::generate()?;
        let kept = chip
            .keep(auth.as_slice(), key.expose())
            .map_err(|_| Error::NoChip)?;
        let slot = Slot {
            salt: *salt,
            boot: chip.boot(),
            wrong: 0,
            kept,
            sealed: vault_crypto::seal(
                key.expose(),
                &context(PIN_LABEL, self.user),
                local.expose(),
            )?,
        };
        let mut again = zeroize::Zeroizing::new(Vec::with_capacity(SALT_LEN + 32));
        again.extend_from_slice(salt);
        again.extend_from_slice(auth.as_slice());
        let tx = self.db.begin()?;
        tx.set_meta(SLOT, &slot.write())?;
        put_setting(&tx, local, KEPT, &again)?;
        tx.commit()
    }
}

// So that the two labels can't be confused by a later change.
const _: () = assert!(PIN_LABEL.len() != LOCAL_KEY_LABEL.len());
