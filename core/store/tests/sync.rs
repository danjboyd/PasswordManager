//! Several devices and a server, honest and not. All data is invented.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic
)]
mod support;
use std::cell::RefCell;
use std::path::Path;
use std::rc::Rc;
use support::lab::{COST, Lab, PASS, add, password, set};
use vault_model::cbor::Fields;
use vault_model::{Blob, EntryId, Value, field};
use vault_store::pairing::Pairing;
use vault_store::session::relay::{Relay, Request, Step};
use vault_store::session::sync::Synced;
use vault_store::{Error, Session};
use vault_verify::Fault;

/// Sync in steps, doing `between` while each request is on its way.
fn in_steps(
    lab: &Lab,
    s: &mut Session,
    mut between: impl FnMut(&mut Session, usize),
) -> vault_store::Result<Synced> {
    let mut relay = Relay::default();
    for n in 0.. {
        match s.sync_step(&mut relay, false)? {
            Step::Send(r) => {
                between(s, n);
                let reply = lab.answer(&r);
                relay.answer(r, reply);
            }
            Step::Done(d) => return Ok(d),
            Step::Large => return s.sync(&mut lab.line()),
        }
    }
    unreachable!()
}

#[test]
fn a_full_vault_meets_a_server_for_the_first_time_in_steps() {
    let lab = Lab::new();
    let mut a = Session::create(&lab.path("a"), PASS, "A", COST).unwrap();
    // More than goes in one request, and more than one vault.
    for i in 0..300 {
        add(&mut a, &format!("Entry {i}"), "invented");
    }
    let team = a.new_vault("Team").unwrap();
    a.add(team, |e| e.set_text(field::TITLE, "Shared")).unwrap();
    let code = lab.server.borrow_mut().invite();
    a.join(&mut lab.line(), "https://test", &[], &code).unwrap();
    // It has less than this vault does, but it was never put back.
    let done = in_steps(&lab, &mut a, |_, _| {}).unwrap();
    assert_eq!((done.sent, a.unsent().unwrap()), (303, 0));
    let b = lab.pair(&mut a, "b");
    assert_eq!(picture(&a), picture(&b));
}

/// Everything a session shows, to compare two of them.
fn picture(s: &Session) -> Vec<(EntryId, bool, Vec<u8>, Vec<u8>)> {
    let mut all: Vec<_> = s
        .list()
        .iter()
        .map(|l| (l.id, false))
        .chain(s.deleted().iter().map(|l| (l.id, true)))
        .map(|(id, deleted)| {
            let e = s.entry(id).unwrap();
            let secrets = e.secrets.to_value(&e.summary.seen).encode();
            (id, deleted, e.summary.to_value().encode(), secrets)
        })
        .collect();
    all.sort();
    all
}

#[test]
fn two_computers_edit_offline_and_end_identical() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    let bank = add(&mut a, "Bank", "Two-2");
    let old = add(&mut a, "Old", "Three-3");
    lab.sync(&mut a);
    let mut b = lab.pair(&mut a, "b");
    lab.sync(&mut a);
    assert_eq!(picture(&a), picture(&b));

    // Both offline.
    set(&mut a, mail, "Mail-from-A");
    a.edit(bank, |e| e.set_text(field::USERNAME, "sam"))
        .unwrap();
    a.delete(old).unwrap();
    let new = add(&mut a, "New on A", "Four-4");
    set(&mut b, mail, "Mail-from-B");
    b.edit(bank, |e| e.set_text(field::CATEGORY, "Money"))
        .unwrap();
    b.edit(old, |e| e.set_text(field::TITLE, "Still used"))
        .unwrap();
    add(&mut b, "New on B", "Five-5");
    lab.sync(&mut a);
    lab.sync(&mut b);
    lab.sync(&mut a);
    assert_eq!(picture(&a), picture(&b));
    assert_eq!(a.list().len(), 5);
    assert_eq!(password(&b, new), "Four-4");
    // Both passwords are kept, and both computers ask.
    assert!(a.needs_choice(mail).unwrap() && b.needs_choice(mail).unwrap());
    set(&mut b, mail, "Mail-from-A");
    lab.sync(&mut b);
    lab.sync(&mut a);
    assert!(!a.needs_choice(mail).unwrap());
    assert_eq!(password(&a, mail), "Mail-from-A");
    assert_eq!(picture(&a), picture(&b));

    // Deleted forever goes everywhere, contents and all.
    a.purge(new).unwrap();
    lab.sync(&mut a);
    lab.sync(&mut b);
    assert!(b.entry(new).is_err());
    assert_eq!(picture(&a), picture(&b));
}

