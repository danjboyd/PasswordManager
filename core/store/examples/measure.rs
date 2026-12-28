//! Real sizes and speeds: `cargo run --release -p vault-store --example measure
//! [entries] [changes each]`. Uses invented data in a temporary folder. With
//! `memory PATH` it makes such a vault there, or opens it and shows what that
//! takes, as the filling extension would (Linux only).
#![allow(clippy::unwrap_used, clippy::indexing_slicing)]

use std::time::Instant;
use vault_crypto::passphrase::Cost;
use vault_model::{Kind, field};
use vault_store::seal::secret_text;
use vault_store::{Locked, Session};

/// Memory in use now, and the most so far, in MB.
fn memory() -> String {
    let all = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
    let kb = |name: &str| -> f64 {
        let line = all.lines().find(|l| l.starts_with(name));
        let n = line.and_then(|l| l.split_whitespace().nth(1)?.parse::<f64>().ok());
        n.unwrap_or_default() / 1000.0
    };
    format!("{:.1} MB, {:.1} at most", kb("VmRSS"), kb("VmHWM"))
}

fn fill(s: &mut Session, entries: usize) -> Vec<vault_model::EntryId> {
    let v = s.default_vault().unwrap();
    (0..entries)
        .map(|i| {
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
            u.unwrap().entry
        })
        .collect()
}

fn open_once(path: &std::path::Path) {
    let key = path.with_extension("key");
    if !path.exists() {
        let mut s = Session::create(path, b"invented", "Measuring", Cost::MINIMUM).unwrap();
        fill(&mut s, 5000);
        std::fs::write(key, s.hold().unwrap().as_slice()).unwrap();
        return;
    }
    let key = std::fs::read(key).unwrap();
    let locked = Locked::open_to_read(path).unwrap();
    println!("locked: {}", memory());
    let t = Instant::now();
    let s = locked.unlock_with_held(&key).map_err(|e| e.1).unwrap();
    let t = t.elapsed();
    println!("open, {} entries: {} ({t:?})", s.list().len(), memory());
}

fn main() {
    if let [Some(a), Some(path)] = [1, 2].map(|i| std::env::args().nth(i))
        && a == "memory"
    {
        return open_once(path.as_ref());
    }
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
    let start = Instant::now();
    let ids = fill(&mut s, entries);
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
