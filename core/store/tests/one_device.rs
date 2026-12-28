//! One device, no server: everything in an ordinary day, and the bad ones.
//! All data is invented.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]
use std::path::Path;
use vault_crypto::passphrase::Cost;
use vault_model::entry::Editor;
use vault_model::{EntryId, Kind, Value, field};
use vault_store::copy::CopyKey;
use vault_store::seal::secret_text;
use vault_store::session::read_recovery_code;
use vault_store::{Error, Locked, Session};

const COST: Cost = Cost::MINIMUM;
const PASS: &[u8] = b"an invented passphrase";

fn new(dir: &Path) -> Session {
    Session::create(&dir.join("v.vault"), PASS, "Test computer", COST).unwrap()
}

fn login<'a>(title: &'a str, password: &'a str) -> impl FnOnce(&mut Editor) + 'a {
    move |e| {
        e.set_kind(Kind::Login);
        e.set_text(field::TITLE, title);
        e.set_text(field::USERNAME, "sam@example.test");
        e.set_sites(&["example.test"]);
        e.set(field::PASSWORD, secret_text(password).unwrap());
    }
}

fn add(s: &mut Session, title: &str, password: &str) -> EntryId {
    let v = s.default_vault().unwrap();
    s.add(v, login(title, password)).unwrap().entry
}

fn password(s: &Session, id: EntryId) -> String {
    let e = s.entry(id).unwrap();
    e.secrets
        .get(field::PASSWORD)
        .and_then(Value::as_text)
        .unwrap_or("")
        .to_owned()
}

fn earlier(s: &Session, id: EntryId) -> Vec<String> {
    let e = s.entry(id).unwrap();
    e.secrets
        .earlier(field::PASSWORD)
        .map(|s| s.value.as_text().unwrap().to_owned())
        .collect()
}

fn titles(s: &Session) -> Vec<&str> {
    s.list()
        .iter()
        .map(|l| l.summary.text(field::TITLE))
        .collect()
}

fn assert_sound(s: &Session) {
    assert_eq!(s.check().unwrap().problems, Vec::<String>::new());
}

#[test]
fn a_day_of_use() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("v.vault");
    let mut s = new(dir.path());
    let bank = add(&mut s, "bank", "First-Pass-1");
    add(&mut s, "Airline", "Second-Pass-2");
    assert_eq!(titles(&s), ["Airline", "bank"]);

    let change = s
        .edit(bank, |e| {
            e.set(field::PASSWORD, secret_text("Third-Pass-3").unwrap())
        })
        .unwrap()
        .unwrap();
    s.edit(bank, |e| e.set_text(field::CATEGORY, "Money"))
        .unwrap()
        .unwrap();
    assert!(
        s.edit(bank, |e| e.set_text(field::CATEGORY, "Money"))
            .unwrap()
            .is_none()
    );
    assert_eq!(password(&s, bank), "Third-Pass-3");
    assert_eq!(earlier(&s, bank), ["First-Pass-1"]);

    // Undo puts the password back, keeps the later category, loses nothing.
    s.undo(&change).unwrap();
    assert_eq!(password(&s, bank), "First-Pass-1");
    assert_eq!(s.summary(bank).unwrap().text(field::CATEGORY), "Money");
    assert!(earlier(&s, bank).contains(&"Third-Pass-3".to_owned()));

    let deleted = s.delete(bank).unwrap();
    assert_eq!((titles(&s), s.deleted().len()), (vec!["Airline"], 1));
    s.undo(&deleted).unwrap();
    assert_eq!(titles(&s), ["Airline", "bank"]);
    assert_eq!(password(&s, bank), "First-Pass-1");
    assert_sound(&s);

    // Lock, fail to unlock, unlock.
    let locked = s.lock().unwrap();
    let (locked, e) = locked.unlock(b"wrong").unwrap_err();
    assert!(matches!(e, Error::WrongKey));
    let mut s = locked.unlock(PASS).map_err(|e| e.1).unwrap();
    assert_eq!(password(&s, bank), "First-Pass-1");

    s.set_passphrase(b"another one", COST).unwrap();
    assert!(s.is_passphrase(b"another one").unwrap() && !s.is_passphrase(PASS).unwrap());
    s.set_setting("draft", b"half typed").unwrap();
    drop(s);
    let (l, e) = Locked::open(&path).unwrap().unlock(PASS).unwrap_err();
    assert!(matches!(e, Error::WrongKey));
    let mut s = l.unlock(b"another one").map_err(|e| e.1).unwrap();
    assert_eq!(
        s.setting("draft").unwrap().unwrap().as_slice(),
        b"half typed"
    );

    s.delete(bank).unwrap();
    s.purge(bank).unwrap();
    assert!(s.deleted().is_empty() && matches!(s.entry(bank), Err(Error::NotFound)));
    assert_sound(&s);
}

