//! Vaults with several people in them, some of them hostile.
//! All data is invented.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic
)]
mod support;
use support::lab::{COST, Lab, PASS, add, password, set};
use vault_model::{EntryId, VaultId, field};
use vault_store::copy::CopyKey;
use vault_store::seal::secret_text;
use vault_store::{Error, Session};
use vault_verify::{Item, Role};

/// Two people, and a vault the first shares with the second.
fn family(lab: &Lab) -> (Session, Session, VaultId) {
    let mut ann = lab.first();
    let mut bo = lab.person("bo", "Bo's computer");
    let v = ann.new_vault("Family").unwrap();
    share(lab, &mut ann, &bo, v, Role::Member);
    lab.sync(&mut bo);
    (ann, bo, v)
}

fn share(lab: &Lab, from: &mut Session, with: &Session, v: VaultId, role: Role) {
    from.share(&mut lab.line(), v, &with.person_code(), role, "Someone")
        .unwrap();
}

fn put(s: &mut Session, v: VaultId, title: &str, pw: &str) -> EntryId {
    s.add(v, |e| {
        e.set_text(field::TITLE, title);
        e.set(field::PASSWORD, secret_text(pw).unwrap());
    })
    .unwrap()
    .entry
}

fn stopped(s: &Session, v: VaultId) -> Option<String> {
    s.vaults().into_iter().find(|i| i.id == v)?.stopped
}

#[test]
fn people_share_a_vault_and_nothing_else() {
    let lab = Lab::new();
    let (mut ann, mut bo, v) = family(&lab);
    let secret = add(&mut ann, "Mine", "only-ann");
    let door = put(&mut ann, v, "Front door", "1234");
    lab.sync(&mut ann);
    lab.sync(&mut bo);
    assert_eq!(password(&bo, door), "1234");
    assert!(matches!(bo.entry(secret), Err(Error::NotFound)));
    set(&mut bo, door, "5678");
    // Both change things at once.
    let milk = put(&mut bo, v, "Milkman", "m");
    put(&mut ann, v, "Gate", "g");
    lab.sync(&mut bo);
    lab.sync(&mut ann);
    lab.sync(&mut bo);
    assert_eq!(password(&ann, door), "5678");
    assert_eq!(password(&ann, milk), "m");
    assert_eq!(bo.list().len(), 3);
    let info = &bo.vaults()[1];
    assert_eq!(info.name.as_deref(), Some("Family"));
    assert_eq!(info.members.len(), 2);
    // New entries never go to a shared vault unasked.
    for s in [&ann, &bo] {
        assert_ne!(s.default_vault().unwrap(), v);
    }
    // Paired computers and saved copies have it too.
    let code = bo.add_recovery_code(Some(&mut lab.line())).unwrap();
    let phone = lab.pair(&mut bo, "phone");
    assert_eq!(password(&phone, door), "5678");
    let code = vault_store::session::read_recovery_code(&code).unwrap();
    let copy = Session::open_copy(
        &bo.saved_copy().unwrap(),
        &CopyKey::Recovery(code.as_slice()),
    );
    assert_eq!(password(&copy.unwrap(), door), "5678");
    // And it opens again from the file.
    drop(phone);
    let l = vault_store::Locked::open(&lab.path("phone")).unwrap();
    let phone = l.unlock(PASS).map_err(|(_, e)| e).unwrap();
    assert_eq!(password(&phone, door), "5678");
}

