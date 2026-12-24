//! The part of deterministic CBOR (RFC 8949, section 4.2) this format uses:
//! unsigned integers, byte and text strings, arrays, maps with unsigned
//! integer keys, booleans and null.
//!
//! There is exactly one way to write each value, and the reader refuses every
//! other way. So a value read and written again gives the same bytes.

use crate::{Blob, Error, Result};
use std::collections::BTreeMap;

/// Nesting deeper than this is refused.
pub const MAX_DEPTH: usize = 12;
/// Most values in one piece of data. A byte can stand for a whole [`Value`], so
/// without this a file or a server could ask for forty times its size.
pub const MAX_VALUES: usize = 4_000_000;

/// One value.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum Value {
    /// Null. In a field, it means the field was cleared.
    Null,
    /// True or false.
    Bool(bool),
    /// An unsigned integer.
    Uint(u64),
    /// A byte string.
    Bytes(Blob),
    /// UTF-8 text.
    Text(Blob),
    /// An array.
    Array(Vec<Value>),
    /// A map with unsigned integer keys.
    Map(BTreeMap<u64, Value>),
}

impl Value {
    /// Text.
    #[must_use]
    pub fn text(s: &str) -> Self {
        Self::Text(s.into())
    }

    /// A byte string.
    #[must_use]
    pub fn bytes(b: &[u8]) -> Self {
        Self::Bytes(b.into())
    }

    /// The text, if this is text.
    #[must_use]
    pub fn as_text(&self) -> Option<&str> {
        match self {
            Self::Text(b) => core::str::from_utf8(b.as_slice()).ok(),
            _ => None,
        }
    }

    /// The integer, if this is one.
    #[must_use]
    pub fn as_uint(&self) -> Option<u64> {
        match self {
            Self::Uint(n) => Some(*n),
            _ => None,
        }
    }

    /// The bytes, if this is a byte string.
    #[must_use]
    pub fn as_bytes(&self) -> Option<&[u8]> {
        match self {
            Self::Bytes(b) => Some(b.as_slice()),
            _ => None,
        }
    }

    /// The items, if this is an array.
    #[must_use]
    pub fn as_array(&self) -> Option<&[Value]> {
        match self {
            Self::Array(v) => Some(v),
            _ => None,
        }
    }

    /// Write this value.
    pub fn write(&self, out: &mut impl Sink) {
        match self {
            Self::Null => out.put(&[0xf6]),
            Self::Bool(b) => out.put(&[if *b { 0xf5 } else { 0xf4 }]),
            Self::Uint(n) => head(out, 0, *n),
            Self::Bytes(b) => {
                head(out, 2, b.len() as u64);
                out.put(b.as_slice());
            }
            Self::Text(b) => {
                head(out, 3, b.len() as u64);
                out.put(b.as_slice());
            }
            Self::Array(v) => {
                head(out, 4, v.len() as u64);
                v.iter().for_each(|x| x.write(out));
            }
            Self::Map(m) => {
                head(out, 5, m.len() as u64);
                for (k, v) in m {
                    head(out, 0, *k);
                    v.write(out);
                }
            }
        }
    }

    /// This value's bytes. For secrets, use [`Value::write`] into locked memory.
    #[must_use]
    pub fn encode(&self) -> Vec<u8> {
        let mut v = Vec::with_capacity(self.encoded_len());
        self.write(&mut v);
        v
    }

    /// How many bytes [`Value::write`] produces.
    #[must_use]
    pub fn encoded_len(&self) -> usize {
        let mut n = Counter(0);
        self.write(&mut n);
        n.0
    }

    /// Read exactly one value. Strings share `src`'s memory.
    ///
    /// # Errors
    /// [`Error::Encoding`] for anything but the one allowed encoding.
    pub fn decode(src: &Blob) -> Result<Self> {
        let (v, used) = Self::decode_prefix(src)?;
        if used == src.len() {
            Ok(v)
        } else {
            Err(Error::Encoding)
        }
    }

    /// Read one value from the start of `src`, and say how long it was.
    ///
    /// # Errors
    /// As [`Value::decode`].
    pub fn decode_prefix(src: &Blob) -> Result<(Self, usize)> {
        let mut r = Reader {
            src,
            at: 0,
            left: MAX_VALUES,
        };
        let v = r.value(0)?;
        Ok((v, r.at))
    }
}

/// Somewhere to write bytes.
pub trait Sink {
    /// Append `bytes`.
    fn put(&mut self, bytes: &[u8]);
}

impl Sink for Vec<u8> {
    fn put(&mut self, bytes: &[u8]) {
        self.extend_from_slice(bytes);
    }
}

struct Counter(usize);

impl Sink for Counter {
    fn put(&mut self, bytes: &[u8]) {
        self.0 = self.0.saturating_add(bytes.len());
    }
}

