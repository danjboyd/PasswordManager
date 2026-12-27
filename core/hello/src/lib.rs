//! Windows Hello, for unlocking with a face, a finger or the computer's PIN.
//!
//! Windows makes a key for this app and account, and signs with it only after
//! asking the person. It can't encrypt. What that's used for is in
//! `vault_pin::hello`. Everywhere but on Windows there is none.

use zeroize::Zeroizing;

/// Why there's no signature.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Trouble {
    /// The person closed the question, or Windows didn't know them.
    No,
    /// This computer has no Windows Hello, or it isn't set up, or the key is gone.
    Gone,
}

impl core::fmt::Display for Trouble {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str(match self {
            Self::No => "Windows Hello didn't say yes",
            Self::Gone => "Windows Hello isn't set up here",
        })
    }
}

impl core::error::Error for Trouble {}

/// Signs after asking the person. The same bytes must give the same signature.
pub trait Signer {
    /// Ask, and sign. `new` makes the key first if there is none.
    ///
    /// # Errors
    /// [`Trouble`].
    fn sign(&self, bytes: &[u8], new: bool) -> Result<Zeroizing<Vec<u8>>, Trouble>;
}

#[cfg(all(windows, not(feature = "stand-in")))]
mod hello;
#[cfg(all(windows, not(feature = "stand-in")))]
pub use hello::Hello;

#[cfg(feature = "stand-in")]
mod stand_in;
#[cfg(feature = "stand-in")]
pub use stand_in::Hello;

#[cfg(not(any(windows, feature = "stand-in")))]
mod none {
    use super::{Signer, Trouble, Zeroizing};

    /// No Windows Hello. It can't be made.
    #[derive(Clone, Copy, Debug)]
    pub enum Hello {}

    impl Hello {
        /// There is none here.
        #[must_use]
        pub const fn find() -> Option<Self> {
            None
        }
        /// Forget the key.
        pub const fn forget(self) {}
    }

    impl Signer for Hello {
        fn sign(&self, _: &[u8], _: bool) -> Result<Zeroizing<Vec<u8>>, Trouble> {
            match *self {}
        }
    }
}
#[cfg(not(any(windows, feature = "stand-in")))]
pub use none::Hello;