#[test]
fn random_days_on_three_computers() {
    let runs = std::env::var("VAULT_SYNC_RUNS").map_or(4, |r| r.parse().unwrap());
    for seed in 0..runs {
        random_day(seed);
    }
}

fn random_day(seed: u64) {
    let lab = Lab::new();
    let mut x = seed.wrapping_mul(0x9e37_79b9_7f4a_7c15) | 1;
    let mut roll = |n: u64| {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        (x % n) as usize
    };
    let mut a = lab.first();
    for i in 0..4 {
        add(&mut a, &format!("Entry {i}"), "Start-0");
    }
    lab.sync(&mut a);
    let b = lab.pair(&mut a, "b");
    let c = lab.pair(&mut a, "c");
    let mut all = [a, b, c];
    // Each may also be partway through a sync that's taken in steps, with a
    // request sent or an answer waiting while other things happen.
    let mut partway: [Option<(Relay, Option<Request>)>; 3] = [None, None, None];
    for step in 0..120 {
        let who = roll(3);
        let s = &mut all[who];
        if roll(2) == 0 {
            let (relay, asked) = partway[who].get_or_insert_default();
            if let Some(r) = asked.take() {
                let reply = lab.answer(&r);
                relay.answer(r, reply);
            }
            match s.sync_step(relay, false) {
                Ok(Step::Send(r)) => *asked = Some(r),
                Ok(_) => partway[who] = None,
                Err(e) => panic!("seed {seed} step {step}: {e}"),
            }
            continue;
        }
        let ids: Vec<EntryId> = s.list().iter().map(|l| l.id).collect();
        let gone: Vec<EntryId> = s.deleted().iter().map(|l| l.id).collect();
        match roll(10) {
            0 => drop(add(s, &format!("Step {step}"), "New-1")),
            1..=4 if !ids.is_empty() => {
                set(s, ids[roll(ids.len() as u64)], &format!("P-{step}"));
            }
            5 if !ids.is_empty() => {
                s.edit(ids[roll(ids.len() as u64)], |e| {
                    e.set_text(field::TITLE, &format!("T {step}"));
                })
                .unwrap();
            }
            6 if !ids.is_empty() => drop(s.delete(ids[roll(ids.len() as u64)]).unwrap()),
            7 if !gone.is_empty() => {
                let id = gone[roll(gone.len() as u64)];
                if roll(2) == 0 {
                    s.purge(id).unwrap();
                } else {
                    s.restore(id).unwrap();
                }
            }
            _ => drop(s.sync(&mut lab.line()).unwrap()),
        }
    }
    for _ in 0..2 {
        all.iter_mut().for_each(|s| lab.sync(s));
    }
    assert_eq!(picture(&all[0]), picture(&all[1]), "seed {seed}");
    assert_eq!(picture(&all[0]), picture(&all[2]), "seed {seed}");
}

#[test]
fn the_vault_can_be_used_while_it_syncs() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    lab.sync(&mut a);
    let mut b = lab.pair(&mut a, "b");
    lab.sync(&mut a);

    // A quiet sync takes few requests.
    let mut asked = 0;
    let d = in_steps(&lab, &mut a, |_, _| asked += 1).unwrap();
    assert_eq!((d, asked), (Synced::default(), 4));

    // A change before every answer, on both sides, still ends.
    let mut edits = 0;
    for i in 0..5 {
        set(&mut b, mail, &format!("B-{i}"));
        in_steps(&lab, &mut b, |_, _| {}).unwrap();
        in_steps(&lab, &mut a, |s, n| {
            if n < 12 {
                add(s, &format!("Typed {i}-{n}"), "Two-2");
                edits += 1;
            }
        })
        .unwrap();
        assert_eq!(a.unsent().unwrap(), 0);
        assert!(password(&a, mail) == format!("B-{i}"));
    }
    in_steps(&lab, &mut b, |_, _| {}).unwrap();
    assert_eq!(picture(&a), picture(&b));
    assert_eq!(b.list().len(), 1 + edits);

    // The token runs out halfway.
    set(&mut a, mail, "Later");
    in_steps(&lab, &mut a, |_, n| {
        if n == 2 {
            lab.server.borrow_mut().tokens.clear();
        }
    })
    .unwrap();
    assert_eq!(a.unsent().unwrap(), 0);

    // Too much for steps: it says so, and an ordinary sync does it.
    for i in 0..700 {
        add(&mut a, &format!("Many {i}"), "Three-3");
    }
    in_steps(&lab, &mut a, |_, _| {}).unwrap();
    let mut relay = Relay::default();
    loop {
        match b.sync_step(&mut relay, false).unwrap() {
            Step::Send(r) => {
                let reply = lab.answer(&r);
                relay.answer(r, reply);
            }
            Step::Large => break,
            Step::Done(d) => panic!("{d:?}"),
        }
    }
    lab.sync(&mut b);
    assert_eq!(picture(&a), picture(&b));

    // A server that was put back still needs a person's word.
    let backup = lab.server.borrow().state.clone();
    set(&mut a, mail, "Lost");
    lab.sync(&mut a);
    lab.server.borrow_mut().state = backup;
    let e = in_steps(&lab, &mut a, |_, _| {}).unwrap_err();
    assert!(matches!(e, Error::Restored(1)), "{e:?}");
}

