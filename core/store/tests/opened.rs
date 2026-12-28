//! Secrets are opened only when a value is shown, copied, edited, filled or
//! checked. This counts the openings. All data is invented.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]
mod support;
use support::lab::{COST, Lab, PASS, add, password, set};
use vault_model::field;
use vault_store::Locked;
use vault_store::copy::CopyKey;
use vault_store::seal::opened;
use vault_store::session::together::Together;

/// What `f` gives, and how many versions had their secrets opened meanwhile.
fn count<T>(f: impl FnOnce() -> T) -> (T, u64) {
    let before = opened();
    let t = f();
    (t, opened() - before)
}

#[test]
fn an_ordinary_day_opens_only_the_entries_that_are_used() {
    let lab = Lab::new();
    let mut a = lab.first();
    let (ids, n) = count(|| {
        (0..50)
            .map(|i| add(&mut a, &format!("Entry {i}"), "invented"))
            .collect::<Vec<_>>()
    });
    assert_eq!(n, 0, "adding");
    // The lab's own `sync` also checks the file, which opens everything.
    let (_, n) = count(|| a.sync(&mut lab.line()).unwrap());
    assert_eq!(n, 0, "sending");
    let (mut b, n) = count(|| lab.pair(&mut a, "b"));
    assert_eq!(
        (b.list().len(), n),
        (50, 0),
        "a second computer gets them all"
    );

    // One use, one entry.
    assert_eq!(count(|| password(&b, ids[7])), ("invented".into(), 1));
    assert_eq!(count(|| set(&mut b, ids[7], "another")).1, 1, "editing");
    let (undo, n) = count(|| b.delete(ids[8]).unwrap());
    assert_eq!(n, 1, "deleting writes the entry again");
    assert_eq!(b.deleted().len(), 1);
    // The version before, the one made, and the current one.
    assert_eq!(count(|| b.undo(&undo).unwrap()).1, 3, "undoing");
    assert_eq!(count(|| b.purge(ids[9]).unwrap()).1, 0, "deleting forever");

    let ((), n) = count(|| {
        b.sync(&mut lab.line()).unwrap();
        a.sync(&mut lab.line()).unwrap();
        b.set_passphrase(PASS, COST).unwrap();
        b.tidy().unwrap();
        for l in b.list() {
            assert!(l.summary.text(field::TITLE).starts_with("Entry"));
            assert!(!b.needs_choice(l.id).unwrap());
        }
    });
    assert_eq!(n, 0, "syncing, a new passphrase, tidying up and the list");

    let code = b.add_recovery_code(Some(&mut lab.line())).unwrap();
    let (copy, n) = count(|| b.saved_copy().unwrap());
    assert_eq!(n, 0, "saving a copy");
    let key = vault_store::session::read_recovery_code(&code).unwrap();
    let (c, n) = count(|| {
        vault_store::Session::open_copy(&copy, &CopyKey::Recovery(key.as_slice())).unwrap()
    });
    assert_eq!((c.list().len(), n), (49, 0), "looking into a saved copy");

    let (b, n) = count(|| b.lock().unwrap().unlock(PASS).map_err(|e| e.1).unwrap());
    assert_eq!((b.list().len(), n), (49, 0), "locking and unlocking");
    assert_eq!(count(|| password(&b, ids[7])), ("another".into(), 1));
}

#[test]
fn a_disagreement_opens_only_that_entry() {
    let lab = Lab::new();
    let mut a = lab.first();
    let ids: Vec<_> = (0..20)
        .map(|i| add(&mut a, &format!("Entry {i}"), "invented"))
        .collect();
    a.sync(&mut lab.line()).unwrap();
    let mut b = lab.pair(&mut a, "b");
    set(&mut a, ids[3], "from a");
    set(&mut b, ids[3], "from b");
    let ((), n) = count(|| {
        a.sync(&mut lab.line()).unwrap();
        b.sync(&mut lab.line()).unwrap();
        a.sync(&mut lab.line()).unwrap();
    });
    assert_eq!(n, 0, "putting two edits together");
    // The list says that this one needs a choice, and has to look for that.
    let (apart, n) = count(|| {
        let all = a.list();
        all.iter().filter(|l| a.needs_choice(l.id).unwrap()).count()
    });
    assert_eq!((apart, n), (1, 2), "both versions of one entry");
}

#[test]
fn the_filling_extension_opens_only_what_it_fills() {
    let lab = Lab::new();
    let mut a = lab.first();
    let ids: Vec<_> = (0..20)
        .map(|i| add(&mut a, &format!("Entry {i}"), "invented"))
        .collect();
    let path = lab.path("a");
    let mut all = Together::new(&path, a).unwrap();
    let key = all.hold().unwrap();
    drop(all);
    assert!(Locked::open_to_read(&path).unwrap().takes_held().unwrap());
    let (t, n) = count(|| Together::open_to_read(&path, key.as_slice()).unwrap());
    assert_eq!((t.list().len(), n), (20, 0), "unlocking and the list");
    let (e, n) = count(|| t.entry(ids[5]).unwrap());
    assert!(e.secrets.get(field::PASSWORD).is_some());
    assert_eq!(n, 1, "filling");
}
