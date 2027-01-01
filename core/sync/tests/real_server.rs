//! Two computers and the real server, with its own PostgreSQL. It needs the
//! server built, so it runs only where `VAULT_SERVER_TEST` names
//! `server/test-server.sh`. All data is invented.
// The server itself runs on Linux.
#![cfg(unix)]
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic
)]
mod support;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::time::Instant;
use support::Proxy;
use support::provider::{CLIENT, Provider, Says};
use support::real::{COST, PASS, Server, browser};
use vault_model::entry::Editor;
use vault_model::{EntryId, Kind, Value, field};
use vault_send::{Code, Page};
use vault_store::seal::secret_text;
use vault_store::session::sync::Wire;
use vault_store::{Error, Session};
use vault_sync::Https;
use vault_sync::signin::{SignIn, SignedIn};

fn add(s: &mut Session, title: &str) -> EntryId {
    let v = s.default_vault().unwrap();
    s.add(v, |e: &mut Editor| {
        e.set_kind(Kind::Login);
        e.set_text(field::TITLE, title);
        e.set(field::PASSWORD, secret_text("Invented-1").unwrap());
    })
    .unwrap()
    .entry
}

fn set(s: &mut Session, id: EntryId, password: &str) {
    s.edit(id, |e| {
        e.set(field::PASSWORD, secret_text(password).unwrap())
    })
    .unwrap()
    .unwrap();
}

fn picture(s: &Session) -> Vec<(EntryId, Vec<u8>, Vec<u8>)> {
    let mut all: Vec<_> = s
        .list()
        .iter()
        .chain(s.deleted().iter())
        .map(|l| {
            let e = s.entry(l.id).unwrap();
            let secrets = e.secrets.to_value(&e.summary.seen).encode();
            (l.id, e.summary.to_value().encode(), secrets)
        })
        .collect();
    all.sort();
    all
}

#[test]
fn two_computers_and_the_real_server() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    let mail = add(&mut a, "Mail");
    for n in 0..250 {
        add(&mut a, &format!("Entry {n}"));
    }
    a.sync(&mut w).unwrap();
    assert_eq!(a.unsent().unwrap(), 0);
    let mut b = server.pair(&mut a, &dir.path().join("b"));
    b.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    assert_eq!(picture(&a), picture(&b));
    assert_eq!(b.list().len(), 251);

    // Both change things while apart, then meet.
    set(&mut a, mail, "From-A");
    let new = add(&mut a, "Only on A");
    set(&mut b, mail, "From-B");
    b.delete(
        b.list()
            .iter()
            .find(|l| l.summary.text(field::TITLE) == "Entry 7")
            .unwrap()
            .id,
    )
    .unwrap();
    a.sync(&mut w).unwrap();
    b.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    assert_eq!(picture(&a), picture(&b));
    assert!(b.needs_choice(mail).unwrap());
    assert!(b.entry(new).is_ok());
    set(&mut b, mail, "Chosen");
    b.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    assert_eq!(
        a.entry(mail)
            .unwrap()
            .secrets
            .get(field::PASSWORD)
            .and_then(Value::as_text),
        Some("Chosen")
    );
    for s in [&a, &b] {
        assert!(s.check().unwrap().problems.is_empty());
    }

    // The server knows nothing it could read, and logged nothing it shouldn't.
    let dump = Command::new("pg_dump")
        .args(["-d", &server.database()])
        .output()
        .unwrap();
    assert!(dump.status.success());
    let dump = String::from_utf8(dump.stdout).unwrap();
    for secret in ["Mail", "Only on A", "Chosen", "Computer B"] {
        let hex: String = secret.bytes().map(|b| format!("{b:02x}")).collect();
        assert!(!dump.contains(secret) && !dump.contains(&hex), "{secret}");
    }
    let log = server.log();
    assert!(
        !log.contains("Bearer") && !log.contains("127.0.0.1 "),
        "{log}"
    );
}

#[test]
fn a_restored_backup_loses_nothing() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    let mail = add(&mut a, "Mail");
    a.sync(&mut w).unwrap();
    let mut b = server.pair(&mut a, &dir.path().join("b"));
    a.sync(&mut w).unwrap();
    b.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    let backup = server.dir.join("backup");
    let dump = |args: &[&str]| {
        let o = Command::new(args[0]).args(&args[1..]).output().unwrap();
        assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    };
    let db = server.database();
    dump(&["pg_dump", "-Fc", "-f", backup.to_str().unwrap(), "-d", &db]);
    set(&mut a, mail, "After the backup");
    a.sync(&mut w).unwrap();
    let extra = add(&mut b, "Also after");
    b.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    dump(&[
        "pg_restore",
        "--clean",
        "--if-exists",
        "-d",
        &db,
        backup.to_str().unwrap(),
    ]);

    assert!(matches!(a.sync(&mut w), Err(Error::Restored(2))));
    assert!(matches!(b.sync(&mut w), Err(Error::Restored(2))));
    a.sync_restored(&mut w).unwrap();
    for s in [&mut b, &mut a] {
        s.sync(&mut w).unwrap();
    }
    assert_eq!(picture(&a), picture(&b));
    assert!(a.entry(extra).is_ok());
    assert!(a.check().unwrap().problems.is_empty());
}

/// "The secret works once, expires in 10 minutes and MUST NOT pass through the server."
#[test]
fn a_pairing_code_works_once_and_not_after_ten_minutes() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut a = server.first(&dir.path().join("a"));
    let (mut w, pin) = Https::meet(&server.proxy.address).unwrap();
    let start = |w: &mut Https| {
        vault_store::pairing::Pairing::start(w, &server.proxy.address, &pin, "B").unwrap()
    };
    let late = start(&mut w);
    let lasts = "SELECT extract(epoch FROM expires - now())::int BETWEEN 590 AND 600 FROM pairings";
    assert_eq!(server.sql(lasts).trim(), "t");
    server.sql("UPDATE pairings SET expires = now()");
    assert!(a.asking(&mut server.line(), late.code()).is_err());

    let once = start(&mut w);
    let asking = a.asking(&mut server.line(), once.code()).unwrap();
    a.accept(&mut server.line(), &asking).unwrap();
    // Someone who saw the code comes second, before and after the computer has its answer.
    assert!(a.accept(&mut server.line(), &asking).is_err());
    let b = dir.path().join("b");
    assert!(once.finish(&mut w, &b, PASS, COST).unwrap().is_some());
    assert!(a.accept(&mut server.line(), &asking).is_err());
    // The server never saw the code.
    let all = server.sql("SELECT coalesce(string_agg(p::text, ' '), '') FROM pairings p");
    let digits = |s: &str| s.replace('-', "").to_lowercase();
    assert!(!digits(&all).contains(&digits(once.code())));
}

