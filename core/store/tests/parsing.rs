//! Broken and hostile bytes never crash a reader, and whatever a reader
//! accepts it writes back exactly.
//! `fuzz/` has the coverage-guided fuzzer.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

use vault_model::sim::{Rand, run};
use vault_model::{Blob, Secrets, Summary, Value};
use vault_store::copy::Copy;
use vault_verify::{Header, Item, UserStatement, VaultStatement};

fn damage(r: &mut Rand, b: &mut Vec<u8>) {
    for _ in 0..=r.below(4) {
        let len = b.len().max(1);
        let at = r.below(len);
        match r.below(6) {
            0 => b.truncate(at),
            1 if at < b.len() => b[at] ^= 1 << r.below(8),
            2 if at < b.len() => b[at] = [0, 0x17, 0x18, 0x7f, 0x80, 0x9b, 0xbb, 0xff][r.below(8)],
            3 => b.insert(at.min(b.len()), r.number() as u8),
            4 if at < b.len() => drop(b.remove(at)),
            _ => {
                let to = (at + r.below(40)).min(b.len());
                let piece = b[at.min(to)..to].to_vec();
                b.extend(piece);
            }
        }
    }
}

#[test]
fn damaged_bytes_are_refused_or_mean_exactly_what_they_say() {
    let runs: u64 = std::env::var("RUNS")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(60_000);
    let path = format!(
        "{}/../../format/vectors/sample.vaultcopy",
        env!("CARGO_MANIFEST_DIR")
    );
    let file = std::fs::read(path).unwrap();
    let copy = Copy::decode(&file).unwrap();
    let mut seeds: Vec<(u8, Vec<u8>)> = vec![(0, copy.statements[1].0.clone())];
    for item in copy.vaults[0].log.iter().chain(&copy.vaults[0].unsent) {
        match item {
            Item::Statement { statement, .. } => seeds.push((1, statement.clone())),
            Item::Revision { header, .. } => seeds.push((2, header.clone())),
        }
        seeds.push((3, item.to_value().encode()));
    }
    for e in (0..40).flat_map(|s| run(s).heads) {
        seeds.push((4, e.summary.to_value().encode()));
        if e.summary.purged.is_none() {
            seeds.push((5, e.secrets.to_value(&e.summary.seen).encode()));
        }
    }
    let seen = run(0).heads[0].summary.seen.clone();
    // Where the coverage-guided fuzzer starts from.
    if let Some(dir) = std::env::var_os("VAULT_SEEDS") {
        for (n, (kind, b)) in seeds.iter().enumerate() {
            let name = std::path::Path::new(&dir).join(format!("seed{n}"));
            std::fs::write(name, [&[*kind], &b[..]].concat()).unwrap();
        }
    }
    let (mut r, mut accepted) = (Rand::new(1), 0);
    for _ in 0..runs {
        let (kind, mut b) = seeds[r.below(seeds.len())].clone();
        damage(&mut r, &mut b);
        let blob = Blob::from(&b[..]);
        let back = match kind {
            0 => UserStatement::decode(&b).ok().map(|s| s.encode()),
            1 => VaultStatement::decode(&b).ok().map(|s| s.encode()),
            2 => Header::decode(&b).ok().map(|h| h.encode()),
            3 => Value::decode(&blob)
                .ok()
                .and_then(|v| Item::from_value(v).ok())
                .map(|i| i.to_value().encode()),
            4 => Summary::decode(&blob).ok().map(|s| s.to_value().encode()),
            _ => Secrets::decode(&blob, &seen)
                .ok()
                .map(|s| s.to_value(&seen).encode()),
        };
        if let Some(back) = back {
            accepted += 1;
            assert_eq!(back, b, "kind {kind}");
        }
    }
    // A whole file, less often because it is large.
    for _ in 0..runs / 200 {
        let mut b = file.clone();
        damage(&mut r, &mut b);
        let _ = Copy::decode(&b);
    }
    assert!(
        accepted > runs / 100,
        "too few get through to test anything"
    );
}