#[test]
fn only_owners_change_who_is_in_it() {
    let lab = Lab::new();
    let (mut ann, mut bo, v) = family(&lab);
    let mut cy = lab.person("cy", "Cy's computer");
    let mut line = lab.line();
    let code = cy.person_code();
    let no = bo.share(&mut line, v, &code, Role::Owner, "Cy");
    assert!(matches!(no, Err(Error::ReadOnly)));
    let me = ann.vaults()[1].members.iter().find(|m| m.me).unwrap().id;
    assert!(matches!(bo.unshare(&mut line, v, me), Err(Error::ReadOnly)));
    // Nor can anyone share their private vault, by mistake or otherwise.
    let own = ann.default_vault().unwrap();
    let no = ann.share(&mut line, own, &code, Role::Member, "Cy");
    assert!(matches!(no, Err(Error::ReadOnly)));
    let nobody = ann.share(&mut line, v, "0000-0000-0000-0000-0000", Role::Member, "?");
    assert!(matches!(nobody, Err(Error::Refused(c)) if c == "not-found"));
    // Made an owner, Bo can.
    share(&lab, &mut ann, &bo, v, Role::Owner);
    lab.sync(&mut bo);
    share(&lab, &mut bo, &cy, v, Role::Member);
    lab.sync(&mut cy);
    lab.sync(&mut ann);
    assert_eq!(ann.vaults()[1].members.len(), 3);
    ann.rename_vault(&mut line, v, "Home").unwrap();
    lab.sync(&mut cy);
    assert_eq!(cy.vaults()[1].name.as_deref(), Some("Home"));
}

#[test]
fn someone_removed_reads_nothing_written_later() {
    let lab = Lab::new();
    let (mut ann, mut bo, v) = family(&lab);
    let door = put(&mut ann, v, "Door", "1");
    lab.sync(&mut ann);
    lab.sync(&mut bo);
    let who = ann.vaults()[1].members.iter().find(|m| !m.me).unwrap().id;
    let change = ann.unshare(&mut lab.line(), v, who).unwrap();
    assert_eq!(change, [door]);
    set(&mut ann, door, "2");
    lab.sync(&mut ann);
    // Bo is told, keeps what he had, and can't write there any more.
    lab.sync(&mut bo);
    assert!(bo.vaults()[1].left);
    assert_eq!(password(&bo, door), "1");
    assert!(matches!(
        bo.edit(door, |e| e.set_text(field::TITLE, "x")),
        Err(Error::ReadOnly)
    ));
    add(&mut bo, "Still works", "y");
    lab.sync(&mut bo);
    // His keys open nothing of what the server has from then on, even if it
    // shows him everything.
    let server = lab.server.borrow();
    let vault = &server.state.vaults[&v];
    assert!(!vault.log.keys.contains_key(&who));
    assert_eq!(vault.log.key_number, 2);
    drop(server);
    // Let in again, he catches up.
    share(&lab, &mut ann, &bo, v, Role::Member);
    lab.sync(&mut bo);
    assert!(!bo.vaults()[1].left);
    assert_eq!(password(&bo, door), "2");
}

#[test]
fn passwords_that_others_saw_are_listed_until_they_change() {
    let lab = Lab::new();
    let (mut ann, mut bo, v) = family(&lab);
    let door = put(&mut ann, v, "Door", "1");
    let gate = put(&mut ann, v, "Gate", "2");
    let safe = put(&mut ann, v, "Safe", "3");
    add(&mut ann, "Mine", "m");
    lab.sync(&mut ann);
    assert!(ann.seen().unwrap().is_empty());
    let who = ann.vaults()[1].members.iter().find(|m| !m.me).unwrap().id;
    let mut all = ann.unshare(&mut lab.line(), v, who).unwrap();
    let mut seen = ann.seen().unwrap();
    all.sort_unstable();
    seen.sort_unstable();
    assert_eq!((seen.len(), &seen), (3, &all));
    // Another name doesn't help. Another password does, until it's undone.
    ann.edit(door, |e| e.set_text(field::TITLE, "Front"))
        .unwrap();
    let undo = ann
        .edit(door, |e| {
            e.set(field::PASSWORD, secret_text("9").unwrap());
        })
        .unwrap()
        .unwrap();
    assert!(!ann.seen().unwrap().contains(&door));
    ann.undo(&undo).unwrap();
    assert!(ann.seen().unwrap().contains(&door));
    set(&mut ann, door, "10");
    // One goes to the private vault, where it's as well known as before.
    let own = ann.default_vault().unwrap();
    let gate = ann.move_entry(gate, own).unwrap();
    ann.forget_seen(safe).unwrap();
    assert_eq!(ann.seen().unwrap(), [gate]);
    // It's still there after locking.
    drop(ann);
    let l = vault_store::Locked::open(&lab.path("a")).unwrap();
    let mut ann = l.unlock(PASS).map_err(|(_, e)| e).unwrap();
    assert_eq!(ann.seen().unwrap(), [gate]);
    set(&mut ann, gate, "11");
    assert!(ann.seen().unwrap().is_empty());
    // Moving something out of a vault that others are still in counts too.
    share(&lab, &mut ann, &bo, v, Role::Member);
    lab.sync(&mut bo);
    let moved = ann.move_entry(safe, own).unwrap();
    assert_eq!(ann.seen().unwrap(), [moved]);
}

