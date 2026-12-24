//! Passwords made for the user.

use crate::Result;
use vault_crypto::locked;
use vault_crypto::passphrase::below;
use vault_model::{Blob, Value};

/// 2,048 short English words (BIP 39's list), so each is worth 11 bits.
const WORDS: &str = include_str!("words.txt");
const COUNT: u32 = 2048;

/// Four words and a two-digit number, such as `Velvet-Summit-Raven-Piano-83`:
/// 4 × 11 bits and 90 numbers, or 50.5 bits.
///
/// # Errors
/// If locked memory runs out.
pub fn words() -> Result<Value> {
    // Long enough for four eight-letter words and the rest.
    let mut buf = locked(4 * 9 + 2)?;
    let mut at = 0usize;
    let mut put = |b: u8| {
        if let Some(slot) = buf.as_mut_slice().get_mut(at) {
            *slot = b;
            at = at.saturating_add(1);
        }
    };
    for _ in 0..4 {
        let word = WORDS.lines().nth(below(COUNT) as usize).unwrap_or_default();
        for (i, b) in word.bytes().enumerate() {
            put(if i == 0 { b.to_ascii_uppercase() } else { b });
        }
        put(b'-');
    }
    let number = below(90).saturating_add(10);
    for digit in [number / 10, number % 10] {
        put(b'0'.saturating_add(u8::try_from(digit).unwrap_or(0)));
    }
    let all: Blob = crate::seal::locked_blob(buf);
    Ok(Value::Text(all.slice(0, at).unwrap_or(all)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn four_words_and_a_number_worth_fifty_bits() {
        let list: std::collections::BTreeSet<&str> = WORDS.lines().collect();
        assert_eq!(list.len(), COUNT as usize);
        assert!((f64::from(COUNT).log2() * 4.0 + 90f64.log2()) >= 50.0);
        let mut seen = std::collections::BTreeSet::new();
        for _ in 0..500 {
            let v = words().unwrap();
            let text = v.as_text().unwrap().to_owned();
            let parts: Vec<&str> = text.split('-').collect();
            assert_eq!(parts.len(), 5, "{text}");
            for w in &parts[..4] {
                assert!(
                    list.contains(w.to_lowercase().as_str())
                        && w.as_bytes()[0].is_ascii_uppercase()
                );
            }
            assert!((10..100).contains(&parts[4].parse::<u32>().unwrap()));
            assert!(seen.insert(text));
        }
    }
}
