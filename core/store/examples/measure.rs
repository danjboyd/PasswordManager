//! Real sizes and speeds: `cargo run --release -p vault-store --example measure
//! [entries] [changes each]`. Uses invented data in a temporary folder.
#![allow(clippy::unwrap_used, clippy::indexing_slicing)]

use std::time::Instant;
use vault_crypto::passphrase::Cost;
use vault_model::{Kind, field};
use vault_store::seal::secret_text;
use vault_store::{Locked, Session};

fn main() {
    let n: Vec<usize> = std::env::args()
        .skip(1)
        .map(|a| a.parse().unwrap())
        .collect();
    let (entries, changes) = match n[..] {
        [e, c] => (e, c),
        _ => (5000, 10),
    };
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("v");
    let mut s = Session::create(&path, b"invented", "Measuring", Cost::MINIMUM).unwrap();
    let v = s.default_vault().unwrap();
    let start = Instant::now();
    let mut ids = Vec::new();
    for i in 0..entries {
        let u = s.add(v, |e| {
            e.set_kind(Kind::Login);
            e.set_text(field::TITLE, &format!("Example service {i}"));
            e.set_text(field::USERNAME, &format!("sam{i}@example.test"));
            e.set_sites(&[format!("service{i}.example.test")]);
            e.set(
                field::PASSWORD,
                secret_text(&format!("Velvet-Summit-{i}")).unwrap(),
            );
        });
        ids.push(u.unwrap().entry);
    }
    let mb = |b: u64| b as f64 / 1e6;
    let size = || std::fs::metadata(&path).unwrap().len();
    println!(
        "{entries} entries added once: file {:.1} MB, {:?} each",
        mb(size()),
        start.elapsed() / entries as u32
    );
    let start = Instant::now();
    for c in 1..changes {
        for id in &ids {
            s.edit(*id, |e| {
                e.set(
                    field::PASSWORD,
                    secret_text(&format!("Raven-{c}-{id}")).unwrap(),
                )
            })
            .unwrap();
        }
    }
    println!(
        "{changes} revisions each: file {:.1} MB, {:?} per change",
        mb(size()),
        start.elapsed() / (entries * (changes - 1).max(1)) as u32
    );
    let t = Instant::now();
    let copy = s.saved_copy().unwrap();
    println!(
        "saved copy (all headers, current contents): {:.1} MB in {:?}",
        mb(copy.len() as u64),
        t.elapsed()
    );
    let t = Instant::now();
    let r = s.check().unwrap();
    println!(
        "full check: {} revisions, {} problems, {:?}",
        r.revisions,
        r.problems.len(),
        t.elapsed()
    );
    drop(s);
    let locked = Locked::open(&path).unwrap();
    let t = Instant::now();
    vault_crypto::passphrase::stretch(b"x", &[0; 16], Cost::MINIMUM).unwrap();
    let argon = t.elapsed();
    let t = Instant::now();
    let s = locked.unlock(b"invented").map_err(|e| e.1).unwrap();
    println!(
        "unlock: {:?} after the passphrase ({argon:?} for Argon2id)",
        t.elapsed().saturating_sub(argon)
    );
    let t = Instant::now();
    let hits = s
        .list()
        .iter()
        .filter(|l| l.summary.text(field::TITLE).to_lowercase().contains("e 49"))
        .count();
    println!(
        "list, sort and search {} entries: {:?} ({hits} found)",
        s.list().len(),
        t.elapsed()
    );
    // A header with its signature, as sent or stored.
    println!(
        "per revision: header about 330 bytes, signature {} bytes",
        vault_crypto::DUAL_SIG_LEN
    );
}