#[test]
fn a_removed_computer_and_strangers_are_shut_out() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    add(&mut a, "Mail");
    a.sync(&mut w).unwrap();
    let mut b = server.pair(&mut a, &dir.path().join("b"));
    b.sync(&mut w).unwrap();
    let own = a
        .devices()
        .unwrap()
        .iter()
        .find(|(_, n)| n == "Computer B")
        .unwrap()
        .0
        .id;
    a.remove_devices(&[own], Some(&mut w)).unwrap();
    add(&mut b, "Too late");
    assert!(matches!(b.sync(&mut w), Err(Error::Refused(c)) if c == "auth"));
    a.sync(&mut w).unwrap();

    // An invitation works once.
    let code = server.invite();
    let p = &server.proxy;
    let mut c = Session::create(&dir.path().join("c"), PASS, "C", COST).unwrap();
    c.join(&mut w, &p.address, &p.pin, &code).unwrap();
    let mut d = Session::create(&dir.path().join("d"), PASS, "D", COST).unwrap();
    let again = d.join(&mut w, &p.address, &p.pin, &code);
    assert!(matches!(again, Err(Error::Refused(c)) if c == "code"));

    // Someone else's vault looks just like one that doesn't exist.
    c.sync(&mut w).unwrap();
    let token = server.sql("SELECT encode(id, 'hex') FROM vaults v JOIN memberships m ON m.vault = v.id ORDER BY number DESC LIMIT 1");
    let t = c.token_for(&mut w).unwrap();
    let mut look = |id: &str| {
        let r = w
            .send("GET", &format!("/v1/vaults/{id}/log"), Some(&t), None)
            .unwrap();
        (r.status, r.body.len(), r.body[..12].to_vec())
    };
    assert_eq!(look(token.trim()), look(&"0".repeat(32)));
    // Writing there tells no more.
    let v = c.new_vault("Mine").unwrap();
    let mut spy = Spy(server.line(), Vec::new());
    c.sync(&mut spy).unwrap();
    let (_, body) = spy.1.iter().find(|(p, _)| p.contains("/vaults/")).unwrap();
    let mut write = |id: &str| {
        let r = w
            .send(
                "POST",
                &format!("/v1/vaults/{id}/log"),
                Some(&t),
                Some(body),
            )
            .unwrap();
        (r.status, r.body.len(), r.body[..12].to_vec())
    };
    assert_ne!(format!("{v}"), token.trim());
    assert_eq!(write(token.trim()), write(&"0".repeat(32)));
    // Not even with a body made for that vault, whoever signed it.
    let forged = |id: &str| {
        let from = hex(&v.0);
        let text = hex(&body.encode()).replace(&from, id);
        let bytes: Vec<u8> = (0..text.len() / 2)
            .map(|i| u8::from_str_radix(&text[2 * i..2 * i + 2], 16).unwrap())
            .collect();
        Value::decode(&vault_model::Blob::from(bytes)).unwrap()
    };
    // The answers are the same, but for the number that each request gets.
    let reply = |r: vault_store::session::sync::Reply| {
        let Value::Map(mut m) = Value::decode(&vault_model::Blob::from(r.body)).unwrap() else {
            panic!("not a map");
        };
        assert!(m.remove(&2).is_some());
        (r.status, m)
    };
    let mut write = |id: &str| {
        let path = format!("/v1/vaults/{id}/log");
        reply(w.send("POST", &path, Some(&t), Some(&forged(id))).unwrap())
    };
    let (theirs, nobodys) = (write(token.trim()), write(&"0".repeat(32)));
    assert_eq!(theirs, nobodys);
    assert_eq!(theirs.0, 404);
    // Nor does the time tell. Each is asked in turn, since the computer has
    // other things to do too, and the middle one of many counts.
    let device = server.sql("SELECT encode(id, 'hex') FROM devices WHERE NOT removed LIMIT 1");
    let none = "0".repeat(32);
    let bad = [7u8; 5000];
    // A busy computer can upset one round. What tells them apart would do so
    // in each. Tries are counted by address, so each round has its own.
    let mut rounds = Vec::new();
    loop {
        *server.proxy.from.lock().unwrap() = Some(format!("198.51.100.{}", rounds.len()));
        let mut times = vec![Vec::new(); 6];
        for _ in 0..150 {
            for (i, id) in [token.trim(), &none].into_iter().enumerate() {
                let path = format!("/v1/vaults/{id}/log");
                let body = forged(id);
                for (j, (method, body)) in [("GET", None), ("POST", Some(&body))].iter().enumerate()
                {
                    let start = Instant::now();
                    w.send(method, &path, Some(&t), *body).unwrap();
                    times[2 * j + i].push(start.elapsed());
                }
            }
            for (i, id) in [device.trim(), &none].into_iter().enumerate() {
                let id: Vec<u8> = (0..16)
                    .map(|i| u8::from_str_radix(&id[2 * i..2 * i + 2], 16).unwrap())
                    .collect();
                let id = (1, Value::bytes(&id));
                let got = ask(
                    &mut w,
                    "POST",
                    "/v1/session/challenge",
                    std::slice::from_ref(&id),
                )
                .unwrap();
                let body = [id, (2, got[&1].clone()), (3, Value::bytes(&bad))];
                let start = Instant::now();
                assert!(ask(&mut w, "POST", "/v1/session", &body).is_err());
                times[4 + i].push(start.elapsed());
            }
        }
        let middle: Vec<_> = times
            .iter_mut()
            .map(|t| {
                t.sort();
                t[t.len() / 2].as_secs_f64()
            })
            .collect();
        println!("read, write, sign in; there and not: {middle:?}");
        let same = middle
            .chunks(2)
            .all(|two| (two[0] / two[1] - 1.0).abs() < 0.15);
        rounds.push(middle);
        if same {
            break;
        }
        assert!(rounds.len() < 3, "{rounds:?}");
    }
    // Nor is anyone's list of devices shown to someone they share nothing with.
    let who = server.sql("SELECT encode(user_id, 'hex') FROM user_statements GROUP BY user_id ORDER BY count(*) DESC LIMIT 1");
    let mut list = |id: &str| {
        let r = w.send("GET", &format!("/v1/users/{id}/log"), Some(&t), None);
        r.unwrap().status
    };
    assert_eq!([list(who.trim()), list(&"0".repeat(64))], [404, 404]);
    // No token, and a wrong one.
    for t in [None, Some(&[9u8; 32])] {
        assert_eq!(w.send("GET", "/v1/vaults", t, None).unwrap().status, 401);
    }
    assert_ne!(server.port, 0);
}

#[test]
fn a_hostile_client_gets_nothing_past_the_server() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    let mail = add(&mut a, "Mail");
    a.sync(&mut w).unwrap();
    set(&mut a, mail, "Second");
    let mut spy = Spy(server.line(), Vec::new());
    a.sync(&mut spy).unwrap();
    let t = a.token_for(&mut w).unwrap();
    let state = "SELECT md5(string_agg(i::text, '' ORDER BY number)) || max(number) FROM items i";
    let before = server.sql(state);

    // Sending again changes nothing and gets the same number.
    let (path, body) = spy
        .1
        .iter()
        .find(|(p, _)| p.contains("/vaults/"))
        .unwrap()
        .clone();
    let r = w.send("POST", &path, Some(&t), Some(&body)).unwrap();
    assert_eq!(r.status, 200);
    assert_eq!(server.sql(state), before);

    // One bit changed anywhere in what's signed or sealed.
    let bytes = body.encode();
    let mut refused = 0;
    for at in (0..bytes.len()).step_by(7) {
        let mut b = bytes.to_vec();
        b[at] ^= 1;
        let Ok(v) = Value::decode(&vault_model::Blob::from(b)) else {
            continue;
        };
        let r = w.send("POST", &path, Some(&t), Some(&v)).unwrap();
        // A reply of 200 holds either a refusal or, where the changed bit is
        // outside what the item's hash covers, the number it already had.
        assert!(
            [200, 400, 404, 409].contains(&r.status),
            "bit {at}: {}",
            r.status
        );
        refused += 1;
        assert_eq!(server.sql(state), before, "bit {at}");
    }
    assert!(refused > 100, "{refused}");

    // Bytes that aren't CBOR at all, or aren't a map.
    for v in [Value::Uint(1), Value::Array(vec![]), Value::text("x")] {
        for p in ["/v1/join", "/v1/session", "/v1/session/challenge", &path] {
            let r = w.send("POST", p, Some(&t), Some(&v)).unwrap();
            assert!((400..500).contains(&r.status), "{p} {}", r.status);
        }
    }
    assert_eq!(server.sql(state), before);
}