#[test]
fn a_change_under_an_old_key_is_sealed_again() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    let mut b = lab.pair(&mut a, "b");
    let c = lab.pair(&mut a, "c");
    lab.sync(&mut b);
    let c_id = b
        .devices()
        .unwrap()
        .iter()
        .find(|(_, n)| n == "c")
        .unwrap()
        .0
        .id;

    // B writes offline, some of it twice, while A removes C.
    set(&mut b, mail, "From-B-1");
    set(&mut b, mail, "From-B-2");
    let new = add(&mut b, "New on B", "Kept-3");
    let gone = add(&mut b, "Gone", "Gone-4");
    b.delete(gone).unwrap();
    b.purge(gone).unwrap();
    a.remove_devices(&[c_id], Some(&mut lab.line())).unwrap();
    set(&mut a, mail, "From-A");
    lab.sync(&mut a);
    lab.sync(&mut b);
    lab.sync(&mut a);
    assert_eq!(picture(&a), picture(&b));
    assert_eq!(password(&a, new), "Kept-3");
    let choices = a
        .entry(mail)
        .unwrap()
        .secrets
        .choices(field::PASSWORD)
        .len();
    assert_eq!(choices, 2);

    // The removed computer can't sync, and still opens what it had.
    let mut c = c;
    let e = c.sync(&mut lab.line()).unwrap_err();
    assert!(matches!(e, Error::Refused(_)), "{e:?}");
    assert_eq!(password(&c, mail), "One-1");
}

#[test]
fn a_restored_server_loses_nothing() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    lab.sync(&mut a);
    let mut b = lab.pair(&mut a, "b");
    let backup = lab.server.borrow().state.clone();

    // After the backup: changes from both, a new recovery code, a removed device.
    let c = lab.pair(&mut a, "c");
    drop(c);
    lab.sync(&mut b);
    set(&mut b, mail, "Two-2");
    lab.sync(&mut b);
    lab.sync(&mut a);
    let later = add(&mut a, "Later", "Three-3");
    let c_id = a
        .devices()
        .unwrap()
        .iter()
        .find(|(_, n)| n == "c")
        .unwrap()
        .0
        .id;
    a.remove_devices(&[c_id], Some(&mut lab.line())).unwrap();
    set(&mut a, mail, "Four-4");
    lab.sync(&mut a);
    lab.sync(&mut b);
    set(&mut b, mail, "Five-5");
    lab.sync(&mut b);
    let offline = add(&mut a, "Only on A", "Six-6");

    lab.server.borrow_mut().state = backup;
    // Nobody accepts that without being asked, and nothing changes here.
    let before = picture(&a);
    let e = a.sync(&mut lab.line()).unwrap_err();
    assert!(matches!(e, Error::Restored(n) if n >= 4), "{e:?}");
    assert_eq!(picture(&a), before);
    a.sync_restored(&mut lab.line()).unwrap();
    lab.sync(&mut a);
    // B sees the owner's statement, and puts back what only it had.
    lab.sync(&mut b);
    lab.sync(&mut a);
    assert_eq!(picture(&a), picture(&b));
    assert_eq!(password(&a, mail), "Five-5");
    assert_eq!(password(&b, later), "Three-3");
    assert_eq!(password(&b, offline), "Six-6");
    let mut d = lab.pair(&mut b, "d");
    lab.sync(&mut d);
    assert_eq!(picture(&d), picture(&b));
}

/// Bring a saved copy back with its recovery code, as a new device.
fn bring_back(lab: &Lab, name: &str, file: &[u8], code: &[u8]) -> Session {
    Session::restore_copy(&lab.path(name), file, code, PASS, name, COST).unwrap()
}

fn id_of(s: &Session, name: &str) -> vault_model::DeviceId {
    let all = s.devices().unwrap();
    all.iter().find(|(_, n)| n.starts_with(name)).unwrap().0.id
}

