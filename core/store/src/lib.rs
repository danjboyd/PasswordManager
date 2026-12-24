//! Everything the apps do to a vault on one device. Nothing above this crate
//! does cryptography, and nothing below it knows about files.

pub mod copy;
pub mod db;
pub mod generate;
pub mod keyring;
pub mod onetime;
pub mod seal;
pub mod session;

pub use session::{Draft, Listed, Locked, Session, Undo};

/// Why something couldn't be done.
#[derive(Debug)]
pub enum Error {
    /// The passphrase or recovery code is wrong.
    WrongKey,
    /// There is no such entry, vault or file.
    NotFound,
    /// Something is already there.
    Exists,
    /// This vault can be read but not changed, as with a saved copy.
    ReadOnly,
    /// Another program has this vault open.
    InUse,
    /// The file isn't a Vault file, or a newer version made it.
    NotAVault,
    /// Contents that don't open or don't check. Says what was found.
    Damaged(vault_verify::Fault),
    /// An entry would be larger than 64 KiB.
    TooLarge,
    /// The disk or database failed.
    Storage(String),
    /// Cryptography failed for a reason of its own, such as no locked memory.
    Crypto(vault_crypto::Error),
}

impl core::fmt::Display for Error {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::WrongKey => {
                f.write_str("that passphrase or recovery code doesn't open this vault")
            }
            Self::NotFound => f.write_str("not found"),
            Self::Exists => f.write_str("already exists"),
            Self::ReadOnly => f.write_str("this copy can be read but not changed"),
            Self::InUse => f.write_str("this vault is open in another program"),
            Self::NotAVault => f.write_str("this isn't a vault this version can read"),
            Self::Damaged(why) => write!(f, "this vault is damaged: {why}"),
            Self::TooLarge => f.write_str("an entry can't be larger than 64 KiB"),
            Self::Storage(why) => write!(f, "the vault file couldn't be read or written: {why}"),
            Self::Crypto(why) => write!(f, "{why}"),
        }
    }
}

impl std::error::Error for Error {}

impl From<vault_verify::Fault> for Error {
    fn from(f: vault_verify::Fault) -> Self {
        Self::Damaged(f)
    }
}

impl From<vault_model::Error> for Error {
    fn from(e: vault_model::Error) -> Self {
        match e {
            vault_model::Error::TooLarge => Self::TooLarge,
            _ => Self::Damaged(vault_verify::Fault::Malformed),
        }
    }
}

impl From<vault_crypto::Error> for Error {
    fn from(e: vault_crypto::Error) -> Self {
        match e {
            vault_crypto::Error::Decrypt => Self::Damaged(vault_verify::Fault::Forged),
            e => Self::Crypto(e),
        }
    }
}

/// Result alias for this crate.
pub type Result<T> = core::result::Result<T, Error>;

/// Seconds since 1970, for display only.
#[must_use]
pub fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}