#[test]
fn a_member_who_removes_a_computer_renews_the_shared_vaults() {
    let lab = Lab::new();
    let (mut ann, mut bo, v) = family(&lab);
    let door = put(&mut ann, v, "Door", "1");
    lab.sync(&mut ann);
    let phone = lab.pair(&mut bo, "phone");
    let id = phone.device_id().unwrap();
    bo.remove_devices(&[id], Some(&mut lab.line())).unwrap();
    assert_eq!(lab.server.borrow().state.vaults[&v].log.key_number, 2);
    lab.sync(&mut ann);
    set(&mut ann, door, "2");
    lab.sync(&mut ann);
    lab.sync(&mut bo);
    assert_eq!(password(&bo, door), "2");
}

#[test]
fn keys_sealed_to_an_old_user_key_are_replaced_before_anything_is_written() {
    let lab = Lab::new();
    let (mut ann, mut bo, _) = family(&lab);
    let phone = lab.pair(&mut bo, "phone");
    // Bo removes a computer just as Ann, who hasn't heard, shares another vault.
    let before = lab.server.borrow().state.clone();
    bo.remove_devices(&[phone.device_id().unwrap()], Some(&mut lab.line()))
        .unwrap();
    let after = std::mem::replace(&mut lab.server.borrow_mut().state, before);
    let w = ann.new_vault("Work").unwrap();
    share(&lab, &mut ann, &bo, w, Role::Member);
    let late = lab.server.borrow().state.vaults[&w].clone();
    lab.server.borrow_mut().state = after;
    lab.server.borrow_mut().state.vaults.insert(w, late);
    // Bo can't open it yet, but everything else works.
    add(&mut bo, "Mine", "x");
    bo.sync(&mut lab.line()).unwrap();
    assert_eq!(
        bo.closed().len() + usize::from(stopped(&bo, w).is_some()),
        0
    );
    assert!(bo.vaults().iter().all(|i| i.id != w));
    let e = put(&mut ann, w, "Plan", "p");
    lab.sync(&mut ann);
    let server = lab.server.borrow();
    let items = &server.state.vaults[&w].items;
    let written = items
        .iter()
        .position(|(_, i)| matches!(i, Item::Revision { .. }));
    assert_eq!(server.state.vaults[&w].log.key_number, 2);
    assert_eq!(written, Some(items.len() - 1));
    drop(server);
    lab.sync(&mut bo);
    assert_eq!(password(&bo, e), "p");
}

#[test]
fn a_member_who_writes_rubbish_stops_nothing_else() {
    let lab = Lab::new();
    let (mut ann, mut bo, v) = family(&lab);
    let mine = add(&mut ann, "Mine", "1");
    lab.sync(&mut ann);
    // An entry with the ID of a private one of Ann's.
    let fake = vault_store::session::Draft {
        id: mine,
        fields: vec![(field::TITLE, 1, vault_model::Value::text("Fake"))],
        earlier: Vec::new(),
        changed: 1,
    };
    bo.import(v, vec![fake]).unwrap();
    bo.delete(mine).unwrap();
    bo.purge(mine).unwrap();
    lab.sync(&mut bo);
    lab.sync(&mut ann);
    assert_eq!(password(&ann, mine), "1");
    set(&mut ann, mine, "2");
    lab.sync(&mut ann);
    let own = ann.default_vault().unwrap();
    let n = lab.server.borrow().state.vaults[&own].items.len();
    assert_eq!(n, 3, "it went to the private vault");
    // A change that breaks the rules, which this server lets through.
    let mut server = lab.server.borrow_mut();
    let vault = server.state.vaults.get_mut(&v).unwrap();
    let last = vault.items.last().unwrap().1.clone();
    vault.log.number += 1;
    vault.log.hash = vault_verify::VaultLog::next_hash(&vault.log.hash, &last.hash());
    vault.items.push((vault.log.hash, last));
    drop(server);
    set(&mut ann, mine, "3");
    ann.sync(&mut lab.line()).unwrap();
    assert!(stopped(&ann, v).is_some());
    assert_eq!(lab.server.borrow().state.vaults[&own].items.len(), 4);
    // She can still remove a computer of her own.
    let phone = lab.pair(&mut ann, "phone");
    ann.remove_devices(&[phone.device_id().unwrap()], Some(&mut lab.line()))
        .unwrap();
    assert_eq!(password(&ann, mine), "3");
}