#[test]
fn a_vault_brought_back_offline_can_sync_again() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    let code = a.add_recovery_code(Some(&mut lab.line())).unwrap();
    let code = vault_store::session::read_recovery_code(&code).unwrap();
    let code = code.as_slice();
    lab.sync(&mut a);
    let file = a.saved_copy().unwrap();
    let go =
        |s: &mut Session, c: &[u8]| s.reconnect(&mut lab.line(), "https://test", &[], c, false);

    // Nothing changed on the server: what was added here is simply sent.
    let mut b = bring_back(&lab, "b", &file, code);
    set(&mut b, mail, "Two-2");
    assert!(matches!(go(&mut b, &[7; 20]), Err(Error::WrongKey)));
    go(&mut b, code).unwrap();
    assert!(matches!(go(&mut b, code), Err(Error::Exists)));
    lab.sync(&mut b);
    lab.sync(&mut a);
    assert_eq!(password(&a, mail), "Two-2");

    // Brought back and forgotten twice, with edits each time, while the server's
    // list both grew and lost a device, so every key moved on.
    let c = bring_back(&lab, "c", &file, code);
    let mut c = c;
    let only_c = add(&mut c, "Only on C", "Three-3");
    set(&mut c, only_c, "Three-4");
    let c = c.lock().unwrap();
    let (mut c, own) = {
        let s = c.recover(code, PASS, "c again", COST).map_err(|e| e.1);
        let s = s.unwrap();
        let own = s.device_id().unwrap();
        (s, own)
    };
    set(&mut c, only_c, "Three-5");
    let only_c2 = add(&mut c, "Also on C", "Four-4");
    drop(lab.pair(&mut a, "d"));
    let b_id = id_of(&a, "b");
    a.remove_devices(&[b_id], Some(&mut lab.line())).unwrap();
    let after = add(&mut a, "Under the new key", "Five-5");
    lab.sync(&mut a);

    // A server that breaks the list changes nothing here, and it can be tried again.
    let before = picture(&c);
    lab.lie(|m, p, f| {
        if m == "GET"
            && p.contains("/users/")
            && let Some(Value::Array(l)) = f.0.get_mut(&1)
        {
            l.remove(0);
        }
    });
    assert!(matches!(go(&mut c, code), Err(Error::BadServer(_))));
    assert_eq!(picture(&c), before);
    assert!(c.link().unwrap().is_none());
    // The connection fails after the server has the new devices, but before the rest.
    lab.lie(|m, p, f| {
        if m == "GET" && p.contains("/vaults/") {
            f.0.clear();
        }
    });
    assert!(matches!(go(&mut c, code), Err(Error::BadServer(_))));
    assert_eq!(picture(&c), before);
    assert!(c.link().unwrap().is_none());
    lab.server.borrow_mut().lie = None;

    go(&mut c, code).unwrap();
    assert_eq!(c.device_id(), Some(own));
    lab.sync(&mut c);
    lab.sync(&mut a);
    lab.sync(&mut c);
    assert_eq!(picture(&a), picture(&c));
    assert_eq!(password(&a, only_c), "Three-5");
    assert_eq!(password(&a, only_c2), "Four-4");
    assert_eq!(password(&c, after), "Five-5");
    assert_eq!(password(&c, mail), "Two-2");
    // The same file opens again, and a new device sees all of it.
    let c = c.lock().unwrap().unlock(PASS).map_err(|e| e.1);
    let mut c = c.unwrap();
    lab.sync(&mut c);
    let mut e = lab.pair(&mut c, "e");
    lab.sync(&mut e);
    assert_eq!(picture(&e), picture(&c));
}

#[test]
fn a_removal_made_apart_is_never_dropped() {
    let lab = Lab::new();
    let mut a = lab.first();
    add(&mut a, "Mail", "One-1");
    let code = a.add_recovery_code(Some(&mut lab.line())).unwrap();
    let code = vault_store::session::read_recovery_code(&code).unwrap();
    lab.sync(&mut a);
    let file = a.saved_copy().unwrap();
    let go =
        |s: &mut Session| s.reconnect(&mut lab.line(), "https://test", &[], code.as_slice(), false);

    // With the server's list as it was, a removal made here is sent.
    let old = id_of(&a, "Computer A");
    let mut b = bring_back(&lab, "b", &file, code.as_slice());
    b.remove_devices(&[old], None).unwrap();
    let names: Vec<_> = b.devices().unwrap().into_iter().map(|d| d.1).collect();
    assert!(names.contains(&"b".into()) && names.iter().any(|n| n.starts_with("Recovery code")));
    let new = add(&mut b, "After", "Two-2");
    go(&mut b).unwrap();
    lab.sync(&mut b);
    assert_eq!(password(&b, new), "Two-2");
    assert!(a.sync(&mut lab.line()).is_err());

    // The list there has changed since the copy, so this one can't be joined.
    let mut c = bring_back(&lab, "c", &file, code.as_slice());
    c.remove_devices(&[old], None).unwrap();
    assert!(matches!(go(&mut c), Err(Error::Diverged)));
    assert!(c.link().unwrap().is_none());

    // Once the code is removed there, it adds nobody.
    let recovery = id_of(&b, "Recovery code");
    b.remove_devices(&[recovery], Some(&mut lab.line()))
        .unwrap();
    let mut d = bring_back(&lab, "d", &file, code.as_slice());
    assert!(matches!(go(&mut d), Err(Error::Refused(c)) if c == "auth"));
}

