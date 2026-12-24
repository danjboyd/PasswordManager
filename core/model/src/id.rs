//! Identifiers.

use core::fmt;

macro_rules! id {
    ($(#[$doc:meta])* $name:ident, $len:literal) => {
        $(#[$doc])*
        #[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
        pub struct $name(pub [u8; $len]);

        impl fmt::Debug for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                fmt::Display::fmt(self, f)
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                self.0.iter().try_for_each(|b| write!(f, "{b:02x}"))
            }
        }

        impl TryFrom<&[u8]> for $name {
            type Error = crate::Error;
            fn try_from(b: &[u8]) -> crate::Result<Self> {
                b.try_into().map(Self).map_err(|_| crate::Error::Structure)
            }
        }
    };
}

id!(
    /// The hash of a person's first signed statement.
    UserId, 32
);
id!(
    /// The start of the hash of a device's public keys.
    DeviceId, 16
);
id!(
    /// The start of the hash of the statement that created the vault.
    VaultId, 16
);
id!(
    /// 128 random bits.
    EntryId, 16
);
id!(
    /// 128 random bits.
    RevisionId, 16
);
