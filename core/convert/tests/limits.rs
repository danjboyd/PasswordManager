//! A `KeePass` file says how much work it takes to open. Numbers of an odd
//! length went past the limits, because the library reads the start of them.
#![allow(
    missing_docs,
    clippy::unwrap_used,
    clippy::panic,
    clippy::indexing_slicing
)]
use vault_convert::keepass;
use vault_model::VaultId;

fn why(file: &[u8]) -> String {
    let start = std::time::Instant::now();
    let r = keepass::read(file, "x", None, VaultId([7; 16]));
    assert!(start.elapsed().as_secs() < 10);
    r.err().unwrap().to_string()
}

fn kdbx3(len: u8) -> Vec<u8> {
    let mut f = vec![0x03, 0xd9, 0xa2, 0x9a, 0x67, 0xfb, 0x4b, 0xb5, 1, 0, 3, 0];
    let mut put = |id: u8, b: &[u8]| {
        f.push(id);
        f.extend(u16::try_from(b.len()).unwrap().to_le_bytes());
        f.extend(b);
    };
    put(
        2,
        &[
            0x31, 0xc1, 0xf2, 0xe6, 0xbf, 0x71, 0x43, 0x50, 0xbe, 0x58, 0x05, 0x21, 0x6a, 0xfc,
            0x5a, 0xff,
        ],
    );
    put(3, &[0; 4]);
    put(4, &[1; 32]);
    put(5, &[1; 32]);
    put(6, &vec![0xff_u8; len.into()]);
    put(7, &[1; 16]);
    put(8, &[1; 32]);
    put(9, &[1; 32]);
    put(10, &[2, 0, 0, 0]);
    put(0, &[]);
    f.extend([0; 64]);
    f
}
fn kdbx4(m: u64, i: u64, lanes: u32, extra: usize) -> Vec<u8> {
    use sha2::Digest;
    let mut d = vec![0, 1];
    let mut item = |t: u8, k: &str, v: &[u8]| {
        d.push(t);
        d.extend(u32::try_from(k.len()).unwrap().to_le_bytes());
        d.extend(k.as_bytes());
        d.extend(u32::try_from(v.len()).unwrap().to_le_bytes());
        d.extend(v);
    };
    let long = |n: u64| {
        let mut b = n.to_le_bytes().to_vec();
        b.extend(vec![0; extra]);
        b
    };
    item(
        0x42,
        "$UUID",
        &[
            0x9e, 0x29, 0x8b, 0x19, 0x56, 0xdb, 0x47, 0x73, 0xb2, 0x3d, 0xfc, 0x3e, 0xc6, 0xf0,
            0xa1, 0xe6,
        ],
    );
    item(5, "M", &long(m));
    item(5, "I", &long(i));
    item(4, "P", &lanes.to_le_bytes());
    item(4, "V", &0x13u32.to_le_bytes());
    item(0x42, "S", &[1; 32]);
    d.push(0);
    let mut f = vec![0x03, 0xd9, 0xa2, 0x9a, 0x67, 0xfb, 0x4b, 0xb5, 0, 0, 4, 0];
    let mut put = |id: u8, b: &[u8]| {
        f.push(id);
        f.extend(u32::try_from(b.len()).unwrap().to_le_bytes());
        f.extend(b);
    };
    put(
        2,
        &[
            0x31, 0xc1, 0xf2, 0xe6, 0xbf, 0x71, 0x43, 0x50, 0xbe, 0x58, 0x05, 0x21, 0x6a, 0xfc,
            0x5a, 0xff,
        ],
    );
    put(3, &[0; 4]);
    put(4, &[1; 32]);
    put(7, &[1; 16]);
    put(11, &d);
    put(0, &[]);
    let h = sha2::Sha256::digest(&f);
    f.extend(h.as_slice());
    f.extend([0; 64]);
    f
}

#[test]
fn a_file_cannot_ask_for_too_much_work() {
    for extra in [0, 1, 8] {
        for (memory, passes) in [(1 << 20, u64::from(u32::MAX)), (3 << 30, 1)] {
            let why = why(&kdbx4(memory, passes, 1, extra));
            assert_eq!(why.contains("damaged"), extra > 0, "{why}");
        }
    }
    for len in [7, 8, 9, 16] {
        assert_eq!(why(&kdbx3(len)).contains("damaged"), len != 8);
    }
    assert!(why(&kdbx4(32 << 20, 1, 4096, 0)).contains("threads"));
}
