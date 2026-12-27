//! Argon2id (RFC 9106), the recovery code and generated passwords.

use crate::{Error, LockedBuf, Result, rng};
use argon2::{Algorithm, Argon2, Block, Params, Version};
use std::time::Instant;
use zeroize::Zeroize;

/// How hard a passphrase is to guess. Stored beside what it protects.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Cost {
    /// Memory in KiB.
    pub memory_kib: u32,
    /// Passes over the memory.
    pub passes: u32,
    /// Lanes.
    pub lanes: u32,
}

impl Cost {
    /// The least the spec allows: 64 MiB, 3 passes, 4 lanes.
    pub const MINIMUM: Self = Self {
        memory_kib: 64 * 1024,
        passes: 3,
        lanes: 4,
    };
    /// The most we accept from a file, so a crafted one can't exhaust memory.
    pub const MAX_MEMORY_KIB: u32 = 4 * 1024 * 1024;

    /// Refuse costs that are too weak or absurd.
    ///
    /// # Errors
    /// [`Error::InvalidInput`].
    pub fn check(&self) -> Result<()> {
        let ok = (Self::MINIMUM.memory_kib..=Self::MAX_MEMORY_KIB).contains(&self.memory_kib)
            && (Self::MINIMUM.passes..=16).contains(&self.passes)
            && (Self::MINIMUM.lanes..=16).contains(&self.lanes);
        if ok { Ok(()) } else { Err(Error::InvalidInput) }
    }

    /// Raise the memory until one try takes about a second, up to 1 GiB.
    ///
    /// # Errors
    /// If Argon2id fails.
    pub fn calibrate() -> Result<Self> {
        let mut cost = Self::MINIMUM;
        loop {
            let start = Instant::now();
            stretch(b"calibration", &[0u8; SALT_LEN], cost)?;
            let doubled = cost.memory_kib.saturating_mul(2);
            if start.elapsed().as_millis() >= 700 || doubled > 1024 * 1024 {
                return Ok(cost);
            }
            cost.memory_kib = doubled;
        }
    }
}

/// Salt length.
pub const SALT_LEN: usize = 16;

/// Turn a passphrase into a 256-bit key.
///
/// # Errors
/// [`Error::InvalidInput`] if the cost is out of range.
pub fn stretch(passphrase: &[u8], salt: &[u8; SALT_LEN], cost: Cost) -> Result<LockedBuf> {
    cost.check()?;
    let params = Params::new(cost.memory_kib, cost.passes, cost.lanes, Some(32))
        .map_err(|_| Error::InvalidInput)?;
    let mut out = LockedBuf::new(32)?;
    let mut blocks = vec![Block::default(); params.block_count()];
    let done = Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into_with_memory(passphrase, salt, out.as_mut_slice(), &mut blocks);
    blocks.iter_mut().for_each(Zeroize::zeroize);
    done.map_err(|_| Error::Library)?;
    Ok(out)
}

/// Recovery code length: 160 random bits.
pub const RECOVERY_LEN: usize = 20;

/// Crockford's base 32: no I, L, O or U.
const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/// Write bytes in base 32, in groups of four letters.
#[must_use]
pub fn to_code(bytes: &[u8]) -> String {
    // In one piece from the start: growing would leave parts of it behind.
    let mut out = String::with_capacity(bytes.len().saturating_mul(2).saturating_add(1));
    let (mut acc, mut bits, mut letters) = (0u32, 0u32, 0usize);
    let mut push = |v: u32, out: &mut String| {
        if letters > 0 && letters.is_multiple_of(4) {
            out.push('-');
        }
        letters = letters.saturating_add(1);
        if let Some(c) = ALPHABET.get((v & 31) as usize) {
            out.push(char::from(*c));
        }
    };
    for b in bytes {
        acc = ((acc << 8) | u32::from(*b)) & 0xffff;
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            push(acc >> bits, &mut out);
        }
    }
    if bits > 0 {
        push(acc << (5 - bits), &mut out);
    }
    out
}