#[test]
fn a_server_that_lost_everything_gets_it_back() {
    let lab = Lab::new();
    let mut a = lab.first();
    add(&mut a, "Mail", "One-1");
    lab.sync(&mut a);
    let mut b = lab.pair(&mut a, "b");
    lab.server.borrow_mut().state.vaults.clear();
    assert!(matches!(a.sync(&mut lab.line()), Err(Error::Restored(_))));
    a.sync_restored(&mut lab.line()).unwrap();
    lab.sync(&mut a);
    lab.sync(&mut b);
    assert_eq!(picture(&a), picture(&b));
}

/// Change the items of one log answer.
fn edit_items(m: &mut Fields, f: impl FnOnce(&mut Vec<Value>)) {
    if let Some(Value::Array(items)) = m.0.get_mut(&1) {
        f(items);
    }
}

fn is_log(method: &str, path: &str) -> bool {
    method == "GET" && path.starts_with("/v1/vaults/") && !path.ends_with("limit=0")
}

fn part(item: &mut Value, key: u64) -> &mut Value {
    let Value::Array(a) = item else { panic!() };
    let Value::Map(m) = &mut a[1] else { panic!() };
    m.get_mut(&key).unwrap()
}

fn flip(v: &mut Value) {
    let mut b = v.as_bytes().unwrap().to_vec();
    let i = b.len() / 2;
    b[i] ^= 1;
    *v = Value::Bytes(Blob::from(b));
}

#[test]
fn a_lying_server_is_caught_and_nothing_it_says_is_kept() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    lab.sync(&mut a);
    let mut b = lab.pair(&mut a, "b");
    set(&mut a, mail, "Two-2");
    add(&mut a, "Bank", "Three-3");
    set(&mut a, mail, "Four-4");
    lab.sync(&mut a);

    type Lie = Box<dyn FnMut(&mut Fields)>;
    let other = {
        // A real item, properly signed, from someone else's vault.
        let lab2 = Lab::new();
        let mut x = lab2.first();
        add(&mut x, "Not yours", "Nope-1");
        lab2.sync(&mut x);
        let s = lab2.server.borrow();
        let v = s.state.vaults.values().next().unwrap();
        v.items[1].1.to_value()
    };
    let lies: Vec<(&str, Lie)> = vec![
        (
            "altered summary",
            Box::new(|m| edit_items(m, |i| flip(part(&mut i[0], 3)))),
        ),
        (
            "altered secrets",
            Box::new(|m| edit_items(m, |i| flip(part(&mut i[0], 4)))),
        ),
        (
            "altered header",
            Box::new(|m| edit_items(m, |i| flip(part(&mut i[0], 1)))),
        ),
        (
            "altered signature",
            Box::new(|m| edit_items(m, |i| flip(part(&mut i[0], 2)))),
        ),
        (
            "dropped",
            Box::new(|m| edit_items(m, |i| drop(i.remove(0)))),
        ),
        (
            "dropped the last, and said so",
            Box::new(|m| edit_items(m, |i| drop(i.pop()))),
        ),
        ("reordered", Box::new(|m| edit_items(m, |i| i.swap(0, 1)))),
        (
            "repeated",
            Box::new(|m| {
                edit_items(m, |i| {
                    let again = i[0].clone();
                    i.insert(1, again);
                })
            }),
        ),
        (
            "withheld contents",
            Box::new(|m| {
                edit_items(m, |i| {
                    let last = i.last_mut().unwrap();
                    let Value::Array(a) = last else { panic!() };
                    let Value::Map(m) = &mut a[1] else { panic!() };
                    m.remove(&3);
                    m.remove(&4);
                })
            }),
        ),
        (
            "wrong log hash",
            Box::new(|m| {
                edit_items(m, |i| {
                    let Value::Array(a) = &mut i[0] else { panic!() };
                    flip(&mut a[0]);
                })
            }),
        ),
        (
            "an item from another vault",
            Box::new(move |m| {
                edit_items(m, |i| {
                    let Value::Array(a) = &mut i[0] else { panic!() };
                    a[1] = other.clone();
                })
            }),
        ),
        ("another past", Box::new(|m| flip(m.0.get_mut(&3).unwrap()))),
        (
            "nonsense",
            Box::new(|m| drop(m.0.insert(1, Value::Uint(7)))),
        ),
    ];
    let before = picture(&b);
    for (name, mut lie) in lies {
        lab.lie(move |method, path, m| {
            if is_log(method, path) {
                lie(m);
            }
        });
        let e = b.sync(&mut lab.line()).unwrap_err();
        assert!(matches!(e, Error::BadServer(_)), "{name}: {e:?}");
        assert_eq!(picture(&b), before, "{name}");
    }
    // The truth still works afterwards.
    lab.server.borrow_mut().lie = None;
    lab.sync(&mut b);
    assert_eq!(picture(&a), picture(&b));
}

