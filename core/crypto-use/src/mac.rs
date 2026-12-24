//! HMAC-SHA-512 (RFC 2104), from aws-lc-rs.

use aws_lc_rs::hmac;

/// Tag length.
pub const MAC_LEN: usize = 64;

/// HMAC-SHA-512 of the parts, one after another.
#[must_use]
pub fn hmac_sha512(key: &[u8], parts: &[&[u8]]) -> [u8; MAC_LEN] {
    let mut ctx = hmac::Context::with_key(&hmac::Key::new(hmac::HMAC_SHA512, key));
    for p in parts {
        ctx.update(p);
    }
    let mut out = [0u8; MAC_LEN];
    for (o, i) in out.iter_mut().zip(ctx.sign().as_ref()) {
        *o = *i;
    }
    out
}

#[cfg(test)]
mod tests {
    /// RFC 4231, test case 2.
    #[test]
    fn rfc4231_case_2() {
        let tag = super::hmac_sha512(b"Jefe", &[b"what do ya want ", b"for nothing?"]);
        let hex: String = tag.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(
            hex,
            "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737"
        );
    }
}