#[test]
fn people_share_a_vault_through_the_real_server() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut ann = server.first(&dir.path().join("ann"));
    let mut bo = server.first(&dir.path().join("bo"));
    for s in [&mut ann, &mut bo] {
        add(s, "Private");
        s.sync(&mut w).unwrap();
    }
    let v = ann.new_vault("Family").unwrap();
    let put = |s: &mut Session, title: &str| {
        let e = s.add(v, |e| e.set_text(field::TITLE, title)).unwrap();
        e.entry
    };
    let door = put(&mut ann, "Door");
    let role = vault_verify::Role::Member;
    let who = ann.share(&mut w, v, &bo.person_code(), role, "Bo").unwrap();
    bo.sync(&mut w).unwrap();
    assert_eq!(bo.list().len(), 2);
    // Both write, and Bo removes a computer.
    let phone = server.pair(&mut bo, &dir.path().join("phone"));
    let lost = phone.device_id().unwrap();
    set(&mut bo, door, "from Bo");
    bo.remove_devices(&[lost], Some(&mut w)).unwrap();
    put(&mut ann, "Gate");
    ann.sync(&mut w).unwrap();
    bo.sync(&mut w).unwrap();
    let of = |s: &Session| {
        let all = s.list().iter().filter(|l| l.vault == v).count();
        (
            all,
            format!(
                "{:?}",
                s.entry(door)
                    .unwrap()
                    .secrets
                    .get(field::PASSWORD)
                    .and_then(Value::as_text)
            ),
        )
    };
    assert_eq!(of(&ann).0, 2);
    assert!(of(&ann) == of(&bo));
    assert_eq!(server.sql("SELECT count(*) FROM vaults").trim(), "3");
    // Put back from a backup, by its owner's word alone.
    server.must(&["backup"]);
    set(&mut bo, door, "after the backup");
    bo.sync(&mut w).unwrap();
    ann.sync(&mut w).unwrap();
    let file = server.backups().pop().unwrap();
    server.must(&["restore", file.to_str().unwrap(), "--yes"]);
    bo.sync(&mut w).unwrap();
    let stopped = |s: &Session| s.vaults().iter().filter(|i| i.stopped.is_some()).count();
    assert_eq!(stopped(&bo), 1);
    assert!(matches!(ann.sync(&mut w), Err(Error::Restored(1))));
    ann.sync_restored(&mut w).unwrap();
    bo.sync(&mut w).unwrap();
    assert_eq!(stopped(&bo), 0);
    assert!(of(&ann) == of(&bo));
    // The computer Bo removed was removed after nothing here: still shut out.
    let p = &server.proxy;
    drop(phone);
    let l = vault_store::Locked::open(&dir.path().join("phone")).unwrap();
    let mut phone = l.unlock(PASS).map_err(|(_, e)| e).unwrap();
    let no = phone.sync(&mut w);
    assert!(
        matches!(no, Err(Error::Refused(c)) if c == "auth"),
        "{}",
        p.address
    );
    // Shut out, Bo keeps his own vault and hears no more of this one.
    ann.unshare(&mut w, v, who).unwrap();
    put(&mut ann, "Later");
    ann.sync(&mut w).unwrap();
    bo.sync(&mut w).unwrap();
    assert!(bo.vaults().iter().any(|i| i.id == v && i.left));
    assert_eq!(bo.list().len(), 3);
    let t = bo.token_for(&mut w).unwrap();
    let r = w.send("GET", &format!("/v1/vaults/{v}/log"), Some(&t), None);
    assert_eq!(r.unwrap().status, 404);
    for s in [&ann, &bo] {
        assert!(s.check().unwrap().problems.is_empty());
    }
}

#[test]
fn a_removed_computer_stays_out_after_an_older_backup() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    a.sync(&mut w).unwrap();
    let mut b = server.pair(&mut a, &dir.path().join("b"));
    b.sync(&mut w).unwrap();
    server.must(&["backup"]);
    let id = b.device_id().unwrap();
    a.remove_devices(&[id], Some(&mut w)).unwrap();
    let file = server.backups().pop().unwrap();
    server.must(&["restore", file.to_str().unwrap(), "--yes"]);
    // The backup still has it as one of the computers.
    let no = b.sync(&mut w);
    assert!(matches!(no, Err(Error::Refused(c)) if c == "auth"));
    a.sync_restored(&mut w).unwrap();
    a.sync(&mut w).unwrap();
}

/// A new machine can't know whom the lost one shut out after the backup, so
/// whoever puts it back has to hear so.
#[test]
fn a_new_machine_says_whom_it_cant_know_of() {
    let (Some(old), Some(new)) = (Server::start(), Server::start()) else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    old.first(&dir.path().join("a"))
        .sync(&mut old.line())
        .unwrap();
    old.must(&["invite", "Mallory"]);
    old.must(&["backup"]);
    let file = old.backups().pop().unwrap();
    let said = new.must(&["restore", file.to_str().unwrap()]);
    assert!(said.contains("disable them again"), "{said}");
    // On the machine itself that's known, so it doesn't say it.
    let said = old.must(&["restore", file.to_str().unwrap(), "--yes"]);
    assert!(!said.contains("disable them again"), "{said}");
}

#[test]
fn requests_that_swell_when_read_cost_the_server_nothing() {
    let Some(server) = Server::start() else {
        return;
    };
    let mut w = server.line();
    // A few bytes each here, and a whole object there.
    let empty = Value::Map(std::collections::BTreeMap::new());
    let body = |n: usize| {
        Value::Map(std::collections::BTreeMap::from([
            (1, Value::bytes(&[7; 13])),
            (2, Value::Array(vec![empty.clone(); n])),
            (3, Value::bytes(&[7; 16])),
            (4, Value::bytes(&[7; 16])),
        ]))
    };
    let pids = Command::new("pgrep")
        .args(["-f", &format!("vaultserver --port {}$", server.port)])
        .output()
        .unwrap();
    let pid = String::from_utf8(pids.stdout).unwrap();
    let pid = pid.split_whitespace().last().unwrap().to_owned();
    let used = || {
        let s = std::fs::read_to_string(format!("/proc/{pid}/status")).unwrap();
        let l = s.lines().find(|l| l.starts_with("VmRSS")).unwrap();
        l.split_whitespace().nth(1).unwrap().parse::<u64>().unwrap() / 1024
    };
    let mut join = |n: usize| {
        server.sql("DELETE FROM limits");
        let r = w.send("POST", "/v1/join", None, Some(&body(n))).unwrap();
        r.status
    };
    for _ in 0..20 {
        assert_eq!(join(15_000), 403);
    }
    let before = used();
    for _ in 0..200 {
        assert_eq!(join(15_000), 403);
    }
    assert_eq!(join(2_000_000), 400);
    let after = used();
    assert!(after < before + 40, "{before} MB, then {after} MB");
}

#[test]
fn one_address_that_asks_too_often_stops_only_itself() {
    let Some(server) = Server::start() else {
        return;
    };
    let mut w = server.line();
    let body = Value::Map(std::collections::BTreeMap::from([
        (1, Value::bytes(&[7; 13])),
        (2, Value::Array(vec![])),
        (3, Value::bytes(&[7; 16])),
        (4, Value::bytes(&[7; 16])),
    ]));
    let mut join = |from: &str| {
        *server.proxy.from.lock().unwrap() = Some(from.to_owned());
        let r = w.send("POST", "/v1/join", None, Some(&body)).unwrap();
        r.status
    };
    let tries: Vec<u16> = (0..105).map(|_| join("198.51.100.7")).collect();
    assert_eq!(tries.iter().filter(|s| **s == 429).count(), 5, "{tries:?}");
    assert_ne!(join("198.51.100.8"), 429);
    // One home's addresses count as one. A caller can't make up its own.
    for n in 0..100 {
        join(&format!("2001:db8:1:2::{n}"));
    }
    assert_eq!(join("2001:db8:1:2:ffff::9"), 429);
    assert_ne!(join("2001:db8:1:3::9"), 429);
    assert_eq!(join("203.0.113.9, 198.51.100.7"), 429);
}

#[test]
fn one_person_cant_fill_the_server() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    add(&mut a, "Mail");
    a.sync(&mut w).unwrap();
    server.sql("UPDATE users SET stored = 1024000000");
    add(&mut a, "One too many");
    assert!(matches!(a.sync(&mut w), Err(Error::Refused(c)) if c == "full"));
    // Clearing out counts again what's really there.
    server.must(&["nightly"]);
    a.sync(&mut w).unwrap();
    assert_eq!(a.unsent().unwrap(), 0);
}