#[test]
fn different_pasts_for_different_devices_are_caught() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    lab.sync(&mut a);
    let mut b = lab.pair(&mut a, "b");
    let fork = lab.server.borrow().state.clone();
    set(&mut a, mail, "Only-A-sees-this");
    lab.sync(&mut a);
    let for_a = std::mem::replace(&mut lab.server.borrow_mut().state, fork);
    set(&mut b, mail, "Only-B-sees-this");
    lab.sync(&mut b);
    // B's change names the history it saw. Passed to A as if nothing had
    // happened, by a server that computes every hash it can, it gives it away.
    let vault = a.default_vault().unwrap();
    let from_b = lab.server.borrow().state.vaults[&vault]
        .items
        .last()
        .unwrap()
        .1
        .clone();
    set(&mut b, mail, "And-again");
    lab.sync(&mut b);
    let second = lab.server.borrow().state.vaults[&vault]
        .items
        .last()
        .unwrap()
        .1
        .clone();
    let mut s = lab.server.borrow_mut();
    s.state = for_a;
    let v = s.state.vaults.get_mut(&vault).unwrap();
    for item in [from_b, second] {
        let h = vault_verify::VaultLog::next_hash(&v.log.hash, &item.hash());
        v.log.hash = h;
        v.log.number += 1;
        v.items.push((h, item));
    }
    drop(s);
    let e = a.sync(&mut lab.line()).unwrap_err();
    assert!(matches!(e, Error::BadServer(Fault::LogHash)), "{e:?}");
}

#[test]
fn a_rollback_is_never_silent() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    lab.sync(&mut a);
    let old = lab.server.borrow().state.clone();
    set(&mut a, mail, "Two-2");
    lab.sync(&mut a);
    let mut b = lab.pair(&mut a, "b");
    // The server forgets, and lets B write over the gap as if all were well.
    let people = lab.server.borrow().state.people.clone();
    let statements = lab.server.borrow().state.statements.clone();
    lab.server.borrow_mut().state = old;
    lab.server.borrow_mut().state.people = people;
    lab.server.borrow_mut().state.statements = statements;
    assert!(matches!(b.sync(&mut lab.line()), Err(Error::Restored(1))));
    // An old list of devices is caught too, or put right.
    lab.lie(|method, path, m| {
        if method == "GET" && path.starts_with("/v1/users/") {
            m.0.insert(3, Value::bytes(&[7; 32]));
        }
    });
    assert!(matches!(
        a.sync(&mut lab.line()),
        Err(Error::BadServer(Fault::Chain))
    ));
}

