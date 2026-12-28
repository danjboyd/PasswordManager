//! Everything the apps do to a vault on one device. Nothing above this crate
//! does cryptography, and nothing below it knows about files.

pub mod company;
pub mod copy;
pub mod db;
pub mod generate;
pub mod keyring;
pub mod onetime;
pub mod pairing;
pub mod seal;
pub mod session;

pub use session::together::{Entries, Place, Together};
pub use session::{Draft, Listed, Locked, Session, Undo};
pub use vault_verify::Fault;

/// Why something couldn't be done.
#[derive(Debug)]
pub enum Error {
    /// The passphrase or recovery code is wrong.
    WrongKey,
    /// The PIN won't do this time, only the passphrase: the computer was
    /// restarted, or too many wrong ones were typed.
    PinOver,
    /// A PIN has at least 6 characters.
    TooShort,
    /// This computer has no security chip that this program may use.
    NoChip,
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
    /// The server couldn't be reached. Says why.
    Offline(String),
    /// The server broke the rules, so nothing it sent was kept.
    BadServer(vault_verify::Fault),
    /// The server refused. Holds its code, such as `auth` or `not-found`.
    Refused(String),
    /// The server has less than before, as after a restored backup. An owner
    /// must confirm that. Holds how many changes it has lost.
    Restored(u64),
    /// Someone was removed from this person's list of devices here while the
    /// server's list also changed, so the two can't be joined.
    Diverged,
    /// A server or a file showed a list of devices that this recovery code
    /// never signed, so it may not be this person's.
    Unvouched,
    /// This device was removed from the person's list.
    Removed,
    /// Devices were added to the person's list just before one was to be
    /// removed. Look at the list again first: the one to remove may have added them.
    NewDevices,
    /// This vault has no server, or the change needs one that is reachable.
    NoServer,
    /// Cryptography failed for a reason of its own, such as no locked memory.
    Crypto(vault_crypto::Error),
}

impl core::fmt::Display for Error {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::WrongKey => {
                f.write_str("that passphrase or recovery code doesn't open this vault")
            }
            Self::PinOver => f.write_str("type the passphrase this time"),
            Self::TooShort => f.write_str("a PIN has at least 6 characters"),
            Self::NoChip => f.write_str("this computer has no security chip that can check a PIN"),
            Self::NotFound => f.write_str("not found"),
            Self::Exists => f.write_str("already exists"),
            Self::ReadOnly => f.write_str("this copy can be read but not changed"),
            Self::InUse => f.write_str("this vault is open in another program"),
            Self::NotAVault => f.write_str("this isn't a vault this version can read"),
            Self::Damaged(why) => write!(f, "this vault is damaged: {why}"),
            Self::TooLarge => f.write_str("an entry can't be larger than 64 KiB"),
            Self::Storage(why) => write!(f, "the vault file couldn't be read or written: {why}"),
            Self::Offline(why) => write!(f, "the server couldn't be reached: {why}"),
            Self::BadServer(why) => write!(
                f,
                "the server sent something wrong, so syncing stopped: {why}"
            ),
            Self::Refused(code) if code == "full" => f.write_str(
                "your space on the server is full. Its administrator can allow more with: \
                 vaultserver policy person-megabytes",
            ),
            Self::Refused(code) if code == "sign-in" => f.write_str(
                "it's time to sign in to your work account again. Until then nothing syncs. \
                 With the command, that's: vault sign-in",
            ),
            Self::Refused(code) if code == "another-server" => f.write_str(
                "that isn't the server this vault uses. If it's a new machine in its place, its \
                 administrator has to put back a backup there first",
            ),
            Self::Refused(code) if code == "auth" => f.write_str(
                "the server doesn't let this computer in. Perhaps it was removed on another of \
                 yours, or an administrator disabled you",
            ),
            Self::Refused(code) if code == "own-certificate" => f.write_str(
                "your server had a certificate of its own, and what answers now has another kind",
            ),
            Self::Refused(code) if code == "linked" => f.write_str(
                "that work account goes with another vault on this server, or this vault with \
                 another account. If you lost the other vault, ask the administrator for: \
                 vaultserver unlink",
            ),
            Self::Refused(code) if code == "sign-in-admission-denied" => {
                f.write_str("the server doesn't accept that account")
            }
            Self::Refused(code) if code == "send-elsewhere" => f.write_str(
                "that code is from another server than this vault's, so nothing was sent",
            ),
            Self::Refused(code) if code == "send-key" => {
                write!(f, "{}", vault_send::Error::WrongKey)
            }
            Self::Refused(code) if code == "send-choice" => {
                f.write_str("two devices changed this password. Choose one first, then send it")
            }
            Self::Refused(code) => write!(f, "the server refused: {code}"),
            Self::Restored(n) => write!(
                f,
                "the server is missing {n} changes it had before, as after a restored backup"
            ),
            Self::Diverged => f.write_str(
                "a device was removed here while your list of devices also changed on the server, \
                 so they can't be joined. Export this vault, pair this computer as a new one, \
                 and import the file there",
            ),
            Self::Unvouched => f.write_str(
                "this recovery code can't show that this vault is yours, so it wasn't used. It may \
                 have been added again after a change on two computers. If not, someone may have \
                 put another vault in place of yours",
            ),
            Self::Removed => f.write_str("this device was removed from your list of devices"),
            Self::NewDevices => f.write_str(
                "your list of devices has just grown, so nothing was removed. Look at it again: \
                 a lost computer may have let others in",
            ),
            Self::NoServer => f.write_str("this needs a connection to your server"),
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
