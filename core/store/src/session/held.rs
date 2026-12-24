//! Unlocking with a key that this device's secure hardware holds, for a face
//! or a fingerprint, and reading a vault beside the app that has it open.
//! See `format/FORMAT.md`, section 11.
//!
//! The key is random and in no file. The app gives it to the hardware, which
//! gives it back only to the person it knows. It opens nothing but this
//! device's local key.

use super::{Locked, Session, context};
use crate::db::{Db, Reads as _};
use crate::{Error, Result};
use std::path::Path;
use vault_crypto::{Key32, LockedBuf};

pub(super) const SLOT: &str = "held";
const HELD_LABEL: &[u8] = b"vault/held-key/v1";

impl Locked {
    /// Open a vault file to read it, though another program may have it open.
    ///
    /// # Errors
    /// [`Error::NotFound`], [`Error::NotAVault`], or [`Error::InUse`] if
    /// something was being written just now.
    pub fn open_to_read(path: &Path) -> Result<Self> {
        Self::from_db(Db::open_to_read(path)?)
    }

    /// Whether a held key may open it.
    ///
    /// # Errors
    /// If the file can't be read.
    pub fn takes_held(&self) -> Result<bool> {
        Ok(self.db.meta(SLOT)?.is_some_and(|s| !s.is_empty()))
    }

    /// Unlock with the key that the hardware held. If it's an old one, the
    /// locked vault comes back with the error.
    ///
    /// # Errors
    /// [`Error::WrongKey`], or anything wrong with the file.
    #[allow(clippy::result_large_err)]
    pub fn unlock_with_held(self, key: &[u8]) -> core::result::Result<Session, (Self, Error)> {
        let local = || -> Result<Key32> {
            let sealed = self.db.meta(SLOT)?.unwrap_or_default();
            let local = vault_crypto::open(key, &context(HELD_LABEL, self.user), &sealed)
                .map_err(|_| Error::WrongKey)?;
            Ok(Key32::from_slice(local.as_slice())?)
        };
        match local() {
            Ok(local) => self.load(local),
            Err(e) => Err((self, e)),
        }
    }

    /// Unlock with the local key itself, which the main file keeps for others.
    #[allow(clippy::result_large_err)]
    pub(super) fn unlock_with_local(
        self,
        local: &[u8],
    ) -> core::result::Result<Session, (Self, Error)> {
        match Key32::from_slice(local) {
            Ok(local) => self.load(local),
            Err(e) => Err((self, e.into())),
        }
    }
}

impl Session {
    /// Make a new key for the hardware to hold, in place of any other.
    ///
    /// # Errors
    /// [`Error::ReadOnly`], or if it can't be written.
    pub fn hold(&mut self) -> Result<LockedBuf> {
        let local = self.local.as_ref().ok_or(Error::ReadOnly)?;
        let key = Key32::generate()?;
        let sealed = vault_crypto::seal(
            key.expose(),
            &context(HELD_LABEL, self.user),
            local.expose(),
        )?;
        let tx = self.db.begin()?;
        tx.set_meta(SLOT, &sealed)?;
        tx.commit()?;
        Ok(LockedBuf::from_slice(key.expose()).map_err(vault_crypto::Error::from)?)
    }

    /// Whether the hardware may hold a key for this vault.
    ///
    /// # Errors
    /// If the file can't be read.
    pub fn is_held(&self) -> Result<bool> {
        Ok(self.db.meta(SLOT)?.is_some_and(|s| !s.is_empty()))
    }

    /// Go back to the passphrase alone.
    ///
    /// # Errors
    /// If it can't be written.
    pub fn let_go(&mut self) -> Result<()> {
        let tx = self.db.begin()?;
        tx.set_meta(SLOT, &[])?;
        tx.commit()
    }
}
