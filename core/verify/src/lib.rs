//! Checks that need no secret: signatures, hash chains and membership. The
//! apps and the server run the same code. See `format/FORMAT.md`, 5 to 8.

pub mod append;
pub mod item;
pub mod people;
pub mod session;
pub mod vault;

pub use append::{Shelf, append};
pub use item::{Header, Item};
pub use people::{Device, DeviceType, UserLog, UserStatement};
pub use vault::{Chain, Role, StatementType, VaultLog, VaultStatement};

/// The only format version there is.
pub const VERSION: u64 = 1;
/// 32 zeros: the hash before the first of anything.
pub const NO_HASH: Hash = [0; 32];

pub use vault_crypto::Hash;

/// What is wrong with something received.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Fault {
    /// The bytes aren't in the format.
    Malformed,
    /// A signature doesn't verify, or contents don't match their hash.
    Forged,
    /// The author wasn't allowed to do this.
    NotAllowed,
    /// A step is missing or repeated in someone's chain.
    Chain,
    /// The log hash differs from our own.
    LogHash,
    /// The change uses a vault key that is no longer, or not yet, current.
    KeyNumber,
    /// Cryptography failed for a reason of its own, such as no locked memory.
    Internal,
}

impl core::fmt::Display for Fault {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str(match self {
            Self::Malformed => "malformed data",
            Self::Forged => "a signature or hash does not match",
            Self::NotAllowed => "the author was not allowed to do this",
            Self::Chain => "a change is missing or repeated",
            Self::LogHash => "the log differs from this device's own",
            Self::KeyNumber => "the vault key is not the current one",
            Self::Internal => "a cryptographic operation failed",
        })
    }
}

impl std::error::Error for Fault {}

impl From<vault_model::Error> for Fault {
    fn from(_: vault_model::Error) -> Self {
        Self::Malformed
    }
}

impl From<vault_crypto::Error> for Fault {
    fn from(e: vault_crypto::Error) -> Self {
        match e {
            vault_crypto::Error::Verify => Self::Forged,
            vault_crypto::Error::InvalidKey | vault_crypto::Error::InvalidInput => Self::Malformed,
            _ => Self::Internal,
        }
    }
}

/// Result alias for this crate.
pub type Result<T> = core::result::Result<T, Fault>;

/// The first 16 bytes of a hash, as an ID.
fn short(h: &Hash) -> [u8; 16] {
    let mut out = [0; 16];
    out.iter_mut().zip(h).for_each(|(o, b)| *o = *b);
    out
}

fn check_signature(public: &[u8], label: &str, message: &[u8], signature: &[u8]) -> Result<()> {
    let public = vault_crypto::DualPublicKey::decode(public)?;
    let signature = vault_crypto::DualSignature::decode(signature).map_err(|_| Fault::Forged)?;
    vault_crypto::verify(&public, label, message, &signature).map_err(Into::into)
}
