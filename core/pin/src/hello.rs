//! Unlocking with Windows Hello, after the passphrase was typed once since the
//! app started.
//!
//! Windows Hello signs and can't encrypt. So the held key
//! (`vault_store::session`, `hold`) waits in this program's memory, encrypted
//! under a key that's made from Windows Hello's signature of a random number.
//! Nothing of it is written anywhere, least of all to Windows' own store of
//! passwords: any program of the same person can read that without a question.
//! When the app ends, it's gone, and the passphrase is needed again.
//!
//! A signature by RSA with PKCS #1 v1.5, which is what Windows Hello makes, is
//! the same every time. If it ever weren't, the passphrase goes on working.

use vault_crypto::LockedBuf;
pub use vault_hello::{Hello, Signer, Trouble};

const LABEL: &str = "vault/hello/v1";

/// The held key while the vault is locked. By itself it opens nothing.
pub struct Waiting {
    asked: [u8; 32],
    sealed: Vec<u8>,
}

impl core::fmt::Debug for Waiting {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Waiting").finish_non_exhaustive()
    }
}

impl Waiting {
    /// Ask once, and keep `key` for the next time.
    ///
    /// # Errors
    /// [`Trouble`].
    pub fn new(key: &[u8], signer: &impl Signer) -> Result<Self, Trouble> {
        let random = vault_crypto::Key32::generate().map_err(|_| Trouble::Gone)?;
        // Not secret: Windows sees it. It only has to be new.
        let mut asked = [0; 32];
        asked.copy_from_slice(random.expose());
        let sealed = vault_crypto::seal(
            Self::under(&asked, signer, true)?.as_slice(),
            LABEL.as_bytes(),
            key,
        )
        .map_err(|_| Trouble::Gone)?;
        Ok(Self { asked, sealed })
    }

    /// Ask again, and give the key back.
    ///
    /// # Errors
    /// [`Trouble`]. [`Trouble::Gone`] if the signature isn't the same: then
    /// this never opens again.
    pub fn key(&self, signer: &impl Signer) -> Result<LockedBuf, Trouble> {
        let under = Self::under(&self.asked, signer, false)?;
        vault_crypto::open(under.as_slice(), LABEL.as_bytes(), &self.sealed)
            .map_err(|_| Trouble::Gone)
    }

    fn under(asked: &[u8; 32], signer: &impl Signer, new: bool) -> Result<LockedBuf, Trouble> {
        let mut what = LABEL.as_bytes().to_vec();
        what.extend_from_slice(asked);
        let signed = signer.sign(&what, new)?;
        vault_crypto::derive(&signed, LABEL, &[asked], 32).map_err(|_| Trouble::Gone)
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;
    use std::cell::Cell;
    use zeroize::Zeroizing;

    /// Signs like Windows Hello: the same bytes give the same signature.
    struct Fake {
        secret: u8,
        says: Cell<Result<(), Trouble>>,
        asked: Cell<u32>,
    }

    impl Fake {
        fn new(secret: u8) -> Self {
            Self {
                secret,
                says: Cell::new(Ok(())),
                asked: Cell::new(0),
            }
        }
    }

    impl Signer for Fake {
        fn sign(&self, bytes: &[u8], _: bool) -> Result<Zeroizing<Vec<u8>>, Trouble> {
            self.asked.set(self.asked.get() + 1);
            self.says.get()?;
            Ok(Zeroizing::new(
                vault_crypto::derive(&[self.secret; 32], "test", &[bytes], 64)
                    .unwrap()
                    .as_slice()
                    .repeat(4),
            ))
        }
    }

    const KEY: [u8; 32] = [7; 32];

    #[test]
    fn it_asks_every_time_and_gives_the_key_back() {
        let hello = Fake::new(1);
        let w = Waiting::new(&KEY, &hello).unwrap();
        for n in 2..5 {
            assert_eq!(w.key(&hello).unwrap().as_slice(), KEY);
            assert_eq!(hello.asked.get(), n);
        }
    }

    #[test]
    fn a_no_gives_nothing_and_the_next_yes_does() {
        let hello = Fake::new(1);
        let w = Waiting::new(&KEY, &hello).unwrap();
        hello.says.set(Err(Trouble::No));
        assert_eq!(w.key(&hello).unwrap_err(), Trouble::No);
        assert_eq!(Waiting::new(&KEY, &hello).unwrap_err(), Trouble::No);
        hello.says.set(Ok(()));
        assert_eq!(w.key(&hello).unwrap().as_slice(), KEY);
    }

    #[test]
    fn another_key_of_windows_opens_nothing() {
        let w = Waiting::new(&KEY, &Fake::new(1)).unwrap();
        assert_eq!(w.key(&Fake::new(2)).unwrap_err(), Trouble::Gone);
    }

    #[test]
    fn what_waits_in_memory_shows_nothing_and_is_never_the_same() {
        let hello = Fake::new(1);
        let (a, b) = (
            Waiting::new(&KEY, &hello).unwrap(),
            Waiting::new(&KEY, &hello).unwrap(),
        );
        assert_ne!(a.asked, b.asked);
        assert_ne!(a.sealed, b.sealed);
        assert!(!a.sealed.windows(4).any(|w| w == [7; 4]));
        assert_eq!(format!("{a:?}"), "Waiting { .. }");
    }
}