#[test]
fn a_restored_server_asks_an_owner_only() {
    let lab = Lab::new();
    let (mut ann, mut bo, v) = family(&lab);
    let old = lab.server.borrow().state.clone();
    let door = put(&mut bo, v, "Door", "1");
    lab.sync(&mut bo);
    lab.sync(&mut ann);
    lab.server.borrow_mut().state = old;
    bo.sync(&mut lab.line()).unwrap();
    assert!(stopped(&bo, v).is_some());
    bo.sync_restored(&mut lab.line()).unwrap();
    assert!(stopped(&bo, v).is_some());
    assert!(matches!(ann.sync(&mut lab.line()), Err(Error::Restored(1))));
    ann.sync_restored(&mut lab.line()).unwrap();
    bo.sync(&mut lab.line()).unwrap();
    assert_eq!(stopped(&bo, v), None);
    set(&mut bo, door, "2");
    lab.sync(&mut bo);
    lab.sync(&mut ann);
    assert_eq!(password(&ann, door), "2");
}

#[test]
fn an_entry_moves_between_vaults() {
    let lab = Lab::new();
    let (mut ann, mut bo, v) = family(&lab);
    let e = add(&mut ann, "Netflix", "old");
    set(&mut ann, e, "new");
    let moved = ann.move_entry(e, v).unwrap();
    lab.sync(&mut ann);
    lab.sync(&mut bo);
    assert_eq!(password(&bo, moved), "new");
    assert_eq!(ann.list().len(), 1);
    assert_eq!(ann.deleted().len(), 1);
    // The one before stays private.
    let shared = bo.entry(moved).unwrap();
    assert_eq!(shared.secrets.earlier(field::PASSWORD).count(), 0);
}

#[test]
fn a_vault_made_offline_survives_a_removed_computer() {
    let lab = Lab::new();
    let mut ann = lab.first();
    let mut laptop = lab.pair(&mut ann, "laptop");
    let phone = lab.pair(&mut ann, "phone");
    lab.sync(&mut laptop);
    let v = laptop.new_vault("Trip").unwrap();
    let e = put(&mut laptop, v, "Hotel", "h");
    ann.remove_devices(&[phone.device_id().unwrap()], Some(&mut lab.line()))
        .unwrap();
    lab.sync(&mut laptop);
    lab.sync(&mut ann);
    assert_eq!(password(&ann, e), "h");
    assert_eq!(COST, vault_crypto::passphrase::Cost::MINIMUM);
}

