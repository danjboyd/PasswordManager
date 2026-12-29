//! One-time codes, as sites ask for them (RFC 6238), from what an entry
//! keeps: an `otpauth://` address, or the bare secret a site shows.

use vault_crypto::mac::{CodeHash, one_time_number};
use vault_crypto::sha512_256;
use vault_model::entry::Secrets;
use vault_model::{Value, field};
use zeroize::Zeroizing;

/// A code, and how long it still works.
#[derive(Debug)]
pub struct Code {
    pub digits: Zeroizing<String>,
    /// Seconds.
    pub left: u32,
    /// How many seconds each code works.
    pub lasts: u32,
}

/// Base 32 as sites write it: any case, with spaces, dashes or padding.
fn secret(text: &str) -> Option<Zeroizing<Vec<u8>>> {
    let mut out = Zeroizing::new(Vec::with_capacity(text.len()));
    let (mut held, mut bits) = (0u32, 0u32);
    for c in text.bytes() {
        let v = match c.to_ascii_uppercase() {
            c @ b'A'..=b'Z' => c - b'A',
            c @ b'2'..=b'7' => c - b'2' + 26,
            b' ' | b'-' | b'=' => continue,
            _ => return None,
        };
        held = ((held << 5) | u32::from(v)) & 0xfff;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            out.push(u8::try_from((held >> bits) & 0xff).ok()?);
        }
    }
    (!out.is_empty()).then_some(out)
}

/// Base 32 without padding.
fn letters(secret: &[u8]) -> Zeroizing<String> {
    const LETTERS: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    let mut out = Zeroizing::new(String::with_capacity(secret.len().div_ceil(5) * 8));
    for five in secret.chunks(5) {
        let n = (0..5).fold(0u64, |n, i| {
            (n << 8) | u64::from(five.get(i).copied().unwrap_or(0))
        });
        for i in 0..(five.len() * 8).div_ceil(5) {
            let v = usize::try_from((n >> (35 - 5 * i)) & 31).unwrap_or(0);
            out.push(char::from(LETTERS.get(v).copied().unwrap_or(b'A')));
        }
    }
    out
}

/// An address's `%40` as `@`. A `%` that says nothing stays, and so does a
/// `+`: these addresses mean it.
#[must_use]
pub fn plain(text: &str) -> Zeroizing<String> {
    let mut out = Zeroizing::new(Vec::with_capacity(text.len()));
    let mut rest = text.as_bytes();
    while let Some((c, after)) = rest.split_first() {
        let digit = |i: usize| after.get(i).and_then(|c| char::from(*c).to_digit(16));
        if let (b'%', Some(a), Some(b)) = (*c, digit(0), digit(1)) {
            out.push(u8::try_from(a * 16 + b).unwrap_or(b'?'));
            rest = after.get(2..).unwrap_or_default();
        } else {
            out.push(*c);
            rest = after;
        }
    }
    Zeroizing::new(String::from_utf8_lossy(&out).into_owned())
}

fn escaped(text: &str) -> String {
    text.bytes().fold(String::new(), |mut s, c| {
        if c.is_ascii_alphanumeric() || b"-._~".contains(&c) {
            s.push(char::from(c));
        } else {
            s.push_str(&format!("%{c:02X}"));
        }
        s
    })
}

/// What a code changes with.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Moves {
    /// A new code each so many seconds.
    Time(u64),
    /// A new code for each use, from this count on (RFC 4226).
    Count(u64),
}

/// How to make an account's codes.
#[derive(Clone, PartialEq, Eq)]
pub struct Recipe {
    pub secret: Zeroizing<Vec<u8>>,
    pub hash: CodeHash,
    pub digits: u32,
    pub moves: Moves,
    /// Who asks for the code, such as a site's name. May be empty.
    pub issuer: String,
    /// The name the person signs in with. May be empty.
    pub account: String,
}

impl core::fmt::Debug for Recipe {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("Recipe")
    }
}

/// Whether it's an address, and not just the secret.
fn is_address(kept: &str) -> bool {
    kept.get(..10)
        .is_some_and(|s| s.eq_ignore_ascii_case("otpauth://"))
}

