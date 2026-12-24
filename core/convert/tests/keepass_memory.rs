//! A KeePass file can't make us take all the memory there is.
#![allow(clippy::unwrap_used)]
use vault_convert::{Error, keepass};
use vault_model::VaultId;

fn header(memory: &[u64]) -> Vec<u8> {
    let mut d = vec![0, 1];
    for m in memory {
        d.extend([5, 1, 0, 0, 0, b'M', 8, 0, 0, 0]);
        d.extend(m.to_le_bytes());
    }
    d.push(0);
    let mut f = vec![0x03, 0xd9, 0xa2, 0x9a, 0x67, 0xfb, 0x4b, 0xb5, 0, 0, 4, 0];
    // Something else first, then the settings for the password.
    f.extend([2, 1, 0, 0, 0, 7, 11]);
    f.extend(u32::try_from(d.len()).unwrap().to_le_bytes());
    f.extend(d);
    f.extend([0, 0, 0, 0, 0]);
    f
}

fn refused(memory: &[u64]) -> bool {
    match keepass::read(&header(memory), "x", None, VaultId([1; 16])) {
        Err(Error::Unreadable(why)) => why.contains("2 GB"),
        _ => false,
    }
}

#[test]
fn a_file_that_asks_for_too_much_is_refused() {
    assert!(refused(&[1 << 40]));
    assert!(refused(&[(2 << 30) + 1]));
    assert!(refused(&[1 << 20, u64::MAX]));
    assert!(refused(&[u64::MAX, 1 << 20]));
    assert!(!refused(&[2 << 30]));
    assert!(!refused(&[]));
}