#[test]
fn two_administrators_get_a_vault_back() {
    use vault_store::company;
    let lab = Lab::new();
    let mut line = lab.line();
    let code = lab.server.borrow_mut().invite();
    let (rescuer, pieces) = company::start(&mut line, "https://test", &[], &code, 3).unwrap();
    let who = rescuer.person_code();
    assert_eq!(pieces.len(), 3);
    drop(rescuer);

    let mut ann = lab.person("ann", "Ann");
    let mail = add(&mut ann, "Mail", "secret-1");
    lab.sync(&mut ann);
    let private = ann.default_vault().unwrap();
    let family = ann.new_vault("Team").unwrap();
    // Their role is no good for anyone else, and no other role for them.
    let e = ann.share(&mut line, private, &who, Role::Member, "Company");
    assert!(e.is_err());
    let mut bo = lab.person("bo", "Bo");
    let e = ann.share(&mut line, private, &bo.person_code(), Role::Recovery, "Bo");
    assert!(matches!(e, Err(Error::Refused(c)) if c == "role"));
    ann.share(&mut line, private, &who, Role::Recovery, "Company")
        .unwrap();
    set(&mut ann, mail, "secret-2");
    lab.sync(&mut ann);
    // New entries still go to the private vault, which Ann can see has a guest.
    assert_eq!(ann.default_vault().unwrap(), private);
    let of = |s: &Session, v| s.vaults().into_iter().find(|i| i.id == v).unwrap();
    assert_eq!(of(&ann, private).members.len(), 2);

    // One piece isn't enough, nor is one twice, and a slip shows at once.
    let read = |i: usize| company::read_piece(&pieces[i]).unwrap();
    let mut slip = pieces[0].to_string();
    slip.replace_range(7..8, if &slip[7..8] == "7" { "8" } else { "7" });
    assert!(matches!(company::read_piece(&slip), Err(Error::WrongKey)));
    for p in [vec![read(0)], vec![read(0), read(0)]] {
        let e = company::open(&mut line, "https://test", &[], &who, &p);
        assert!(matches!(e, Err(Error::WrongKey)));
    }
    // Any two are. They reach only what it was let into, and read nothing.
    for (a, b) in [(0, 1), (2, 0)] {
        let p = [read(a), read(b)];
        let s = company::open(&mut line, "https://test", &[], &who, &p).unwrap();
        let all: Vec<_> = s.vaults().iter().map(|v| v.id).collect();
        assert_eq!(all, [private]);
        assert!(s.list().is_empty());
    }
    let p = [read(1), read(2)];
    let mut s = company::open(&mut line, "https://test", &[], &who, &p).unwrap();
    assert!(s.rescue(&mut line, family, &bo.person_code()).is_err());
    s.rescue(&mut line, private, &bo.person_code()).unwrap();
    assert!(matches!(
        s.rescue(&mut line, private, &bo.person_code()),
        Err(Error::Exists)
    ));
    // It can do nothing else there.
    assert!(s.unshare(&mut line, private, ann.user_id()).is_err());
    let e = s.add(private, |e| e.set_text(vault_model::field::TITLE, "x"));
    assert!(e.is_err());
    drop(s);

    lab.sync(&mut bo);
    assert_eq!(password(&bo, mail), "secret-2");
    // Bo's own entries don't start going there.
    assert_ne!(bo.default_vault().unwrap(), private);
    // Ann sees that it was used, and on whom.
    lab.sync(&mut ann);
    let used: Vec<_> = of(&ann, private)
        .members
        .into_iter()
        .filter(|m| m.recovered)
        .map(|m| m.id)
        .collect();
    assert_eq!(used, [bo.user_id()]);
    // Shut out, it's of no more use.
    let guest = of(&ann, private).members;
    let guest = guest.iter().find(|m| m.role == Role::Recovery).unwrap().id;
    ann.unshare(&mut line, private, guest).unwrap();
    let p = [read(0), read(1)];
    let mut s = company::open(&mut line, "https://test", &[], &who, &p).unwrap();
    let cy = lab.person("cy", "Cy");
    assert!(s.rescue(&mut line, private, &cy.person_code()).is_err());
}

