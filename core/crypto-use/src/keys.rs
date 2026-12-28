//! Device, recovery and user keys, and sealing a key to someone.

#[cfg(feature = "device")]
use crate::{DualSigningKey, derive};
use crate::{LockedBuf, Result};
use crypto::e2e::{self, AgentKemSecret};

/// Length of an X-Wing public key.
pub const KEM_PUBLIC_LEN: usize = e2e::PUBLIC_KEY_LEN;
/// What sealing to a public key adds to a message's length.
pub const WRAP_OVERHEAD: usize = e2e::OVERHEAD;

/// An X-Wing private key, held as its 32-byte seed in locked memory.
#[derive(Debug)]
pub struct KemSecret(AgentKemSecret);

impl KemSecret {
    /// A fresh key.
    ///
    /// # Errors
    /// If locked memory runs out.
    pub fn generate() -> Result<Self> {
        AgentKemSecret::generate().map(Self)
    }

    /// Rebuild a key from its stored seed.
    ///
    /// # Errors
    /// If the seed is not 32 bytes.
    pub fn from_seed(seed: &[u8]) -> Result<Self> {
        AgentKemSecret::from_seed(seed).map(Self)
    }

    /// The seed, for storing under another key. Keep the borrow short.
    #[must_use]
    pub fn expose_seed(&self) -> &[u8] {
        self.0.expose_seed()
    }

    /// The public key others seal to.
    ///
    /// # Errors
    /// If the key is unusable.
    pub fn public(&self) -> Result<Vec<u8>> {
        self.0.public_key()
    }

    /// Open something sealed with [`seal_to`] under the same context.
    ///
    /// # Errors
    /// [`crate::Error::Decrypt`] if it was changed or meant for someone else.
    pub fn open(&self, context: &[u8], blob: &[u8]) -> Result<LockedBuf> {
        e2e::open_with(&self.0, context, blob)
    }
}

/// Seal `plaintext` to a public key: X-Wing, HKDF-SHA-512, XChaCha20-Poly1305.
/// `context` must start with its own label.
///
/// # Errors
/// If the public key is malformed or the plaintext is empty.
pub fn seal_to(public: &[u8], context: &[u8], plaintext: &[u8]) -> Result<Vec<u8>> {
    e2e::seal_to(public, context, plaintext)
}

/// Check that a public key is one [`seal_to`] accepts.
///
/// # Errors
/// If it is malformed.
pub fn check_public(public: &[u8]) -> Result<()> {
    e2e::check_public_key(public)
}

/// One device's private keys: signing and opening.
#[cfg(feature = "device")]
#[derive(Debug)]
pub struct DeviceKeys {
    /// Signs revisions and statements.
    pub sign: DualSigningKey,
    /// Opens keys sealed to this device.
    pub kem: KemSecret,
}

/// Length of [`DeviceKeys::to_seeds`].
#[cfg(feature = "device")]
pub const DEVICE_SEEDS_LEN: usize = 96;

#[cfg(feature = "device")]
impl DeviceKeys {
    /// Fresh keys for a new device.
    ///
    /// # Errors
    /// If locked memory runs out.
    pub fn generate() -> Result<Self> {
        Ok(Self {
            sign: DualSigningKey::generate()?,
            kem: KemSecret::generate()?,
        })
    }

    /// Rebuild from 96 bytes: signing seeds (64), then the X-Wing seed (32).
    ///
    /// # Errors
    /// If the length is wrong.
    pub fn from_seeds(seeds: &[u8]) -> Result<Self> {
        let (sign, kem) = seeds
            .split_at_checked(crypto::sign::SEED_LEN)
            .ok_or(crate::Error::InvalidKey)?;
        Ok(Self {
            sign: DualSigningKey::from_seeds(sign)?,
            kem: KemSecret::from_seed(kem)?,
        })
    }

    /// The seeds, in locked memory, for storing under the local key.
    ///
    /// # Errors
    /// If locked memory runs out.
    pub fn to_seeds(&self) -> Result<LockedBuf> {
        let mut out = LockedBuf::new(DEVICE_SEEDS_LEN)?;
        let (a, b) = out.as_mut_slice().split_at_mut(crypto::sign::SEED_LEN);
        a.copy_from_slice(self.sign.expose_seeds());
        b.copy_from_slice(self.kem.expose_seed());
        Ok(out)
    }

    /// The recovery code's keys. The code is 160 random bits, so it needs no
    /// stretching.
    ///
    /// # Errors
    /// If the code is not 20 bytes.
    pub fn from_recovery_code(code: &[u8]) -> Result<Self> {
        if code.len() != crate::passphrase::RECOVERY_LEN {
            return Err(crate::Error::InvalidInput);
        }
        let seeds = derive(code, "vault/recovery-keys/v1", &[], DEVICE_SEEDS_LEN)?;
        Self::from_seeds(seeds.as_slice())
    }

    /// Company recovery's keys, from the 32 random bytes that administrators
    /// hold in pieces.
    ///
    /// # Errors
    /// If the secret is not 32 bytes.
    pub fn from_company_secret(secret: &[u8]) -> Result<Self> {
        if secret.len() != 32 {
            return Err(crate::Error::InvalidInput);
        }
        let seeds = derive(secret, "vault/company-recovery/v1", &[], DEVICE_SEEDS_LEN)?;
        Self::from_seeds(seeds.as_slice())
    }
}
