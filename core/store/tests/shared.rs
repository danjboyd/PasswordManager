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