/// `format/vectors/shared.vaultcopy`, for other readers. `VAULT_VECTORS=1`
/// makes it anew. Otherwise this checks that the one there still opens.
#[test]
fn the_shared_sample_opens() {
    use serde_json::json;
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../format/vectors");
    let (file, about) = (dir.join("shared.vaultcopy"), dir.join("shared.json"));
    let tell = |s: &Session| {
        let mut all = s.vaults();
        all.sort_by_key(|v| v.id);
        let one = |v: &vault_store::session::shared::VaultInfo| {
            let role = |r| match r {
                Role::Owner => 1,
                Role::Member => 2,
                Role::Recovery => 3,
            };
            let members: Vec<_> = v
                .members
                .iter()
                .map(|m| json!([m.id.to_string(), role(m.role)]))
                .collect();
            let let_in = v.members.iter().filter(|m| m.recovered);
            let let_in: Vec<_> = let_in.map(|m| m.id.to_string()).collect();
            let list = s.list();
            let mut titles: Vec<_> = list
                .iter()
                .filter(|l| l.vault == v.id)
                .map(|l| l.summary.text(field::TITLE))
                .collect();
            titles.sort_unstable();
            json!({ "id": v.id.to_string(), "name": v.name, "private": v.private,
                    "members": members, "recovered": let_in, "titles": titles })
        };
        serde_json::Value::Array(all.iter().map(one).collect())
    };
    if std::env::var_os("VAULT_VECTORS").is_some() {
        use vault_store::company;
        let lab = Lab::new();
        let mut line = lab.line();
        let invite = lab.server.borrow_mut().invite();
        let (rescuer, pieces) = company::start(&mut line, "https://test", &[], &invite, 2).unwrap();
        let who = rescuer.person_code();
        let (mut ann, mut bo, v) = family(&lab);
        add(&mut ann, "Mine", "invented-1");
        put(&mut ann, v, "Front door", "invented-2");
        ann.share(&mut line, v, &who, Role::Recovery, "Company")
            .unwrap();
        lab.sync(&mut bo);
        put(&mut bo, v, "Bo's gate", "invented-3");
        // Bo removes a computer, so the vault gets a new key by a member's hand.
        let phone = lab.pair(&mut bo, "phone").device_id().unwrap();
        bo.remove_devices(&[phone], Some(&mut line)).unwrap();
        lab.sync(&mut bo);
        ann.rename_vault(&mut line, v, "Home").unwrap();
        let cy = lab.person("cy", "Cy");
        let p = [0, 1].map(|i| company::read_piece(&pieces[i]).unwrap());
        let mut s = company::open(&mut line, "https://test", &[], &who, &p).unwrap();
        s.rescue(&mut line, v, &cy.person_code()).unwrap();
        put(&mut bo, v, "Last", "invented-4");
        lab.sync(&mut bo);
        let code = ann.add_recovery_code(Some(&mut line)).unwrap();
        lab.sync(&mut ann);
        let j = json!({ "recovery_code": code.as_str(), "vaults": tell(&ann) });
        let text = serde_json::to_string_pretty(&j).unwrap() + "\n";
        std::fs::write(&about, text).unwrap();
        std::fs::write(&file, ann.saved_copy().unwrap()).unwrap();
    }
    let about: serde_json::Value = serde_json::from_slice(&std::fs::read(about).unwrap()).unwrap();
    let code = about["recovery_code"].as_str().unwrap();
    let code = vault_store::session::read_recovery_code(code).unwrap();
    let copy = std::fs::read(file).unwrap();
    let s = Session::open_copy(&copy, &CopyKey::Recovery(code.as_slice())).unwrap();
    assert_eq!(tell(&s), about["vaults"]);
}

#[test]
fn nobody_can_name_a_vault_like_one_of_yours() {
    let lab = Lab::new();
    let mut ann = lab.first();
    let mut bo = lab.person("bo", "Bo's computer");
    let own = bo.new_vault("Family").unwrap();
    for name in [
        "Family",
        "fam\u{200b}ily ",
        "Family (2)",
        "Private",
        "\u{202e}drowssaP\n",
        "\u{2060}",
        &"long".repeat(500),
        "👨\u{200d}👩\u{200d}👧 home",
    ] {
        let v = ann.new_vault(name).unwrap();
        share(&lab, &mut ann, &bo, v, Role::Member);
    }
    lab.sync(&mut bo);
    let all = bo.vaults();
    let named = |id| all.iter().find(|v| v.id == id).unwrap().name.clone();
    assert_eq!(named(own).as_deref(), Some("Family"));
    let names: Vec<_> = all.iter().filter_map(|v| v.name.clone()).collect();
    let different: std::collections::BTreeSet<_> = names
        .iter()
        .map(|n| n.replace('\u{200b}', "").to_lowercase())
        .collect();
    assert_eq!(different.len(), names.len());
    assert_eq!(names.len(), 8);
    assert!(names.iter().all(|n| n.chars().count() <= 86));
    assert!(names.iter().any(|n| n == "drowssaP"));
    assert!(names.iter().any(|n| n == "Private (2)"));
    assert!(names.iter().any(|n| n.starts_with("👨\u{200d}👩")));
    assert!(
        !names
            .iter()
            .any(|n| n.contains(['\u{202e}', '\n', '\u{200b}']))
    );
}
