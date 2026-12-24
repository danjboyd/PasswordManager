//! Every part of the format: what a reader accepts, it writes back exactly.
#![no_main]
use libfuzzer_sys::fuzz_target;
use vault_model::{Blob, Secrets, Summary, Value};
use vault_verify::{Header, Item, UserStatement, VaultStatement};

fuzz_target!(|b: &[u8]| {
    let Some((kind, b)) = b.split_first() else {
        return;
    };
    let blob = Blob::from(b);
    let back = match kind % 7 {
        0 => UserStatement::decode(b).ok().map(|s| s.encode()),
        1 => VaultStatement::decode(b).ok().map(|s| s.encode()),
        2 => Header::decode(b).ok().map(|h| h.encode()),
        3 => Value::decode(&blob)
            .ok()
            .and_then(|v| Item::from_value(v).ok())
            .map(|i| i.to_value().encode()),
        4 => Summary::decode(&blob).ok().map(|s| s.to_value().encode()),
        5 => {
            // A summary, then its secrets.
            let Ok((_, used)) = Value::decode_prefix(&blob) else {
                return;
            };
            let Ok(summary) = Summary::decode(&Blob::from(&b[..used])) else {
                return;
            };
            let seen = summary.seen;
            let b = &b[used..];
            if let Ok(s) = Secrets::decode(&Blob::from(b), &seen) {
                assert_eq!(s.to_value(&seen).encode(), b);
            }
            return;
        }
        _ => Value::decode(&blob).ok().map(|v| v.encode()),
    };
    if let Some(back) = back {
        assert_eq!(back, b);
    }
});