/// Remembers what was sent.
fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

struct Spy(Https, Vec<(String, Value)>);

impl Wire for Spy {
    fn send(
        &mut self,
        method: &str,
        path: &str,
        token: Option<&[u8; 32]>,
        body: Option<&Value>,
    ) -> vault_store::Result<vault_store::session::sync::Reply> {
        if let Some(b) = body {
            self.1.push((path.to_owned(), b.clone()));
        }
        self.0.send(method, path, token, body)
    }
}

#[test]
fn computers_that_write_at_the_same_moment_all_end_identical() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut a = server.first(&dir.path().join("a"));
    let shared = add(&mut a, "Shared");
    a.sync(&mut server.line()).unwrap();
    let mut all = Vec::new();
    for name in ["b", "c", "d"] {
        all.push(server.pair(&mut a, &dir.path().join(name)));
    }
    all.push(a);
    std::thread::scope(|scope| {
        for (n, s) in all.iter_mut().enumerate() {
            let server = &server;
            scope.spawn(move || {
                let mut w = server.line();
                s.sync(&mut w).unwrap();
                for i in 0..12 {
                    add(s, &format!("{n}-{i}"));
                    set(s, shared, &format!("{n}-{i}"));
                    // Being told to try again later is an answer too.
                    match s.sync(&mut w) {
                        Ok(_) => {}
                        Err(Error::Refused(c)) if c == "busy" => {}
                        Err(e) => panic!("{n}: {e}"),
                    }
                }
            });
        }
    });
    let mut w = server.line();
    for _ in 0..2 {
        for s in &mut all {
            s.sync(&mut w).unwrap();
        }
    }
    let first = picture(&all[0]);
    assert_eq!(first.len(), 49);
    for s in &all {
        assert_eq!(picture(s), first);
        assert!(s.check().unwrap().problems.is_empty());
    }
}

#[test]
fn a_change_is_announced_at_once() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    let mail = add(&mut a, "Mail");
    a.sync(&mut w).unwrap();
    let mut b = server.pair(&mut a, &dir.path().join("b"));
    b.sync(&mut w).unwrap();
    assert!(matches!(w.notices(&[7; 32]), Err(Error::Refused(c)) if c == "auth"));

    let token = b.token_for(&mut w).unwrap();
    let (tell, told) = std::sync::mpsc::channel();
    let listener = server.line();
    let thread = std::thread::spawn(move || {
        let mut n = listener.notices(&token).unwrap();
        tell.send(true).unwrap();
        while let Ok(changed) = n.wait() {
            if changed {
                tell.send(true).unwrap();
            }
        }
        tell.send(false).unwrap();
    });
    let wait = |most: u64| told.recv_timeout(std::time::Duration::from_secs(most));
    assert!(wait(10).unwrap());
    for i in 0..5 {
        set(&mut a, mail, &format!("Change {i}"));
        let start = std::time::Instant::now();
        a.sync(&mut w).unwrap();
        assert!(wait(2).unwrap());
        b.sync(&mut w).unwrap();
        assert_eq!(picture(&a), picture(&b));
        eprintln!("seen by the other computer after {:?}", start.elapsed());
    }

    // Someone else's change isn't announced.
    let p = &server.proxy;
    let mut c = Session::create(&dir.path().join("c"), PASS, "C", COST).unwrap();
    c.join(&mut w, &p.address, &p.pin, &server.invite())
        .unwrap();
    add(&mut c, "Private");
    c.sync(&mut w).unwrap();
    assert!(wait(2).is_err());

    // PostgreSQL drops the listening connection: it comes back, and says so.
    server.sql("SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE query LIKE 'LISTEN%'");
    assert!(wait(10).unwrap());

    // A removed computer hears of its own removal, and then nothing.
    let id = b.device_id().unwrap();
    a.remove_devices(&[id], Some(&mut w)).unwrap();
    while wait(25).unwrap() {}
    thread.join().unwrap();
}

#[test]
fn the_administrators_commands() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let link = server.must(&["invite", "Sam", "Example"]);
    let link = vault_sync::Invitation::read(&link).unwrap();
    let mut a = Session::create(&dir.path().join("a"), PASS, "Computer A", COST).unwrap();
    a.join(&mut w, &link.address, &link.pin, &link.code)
        .unwrap();
    let mail = add(&mut a, "Mail");
    a.sync(&mut w).unwrap();
    let mut b = server.pair(&mut a, &dir.path().join("b"));
    b.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    let users = server.must(&["users"]);
    assert!(
        users.contains("Sam Example") && users.contains("2 devices"),
        "{users}"
    );
    assert_eq!(server.must(&["devices", "Sam Example"]).lines().count(), 3);

    // Someone disabled can't sync, and can again once enabled.
    server.must(&["disable", "Sam Example"]);
    assert!(matches!(a.sync(&mut w), Err(Error::Refused(c)) if c == "auth"));
    assert!(server.must(&["users"]).contains("(disabled)"));
    server.must(&["enable", &users[..8]]);
    a.sync(&mut w).unwrap();
    for wrong in [
        &["disable"][..],
        &["disable", "Nobody"],
        &["policy", "nonsense", "3"],
        &["policy", "invitation-days", "0"],
        &["policy", "replaced-days", "5"],
        &["policy", "backup-days", "3x"],
        &["restore"],
        &["restore", "/nowhere"],
        &["nonsense"],
    ] {
        let (ok, said) = server.admin(wrong);
        assert!(
            !ok && said.starts_with("vaultserver: "),
            "{wrong:?}: {said}"
        );
    }
    server.must(&["policy", "invitation-days", "2"]);
    assert!(server.must(&["policy"]).contains("invitation-days      2"));
    server.must(&["invite"]);
    assert_eq!(
        server
            .sql("SELECT count(*) FROM invitations WHERE expires < now() + interval '49 hours'")
            .trim(),
        "1"
    );

    // A backup holds nothing readable, and only its owner may open the file.
    server.must(&["backup"]);
    let file = server.backups().pop().unwrap();
    use std::os::unix::fs::PermissionsExt;
    assert_eq!(
        std::fs::metadata(&file).unwrap().permissions().mode() & 0o777,
        0o600
    );
    let file = file.to_str().unwrap();

    // Changes on both computers after it, then someone else is shut out.
    set(&mut a, mail, "After the backup");
    a.sync(&mut w).unwrap();
    let extra = add(&mut b, "Also after");
    b.sync(&mut w).unwrap();
    let p = &server.proxy;
    let link = server.must(&["invite", "Other"]);
    let link = vault_sync::Invitation::read(&link).unwrap();
    let mut c = Session::create(&dir.path().join("c"), PASS, "C", COST).unwrap();
    c.join(&mut w, &p.address, &p.pin, &link.code).unwrap();
    let made = server.must(&["backup"]);
    let named = |said: &str| said[6..said.rfind(", ").unwrap()].to_owned();
    let both = named(&made);
    assert_ne!(both, file, "a backup never replaces another");
    let unused = server.invite();

    // Nothing happens without a yes, or with a file that isn't whole.
    let state = "SELECT restores || ' ' || (SELECT count(*) FROM items) FROM server";
    let before = server.sql(state);
    assert!(!server.admin(&["restore", file]).0);
    let bytes = std::fs::read(file).unwrap();
    let bad = server.dir.join("bad");
    for cut in [0, 100, bytes.len() / 2, bytes.len() - 40] {
        std::fs::write(&bad, &bytes[..cut]).unwrap();
        let (ok, said) = server.admin(&["restore", bad.to_str().unwrap(), "--yes"]);
        assert!(!ok && said.contains("nothing was changed"), "{cut}: {said}");
        assert_eq!(server.sql(state), before);
    }

    // Put back while the server runs and devices are connected.
    let token = a.token_for(&mut w).unwrap();
    let mut notices = server.line().notices(&token).unwrap();
    server.must(&["restore", file, "--yes"]);
    assert!(notices.wait().unwrap(), "devices hear of it");
    assert!(server.sql(state).starts_with("1 "));
    let e = a.sync(&mut w).unwrap_err();
    assert!(matches!(e, Error::Restored(1)), "{e:?} {}", server.log());
    a.sync_restored(&mut w).unwrap();
    b.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    assert_eq!(picture(&a), picture(&b));
    assert!(a.entry(extra).is_ok());

    // The other backup is from a past that devices have left behind.
    let before = server.sql(state);
    let (ok, said) = server.admin(&["restore", &both, "--yes"]);
    assert!(!ok && said.contains("before an earlier restore"), "{said}");
    assert_eq!(server.sql(state), before);

    // Whoever was shut out since a backup stays out, and old invitations are dead.
    let latest = named(&server.must(&["backup"]));
    set(&mut a, mail, "After the second backup");
    a.sync(&mut w).unwrap();
    server.must(&["disable", "Sam Example"]);
    server.must(&["restore", &latest, "--yes"]);
    assert!(server.sql(state).starts_with("2 "));
    let users = server.must(&["users"]);
    assert!(users.contains("Sam Example  (disabled)"), "{users}");
    let mut d = Session::create(&dir.path().join("d"), PASS, "D", COST).unwrap();
    let e = d.join(&mut w, &p.address, &p.pin, &unused);
    assert!(matches!(e, Err(Error::Refused(c)) if c == "code"));
    server.must(&["enable", "Sam Example"]);
    a.sync_restored(&mut w).unwrap();
    b.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    assert_eq!(picture(&a), picture(&b));

    // Another server's backup is refused.
    let other = Server::start().unwrap();
    other.must(&["backup"]);
    let theirs = other.backups().pop().unwrap();
    let (ok, said) = server.admin(&["restore", theirs.to_str().unwrap(), "--yes"]);
    assert!(!ok && said.contains("nothing was changed"), "{said}");

    // Every night: old backups and the contents of old replaced changes go.
    let old = server
        .dir
        .join("backups/nightly-20200101-000000.vaultbackup");
    let kept = server.dir.join("backups/mine-20200101-000000.vaultbackup");
    for f in [&old, &kept] {
        let f = std::fs::File::create(f).unwrap();
        f.set_modified(std::time::UNIX_EPOCH).unwrap();
    }
    server.sql("UPDATE items SET replaced = now() - interval '91 days' WHERE replaced IS NOT NULL");
    let said = server.must(&["nightly"]);
    assert!(!said.contains("of 0 replaced"), "{said}");
    assert!(!old.exists() && kept.exists());
    let mut e = server.pair(&mut a, &dir.path().join("e"));
    e.sync(&mut w).unwrap();
    a.sync(&mut w).unwrap();
    assert_eq!(picture(&e), picture(&a));

    // The doctor finds what's wrong, and nothing when nothing is.
    let said = server.must(&["doctor"]);
    assert!(said.contains("No faults found"), "{said}");
    let who = server.proxy.from.lock().unwrap().take();
    let (ok, said) = server.admin(&["doctor"]);
    assert!(!ok && said.contains("X-Forwarded-For"), "{said}");
    *server.proxy.from.lock().unwrap() = who;
    server.sql("UPDATE vaults SET number = number + 1");
    server.sql("UPDATE server SET pin = '\\x00'");
    server.sql("DELETE FROM events WHERE what = 'backup'");
    let (ok, said) = server.admin(&["doctor"]);
    assert!(!ok && said.matches("FAULT").count() == 3, "{said}");
}