/// Read [`to_code`] output back. Spaces, dashes and case don't matter, and
/// letters that look like digits are read as those digits.
///
/// # Errors
/// [`Error::InvalidInput`] unless it holds exactly `len` bytes.
pub fn from_code(text: &str, len: usize) -> Result<LockedBuf> {
    let mut out = LockedBuf::new(len)?;
    let (mut acc, mut bits, mut n) = (0u32, 0u32, 0usize);
    for c in text.chars() {
        let c = match c.to_ascii_uppercase() {
            '-' | ' ' | '\n' | '\r' | '\t' => continue,
            'O' => '0',
            'I' | 'L' => '1',
            c => c,
        };
        let v = ALPHABET
            .iter()
            .position(|a| char::from(*a) == c)
            .ok_or(Error::InvalidInput)?;
        acc = ((acc << 5) | u32::try_from(v).map_err(|_| Error::InvalidInput)?) & 0xffff;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            let slot = out.as_mut_slice().get_mut(n).ok_or(Error::InvalidInput)?;
            *slot = u8::try_from((acc >> bits) & 0xff).map_err(|_| Error::InvalidInput)?;
            n = n.saturating_add(1);
        }
    }
    let spare = acc & ((1 << bits) - 1);
    if n == len && bits < 5 && spare == 0 {
        Ok(out)
    } else {
        Err(Error::InvalidInput)
    }
}

/// Length of the secret in a pairing code or an invitation: 100 bits.
pub const SHORT_LEN: usize = 13;
const SHORT_LETTERS: usize = 20;

/// A fresh 100-bit code, as 20 letters in groups of four.
#[must_use]
pub fn short_code() -> zeroize::Zeroizing<String> {
    let mut bytes = zeroize::Zeroizing::new(rng::array::<SHORT_LEN>());
    if let Some(last) = bytes.last_mut() {
        *last &= 0xf0;
    }
    let mut text = to_code(&*bytes);
    text.truncate(SHORT_LETTERS + SHORT_LETTERS / 4 - 1);
    zeroize::Zeroizing::new(text)
}

/// Read a [`short_code`] as typed.
///
/// # Errors
/// If it isn't one.
pub fn read_short_code(text: &str) -> Result<LockedBuf> {
    // The code is 20 letters, 100 bits. The last 4 bits of 13 bytes are zero.
    from_code(&zeroize::Zeroizing::new(format!("{text}0")), SHORT_LEN)
}

/// A random number below `n`, without bias.
#[must_use]
pub fn below(n: u32) -> u32 {
    if n < 2 {
        return 0;
    }
    let limit = u32::MAX - (u32::MAX % n);
    loop {
        let v = u32::from_le_bytes(rng::array());
        if v < limit {
            return v % n;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn argon2id_matches_the_reference_library() {
        // Made with argon2-cffi (the reference C code); see format/tools/check_argon2.py.
        let key = stretch(b"invented passphrase", b"0123456789abcdef", Cost::MINIMUM).unwrap();
        let hex: String = key.as_slice().iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(hex, include_str!("../tests/argon2id.hex").trim());
    }

    #[test]
    fn weak_or_absurd_costs_are_refused() {
        for cost in [
            Cost {
                memory_kib: 1024,
                ..Cost::MINIMUM
            },
            Cost {
                passes: 1,
                ..Cost::MINIMUM
            },
            Cost {
                memory_kib: u32::MAX,
                ..Cost::MINIMUM
            },
        ] {
            assert!(stretch(b"x", &[0; 16], cost).is_err());
        }
    }

    #[test]
    fn codes_round_trip_and_forgive_typing() {
        for len in 1..=40 {
            let bytes: Vec<u8> = (0..len).map(|i| (i * 37 + 200) as u8).collect();
            let code = to_code(&bytes);
            assert_eq!(from_code(&code, len).unwrap().as_slice(), &bytes[..]);
            let messy = code
                .to_lowercase()
                .replace('-', " ")
                .replace('0', "o")
                .replace('1', "l");
            assert_eq!(from_code(&messy, len).unwrap().as_slice(), &bytes[..]);
            assert!(from_code(&code, len + 1).is_err());
        }
        assert_eq!(to_code(&[0xff; 20]).len(), 32 + 7);
        // It never grew, which would have left a part of it in freed memory.
        assert_eq!(to_code(&[0xff; 20]).capacity(), 41);
        assert!(from_code("U000", 2).is_err());
    }
}