impl Recipe {
    /// Read what an entry keeps. None for a kind this doesn't know: no code is
    /// better than a wrong one.
    #[must_use]
    pub fn read(kept: &str) -> Option<Self> {
        let kept = kept.trim();
        if !is_address(kept) {
            return Self {
                secret: secret(kept)?,
                hash: CodeHash::Sha1,
                digits: 6,
                moves: Moves::Time(30),
                issuer: String::new(),
                account: String::new(),
            }
            .checked();
        }
        let rest = kept.get(10..)?;
        let (kind, rest) = rest.split_once('/')?;
        let counts = kind.eq_ignore_ascii_case("hotp");
        if !counts && !kind.eq_ignore_ascii_case("totp") {
            return None;
        }
        let (label, query) = rest.split_once('?')?;
        // A name may hold a colon of its own only as %3A, but not everyone
        // keeps to that.
        let label = plain(label);
        let (mut issuer, account) = match label.split_once(':') {
            Some((i, a)) => (i.trim().to_owned(), a.trim().to_owned()),
            None => (String::new(), label.trim().to_owned()),
        };
        let (mut key, mut digits, mut hash) = (None, 6u32, CodeHash::Sha1);
        let (mut period, mut count) = (30u64, 0u64);
        for part in query.split('&').filter(|p| !p.is_empty()) {
            let (name, value) = part.split_once('=')?;
            let value = plain(value);
            match name.to_ascii_lowercase().as_str() {
                "secret" => key = Some(secret(&value)?),
                "digits" => digits = value.parse().ok()?,
                "period" => period = value.parse().ok()?,
                "counter" => count = value.parse().ok()?,
                "issuer" if !value.trim().is_empty() => value.trim().clone_into(&mut issuer),
                "algorithm" => {
                    hash = match value.to_ascii_uppercase().as_str() {
                        "SHA1" => CodeHash::Sha1,
                        "SHA256" => CodeHash::Sha256,
                        "SHA512" => CodeHash::Sha512,
                        _ => return None,
                    }
                }
                // Steam's letters, for one.
                "encoder" => return None,
                _ => {}
            }
        }
        Self {
            secret: key?,
            hash,
            digits,
            moves: if counts {
                Moves::Count(count)
            } else {
                Moves::Time(period)
            },
            issuer,
            account,
        }
        .checked()
    }

    /// Itself, if it makes codes this knows.
    #[must_use]
    pub fn checked(self) -> Option<Self> {
        let known = match self.moves {
            Moves::Time(s) => (1..=3600).contains(&s),
            // The last count there is could never move on.
            Moves::Count(n) => i64::try_from(n).is_ok(),
        };
        (known && (6..=8).contains(&self.digits) && !self.secret.is_empty()).then_some(self)
    }

    /// As an `otpauth://` address.
    #[must_use]
    pub fn address(&self) -> Zeroizing<String> {
        let (kind, last) = match self.moves {
            Moves::Time(s) => ("totp", format!("period={s}")),
            Moves::Count(n) => ("hotp", format!("counter={n}")),
        };
        let who = if self.issuer.is_empty() {
            escaped(&self.account)
        } else {
            format!("{}:{}", escaped(&self.issuer), escaped(&self.account))
        };
        let issuer = if self.issuer.is_empty() {
            String::new()
        } else {
            format!("&issuer={}", escaped(&self.issuer))
        };
        let hash = match self.hash {
            CodeHash::Sha1 => "SHA1",
            CodeHash::Sha256 => "SHA256",
            CodeHash::Sha512 => "SHA512",
        };
        Zeroizing::new(format!(
            "otpauth://{kind}/{who}?secret={}{issuer}&algorithm={hash}&digits={}&{last}",
            *letters(&self.secret),
            self.digits
        ))
    }

    /// The code for a count, or for a stretch of time.
    #[must_use]
    pub fn code_at(&self, count: u64) -> Zeroizing<String> {
        let n = one_time_number(self.hash, &self.secret, count) % 10u32.pow(self.digits.min(9));
        Zeroizing::new(format!("{n:0w$}", w = self.digits as usize))
    }

    /// The code at this moment, in seconds since 1970. None if it moves with
    /// each use: then [`crate::Session::next_code`] gives one.
    #[must_use]
    pub fn code(&self, now: u64) -> Option<Code> {
        let Moves::Time(period) = self.moves else {
            return None;
        };
        Some(Code {
            digits: self.code_at(now / period),
            left: u32::try_from(period - now % period).ok()?,
            lasts: u32::try_from(period).ok()?,
        })
    }
}

/// What tells one code's count from another's, for when one is replaced while
/// another device still uses the old one.
fn mark(secret: &[u8]) -> u64 {
    let h = sha512_256(&[b"vault/code-count/v1", secret]);
    u64::from_be_bytes(h.first_chunk().copied().unwrap_or_default())
}

/// What an entry keeps once a code that counts was used `n` times.
pub(crate) fn used(secret: &[u8], n: u64) -> Value {
    Value::Array(vec![Value::Uint(mark(secret)), Value::Uint(n)])
}

/// How often this code was used, as far as anyone knows.
fn count(secrets: &Secrets, secret: &[u8]) -> u64 {
    let mark = Value::Uint(mark(secret));
    let sets = secrets.fields.get(&field::CODE_COUNT).into_iter().flatten();
    sets.filter_map(|s| match &s.value {
        Value::Array(a) => match a.as_slice() {
            [m, n] if *m == mark => n.as_uint(),
            _ => None,
        },
        _ => None,
    })
    .max()
    .unwrap_or(0)
}

