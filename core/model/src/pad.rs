//! Padding, so sizes say little about contents.
//!
//! A `0x80` byte follows the content, then zeros up to 256, 512, 1,024 or
//! 2,048 bytes, or else a multiple of 4,096.

use crate::{Error, Result};

/// An entry's two padded parts together may not exceed this.
pub const MAX_ENTRY: usize = 64 * 1024;

/// The padded size for `len` bytes of content.
#[must_use]
pub fn padded_len(len: usize) -> usize {
    let need = len.saturating_add(1);
    [256, 512, 1024, 2048]
        .into_iter()
        .find(|s| need <= *s)
        .unwrap_or_else(|| need.div_ceil(4096).saturating_mul(4096))
}

/// Whether `len` is a size that padding produces.
#[must_use]
pub fn is_padded_len(len: usize) -> bool {
    len > 0 && padded_len(len.saturating_sub(1)) == len
}

/// The length of the content inside `padded`.
///
/// # Errors
/// [`Error::Structure`] if the padding is wrong.
pub fn content_len(padded: &[u8]) -> Result<usize> {
    let end = padded
        .iter()
        .rposition(|b| *b != 0)
        .ok_or(Error::Structure)?;
    if padded.get(end) == Some(&0x80) && padded_len(end) == padded.len() {
        Ok(end)
    } else {
        Err(Error::Structure)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sizes() {
        for (len, want) in [
            (0, 256),
            (255, 256),
            (256, 512),
            (1023, 1024),
            (2047, 2048),
            (2048, 4096),
            (4095, 4096),
            (4096, 8192),
        ] {
            assert_eq!(padded_len(len), want);
            assert!(is_padded_len(want));
            let mut p = vec![7u8; len];
            p.push(0x80);
            p.resize(want, 0);
            assert_eq!(content_len(&p).unwrap(), len);
            p.push(0);
            assert!(content_len(&p).is_err());
        }
        assert!(content_len(&[0; 256]).is_err());
        assert!(!is_padded_len(3000));
    }
}
