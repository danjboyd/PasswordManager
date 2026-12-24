//! What a removed device can do with its old keys and a server on its side.
//! Each of these once worked. All data is invented.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic
)]
mod support;
use support::Vault;
use support::lab::{COST, Lab, PASS, add, password, set};
use vault_crypto::keys::DeviceKeys;
use vault_model::entry::Change;
use vault_model::{Entry, EntryId, Kind, RevisionId, field};
use vault_store::seal::secret_text;
use vault_store::{Error, Session, keyring};
use vault_verify::vault::People;
use vault_verify::{Fault, Header, Item, NO_HASH, StatementType, VaultLog, VaultStatement};

fn recovery(lab: &Lab, a: &mut Session) -> DeviceKeys {
    let t = a.add_recovery_code(Some(&mut lab.line())).unwrap();
    let c = vault_store::session::read_recovery_code(&t).unwrap();
    DeviceKeys::from_recovery_code(c.as_slice()).unwrap()
}
fn remove(lab: &Lab, a: &mut Session, d: &DeviceKeys) {
    a.remove_devices(&[keyring::device_id(d).unwrap()], Some(&mut lab.line()))
        .unwrap();
}
fn push(v: &mut Vault, item: Item, people: &People) {
    if let Err(f) = v.log.apply(&item, people, true) {
        // An honest check would refuse this. The server here isn't honest.
        assert_eq!(f, Fault::NotAllowed);
        v.log.number += 1;
        v.log.hash = VaultLog::next_hash(&v.log.hash, &item.hash());
        if let Item::Statement { statement, .. } = &item {
            let s = VaultStatement::decode(statement).unwrap();
            v.log.members = s.members;
            v.log.key_number = s.key_number;
            v.log.key_check = s.key_check;
            v.log.last_statement = VaultStatement::hash(statement);
        }
    }
    v.items.push((v.log.hash, item));
}
fn truncate(v: &Vault, n: usize, people: &People) -> Vault {
    let mut o = Vault {
        log: VaultLog::empty(v.log.id),
        items: vec![],
    };
    for (_, i) in v.items.iter().take(n) {
        push(&mut o, i.clone(), people);
    }
    o
}
fn header(v: &VaultLog, entry: EntryId, d: &DeviceKeys, parents: Vec<RevisionId>) -> Header {
    let id = keyring::device_id(d).unwrap();
    let c = v.chains.get(&id).copied().unwrap_or_default();
    Header {
        vault: v.id,
        entry,
        revision: RevisionId(vault_crypto::rng::array()),
        parents,
        key_number: v.key_number,
        author: id,
        count: c.count + 1,
        previous: c.last,
        seen_number: v.number,
        seen_hash: v.hash,
        summary: (NO_HASH, 0),
        secrets: (NO_HASH, 0),
    }
}

#[test]
fn a_removed_device_cant_offer_a_vault_of_its_own() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "Old-1");
    lab.sync(&mut a);
    let d = recovery(&lab, &mut a);
    remove(&lab, &mut a, &d);
    lab.sync(&mut a);
    let people = lab.server.borrow().state.people.clone();
    let mut me = people.values().next().unwrap().clone();
    assert!(!me.devices.contains_key(&keyring::device_id(&d).unwrap()));
    me.key_number = 1; // a claim nobody checks
    let real = a.default_vault().unwrap();
    let (item, id, keys) = loop {
        let x = keyring::create_vault(&me, &d, None).unwrap();
        if x.1 < real {
            break x;
        }
    };
    let mut v = Vault {
        log: VaultLog::empty(id),
        items: vec![],
    };
    push(&mut v, item, &people);
    // an entry with the same ID as the real one
    let e = Entry::default()
        .change(
            Change {
                device: keyring::device_id(&d).unwrap(),
                time: 1,
            },
            &[],
        )
        .unwrap();
    let mut e = e;
    e.set_kind(Kind::Login);
    e.set_text(field::TITLE, "Mail");
    e.set(field::PASSWORD, secret_text("Old-1").unwrap());
    let e = e.save().unwrap().unwrap();
    let h = header(&v.log, mail, &d, vec![]);
    let i = vault_store::seal::seal_revision(h, &e, keys.get(1).unwrap(), &d.sign).unwrap();
    push(&mut v, i, &people);
    lab.server.borrow_mut().state.vaults.insert(id, v);
    // The server offers it. Nothing here takes it in.
    let refused = a.sync(&mut lab.line());
    assert!(
        matches!(refused, Err(Error::BadServer(Fault::NotAllowed))),
        "{refused:?}"
    );
    assert_eq!(a.default_vault().unwrap(), real);
    assert_eq!(password(&a, mail), "Old-1");
    set(&mut a, mail, "Changed-after-removal");
    drop(a.sync(&mut lab.line()));
    assert_eq!(lab.server.borrow().state.vaults[&id].items.len(), 2);
}

