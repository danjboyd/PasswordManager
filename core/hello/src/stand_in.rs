use super::{Signer, Trouble, Zeroizing};

/// The packaging looks for these words in what it ships.
const MARK: &str = "STAND-IN FOR WINDOWS HELLO";

/// Says yes to everything, or no if `VAULT_HELLO_SAYS_NO` is set.
#[derive(Clone, Copy, Debug)]
pub struct Hello(());

impl Hello {
    /// Always there.
    #[must_use]
    pub const fn find() -> Option<Self> {
        Some(Self(()))
    }
    /// Forget the key.
    pub const fn forget(self) {}
}

impl Signer for Hello {
    fn sign(&self, bytes: &[u8], _: bool) -> Result<Zeroizing<Vec<u8>>, Trouble> {
        if std::env::var_os("VAULT_HELLO_SAYS_NO").is_some() {
            return Err(Trouble::No);
        }
        let mut out = bytes.to_vec();
        out.extend_from_slice(MARK.as_bytes());
        Ok(Zeroizing::new(out.repeat(4)))
    }
}