/// How to make an entry's codes, with the count as it stands now. None if it
/// has none, or one of a kind this doesn't know.
#[must_use]
pub fn recipe(secrets: &Secrets) -> Option<Recipe> {
    let mut r = Recipe::read(secrets.get(field::ONE_TIME_CODE)?.as_text()?)?;
    if let Moves::Count(n) = &mut r.moves {
        *n = (*n).max(count(secrets, &r.secret));
    }
    r.checked()
}

/// What to write into a file for others: the entry's address, with the count as
/// it stands now, or what's kept if this doesn't understand it.
#[must_use]
pub fn kept(secrets: &Secrets) -> Zeroizing<String> {
    match recipe(secrets) {
        Some(r) if matches!(r.moves, Moves::Count(_)) => r.address(),
        _ => Zeroizing::new(
            secrets
                .get(field::ONE_TIME_CODE)
                .and_then(Value::as_text)
                .unwrap_or_default()
                .to_owned(),
        ),
    }
}

/// The code at this moment from what an entry keeps; see [`Recipe`].
#[must_use]
pub fn code(kept: &str, now: u64) -> Option<Code> {
    Recipe::read(kept)?.code(now)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]
    use super::{Moves, Recipe, code, letters};

    /// RFC 6238, appendix B. The secrets are "1234567890" repeated.
    #[test]
    fn the_standards_own_examples() {
        let twenty = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
        let long = "GEZDGNBVGY3TQOJQ".repeat(4);
        let s256 = &long[..52];
        let s512 = &format!("{}GEZDGNA", &long.repeat(2)[..96]);
        for (now, one, two, five) in [
            (59, "94287082", "46119246", "90693936"),
            (1_111_111_109, "07081804", "68084774", "25091201"),
            (1_111_111_111, "14050471", "67062674", "99943326"),
            (1_234_567_890, "89005924", "91819424", "93441116"),
            (2_000_000_000, "69279037", "90698825", "38618901"),
            (20_000_000_000, "65353130", "77737706", "47863826"),
        ] {
            for (key, hash, want) in [
                (twenty, "SHA1", one),
                (s256, "SHA256", two),
                (s512, "sha512", five),
            ] {
                let a = format!("otpauth://totp/A:b?secret={key}&digits=8&algorithm={hash}");
                assert_eq!(code(&a, now).unwrap().digits.as_str(), want, "{hash} {now}");
            }
        }
    }

    #[test]
    fn what_people_type_and_what_isnt_known() {
        let c = code("gezd gnbv gy3t qojq gezd gnbv gy3t qojq", 59).unwrap();
        assert_eq!((c.digits.as_str(), c.left), ("287082", 1));
        for bad in [
            "",
            "not a secret!",
            "otpauth://hotp/A?secret=GEZDGNBV&counter=1",
            "otpauth://totp/A",
            "otpauth://totp/A?digits=6",
            "otpauth://totp/A?secret=GEZDGNBV&digits=99",
            "otpauth://totp/A?secret=GEZDGNBV&period=0",
            "otpauth://totp/A?secret=GEZDGNBV&algorithm=MD5",
            "otpauth://totp/A?secret=GEZDGNBV&encoder=steam",
            "otpauth://tötp/A?secret=GEZDGNBV",
        ] {
            assert!(code(bad, 59).is_none(), "{bad}");
        }
    }

    /// RFC 4226, appendix D.
    #[test]
    fn codes_that_count() {
        let r = Recipe::read("otpauth://hotp/A?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=3");
        let r = r.unwrap();
        assert_eq!(r.moves, Moves::Count(3));
        assert!(r.code(59).is_none());
        let all = [
            "755224", "287082", "359152", "969429", "338314", "254676", "287922", "162583",
            "399871", "520489",
        ];
        for (n, want) in (0..).zip(all) {
            assert_eq!(r.code_at(n).as_str(), want);
        }
    }

    /// RFC 4648, section 10.
    #[test]
    fn letters_and_addresses_there_and_back() {
        for (bytes, want) in [
            ("f", "MY"),
            ("fo", "MZXQ"),
            ("foo", "MZXW6"),
            ("foob", "MZXW6YQ"),
            ("fooba", "MZXW6YTB"),
            ("foobar", "MZXW6YTBOI"),
        ] {
            assert_eq!(letters(bytes.as_bytes()).as_str(), want);
        }
        for a in [
            "otpauth://totp/Big%20Shop:anna%40example.com?secret=GEZDGNBV&issuer=Big%20Shop&algorithm=SHA256&digits=8&period=60",
            "otpauth://hotp/anna?secret=GEZDGNBV&algorithm=SHA1&digits=6&counter=7",
        ] {
            assert_eq!(Recipe::read(a).unwrap().address().as_str(), a);
        }
        let r =
            Recipe::read("OTPAUTH://TOTP/Caf%C3%A9:%20a:b%zz?Secret=gezdgnbv%3D%3d&&x=1").unwrap();
        assert_eq!((r.issuer.as_str(), r.account.as_str()), ("Café", "a:b%zz"));
    }
}