#[test]
fn a_removed_device_cant_undo_its_removal() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "Old-1");
    lab.sync(&mut a);
    let d = recovery(&lab, &mut a);
    let real = a.default_vault().unwrap();
    let old = lab.server.borrow().state.clone();
    let me0 = old.people.values().next().unwrap().clone();
    let uk = keyring::open_user_key(&me0, &d).unwrap();
    let keys = keyring::open_vault_keys(&old.vaults[&real].log, me0.id, &uk).unwrap();
    remove(&lab, &mut a, &d);
    lab.sync(&mut a);
    let people = lab.server.borrow().state.people.clone();
    let mut v = truncate(&lab.server.borrow().state.vaults[&real], 2, &people);
    let l = v.log.clone();
    let s = VaultStatement {
        kind: StatementType::Restored,
        vault: real,
        previous: l.last_statement,
        author: keyring::device_id(&d).unwrap(),
        key_number: l.key_number,
        key_check: l.key_check,
        members: l.members.clone(),
        keys: Default::default(),
        nonce: None,
        restored: Some((l.number, l.hash)),
        name: None,
    }
    .encode();
    let sig = d.sign.sign("vault/vault/v1", &s).unwrap().encode();
    push(
        &mut v,
        Item::Statement {
            statement: s,
            signature: sig,
        },
        &people,
    );
    let Item::Revision {
        header: hb, parts, ..
    } = v.items[1].1.clone()
    else {
        panic!()
    };
    let h0 = Header::decode(&hb).unwrap();
    let (p1, p2) = parts.unwrap();
    let k = keys.get(1).unwrap();
    let sm = vault_store::seal::open_summary(&h0, k, &p1).unwrap();
    let se = vault_store::seal::open_secrets(&h0, k, &sm.seen, &p2).unwrap();
    let e = Entry {
        summary: sm.clone(),
        secrets: se,
    }
    .change(
        Change {
            device: keyring::device_id(&d).unwrap(),
            time: 1,
        },
        &[&sm],
    )
    .unwrap()
    .purge();
    let i = vault_store::seal::seal_revision(
        header(&v.log, mail, &d, vec![h0.revision]),
        &e,
        k,
        &d.sign,
    )
    .unwrap();
    push(&mut v, i, &people);
    lab.server.borrow_mut().state.vaults.insert(real, v);
    // Neither by itself, nor when its owner believes there was a restore.
    for confirmed in [false, true] {
        let refused = if confirmed {
            a.sync_restored(&mut lab.line())
        } else {
            a.sync(&mut lab.line())
        };
        assert!(
            matches!(refused, Err(Error::BadServer(Fault::NotAllowed))),
            "{refused:?}"
        );
        assert_eq!(password(&a, mail), "Old-1");
    }
}

#[test]
fn a_removed_device_cant_replace_the_new_key() {
    // It may say which user key it sealed to, truly or not.
    replace_the_new_key(1, Fault::KeyNumber);
    replace_the_new_key(2, Fault::NotAllowed);
}