#[test]
fn changing_kind_keeps_hidden_fields_and_undoing_an_add_deletes_it() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    let v = s.default_vault().unwrap();
    let undo = s.add(v, login("Router", "Hidden-Pass-1")).unwrap();
    s.edit(undo.entry, |e| e.set_kind(Kind::Note)).unwrap();
    s.edit(undo.entry, |e| e.set_kind(Kind::Login)).unwrap();
    assert_eq!(password(&s, undo.entry), "Hidden-Pass-1");
    s.undo(&undo).unwrap();
    assert!(s.list().is_empty());
}

#[test]
fn the_outline_says_whether_there_is_a_one_time_code() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    let shop = add(&mut s, "Shop", "First-Pass-1");
    let has = |s: &Session| s.summary(shop).unwrap().has_code();
    assert!(!has(&s));
    let code = "otpauth://totp/Shop?secret=GEZDGNBVGY3TQOJQ";
    let added = s
        .edit(shop, |e| {
            e.set(field::ONE_TIME_CODE, secret_text(code).unwrap())
        })
        .unwrap()
        .unwrap();
    assert!(has(&s));
    s.edit(shop, |e| e.set_text(field::CATEGORY, "Money"))
        .unwrap();
    assert!(has(&s));
    s.undo(&added).unwrap();
    assert!(!has(&s));
    s.edit(shop, |e| {
        e.set(field::ONE_TIME_CODE, secret_text(code).unwrap())
    })
    .unwrap();
    s.edit(shop, |e| e.set(field::ONE_TIME_CODE, Value::Null))
        .unwrap();
    assert!(!has(&s));
    assert_sound(&s);
}

#[test]
fn one_program_at_a_time_and_only_vault_files() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("v.vault");
    let s = new(dir.path());
    assert!(matches!(Locked::open(&path), Err(Error::InUse)));
    assert!(matches!(
        Session::create(&path, PASS, "x", COST),
        Err(Error::Exists)
    ));
    drop(s);
    assert!(Locked::open(&path).is_ok());
    let other = dir.path().join("other");
    std::fs::write(
        &other,
        b"not a vault at all, but long enough to look at".repeat(100),
    )
    .unwrap();
    assert!(matches!(Locked::open(&other), Err(Error::NotAVault)));
    assert!(matches!(
        Locked::open(&dir.path().join("none")),
        Err(Error::NotFound)
    ));
}