#[test]
fn an_older_database_is_upgraded() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    add(&mut a, "Mail");
    a.sync(&mut w).unwrap();
    // As the first version left it.
    server.sql(
        "ALTER TABLE users DROP COLUMN label; ALTER TABLE invitations DROP COLUMN label; \
         DROP TABLE policy; DROP INDEX items_replaced; DROP INDEX events_what; \
         DELETE FROM arlen_schema_migrations WHERE version LIKE '2026122401%'",
    );
    assert!(server.admin(&["doctor"]).1.contains("vaultserver upgrade"));
    assert!(server.must(&["upgrade"]).contains("before-upgrade"));
    assert!(server.must(&["upgrade"]).contains("up to date"));
    add(&mut a, "Bank");
    a.sync(&mut w).unwrap();
    assert!(server.must(&["users"]).contains("1 devices"));
}

/// A second server on the same database, which can be made to die.
struct Doomed(Child, Proxy);

impl Drop for Doomed {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

impl Doomed {
    fn start(server: &Server, library: &Path, port: u16, at: u32) -> Self {
        let script = std::env::var_os("VAULT_SERVER_TEST").unwrap();
        let root = Path::new(&script).parent().unwrap().to_owned();
        let child = Command::new(root.join("build/vaultserver"))
            .args(["--port", &port.to_string()])
            .env("ARLEN_DATABASE_URL", server.database())
            .env("ARLEN_APP_ROOT", root)
            .env("LD_PRELOAD", library)
            .env("STOP_AT", at.to_string())
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        for _ in 0..200 {
            if std::net::TcpStream::connect(("127.0.0.1", port)).is_ok() {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        let arm = Command::new("kill")
            .args(["-USR2", &child.id().to_string()])
            .status();
        assert!(arm.unwrap().success());
        Self(child, Proxy::to(port))
    }
    fn line(&self) -> Https {
        Https::new(&self.1.address, &self.1.pin).unwrap()
    }
}

/// Every vault's numbers, hashes and log agree.
fn whole(server: &Server) {
    let broken = server.sql(
        "SELECT count(*) FROM vaults v WHERE number <> (SELECT count(*) FROM items WHERE vault = v.id) \
         OR hash IS DISTINCT FROM (SELECT log_hash FROM items WHERE vault = v.id AND number = v.number)",
    );
    assert_eq!(broken.trim(), "0");
}

#[test]
fn a_server_stopped_at_any_step_leaves_whole_changes() {
    if Server::start().is_none() {
        return;
    }
    let tools = tempfile::tempdir().unwrap();
    let library = tools.path().join("stop.so");
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/stop.c");
    let cc = Command::new("cc")
        .args(["-shared", "-fPIC", "-O1", "-o"])
        .args([&library, &source])
        .status();
    assert!(cc.unwrap().success());
    // A spread of the steps. VAULT_STEPS="2/3" takes the second of every three,
    // so that three runs side by side cover them all.
    let steps = std::env::var("VAULT_STEPS").unwrap_or_else(|_| "1/23".into());
    let (first, stride) = steps.split_once('/').unwrap();
    let (mut at, stride): (u32, u32) = (first.parse().unwrap(), stride.parse().unwrap());
    // VAULT_FROM goes on from a step, after a run that was cut short.
    let from = std::env::var("VAULT_FROM").map_or(0, |f| f.parse().unwrap());
    at += from / stride * stride;
    let mut stops = 0;
    'all: loop {
        // Each round leaves more to sync. With one vault for all of them the last
        // step moved away faster than the test came nearer.
        eprintln!("at step {at}");
        let server = Server::start().unwrap();
        let dir = tempfile::tempdir().unwrap();
        let mut w = server.line();
        let mut a = server.first(&dir.path().join("a"));
        let mail = add(&mut a, "Mail");
        a.sync(&mut w).unwrap();
        let mut b = server.pair(&mut a, &dir.path().join("b"));
        b.sync(&mut w).unwrap();
        a.sync(&mut w).unwrap();
        for _ in 0..25 {
            // This pairs far more often than the limit on strangers allows.
            server.sql("DELETE FROM limits");
            // A change on each, a new computer, and one removed: every kind of write.
            set(&mut a, mail, &format!("Step {at}"));
            add(&mut b, &format!("Entry {at}"));
            let file = dir.path().join("c");
            let id = server.pair(&mut a, &file).device_id().unwrap();
            std::fs::remove_file(&file).unwrap();
            let port = server.port + 1000;
            let mut doomed = Doomed::start(&server, &library, port, at);
            let mut d = doomed.line();
            let work = a
                .sync(&mut d)
                .and_then(|_| b.sync(&mut d))
                .and_then(|_| a.remove_devices(&[id], Some(&mut d)))
                .and_then(|()| a.add_recovery_code(Some(&mut d)).map(drop))
                .and_then(|()| b.sync(&mut d));
            // Its connections close a moment before it has quite gone.
            let mut died = doomed.0.try_wait().unwrap().is_some();
            for _ in 0..100 {
                if died || work.is_ok() {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(20));
                died = doomed.0.try_wait().unwrap().is_some();
            }
            whole(&server);
            // Whatever each was told, both carry on with a server that works.
            for _ in 0..2 {
                for s in [&mut a, &mut b] {
                    s.sync(&mut w).unwrap_or_else(|e| panic!("step {at}: {e}"));
                    assert_eq!(s.unsent().unwrap(), 0);
                }
            }
            assert_eq!(picture(&a), picture(&b), "step {at}");
            assert!(a.check().unwrap().problems.is_empty(), "step {at}");
            whole(&server);
            // Keep the list of devices short.
            let extra: Vec<_> = a
                .devices()
                .unwrap()
                .iter()
                .filter(|(d, n)| d.id == id || n.starts_with("Recovery code"))
                .map(|(d, _)| d.id)
                .collect();
            if !extra.is_empty() {
                a.remove_devices(&extra, Some(&mut w)).unwrap();
                b.sync(&mut w).unwrap();
            }
            if !died {
                work.unwrap();
                break 'all;
            }
            stops += 1;
            at += stride;
        }
    }
    eprintln!("stopped at {stops} steps, the last {at}");
    assert!(stops > 10, "{stops}");
}

#[test]
fn a_database_that_loses_power_forgets_nothing_it_confirmed() {
    let Some(server) = Server::start() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let mut w = server.line();
    let mut a = server.first(&dir.path().join("a"));
    let mail = add(&mut a, "Mail");
    a.sync(&mut w).unwrap();
    let bin = Command::new("sh")
        .args(["-c", "ls -d /usr/lib/postgresql/*/bin | tail -1"])
        .output()
        .unwrap();
    let ctl = format!("{}/pg_ctl", String::from_utf8(bin.stdout).unwrap().trim());
    let data = server.dir.join("data");
    let power = |args: &[&str]| {
        let s = Command::new(&ctl)
            .arg("-D")
            .arg(&data)
            .args(args)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
        assert!(s.unwrap().success());
    };
    let options = format!("-k {} -c listen_addresses=''", server.dir.display());
    for round in 0..8u64 {
        let stop = std::sync::atomic::AtomicBool::new(false);
        std::thread::scope(|scope| {
            scope.spawn(|| {
                std::thread::sleep(std::time::Duration::from_millis(150 + round * 37));
                power(&["-m", "immediate", "stop"]);
                stop.store(true, std::sync::atomic::Ordering::SeqCst);
            });
            for n in 0.. {
                set(&mut a, mail, &format!("{round}-{n}"));
                match a.sync(&mut w) {
                    Ok(_) => {}
                    Err(Error::Refused(_) | Error::Offline(_)) => break,
                    Err(e) => panic!("{e}"),
                }
                assert!(!stop.load(std::sync::atomic::Ordering::SeqCst) || n < 10_000);
            }
        });
        power(&["-w", "-o", &options, "-l", "/dev/null", "start"]);
        whole(&server);
        // Restored would mean that it lost something it had confirmed.
        a.sync(&mut w).unwrap();
        assert_eq!(a.unsent().unwrap(), 0);
        whole(&server);
    }
}

/// Sign in, with a browser of its own.
fn sign_in(s: &Server) -> vault_store::Result<SignedIn> {
    let dir = tempfile::tempdir().unwrap();
    let flow = SignIn::start(&s.proxy.address).unwrap();
    let (url, jar) = (flow.url().to_owned(), dir.path().join("jar"));
    let b = std::thread::spawn(move || browser(&url, &jar, true));
    let end = std::time::Instant::now() + std::time::Duration::from_secs(30);
    let got = flow.wait(&mut || std::time::Instant::now() < end && !b.is_finished());
    let _ = b.join().unwrap();
    got
}

fn refused<T>(r: vault_store::Result<T>, with: &str) {
    match r {
        Err(Error::Refused(c)) => assert_eq!(c, with),
        Err(e) => panic!("{e:?}, not {with}"),
        Ok(_) => panic!("allowed, not {with}"),
    }
}

#[test]
fn people_join_with_a_work_account_and_sign_in_again_each_month() {
    let provider = Provider::start();
    let dir = tempfile::tempdir().unwrap();
    let cert = dir.path().join("ca.pem");
    std::fs::write(&cert, &provider.pem).unwrap();
    let Some(s) = Server::trusting(Some(&cert)) else {
        return;
    };
    let (at, pin) = (s.proxy.address.clone(), s.proxy.pin.clone());
    let mut w = s.line();
    let new = |name: &str| Session::create(&dir.path().join(name), PASS, name, COST).unwrap();
    let join = |v: &mut Session, w: &mut Https, got: &SignedIn| {
        v.join_signed_in(w, &at, &pin, &got.code, &got.secret)
    };
    // Every sign-in counts against the address that asks.
    let mut n = 0;
    let mut elsewhere = || {
        n += 1;
        *s.proxy.from.lock().unwrap() = Some(format!("192.0.2.{n}"));
    };

    // Nothing until the administrator sets it up, and never for strangers.
    let page = browser(
        SignIn::start(&at).unwrap().url(),
        &dir.path().join("j"),
        true,
    );
    assert!(page.contains("doesn't use work accounts"), "{page}");
    let (ok, said) = s.admin(&["sign-in", "https://accounts.google.com", "x"]);
    assert!(
        !ok && said.contains("anyone with a Google account"),
        "{said}"
    );
    let (ok, said) = s.admin(&["sign-in", "entra", "common", "x"]);
    assert!(!ok && said.contains("tenant is an ID"), "{said}");
    let said = s.must(&["sign-in", &provider.issuer, CLIENT, "company.example"]);
    assert!(said.contains(&format!("{at}/v1/sign-in/return")), "{said}");
    assert!(s.must(&["sign-in"]).contains("Only from: company.example"));

    // In, once, and only with the secret that stayed in the app.
    let mut a = new("a");
    let got = sign_in(&s).unwrap();
    let thief = SignedIn {
        code: got.code.clone(),
        secret: "0".repeat(64).into(),
    };
    refused(join(&mut a, &mut w, &thief), "code");
    refused(a.join(&mut w, &at, &pin, &got.code), "code");
    join(&mut a, &mut w, &got).unwrap();
    add(&mut a, "Invented Bank");
    a.sync(&mut w).unwrap();
    let mut b = new("b");
    refused(join(&mut b, &mut w, &got), "code");
    let list = s.must(&["users"]);
    assert!(
        list.contains("ada@company.example") && list.contains("work account, last used"),
        "{list}"
    );

    // One account, one vault, until the administrator says otherwise.
    elsewhere();
    let again = sign_in(&s).unwrap();
    refused(join(&mut b, &mut w, &again), "linked");
    // The refusal changed nothing: the code still works for its own person.
    a.signed_in_again(&mut w, &again.code, &again.secret)
        .unwrap();

    // A month later, nothing syncs until they sign in. Their other computers
    // are the same person, so once is enough.
    let mut a2 = s.pair(&mut a, &dir.path().join("a2"));
    a2.sync(&mut w).unwrap();
    let month = "UPDATE users SET signed_in = now() - interval '31 days'; DELETE FROM sessions";
    s.sql(month);
    refused(a.sync(&mut w), "sign-in");
    refused(a2.sync(&mut w), "sign-in");
    assert!(s.must(&["users"]).contains("must sign in again"));
    provider.now(|p| p.person = "person-2".into());
    elsewhere();
    let other = sign_in(&s).unwrap();
    refused(
        a.signed_in_again(&mut w, &other.code, &other.secret),
        "linked",
    );
    provider.now(|p| p.person = "person-1".into());
    let got = sign_in(&s).unwrap();
    a.signed_in_again(&mut w, &got.code, &got.secret).unwrap();
    a.sync(&mut w).unwrap();
    a2.sync(&mut w).unwrap();
    // Someone with only their recovery code has to sign in as well, if it's time.
    let paper = a.add_recovery_code(Some(&mut w)).unwrap();
    let paper = vault_store::session::read_recovery_code(&paper).unwrap();
    s.sql(month);
    let start = |work| {
        let (path, code) = (dir.path().join("a3"), paper.as_slice());
        let mut w = s.line();
        Session::from_server(&path, &mut w, &at, &pin, code, work, "a3", PASS, || {
            Ok(COST)
        })
    };
    refused(start(None), "sign-in");
    let got = sign_in(&s).unwrap();
    let mut a3 = start(Some((&got.code, &got.secret))).unwrap();
    a3.sync(&mut w).unwrap();
    assert_eq!(picture(&a3), picture(&a));
    // The administrator can choose another stretch of time. A session that's
    // still open ends with it.
    s.sql("UPDATE users SET signed_in = now() - interval '3 days'");
    a.sync(&mut w).unwrap();
    s.must(&["policy", "sign-in-days", "2"]);
    refused(a.sync(&mut w), "sign-in");
    s.must(&["policy", "sign-in-days", "30"]);

    // What the provider mustn't be able to pass off, or strangers get past.
    elsewhere();
    let good = provider.says.lock().unwrap().clone();
    let bad = |change: &dyn Fn(&mut Says), why: &str| {
        provider.now(|p| change(p));
        refused(sign_in(&s).map(drop), why);
        provider.now(|p| *p = good.clone());
    };
    bad(&|p| p.forged = true, "sign-in-verification-failed");
    bad(&|p| p.lasts = -600, "sign-in-verification-failed");
    bad(
        &|p| p.audience = "another-app".into(),
        "sign-in-verification-failed",
    );
    bad(
        &|p| p.nonce = Some("old".into()),
        "sign-in-verification-failed",
    );
    bad(&|p| p.refuses = true, "sign-in-provider-error");
    bad(
        &|p| p.email = "eve@elsewhere.example".into(),
        "sign-in-admission-denied",
    );
    bad(&|p| p.verified = false, "sign-in-admission-denied");

    // Finished in another browser than it was begun in, it goes nowhere, and
    // the right one can still finish.
    let flow = SignIn::start(&at).unwrap();
    let (jar, none) = (dir.path().join("jar"), dir.path().join("none"));
    let to = browser(flow.url(), &jar, false);
    let back = browser(&to, &jar, false);
    assert!(
        back.starts_with(&format!("{at}/v1/sign-in/return?")),
        "{back}"
    );
    let page = browser(&back, &none, true);
    assert!(page.contains("started somewhere else"), "{page}");
    let to = browser(&back, &jar, false);
    assert!(
        to.starts_with("http://127.0.0.1:") && to.contains("code="),
        "{to}"
    );
    let page = browser(&back, &jar, true);
    assert!(page.contains("has ended"), "{page}");

    // A name is only what the provider checked, and can't command the
    // administrator's terminal.
    s.must(&["sign-in", &provider.issuer, CLIENT]);
    provider.now(|p| {
        p.person = "person-3".into();
        p.verified = false;
        p.username = r"\u001b[2JEve\r\n\u202e x".into();
    });
    elsewhere();
    let mut e = new("e");
    join(&mut e, &mut w, &sign_in(&s).unwrap()).unwrap();
    // Nor can someone hide another by taking their ID as a name.
    let id = s.sql("SELECT encode(id, 'hex') FROM users WHERE work LIKE '%person-1'");
    s.sql(&format!(
        "INSERT INTO users (id, label) VALUES (decode(repeat('00', 32), 'hex'), '{}')",
        id.trim()
    ));
    assert_eq!(
        s.must(&["devices", id.trim()]).matches("last seen").count(),
        4
    );
    let list = s.must(&["users"]);
    assert!(list.contains("[2JEve x\n"), "{list:?}");
    assert!(!list.contains(['\u{1b}', '\r', '\u{202e}']), "{list:?}");
    provider.now(|p| *p = good.clone());

    // Someone who lost everything starts over, and the old vault stays shut.
    let id = s.sql("SELECT encode(id, 'hex') FROM users WHERE work LIKE '%person-1'");
    s.must(&["unlink", id.trim()]);
    refused(a.sync(&mut w), "auth");
    s.must(&["enable", id.trim()]);
    refused(a.sync(&mut w), "sign-in");
    elsewhere();
    join(&mut b, &mut w, &sign_in(&s).unwrap()).unwrap();
    b.sync(&mut w).unwrap();

    // It can't be tried without end, and the log tells no tales.
    elsewhere();
    for _ in 0..100 {
        let u = format!("{at}/v1/sign-in?challenge=00&state=00&port=1");
        assert!(browser(&u, &none, true).contains("Start again"));
    }
    // The server counts by the clock's ten minutes. If those ended meanwhile,
    // it has started again, and lets these in. They aren't followed: nobody
    // waits for them at the end, which would take 20 seconds each.
    let mut page = String::new();
    for _ in 0..=100 {
        page = browser(SignIn::start(&at).unwrap().url(), &none, false);
        if page.contains("Too many tries") {
            break;
        }
    }
    assert!(page.contains("Too many tries"), "{page}");
    let log = s.log();
    for word in [
        "ada@",
        "person-1",
        "code=",
        "secret-words",
        "192.0.2",
        "eyJ",
    ] {
        assert!(!log.contains(word), "the log has {word}: {log}");
    }
}

/// What the page in the browser does, until there is one.
struct Browser {
    page: Page,
    code: Code,
    secret: Value,
}

impl Browser {
    fn open(w: &mut Https, at: &str) -> vault_store::Result<Self> {
        let page = Page::new().unwrap();
        let m = ask(w, "POST", "/v1/sends", &[(1, Value::bytes(page.key()))])?;
        let id = m[&1].as_bytes().unwrap().try_into().unwrap();
        Ok(Self {
            code: page.code(at, id),
            secret: m[&2].clone(),
            page,
        })
    }
    fn path(&self) -> String {
        let id: String = self.code.id.iter().map(|b| format!("{b:02x}")).collect();
        format!("/v1/sends/{id}")
    }
    /// What has arrived, if anything has.
    fn look(&self, w: &mut Https) -> vault_store::Result<Option<Vec<u8>>> {
        let m = ask(w, "POST", &self.path(), &[(1, self.secret.clone())])?;
        Ok(m.get(&1).map(|v| v.as_bytes().unwrap().to_vec()))
    }
}

fn ask(
    w: &mut Https,
    method: &str,
    path: &str,
    body: &[(u64, Value)],
) -> vault_store::Result<std::collections::BTreeMap<u64, Value>> {
    let body = Value::Map(body.iter().cloned().collect());
    let r = w.send(method, path, None, Some(&body))?;
    let Value::Map(m) = Value::decode(&vault_model::Blob::from(r.body)).unwrap() else {
        panic!("not a map");
    };
    if r.status == 200 {
        return Ok(m);
    }
    Err(Error::Refused(m[&1].as_text().unwrap().to_owned()))
}

#[test]
fn one_password_reaches_a_page_and_then_its_gone() {
    let Some(s) = Server::start() else { return };
    let dir = tempfile::tempdir().unwrap();
    let mut a = s.first(&dir.path().join("a"));
    let id = add(&mut a, "Invented Bank");
    let at = s.proxy.address.clone();
    let (mut w, mut page) = (s.line(), s.line());

    let b = Browser::open(&mut page, &at).unwrap();
    assert!(b.look(&mut page).unwrap().is_none());
    let code = Code::read(&format!("https://app.example/send#{}", b.code.text())).unwrap();
    let to = a.look_at_send(&mut w, &code).unwrap();
    assert_eq!(to.words(), b.code.words());
    a.send_to(&mut w, &to, id).unwrap();
    // One password for one page, and nobody else's page.
    refused(a.look_at_send(&mut w, &code), "not-found");
    refused(a.send_to(&mut w, &to, id), "not-found");
    let zeros = Value::bytes(&[0; 32]);
    refused(
        ask(&mut page, "POST", &b.path(), &[(1, zeros)]),
        "not-found",
    );
    // What the server holds meanwhile is sealed.
    let held = s.sql("SELECT encode(sealed, 'escape') FROM sends");
    assert!(
        !held.trim().is_empty() && !held.contains("invented"),
        "{held}"
    );
    let sealed = b.look(&mut page).unwrap().unwrap();
    refused(b.look(&mut page), "not-found");
    assert_eq!(s.sql("SELECT count(*) FROM sends").trim(), "0");
    let want = a.entry(id).unwrap();
    let want = want
        .secrets
        .get(field::PASSWORD)
        .unwrap()
        .as_text()
        .unwrap();
    let shown = b.page.open(&b.code, &sealed).unwrap();
    assert_eq!(shown.password(), want);

    // A server that puts its own key in the page's place gets nothing.
    let b = Browser::open(&mut page, &at).unwrap();
    let own = Page::new().unwrap();
    let hex: String = own.key().iter().map(|b| format!("{b:02x}")).collect();
    s.sql(&format!("UPDATE sends SET key = '\\x{hex}'"));
    refused(a.look_at_send(&mut w, &b.code), "send-key");
    // Nor does a server this vault doesn't use.
    let elsewhere = b.page.code("https://other.example", b.code.id);
    refused(a.look_at_send(&mut w, &elsewhere), "send-elsewhere");
    // Unless the server says that its page is there.
    s.sql("UPDATE server SET page = 'https://other.example'");
    let b = Browser::open(&mut page, "https://other.example").unwrap();
    let to = a.look_at_send(&mut w, &b.code).unwrap();
    a.send_to(&mut w, &to, id).unwrap();
    assert!(b.look(&mut page).unwrap().is_some());
    let elsewhere = b.page.code("https://else.example", b.code.id);
    refused(a.look_at_send(&mut w, &elsewhere), "send-elsewhere");

    // Two minutes, and no longer.
    let b = Browser::open(&mut page, &at).unwrap();
    let to = a.look_at_send(&mut w, &b.code).unwrap();
    s.sql("UPDATE sends SET expires = now()");
    refused(a.send_to(&mut w, &to, id), "not-found");
    refused(b.look(&mut page), "not-found");

    // One that's never collected goes too, and no backup has it.
    let b = Browser::open(&mut page, &at).unwrap();
    let to = a.look_at_send(&mut w, &b.code).unwrap();
    a.send_to(&mut w, &to, id).unwrap();
    s.must(&["backup"]);
    let file = s.backups().pop().unwrap();
    let dump = Command::new("pg_restore")
        .args(["--data-only", "--file=-"])
        .arg(file)
        .output();
    let dump = String::from_utf8(dump.unwrap().stdout).unwrap();
    assert!(dump.contains("COPY public.items"));
    for t in ["sends", "sign_ins", "sign_in_codes", "sessions"] {
        assert!(!dump.contains(&format!("COPY public.{t} ")), "{t}");
    }
    s.sql("UPDATE sends SET expires = now()");
    let gone = (0..80).any(|_| {
        std::thread::sleep(std::time::Duration::from_millis(500));
        s.sql("SELECT count(*) FROM sends").trim() == "0"
    });
    assert!(gone);

    // Many pages in one office may wait at once. Only guesses are limited.
    let b = Browser::open(&mut page, &at).unwrap();
    for _ in 0..1500 {
        assert!(b.look(&mut page).unwrap().is_none());
    }
    let guess = [(1, Value::bytes(&[0; 32]))];
    let end = (0..200).find_map(|_| match ask(&mut page, "POST", &b.path(), &guess) {
        Err(Error::Refused(c)) if c == "busy" => Some(()),
        _ => None,
    });
    assert!(end.is_some());
    assert!(b.look(&mut page).unwrap().is_none());

    // Only people of this server can send, and pages can't be made without end.
    refused(ask(&mut page, "GET", &b.path(), &[]), "auth");
    refused(
        ask(&mut page, "PUT", &b.path(), &[(1, Value::bytes(b"x"))]),
        "auth",
    );
    let end = (0..40).find_map(|_| Browser::open(&mut page, &at).err());
    refused(Err::<(), _>(end.unwrap()), "busy");
}

/// A server with a stand-in company sign-in, to try an app against by hand:
/// `VAULT_BY_HAND=FOLDER cargo test -p vault-sync --test real_server by_hand -- --ignored`.
/// It writes its address and its folder there, and goes when that file does.
#[test]
#[ignore = "waits for a person"]
fn by_hand() {
    let provider = Provider::start();
    let to = std::path::PathBuf::from(std::env::var_os("VAULT_BY_HAND").unwrap());
    let cert = to.join("ca.pem");
    std::fs::write(&cert, &provider.pem).unwrap();
    let s = Server::trusting(Some(&cert)).unwrap();
    s.must(&["sign-in", &provider.issuer, CLIENT]);
    let facts = to.join("server");
    std::fs::write(
        &facts,
        format!("{}\n{}\n", s.proxy.address, s.dir.display()),
    )
    .unwrap();
    while facts.exists() {
        std::thread::sleep(std::time::Duration::from_millis(300));
    }
}

/// Needs `make -C server page` first.
#[test]
fn the_page_is_served_whole_and_can_reach_nothing_else() {
    let web = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../server/get");
    let Some(s) = Server::start() else { return };
    let get = |path: &str| {
        let url = format!("{}{path}", s.proxy.address);
        let o = Command::new("curl")
            .args(["-ski", "--noproxy", "*", &url])
            .output();
        o.unwrap().stdout
    };
    if !web.join("page.wasm").exists() {
        assert!(get("/get").starts_with(b"HTTP/1.1 404"));
        eprintln!("SKIPPED: the page isn't built");
        return;
    }
    for (path, file, kind) in [
        ("/get", "page.html", "text/html"),
        ("/get/page.css", "page.css", "text/css"),
        ("/get/page.js", "page.js", "text/javascript"),
        ("/get/page.wasm", "page.wasm", "application/wasm"),
        ("/get/medium.ttf", "medium.ttf", "font/ttf"),
    ] {
        let reply = get(path);
        let at = reply.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
        let head = String::from_utf8_lossy(&reply[..at]).to_lowercase();
        assert!(head.starts_with("http/1.1 200"), "{path}: {head}");
        assert!(head.contains(&format!("content-type: {kind}")), "{head}");
        assert!(head.contains("cache-control: no-store"), "{head}");
        let rules = head
            .lines()
            .filter(|l| l.starts_with("content-security-policy:"));
        let rules: Vec<_> = rules.collect();
        assert_eq!(rules.len(), 1, "{head}");
        assert!(rules[0].contains("default-src 'none'; script-src 'self' 'wasm-unsafe-eval';"));
        assert!(!head.contains("set-cookie"), "{head}");
        assert_eq!(reply[at + 4..], std::fs::read(web.join(file)).unwrap());
    }
    for path in [
        "/get/OFL.txt",
        "/get/..%2Fconfig%2Fapp.plist",
        "/get/page.map",
    ] {
        assert!(get(path).starts_with(b"HTTP/1.1 404"), "{path}");
    }
}