#[test]
fn pairing_resists_the_server() {
    let lab = Lab::new();
    let mut a = lab.first();
    add(&mut a, "Mail", "One-1");
    lab.sync(&mut a);
    let mut line = lab.line();

    // The server swaps the new device's keys for its own.
    let p = Pairing::start(&mut line, "https://test", &[], "b").unwrap();
    lab.lie(|method, path, m| {
        if method == "GET" && path.contains("/pairings/") {
            flip(m.0.get_mut(&1).unwrap());
        }
    });
    assert!(matches!(
        a.asking(&mut line, p.code()),
        Err(Error::BadServer(Fault::Forged))
    ));
    lab.server.borrow_mut().lie = None;

    // It sends the new device to another person's vault.
    let asking = a.asking(&mut line, p.code()).unwrap();
    a.accept(&mut line, &asking).unwrap();
    lab.lie(|method, path, m| {
        if method == "GET" && path.contains("/pairings/") {
            flip(m.0.get_mut(&3).unwrap());
        }
    });
    let path = lab.path("b");
    assert!(matches!(
        p.finish(&mut line, &path, PASS, COST),
        Err(Error::BadServer(Fault::Forged))
    ));
    // Or shows it an old list of devices.
    lab.lie(|method, path, m| {
        if method == "GET" && path.contains("/users/") {
            edit_items(m, |i| drop(i.pop()));
        }
    });
    assert!(matches!(
        p.finish(&mut line, &path, PASS, COST),
        Err(Error::BadServer(_))
    ));
    assert!(!path.exists());
    lab.server.borrow_mut().lie = None;
    let mut b = p.finish(&mut line, &path, PASS, COST).unwrap().unwrap();
    lab.sync(&mut b);
    assert_eq!(picture(&a), picture(&b));

    // A wrong code finds nothing.
    let wrong = vault_crypto::passphrase::short_code();
    assert!(matches!(
        a.asking(&mut line, &wrong),
        Err(Error::Refused(_))
    ));
    assert!(matches!(
        a.asking(&mut line, "too short"),
        Err(Error::WrongKey)
    ));
    // The server never saw the code in any form it could use.
    let state = &lab.server.borrow().state;
    let code = vault_crypto::passphrase::read_short_code(p.code()).unwrap();
    for (id, m) in &state.pairings {
        assert!(!id.contains(&p.code().replace('-', "").to_lowercase()));
        for v in m.values() {
            assert!(!v.windows(12).any(|w| w == &code.as_slice()[..12]));
        }
    }
}

#[test]
fn a_removed_device_and_the_server_together_add_nothing() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mail = add(&mut a, "Mail", "One-1");
    let mut b = lab.pair(&mut a, "b");
    lab.sync(&mut a);
    set(&mut b, mail, "From-the-removed-one");
    let rows = b.saved_copy().unwrap();
    let copy = vault_store::copy::Copy::decode(&rows).unwrap();
    let item = copy.vaults[0].unsent[0].clone();
    let b_id = a
        .devices()
        .unwrap()
        .iter()
        .find(|(_, n)| n == "b")
        .unwrap()
        .0
        .id;
    a.remove_devices(&[b_id], Some(&mut lab.line())).unwrap();
    // The server adds it anyway, with hashes that fit.
    let vault = a.default_vault().unwrap();
    {
        let mut s = lab.server.borrow_mut();
        let v = s.state.vaults.get_mut(&vault).unwrap();
        let h = vault_verify::VaultLog::next_hash(&v.log.hash, &item.hash());
        v.log.hash = h;
        v.log.number += 1;
        v.items.push((h, item));
    }
    let e = a.sync(&mut lab.line()).unwrap_err();
    assert!(
        matches!(e, Error::BadServer(Fault::NotAllowed | Fault::KeyNumber)),
        "{e:?}"
    );
    assert_eq!(password(&a, mail), "One-1");
}

#[test]
fn offline_is_only_offline() {
    let lab = Lab::new();
    let mut a = lab.first();
    lab.server.borrow_mut().down = true;
    let mail = add(&mut a, "Mail", "One-1");
    assert!(matches!(a.sync(&mut lab.line()), Err(Error::Offline(_))));
    assert_eq!(password(&a, mail), "One-1");
    assert!(matches!(a.add_recovery_code(None), Err(Error::NoServer)));
    lab.server.borrow_mut().down = false;
    // An answer lost on the way back: the change is there once.
    let n = Rc::new(RefCell::new(0));
    let seen = n.clone();
    lab.lie(move |method, path, m| {
        if method == "POST" && path.starts_with("/v1/vaults/") {
            *seen.borrow_mut() += 1;
            m.0.clear();
        }
    });
    assert!(a.sync(&mut lab.line()).is_err());
    assert_eq!(*n.borrow(), 1);
    lab.server.borrow_mut().lie = None;
    lab.sync(&mut a);
    let vault = a.default_vault().unwrap();
    assert_eq!(lab.server.borrow().state.vaults[&vault].items.len(), 2);
    // An invitation works once.
    let code = lab.server.borrow_mut().invite();
    let mut x = Session::create(Path::new(&lab.path("x")), PASS, "X", COST).unwrap();
    x.join(&mut lab.line(), "https://test", &[], &code).unwrap();
    let mut y = Session::create(Path::new(&lab.path("y")), PASS, "Y", COST).unwrap();
    let e = y.join(&mut lab.line(), "https://test", &[], &code);
    assert!(matches!(e, Err(Error::Refused(c)) if c == "code"));
}