#[test]
fn recovery_code_and_saved_copy_both_get_back_in() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    let id = add(&mut s, "Mail", "Kept-Pass-1");
    s.edit(id, |e| {
        e.set(field::PASSWORD, secret_text("Kept-Pass-2").unwrap())
    })
    .unwrap();
    assert!(!s.has_recovery_code());
    let code = s.add_recovery_code(None).unwrap();
    assert!(s.has_recovery_code());
    let code = read_recovery_code(&code.to_lowercase()).unwrap();
    let copy = s.saved_copy().unwrap();

    for key in [
        CopyKey::Passphrase(PASS),
        CopyKey::Recovery(code.as_slice()),
    ] {
        let mut c = Session::open_copy(&copy, &key).unwrap();
        assert_eq!(password(&c, id), "Kept-Pass-2");
        assert_eq!(earlier(&c, id), ["Kept-Pass-1"]);
        assert!(matches!(c.delete(id), Err(Error::ReadOnly)));
        assert_sound(&c);
    }
    assert!(matches!(
        Session::open_copy(&copy, &CopyKey::Passphrase(b"no")),
        Err(Error::WrongKey)
    ));

    // Any changed byte is noticed. (Every 97th, to keep this quick.)
    for i in (0..copy.len()).step_by(97) {
        let mut bad = copy.clone();
        bad[i] ^= 1;
        assert!(
            Session::open_copy(&bad, &CopyKey::Recovery(code.as_slice())).is_err(),
            "byte {i}"
        );
    }

    // The passphrase is forgotten, on the same computer.
    drop(s);
    let locked = Locked::open(&dir.path().join("v.vault")).unwrap();
    let mut s = locked
        .recover(code.as_slice(), b"new one", "Same computer", COST)
        .map_err(|e| e.1)
        .unwrap();
    s.edit(id, |e| e.set_text(field::TITLE, "Post")).unwrap();
    assert_eq!(
        (password(&s, id).as_str(), s.devices().unwrap().len()),
        ("Kept-Pass-2", 3)
    );
    assert_sound(&s);

    // The computer is lost.
    let path = dir.path().join("new.vault");
    let mut s = Session::restore_copy(
        &path,
        &copy,
        code.as_slice(),
        b"third",
        "New computer",
        COST,
    )
    .unwrap();
    assert_eq!(titles(&s), ["Mail"]);
    s.edit(id, |e| e.set_text(field::TITLE, "Letters")).unwrap();
    assert_sound(&s);
}

#[test]
fn a_removed_recovery_code_opens_nothing_new() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    add(&mut s, "Before", "a");
    let code = s.add_recovery_code(None).unwrap();
    let code = read_recovery_code(&code).unwrap();
    let id = s
        .devices()
        .unwrap()
        .iter()
        .find(|d| d.1.starts_with("Recovery code"))
        .unwrap()
        .0
        .id;
    s.remove_devices(&[id], None).unwrap();
    add(&mut s, "After", "b");
    let copy = s.saved_copy().unwrap();
    assert!(matches!(
        Session::open_copy(&copy, &CopyKey::Recovery(code.as_slice())),
        Err(Error::WrongKey)
    ));
    let c = Session::open_copy(&copy, &CopyKey::Passphrase(PASS)).unwrap();
    assert_eq!(titles(&c), ["After", "Before"]);
    assert_sound(&c);
    drop(s);
    let s = Locked::open(&dir.path().join("v.vault"))
        .unwrap()
        .unlock(PASS)
        .map_err(|e| e.1)
        .unwrap();
    assert_eq!(titles(&s), ["After", "Before"]);
    assert_sound(&s);
}

#[test]
fn an_entry_that_outgrows_its_limit_is_refused_and_history_gives_way_first() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    let id = add(&mut s, "Big", "p0");
    let v = s.default_vault().unwrap();
    let long = "x".repeat(70_000);
    let r = s.add(v, |e| e.set(field::NOTES, secret_text(&long).unwrap()));
    assert!(matches!(r, Err(Error::TooLarge)));
    for i in 1..30 {
        s.edit(id, |e| {
            e.set(field::PASSWORD, secret_text(&format!("p{i}")).unwrap())
        })
        .unwrap();
    }
    assert_eq!(earlier(&s, id).len(), 20);
    assert_eq!(earlier(&s, id)[0], "p28");
    s.edit(id, |e| {
        e.set(field::NOTES, secret_text(&long[..60_000]).unwrap())
    })
    .unwrap();
    assert_sound(&s);
}
