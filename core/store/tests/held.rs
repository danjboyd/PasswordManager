//! Unlocking with a key that the device's hardware holds, and reading beside
//! the app. All data is invented.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic
)]
mod support;
use support::lab::{COST, Lab, PASS, add, password};
use vault_model::field;
use vault_store::db::Db;
use vault_store::session::read_recovery_code;
use vault_store::{Error, Locked, Session, Together};

fn titles(t: &Together) -> Vec<String> {
    let rows = t.list();
    rows.iter()
        .map(|l| l.summary.text(field::TITLE).to_owned())
        .collect()
}

#[test]
fn the_held_key_opens_the_vault_until_its_let_go() {
    let lab = Lab::new();
    let path = lab.path("a");
    let mut t = Together::new(&path, lab.first()).unwrap();
    let bank = add(t.main_mut(), "Bank", "b");
    assert!(!t.main().is_held().unwrap());
    let old = t.hold().unwrap();
    let key = t.hold().unwrap();
    assert!(t.main().is_held().unwrap());
    drop(t);

    let locked = Locked::open(&path).unwrap();
    assert!(locked.takes_held().unwrap());
    let (locked, e) = locked.unlock_with_held(old.as_slice()).unwrap_err();
    assert!(matches!(e, Error::WrongKey), "{e:?}");
    let (locked, e) = locked.unlock_with_held(b"short").unwrap_err();
    assert!(matches!(e, Error::WrongKey), "{e:?}");
    let s = locked.unlock_with_held(key.as_slice()).unwrap();
    let mut t = Together::new(&path, s).unwrap();
    assert_eq!(password(t.main(), bank), "b");
    t.let_go().unwrap();
    drop(t);
    let locked = Locked::open(&path).unwrap();
    assert!(!locked.takes_held().unwrap());
    let (_, e) = locked.unlock_with_held(key.as_slice()).unwrap_err();
    assert!(matches!(e, Error::WrongKey), "{e:?}");
}

#[test]
fn a_recovered_device_doesnt_know_the_held_key() {
    let lab = Lab::new();
    let path = lab.path("a");
    let s = Session::create(&path, PASS, "Phone", COST).unwrap();
    let mut t = Together::new(&path, s).unwrap();
    let code = t.main_mut().add_recovery_code(None).unwrap();
    let key = t.hold().unwrap();
    drop(t);
    let code = read_recovery_code(&code).unwrap();
    let s = Locked::open(&path)
        .unwrap()
        .recover(code.as_slice(), PASS, "Phone", COST)
        .map_err(|(_, e)| e)
        .unwrap();
    assert!(!s.is_held().unwrap());
    drop(s);
    let e = Together::open_to_read(&path, key.as_slice()).unwrap_err();
    assert!(matches!(e, Error::WrongKey), "{e:?}");
}

#[test]
fn it_reads_beside_the_app_and_changes_nothing() {
    let (home, work) = (Lab::new(), Lab::new());
    let path = home.path("a");
    let mut t = Together::new(&path, home.first()).unwrap();
    let bank = add(t.main_mut(), "Bank", "b");
    let key = t.hold().unwrap();
    // A server that's added while the key is held.
    let place = t.start("Work", "Phone").unwrap();
    let code = work.server.borrow_mut().invite();
    let s = t.at_mut(place).unwrap();
    s.join(&mut work.line(), "https://work", &[7; 32], &code)
        .unwrap();
    work.sync(s);
    t.tell(place).unwrap();
    let badge = add(t.at_mut(place).unwrap(), "Badge", "w");
    // Elsewhere than on Apple's devices, the app keeps the file to itself.
    if !cfg!(target_os = "macos") {
        let e = Together::open_to_read(&path, key.as_slice()).unwrap_err();
        assert!(matches!(e, Error::InUse), "{e:?}");
    }
    drop(t);

    // There, others can read it, but a second program can't open it to write.
    let mut app = Db::open_shared(&path).unwrap();
    let e = Db::open_shared(&path).unwrap_err();
    assert!(matches!(e, Error::InUse), "{e:?}");
    let before = std::fs::read(&path).unwrap();
    let mut r = Together::open_to_read(&path, key.as_slice()).unwrap();
    assert_eq!(titles(&r), ["Badge", "Bank"]);
    assert_eq!(password(r.at(place).unwrap(), badge), "w");
    // The app can write while it's being read.
    app.begin().unwrap().commit().unwrap();
    let tx = app.begin().unwrap();
    tx.set_meta("held", &[]).unwrap();
    // And it can still be read while that isn't finished.
    assert_eq!(password(r.at(place).unwrap(), badge), "w");
    drop(tx);

    assert!(matches!(r.main_mut().hold(), Err(Error::ReadOnly)));
    assert!(matches!(r.let_go(), Err(Error::ReadOnly)));
    let e = r.at_mut(place).unwrap().sync(&mut work.line()).unwrap_err();
    assert!(matches!(e, Error::ReadOnly), "{e:?}");
    let e = r.main_mut().delete(bank).unwrap_err();
    assert!(matches!(e, Error::ReadOnly), "{e:?}");
    drop(r);
    assert_eq!(std::fs::read(&path).unwrap(), before);
}

/// A vault that was locked while a thread still used it is let go of a moment
/// later. Whoever unlocks it right away waits for that.
#[test]
fn a_file_that_is_let_go_of_opens() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("v.db");
    drop(Db::create(&path, |_| Ok(())).unwrap());
    let first = Db::open_shared(&path).unwrap();
    let still = std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(150));
        drop(first);
    });
    Db::open_shared(&path).unwrap();
    still.join().unwrap();
}
