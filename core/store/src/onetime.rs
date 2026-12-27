//! One-time codes, as sites ask for them (RFC 6238), from what an entry
//! keeps: an `otpauth://` address, or the bare secret a site shows.

use vault_crypto::mac::{CodeHash, one_time_number};
use zeroize::Zeroizing;

/// A code, and how long it still works.
#[derive(Debug)]
pub struct Code {
    pub digits: Zeroizing<String>,
    /// Seconds.
    pub left: u32,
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

/// The code at this moment, in seconds since 1970. None for a kind this
/// doesn't know: no code is better than a wrong one.
#[must_use]
pub fn code(kept: &str, now: u64) -> Option<Code> {
    let kept = kept.trim();
    let (mut key, mut digits, mut period, mut hash) = (None, 6u32, 30u64, CodeHash::Sha1);
    if kept
        .get(..10)
        .is_some_and(|s| s.eq_ignore_ascii_case("otpauth://"))
    {
        let rest = kept.get(10..)?;
        if !rest.get(..5)?.eq_ignore_ascii_case("totp/") {
            return None;
        }
        for part in rest.split_once('?')?.1.split('&') {
            let (name, value) = part.split_once('=')?;
            match name.to_ascii_lowercase().as_str() {
                "secret" => {
                    let plain = Zeroizing::new(value.replace("%3D", ""));
                    let plain = Zeroizing::new(plain.replace("%3d", ""));
                    key = Some(secret(&plain)?);
                }
                "digits" => digits = value.parse().ok()?,
                "period" => period = value.parse().ok()?,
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
    } else {
        key = Some(secret(kept)?);
    }
    if !(6..=8).contains(&digits) || !(1..=3600).contains(&period) {
        return None;
    }
    let n = one_time_number(hash, &key?, now / period) % 10u32.pow(digits);
    Some(Code {
        digits: Zeroizing::new(format!("{n:0w$}", w = digits as usize)),
        left: u32::try_from(period - now % period).ok()?,
    })
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]
    use super::code;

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
}