fn replace_the_new_key(says: u64, fault: Fault) {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "Old-1");
    lab.sync(&mut a);
    let mut b = lab.pair(&mut a, "b");
    let d = recovery(&lab, &mut a);
    let real = a.default_vault().unwrap();
    let old = lab.server.borrow().state.clone();
    let me0 = old.people.values().next().unwrap().clone();
    let uk = keyring::open_user_key(&me0, &d).unwrap();
    let mut keys = keyring::open_vault_keys(&old.vaults[&real].log, me0.id, &uk).unwrap();
    remove(&lab, &mut a, &d);
    lab.sync(&mut a);
    let people = lab.server.borrow().state.people.clone();
    let mut claim = people.clone();
    claim.values_mut().next().unwrap().key_number = says;
    let mut v = truncate(&lab.server.borrow().state.vaults[&real], 2, &people);
    let i = keyring::change_vault(&v.log, &mut keys, &claim, &d, keyring::Edit::NewKey).unwrap();
    push(&mut v, i, &people);
    lab.server.borrow_mut().state.vaults.insert(real, v);
    let refused = b.sync(&mut lab.line());
    assert!(
        matches!(refused, Err(Error::BadServer(f)) if f == fault),
        "{refused:?}"
    );
    set(&mut b, mail, "Written-after-removal");
    drop(b.sync(&mut lab.line()));
    assert_eq!(lab.server.borrow().state.vaults[&real].items.len(), 3);
}

#[test]
fn two_histories_are_noticed_even_after_a_restore() {
    for restored in [false, true] {
        let lab = Lab::new();
        let mut a = lab.first();
        let mail = add(&mut a, "Mail", "One-1");
        lab.sync(&mut a);
        let mut b = lab.pair(&mut a, "b");
        let people = lab.server.borrow().state.people.clone();
        let real = a.default_vault().unwrap();
        if restored {
            let v = truncate(&lab.server.borrow().state.vaults[&real], 1, &people);
            lab.server.borrow_mut().state.vaults.insert(real, v);
            assert!(matches!(a.sync(&mut lab.line()), Err(Error::Restored(1))));
            a.sync_restored(&mut lab.line()).unwrap();
            lab.sync(&mut a);
            lab.sync(&mut b);
            // both sides have since synced normally, in full
            set(&mut a, mail, "Two-2");
            lab.sync(&mut a);
            lab.sync(&mut b);
            set(&mut b, mail, "Three-3");
            lab.sync(&mut b);
            lab.sync(&mut a);
        }
        let other = add(&mut a, "Other", "x");
        lab.sync(&mut a);
        lab.sync(&mut b);
        let fork = lab.server.borrow().state.clone();
        set(&mut a, mail, "Only-A-sees-this");
        lab.sync(&mut a);
        let for_a = std::mem::replace(&mut lab.server.borrow_mut().state, fork);
        set(&mut b, other, "b1");
        lab.sync(&mut b);
        set(&mut b, other, "b2");
        lab.sync(&mut b);
        let its = lab.server.borrow().state.vaults[&real].items.clone();
        let mut st = for_a;
        let v = st.vaults.get_mut(&real).unwrap();
        for (_, i) in &its[its.len() - 2..] {
            let h = VaultLog::next_hash(&v.log.hash, &i.hash());
            v.log.hash = h;
            v.log.number += 1;
            v.items.push((h, i.clone()));
        }
        lab.server.borrow_mut().state = st;
        let refused = a.sync(&mut lab.line());
        assert!(
            matches!(refused, Err(Error::BadServer(Fault::LogHash))),
            "restored: {restored}: {refused:?}"
        );
    }
}