/// Writes into a fixed buffer, such as locked memory. Anything past the end
/// is dropped, so size the buffer with [`Value::encoded_len`].
#[derive(Debug)]
pub struct SliceSink<'a> {
    buf: &'a mut [u8],
    at: usize,
}

impl<'a> SliceSink<'a> {
    /// Write from the start of `buf`.
    pub fn new(buf: &'a mut [u8]) -> Self {
        Self { buf, at: 0 }
    }
}

impl Sink for SliceSink<'_> {
    fn put(&mut self, bytes: &[u8]) {
        let end = self.at.saturating_add(bytes.len());
        if let Some(dst) = self.buf.get_mut(self.at..end) {
            dst.copy_from_slice(bytes);
        }
        self.at = end;
    }
}

fn head(out: &mut impl Sink, major: u8, n: u64) {
    let m = major << 5;
    let b = n.to_be_bytes();
    match n {
        0..=23 => out.put(&[m | b[7]]),
        24..=0xff => out.put(&[m | 24, b[7]]),
        0x100..=0xffff => out.put(&[m | 25, b[6], b[7]]),
        0x1_0000..=0xffff_ffff => out.put(&[m | 26, b[4], b[5], b[6], b[7]]),
        _ => {
            out.put(&[m | 27]);
            out.put(&b);
        }
    }
}

struct Reader<'a> {
    src: &'a Blob,
    at: usize,
    left: usize,
}

impl Reader<'_> {
    fn take(&mut self, n: usize) -> Result<Blob> {
        let end = self.at.checked_add(n).ok_or(Error::Encoding)?;
        let b = self.src.slice(self.at, end).ok_or(Error::Encoding)?;
        self.at = end;
        Ok(b)
    }

    fn head(&mut self) -> Result<(u8, u8, u64)> {
        let first = *self.src.as_slice().get(self.at).ok_or(Error::Encoding)?;
        self.at = self.at.saturating_add(1);
        let (major, info) = (first >> 5, first & 31);
        let (len, least) = match info {
            0..=23 => return Ok((major, info, u64::from(info))),
            24 => (1, 24),
            25 => (2, 0x100),
            26 => (4, 0x1_0000),
            27 => (8, 0x1_0000_0000),
            _ => return Err(Error::Encoding),
        };
        let n = self
            .take(len)?
            .as_slice()
            .iter()
            .fold(0u64, |n, b| (n << 8) | u64::from(*b));
        // The shortest form is the only form.
        if n < least {
            return Err(Error::Encoding);
        }
        Ok((major, info, n))
    }

    /// An item takes at least one byte, so a count past the end is a lie.
    fn count(&self, n: u64, each: usize) -> Result<usize> {
        let n = usize::try_from(n).map_err(|_| Error::Encoding)?;
        let left = self.src.len().saturating_sub(self.at);
        if n.checked_mul(each).is_some_and(|need| need <= left) {
            Ok(n)
        } else {
            Err(Error::Encoding)
        }
    }

    fn value(&mut self, depth: usize) -> Result<Value> {
        if depth > MAX_DEPTH {
            return Err(Error::Encoding);
        }
        self.left = self.left.checked_sub(1).ok_or(Error::Encoding)?;
        let (major, info, n) = self.head()?;
        match major {
            0 => Ok(Value::Uint(n)),
            2 => {
                let n = self.count(n, 1)?;
                self.take(n).map(Value::Bytes)
            }
            3 => {
                let n = self.count(n, 1)?;
                let b = self.take(n)?;
                core::str::from_utf8(b.as_slice()).map_err(|_| Error::Encoding)?;
                Ok(Value::Text(b))
            }
            4 => {
                let n = self.count(n, 1)?;
                (0..n)
                    .map(|_| self.value(depth.saturating_add(1)))
                    .collect::<Result<_>>()
                    .map(Value::Array)
            }
            5 => {
                let n = self.count(n, 2)?;
                let mut map = BTreeMap::new();
                for _ in 0..n {
                    let (0, _, key) = self.head()? else {
                        return Err(Error::Encoding);
                    };
                    // Strictly rising, so no duplicates and only one order.
                    if map.last_key_value().is_some_and(|(k, _)| *k >= key) {
                        return Err(Error::Encoding);
                    }
                    let v = self.value(depth.saturating_add(1))?;
                    map.insert(key, v);
                }
                Ok(Value::Map(map))
            }
            7 => match info {
                20 => Ok(Value::Bool(false)),
                21 => Ok(Value::Bool(true)),
                22 => Ok(Value::Null),
                _ => Err(Error::Encoding),
            },
            _ => Err(Error::Encoding),
        }
    }
}

/// Reading a map whose keys are known, without losing the ones that aren't.
#[derive(Debug)]
pub struct Fields(pub BTreeMap<u64, Value>);