/// Even one that knows the new key's number, and signs for it.
#[test]
fn a_removed_device_cant_sign_for_a_newer_key() {
    use vault_crypto::keys::DeviceKeys;
    use vault_store::keyring;
    use vault_verify::vault::People;
    use vault_verify::{DeviceType, Header, NO_HASH, VaultLog};
    let (one, two) = (
        DeviceKeys::generate().unwrap(),
        DeviceKeys::generate().unwrap(),
    );
    let (_, log, user_key) =
        keyring::create_user(&one, vault_verify::DeviceType::App, "one").unwrap();
    let described = keyring::describe(&two, DeviceType::App, "two", &user_key).unwrap();
    let removed = described.id;
    let (_, log) = keyring::add_device(&log, &one, &user_key, described).unwrap();
    let (create, id, mut keys) = keyring::create_vault(&log, &one, None).unwrap();
    let mut people = People::from([(log.id, log.clone())]);
    let mut vault = VaultLog::empty(id);
    vault.apply(&create, &people, true).unwrap();
    let change = |v: &VaultLog| {
        let header = Header {
            vault: id,
            entry: EntryId([1; 16]),
            revision: vault_model::RevisionId(vault_crypto::rng::array()),
            parents: Vec::new(),
            key_number: v.key_number,
            author: removed,
            count: 1,
            previous: NO_HASH,
            seen_number: v.number,
            seen_hash: v.hash,
            summary: (NO_HASH, 0),
            secrets: (NO_HASH, 0),
        };
        vault_store::seal::sign_header(&header, &two.sign).unwrap()
    };
    // While it belongs, and between its removal and the vault's new key: yes.
    vault.clone().apply(&change(&vault), &people, true).unwrap();
    let key = keyring::open_user_key(&log, &one).unwrap();
    let (_, log, _) = keyring::remove_devices(&log, &one, &key, &[removed]).unwrap();
    people.insert(log.id, log);
    vault.clone().apply(&change(&vault), &people, true).unwrap();
    // After the vault's new key: never.
    let rekey =
        keyring::change_vault(&vault, &mut keys, &people, &one, keyring::Edit::NewKey).unwrap();
    vault.apply(&rekey, &people, true).unwrap();
    assert_eq!(
        vault.apply(&change(&vault.clone()), &people, true),
        Err(Fault::NotAllowed)
    );
}

#[test]
fn a_new_computer_gets_no_less_than_the_one_that_let_it_in_had() {
    let lab = Lab::new();
    let mut a = lab.first();
    add(&mut a, "Mail", "one");
    lab.sync(&mut a);
    let old = lab.server.borrow().state.vaults.clone();
    add(&mut a, "Bank", "two");
    lab.sync(&mut a);

    let mut line = lab.line();
    let p = Pairing::start(&mut line, "https://test", &[], "B").unwrap();
    let asking = a.asking(&mut line, p.code()).unwrap();
    a.accept(&mut line, &asking).unwrap();
    let mut b = p
        .finish(&mut line, &lab.path("b"), PASS, COST)
        .unwrap()
        .unwrap();
    // The server shows it an older vault, which would otherwise pass.
    let new = std::mem::replace(&mut lab.server.borrow_mut().state.vaults, old);
    let e = b.sync(&mut lab.line());
    assert!(matches!(e, Err(Error::BadServer(_))), "{e:?}");
    assert!(b.list().is_empty());
    lab.server.borrow_mut().state.vaults = new;
    lab.sync(&mut b);
    assert_eq!(picture(&a), picture(&b));
}

#[test]
fn a_lost_computer_cant_hide_what_it_let_in() {
    let lab = Lab::new();
    let mut a = lab.first();
    let mut lost = lab.pair(&mut a, "Lost");
    lab.sync(&mut a);
    // The thief lets one in, and that one another.
    let mut friend = lab.pair(&mut lost, "Friend");
    let other = lab.pair(&mut friend, "Other");
    let (lost, friend, other) = (lost.device_id(), friend.device_id(), other.device_id());
    let [lost, friend, other] = [lost, friend, other].map(Option::unwrap);

    let e = a.remove_devices(&[lost], Some(&mut lab.line()));
    assert!(matches!(e, Err(Error::NewDevices)), "{e:?}");
    assert_eq!(a.devices().unwrap().len(), 4);
    let mut found = a.let_in_by(lost);
    found.sort();
    let mut both = vec![friend, other];
    both.sort();
    assert_eq!(found, both);
    assert_eq!(a.let_in_by(friend), [other]);
    assert!(a.let_in_by(other).is_empty());
    assert_eq!(a.let_in_by(a.device_id().unwrap()).len(), 3);
    a.remove_devices(&[lost, friend, other], Some(&mut lab.line()))
        .unwrap();
    lab.sync(&mut a);
    assert_eq!(a.devices().unwrap().len(), 1);
}