#[test]
fn everything_comes_back_with_only_the_recovery_code() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    let t = a.add_recovery_code(Some(&mut lab.line())).unwrap();
    let code = vault_store::session::read_recovery_code(&t).unwrap();
    let start = |name: &str, code: &[u8]| {
        let (path, at) = (lab.path(name), "https://test");
        Session::from_server(
            &path,
            &mut lab.line(),
            at,
            &[],
            code,
            None,
            name,
            PASS,
            || Ok(COST),
        )
    };
    // The list may have changed since, in every way.
    let b = lab.pair(&mut a, "b");
    set(&mut a, mail, "Two-2");
    let team = a.new_vault("Team").unwrap();
    a.remove_devices(&[b.device_id().unwrap()], Some(&mut lab.line()))
        .unwrap();
    lab.sync(&mut a);

    assert!(matches!(start("c", &[7; 20]), Err(Error::Refused(c)) if c == "auth"));
    assert!(!lab.path("c").exists());
    let mut c = start("c", code.as_slice()).unwrap();
    lab.sync(&mut c);
    assert_eq!(password(&c, mail), "Two-2");
    assert!(c.vaults().iter().any(|v| v.id == team));
    assert!(matches!(start("c", code.as_slice()), Err(Error::Exists)));
    // The lost computer is shut out, and the code still works.
    c.remove_devices(&[a.device_id().unwrap()], Some(&mut lab.line()))
        .unwrap();
    lab.sync(&mut c);
    set(&mut c, mail, "Three-3");
    lab.sync(&mut c);
    assert!(a.sync(&mut lab.line()).is_err());
    let mut d = start("d", code.as_slice()).unwrap();
    lab.sync(&mut d);
    assert_eq!(password(&d, mail), "Three-3");
    // Until it's removed itself.
    let own = DeviceKeys::from_recovery_code(code.as_slice()).unwrap();
    remove(&lab, &mut d, &own);
    assert!(matches!(start("e", code.as_slice()), Err(Error::Refused(c)) if c == "auth"));
}

#[test]
fn a_server_cant_put_a_recovery_code_in_a_list_of_its_own() {
    let lab = Lab::new();
    let mut a = lab.first();
    let before = lab.server.borrow().state.clone();
    let t = a.add_recovery_code(Some(&mut lab.line())).unwrap();
    let code = vault_store::session::read_recovery_code(&t).unwrap();
    let code_id = keyring::device_id(&DeviceKeys::from_recovery_code(code.as_slice()).unwrap());
    let (me, code_id) = (a.user_id(), code_id.unwrap());
    let real = lab.server.borrow().state.people[&me].devices[&code_id].clone();
    let start = |name: &str| {
        let (path, at) = (lab.path(name), "https://test");
        let code = code.as_slice();
        Session::from_server(
            &path,
            &mut lab.line(),
            at,
            &[],
            code,
            None,
            name,
            PASS,
            || Ok(COST),
        )
    };

    // Whoever runs the server makes up a person, and gives them the code's
    // public keys, which it knows.
    let theirs = DeviceKeys::generate().unwrap();
    let (first, log, key) =
        keyring::create_user(&theirs, vault_verify::DeviceType::App, "x").unwrap();
    let mut fake = keyring::describe_public(
        real.signing.clone(),
        real.opening.clone(),
        real.kind,
        "Recovery code",
        &key,
    )
    .unwrap();
    // The code's real signature names the real person.
    fake.vouched.clone_from(&real.vouched);
    let forged = keyring::add_device(&log, &theirs, &key, fake.clone());
    assert!(matches!(forged, Err(Error::Damaged(Fault::Forged))));
    fake.vouched = None;
    let (second, log) = keyring::add_device(&log, &theirs, &key, fake).unwrap();
    {
        let mut s = lab.server.borrow_mut();
        s.state = before;
        s.state.people = [(log.id, log.clone())].into();
        s.state.statements = [(log.id, vec![first, second])].into();
    }
    assert!(matches!(start("b"), Err(Error::Unvouched)));
    // Nor may it name someone else.
    lab.server.borrow_mut().claims = Some(me);
    assert!(start("b").is_err());
    assert!(!lab.path("b").exists());
}