impl Fields {
    /// Read a map.
    ///
    /// # Errors
    /// [`Error::Encoding`], or [`Error::Structure`] if it isn't a map.
    pub fn decode(src: &Blob) -> Result<Self> {
        Self::from_value(Value::decode(src)?)
    }

    /// Take a map apart.
    ///
    /// # Errors
    /// [`Error::Structure`] if it isn't a map.
    pub fn from_value(v: Value) -> Result<Self> {
        match v {
            Value::Map(m) => Ok(Self(m)),
            _ => Err(Error::Structure),
        }
    }

    /// Remove and return a field that must be there.
    ///
    /// # Errors
    /// [`Error::Structure`] if it's missing.
    pub fn take(&mut self, key: u64) -> Result<Value> {
        self.0.remove(&key).ok_or(Error::Structure)
    }

    /// An unsigned integer.
    ///
    /// # Errors
    /// [`Error::Structure`] if it's missing or something else.
    pub fn uint(&mut self, key: u64) -> Result<u64> {
        self.take(key)?.as_uint().ok_or(Error::Structure)
    }

    /// A byte string of a fixed length.
    ///
    /// # Errors
    /// [`Error::Structure`] if it's missing or something else.
    pub fn array<const N: usize>(&mut self, key: u64) -> Result<[u8; N]> {
        self.take(key)?
            .as_bytes()
            .and_then(|b| b.try_into().ok())
            .ok_or(Error::Structure)
    }

    /// A byte string.
    ///
    /// # Errors
    /// [`Error::Structure`] if it's missing or something else.
    pub fn bytes(&mut self, key: u64) -> Result<Vec<u8>> {
        self.take(key)?
            .as_bytes()
            .map(<[u8]>::to_vec)
            .ok_or(Error::Structure)
    }

    /// An array.
    ///
    /// # Errors
    /// [`Error::Structure`] if it's missing or something else.
    pub fn list(&mut self, key: u64) -> Result<Vec<Value>> {
        match self.take(key)? {
            Value::Array(v) => Ok(v),
            _ => Err(Error::Structure),
        }
    }

    /// Refuse anything not yet taken. For signed structures, where a field we
    /// don't understand could change what the statement means.
    ///
    /// # Errors
    /// [`Error::Structure`] if fields remain.
    pub fn done(self) -> Result<()> {
        if self.0.is_empty() {
            Ok(())
        } else {
            Err(Error::Structure)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dec(b: &[u8]) -> Result<Value> {
        Value::decode(&b.into())
    }

    #[test]
    fn known_encodings() {
        for (v, hex) in [
            (Value::Uint(23), "17"),
            (Value::Uint(24), "1818"),
            (Value::Uint(1000), "1903e8"),
            (Value::Uint(u64::MAX), "1bffffffffffffffff"),
            (Value::text("ü"), "62c3bc"),
            (Value::Array(vec![Value::Null, Value::Bool(true)]), "82f6f5"),
            (
                Value::Map([(1, Value::bytes(&[1])), (30, Value::Uint(0))].into()),
                "a2014101181e00",
            ),
        ] {
            let enc = v.encode();
            assert_eq!(
                enc.iter().map(|b| format!("{b:02x}")).collect::<String>(),
                hex
            );
            assert_eq!(enc.len(), v.encoded_len());
            assert_eq!(dec(&enc).unwrap(), v);
        }
    }

    #[test]
    fn every_other_form_is_refused() {
        for bad in [
            &[0x18, 23][..],                    // not the shortest
            &[0x19, 0, 24],                     // not the shortest
            &[0xa2, 2, 0, 1, 0],                // keys out of order
            &[0xa2, 1, 0, 1, 0],                // key twice
            &[0xa1, 0x61, 0x61, 0],             // text key
            &[0x9f, 0xff],                      // indefinite length
            &[0x20],                            // negative
            &[0xf9, 0, 0],                      // float
            &[0xc0, 0x60],                      // tag
            &[0x61, 0xff],                      // not UTF-8
            &[0x9b, 0xff, 0, 0, 0, 0, 0, 0, 0], // huge count
            &[0x41],                            // cut short
            &[0, 0],                            // something after it
            &[],
        ] {
            assert!(dec(bad).is_err(), "{bad:02x?}");
        }
        assert!(dec(&[0x81; 100]).is_err(), "too deep");
    }

    #[test]
    fn few_bytes_cant_become_much_memory() {
        let list = |n: u32| {
            let mut b = vec![0x9a];
            b.extend(n.to_be_bytes());
            b.resize(5 + n as usize, 0xf6);
            Value::decode(&Blob::from(b)).is_ok()
        };
        assert!(list(1_000_000));
        assert!(!list(MAX_VALUES as u32));
    }
}
