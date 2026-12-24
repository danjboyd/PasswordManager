//! Bytes that are wiped after use and never printed.

use core::fmt;
use std::sync::Arc;
use zeroize::Zeroizing;

/// Something that owns bytes and wipes them when dropped. The core puts
/// locked memory behind this for secrets.
pub trait Holder: Send + Sync {
    /// The bytes.
    fn bytes(&self) -> &[u8];
}

impl Holder for Zeroizing<Vec<u8>> {
    fn bytes(&self) -> &[u8] {
        self
    }
}

/// A view into shared, wiped-on-drop bytes. Cloning copies no bytes.
#[derive(Clone)]
pub struct Blob {
    holder: Arc<dyn Holder>,
    start: usize,
    end: usize,
}

impl Blob {
    /// A view of everything in `holder`.
    #[must_use]
    pub fn new(holder: Arc<dyn Holder>) -> Self {
        let end = holder.bytes().len();
        Self {
            holder,
            start: 0,
            end,
        }
    }

    /// The bytes.
    #[must_use]
    pub fn as_slice(&self) -> &[u8] {
        self.holder
            .bytes()
            .get(self.start..self.end)
            .unwrap_or_default()
    }

    /// Part of this view, if it is in range.
    #[must_use]
    pub fn slice(&self, from: usize, to: usize) -> Option<Self> {
        let start = self.start.checked_add(from)?;
        let end = self.start.checked_add(to)?;
        (start <= end && end <= self.end).then(|| Self {
            holder: Arc::clone(&self.holder),
            start,
            end,
        })
    }

    /// Length in bytes.
    #[must_use]
    pub fn len(&self) -> usize {
        self.end.saturating_sub(self.start)
    }

    /// Whether there are no bytes.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

impl From<Vec<u8>> for Blob {
    fn from(v: Vec<u8>) -> Self {
        Self::new(Arc::new(Zeroizing::new(v)))
    }
}

impl From<&[u8]> for Blob {
    fn from(v: &[u8]) -> Self {
        v.to_vec().into()
    }
}

impl From<&str> for Blob {
    fn from(v: &str) -> Self {
        v.as_bytes().into()
    }
}

impl PartialEq for Blob {
    fn eq(&self, other: &Self) -> bool {
        self.as_slice() == other.as_slice()
    }
}

impl Eq for Blob {}

impl PartialOrd for Blob {
    fn partial_cmp(&self, other: &Self) -> Option<core::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for Blob {
    fn cmp(&self, other: &Self) -> core::cmp::Ordering {
        self.as_slice().cmp(other.as_slice())
    }
}

impl fmt::Debug for Blob {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "<{} bytes>", self.len())
    }
}
