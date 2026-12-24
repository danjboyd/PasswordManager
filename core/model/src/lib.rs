//! What an entry is, how it is written down, and what happens when two
//! devices change it apart. See `format/FORMAT.md`, sections 2 to 4.

pub mod blob;
pub mod cbor;
pub mod entry;
pub mod id;
pub mod merge;
pub mod pad;
#[cfg(any(test, feature = "sim"))]
pub mod sim;

pub use blob::Blob;
pub use cbor::Value;
pub use entry::{Change, Entry, Kind, Secrets, Summary, field};
pub use id::{DeviceId, EntryId, RevisionId, UserId, VaultId};

/// Why some bytes are not what they claim to be, or a change can't be made.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    /// Not the deterministic CBOR this format uses.
    Encoding,
    /// Valid CBOR that breaks a rule of the format.
    Structure,
    /// An entry would be larger than 64 KiB.
    TooLarge,
}

impl core::fmt::Display for Error {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str(match self {
            Self::Encoding => "malformed encoding",
            Self::Structure => "breaks a rule of the format",
            Self::TooLarge => "the entry is larger than 64 KiB",
        })
    }
}

impl std::error::Error for Error {}

/// Result alias for this crate.
pub type Result<T> = core::result::Result<T, Error>;
