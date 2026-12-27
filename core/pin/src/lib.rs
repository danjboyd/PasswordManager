//! The computer's security chip, for `vault_store::session::pin`.
//!
//! A TPM 2.0 on Linux, when built with the `tpm` feature. Everywhere else
//! there is none, and the apps offer no PIN. On Windows there's [`hello`].

pub mod hello;

#[cfg(all(target_os = "linux", feature = "tpm"))]
mod tpm;
#[cfg(all(target_os = "linux", feature = "tpm"))]
pub use tpm::Tpm;

#[cfg(not(all(target_os = "linux", feature = "tpm")))]
mod none {
    use vault_store::session::pin::{Chip, ChipError};

    /// No chip. It can't be made.
    #[derive(Debug)]
    pub enum Tpm {}

    impl Tpm {
        /// There is none here.
        #[must_use]
        pub const fn find() -> Option<Self> {
            None
        }
    }

    impl Chip for Tpm {
        fn boot(&self) -> Vec<u8> {
            match *self {}
        }
        fn keep(&mut self, _: &[u8], _: &[u8]) -> Result<Vec<u8>, ChipError> {
            match *self {}
        }
        fn give(&mut self, _: &[u8], _: &[u8]) -> Result<vault_crypto::LockedBuf, ChipError> {
            match *self {}
        }
    }
}
#[cfg(not(all(target_os = "linux", feature = "tpm")))]
pub use none::Tpm;
