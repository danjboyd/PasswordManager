//! What reviews tried and got away with, until it was fixed.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic,
    missing_docs
)]
mod support;
use support::lab::{COST, Lab, PASS, add};
use vault_crypto::keys::DeviceKeys;
use vault_store::{Error, Locked, Session, keyring};
use vault_verify::{DeviceType, Role};

fn share(lab: &Lab, from: &mut Session, with: &Session, v: vault_model::VaultId, role: Role) {
    from.share(&mut lab.line(), v, &with.person_code(), role, "S")
        .unwrap();
}

fn names(s: &Session) -> Vec<String> {
    let mut all: Vec<_> = s.vaults().into_iter().filter_map(|v| v.name).collect();
    all.sort();
    all
}

/// Making someone an owner doesn't make the vault theirs, and theirs keeps its
/// name, whatever the IDs are.
#[test]
fn a_shared_vault_cannot_take_the_name_of_yours() {
    let lab = Lab::new();
    let mut eve = lab.first();
    let mut bo = lab.person("bo", "Bo's computer");
    let own = bo.new_vault("Family").unwrap();
    lab.sync(&mut bo);
    for _ in 0..6 {
        let v = eve.new_vault("Family").unwrap();
        share(&lab, &mut eve, &bo, v, Role::Owner);
    }
    lab.sync(&mut bo);
    let all = bo.vaults();
    assert_eq!(all.len(), 8);
    let named: Vec<_> = all
        .iter()
        .filter(|v| v.name.as_deref() == Some("Family"))
        .collect();
    assert_eq!(named.len(), 1);
    assert_eq!(named[0].id, own);
}

/// Among other people's vaults, the first to come keeps its name, also after a
/// start. Of two that came at once, neither has it.
#[test]
fn a_later_vault_cannot_take_an_earlier_ones_name() {
    let lab = Lab::new();
    let mut ann = lab.first();
    let mut eve = lab.person("eve", "Eve's");
    let mut bo = lab.person("bo", "Bo's");
    let first = ann.new_vault("Office").unwrap();
    share(&lab, &mut ann, &bo, first, Role::Member);
    lab.sync(&mut bo);
    for _ in 0..6 {
        let v = eve.new_vault("0ffice").unwrap();
        share(&lab, &mut eve, &bo, v, Role::Owner);
    }
    lab.sync(&mut bo);
    let Ok(mut bo) = bo.lock().unwrap().unlock(PASS) else {
        panic!()
    };
    let all = bo.vaults();
    assert!(
        all.iter()
            .all(|v| v.id == first || v.name.as_deref() != Some("Office"))
    );
    assert!(
        all.iter()
            .any(|v| v.id == first && v.name.as_deref() == Some("Office"))
    );
    assert_eq!(names(&bo).iter().filter(|n| n.contains(" (")).count(), 6);

    for from in [&mut ann, &mut eve] {
        let v = from.new_vault("Club").unwrap();
        share(&lab, from, &bo, v, Role::Member);
    }
    lab.sync(&mut bo);
    let clubs: Vec<_> = names(&bo)
        .into_iter()
        .filter(|n| n.starts_with("Club"))
        .collect();
    assert_eq!(clubs, ["Club (1)", "Club (2)"]);
}

#[test]
fn names_that_look_alike_get_a_number() {
    let lab = Lab::new();
    let mut eve = lab.first();
    let mut bo = lab.person("bo", "Bo's computer");
    bo.new_vault("Café").unwrap();
    bo.new_vault("Family").unwrap();
    let tricks = [
        "Cafe\u{301}",
        "Family\u{2800}",
        "Family\u{1d173}",
        "Private\u{2800}",
        "Family\u{fff9}",
        "F\u{430}mily",
        "Pr\u{456}vate",
    ];
    for name in tricks {
        let v = eve.new_vault(name).unwrap();
        share(&lab, &mut eve, &bo, v, Role::Member);
    }
    lab.sync(&mut bo);
    let all = names(&bo);
    assert_eq!(all.len(), 9);
    assert_eq!(
        all.iter().filter(|n| n.contains(" (")).count(),
        7,
        "{all:?}"
    );
}

#[test]
fn swapped_file_takes_the_recovery_code() {
    use vault_store::session::read_recovery_code as rd;
    use vault_verify::UserLog;
    let lab = Lab::new();
    let mut a = Session::create(&lab.path("v"), PASS, "Mine", COST).unwrap();
    add(&mut a, "Bank", "real");
    let code = a.add_recovery_code(None).unwrap();
    drop(a);

    let list = |p: &std::path::Path| -> UserLog {
        let db = rusqlite::Connection::open(p).unwrap();
        let mut q = db
            .prepare("select statement, signature from user_items order by number")
            .unwrap();
        let l: Vec<(Vec<u8>, Vec<u8>)> = q
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap()
            .map(|r| r.unwrap())
            .collect();
        UserLog::replay(l.iter().map(|(a, b)| (&a[..], &b[..]))).unwrap()
    };
    // Attacker: only the locked file, no passphrase, no code.
    let rec = list(&lab.path("v"))
        .devices
        .values()
        .find(|d| d.kind == DeviceType::Recovery)
        .unwrap()
        .clone();
    let evil = lab.path("evil");
    let mut e = Session::create(&evil, b"evil", "x", COST).unwrap();
    let back = e.add_recovery_code(None).unwrap();
    drop(e);
    let log = list(&evil);
    let signer = DeviceKeys::from_recovery_code(rd(&back).unwrap().as_slice()).unwrap();
    let key = keyring::open_user_key(&log, &signer).unwrap();
    let fake = keyring::describe_public(
        rec.signing.clone(),
        rec.opening.clone(),
        rec.kind,
        "Recovery code",
        &key,
    )
    .unwrap();
    let ((st, sig), log) = keyring::add_device(&log, &signer, &key, fake).unwrap();
    rusqlite::Connection::open(&evil)
        .unwrap()
        .execute(
            "insert into user_items values (?1,?2,?3,?4)",
            (&log.id.0[..], log.count as i64, &st, &sig),
        )
        .unwrap();
    std::fs::copy(&evil, lab.path("v")).unwrap();

    // Victim: the passphrase "is wrong", so the recovery code it is.
    let l = Locked::open(&lab.path("v")).unwrap();
    let Err((l, Error::WrongKey)) = l.unlock(PASS) else {
        panic!()
    };
    let r = l.recover(rd(&code).unwrap().as_slice(), b"new one", "Mine", COST);
    assert!(matches!(r, Err((_, Error::Unvouched))));
}

#[test]
fn recovering_keeps_what_must_be_changed() {
    let lab = Lab::new();
    let mut ann = lab.first();
    let bo = lab.person("bo", "Bo's");
    let v = ann.new_vault("Home").unwrap();
    share(&lab, &mut ann, &bo, v, Role::Member);
    let id = ann
        .add(v, |e| {
            e.set(
                vault_model::field::PASSWORD,
                vault_store::seal::secret_text("x").unwrap(),
            );
        })
        .unwrap()
        .entry;
    lab.sync(&mut ann);
    ann.unshare(&mut lab.line(), v, bo.user_id()).unwrap();
    assert!(ann.seen().unwrap().contains(&id));
    let code = ann.add_recovery_code(Some(&mut lab.line())).unwrap();
    let l = ann.lock().unwrap();
    let ann = l
        .recover(
            vault_store::session::read_recovery_code(&code)
                .unwrap()
                .as_slice(),
            PASS,
            "again",
            COST,
        )
        .map_err(|e| e.1)
        .unwrap();
    assert!(ann.seen().unwrap().contains(&id));
}
