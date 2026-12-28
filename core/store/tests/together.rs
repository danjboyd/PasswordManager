//! One person with two servers. All data is invented.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic
)]
mod support;
use std::path::Path;
use support::lab::{COST, Lab, PASS, add, password, set};
use vault_model::entry::Kind;
use vault_model::{EntryId, Value, VaultId, field};
use vault_store::copy::CopyKey;
use vault_store::session::read_recovery_code;
use vault_store::{Draft, Error, Locked, Place, Session, Together};
use vault_verify::Role;

const WORK: &str = "https://work";

fn open(path: &Path, pass: &[u8]) -> Together {
    let s = Locked::open(path)
        .unwrap()
        .unlock(pass)
        .map_err(|(_, e)| e)
        .unwrap();
    Together::new(path, s).unwrap()
}

/// A vault that uses `home`, and then `work` too.
fn both(home: &Lab, work: &Lab) -> (Together, Place) {
    let mut t = Together::new(&home.path("a"), home.first()).unwrap();
    let place = t.start("Work", "Computer A").unwrap();
    join(work, &mut t, place);
    (t, place)
}

fn join(work: &Lab, t: &mut Together, place: Place) {
    let code = work.server.borrow_mut().invite();
    let s = t.at_mut(place).unwrap();
    s.join(&mut work.line(), WORK, &[7; 32], &code).unwrap();
    work.sync(s);
    t.tell(place).unwrap();
}

fn titles(t: &Together) -> Vec<String> {
    let rows = t.list();
    rows.iter()
        .map(|l| l.summary.text(field::TITLE).to_owned())
        .collect()
}

fn files(lab: &Lab) -> usize {
    // An open file has a journal beside it, and on a Mac a file that says who
    // has it. That one counts if its vault is gone.
    let all = std::fs::read_dir(lab.dir.path()).unwrap();
    all.map(|f| f.unwrap().path().to_string_lossy().into_owned())
        .filter(|name| !name.ends_with("-journal"))
        .filter(|name| {
            let vault = name.strip_suffix("-owner");
            vault.is_none_or(|v| !Path::new(v).exists())
        })
        .count()
}

fn own(t: &Together, place: Place) -> VaultId {
    t.at(place).unwrap().default_vault().unwrap()
}

#[test]
fn one_passphrase_opens_both_and_one_list_shows_them() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    let bank = add(t.main_mut(), "Bank", "b");
    let mail = add(t.at_mut(place).unwrap(), "Mail", "m");
    add(t.main_mut(), "Zoo", "z");
    drop(t);
    let mut t = open(&home.path("a"), PASS);
    assert_eq!(titles(&t), ["Bank", "Mail", "Zoo"]);
    assert_eq!(t.place_of(bank).unwrap(), Place::MAIN);
    assert_eq!(t.place_of(mail).unwrap(), place);
    assert_eq!(password(t.with(mail).unwrap(), mail), "m");
    let undo = t.with_mut(mail).unwrap().delete(mail).unwrap();
    assert_eq!(titles(&t), ["Bank", "Zoo"]);
    assert_eq!(t.deleted().len(), 1);
    t.undo(&undo).unwrap();
    assert_eq!(t.list().len(), 3);
    let s = t.servers();
    assert_eq!((s.len(), s[1].name.as_str()), (2, "Work"));
    assert_eq!(s[1].address.as_deref(), Some(WORK));

    // Neither server can tell that the other has the same person.
    let (a, b) = (home.server.borrow(), work.server.borrow());
    let devices = |s: &support::Server| -> Vec<_> {
        let people = s.state.people.values();
        people.flat_map(|p| p.devices.keys().copied()).collect()
    };
    assert!(
        a.state
            .people
            .keys()
            .all(|u| !b.state.people.contains_key(u))
    );
    assert!(devices(&a).iter().all(|d| !devices(&b).contains(d)));
}

#[test]
fn a_new_passphrase_opens_everything_and_later_copies() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    add(t.at_mut(place).unwrap(), "Mail", "m");
    let copy = t.at(place).unwrap().saved_copy().unwrap();
    let key = CopyKey::Passphrase(PASS);
    assert_eq!(Session::open_copy(&copy, &key).unwrap().list().len(), 1);
    t.set_passphrase(b"another one", COST).unwrap();
    let copy = t.at(place).unwrap().saved_copy().unwrap();
    assert!(Session::open_copy(&copy, &key).is_err());
    let key = CopyKey::Passphrase(b"another one");
    assert_eq!(Session::open_copy(&copy, &key).unwrap().list().len(), 1);
    drop(t);
    assert_eq!(titles(&open(&home.path("a"), b"another one")), ["Mail"]);
}

#[test]
fn a_forgotten_passphrase_and_a_removed_computer_dont_lose_a_server() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    add(t.at_mut(place).unwrap(), "Mail", "m");
    // Removing a computer makes a new user key, here and by fetching it.
    let phone = home.pair(t.main_mut(), "Phone");
    let mut laptop = home.pair(t.main_mut(), "Laptop");
    let ids = [phone.device_id().unwrap()];
    t.main_mut()
        .remove_devices(&ids, Some(&mut home.line()))
        .unwrap();
    drop(t);
    let mut t = open(&home.path("a"), PASS);
    assert_eq!(titles(&t), ["Mail"]);
    let code = t.main_mut().add_recovery_code(Some(&mut home.line()));
    let code = read_recovery_code(&code.unwrap()).unwrap();
    home.sync(&mut laptop);
    let own = laptop.device_id().unwrap();
    let ids: Vec<_> = laptop
        .devices()
        .unwrap()
        .iter()
        .map(|(d, _)| d.id)
        .collect();
    let mine = t.main().device_id().unwrap();
    // One that's neither of these two is only the recovery code: keep it.
    assert_eq!(ids.iter().filter(|d| **d == own || **d == mine).count(), 2);
    let tablet = home.pair(&mut laptop, "Tablet");
    laptop
        .remove_devices(&[tablet.device_id().unwrap()], Some(&mut home.line()))
        .unwrap();
    home.sync(t.main_mut());
    drop(t);
    assert_eq!(titles(&open(&home.path("a"), PASS)), ["Mail"]);

    let path = home.path("a");
    let s = Locked::open(&path)
        .unwrap()
        .recover(code.as_slice(), b"new one", "Same computer", COST)
        .map_err(|(_, e)| e)
        .unwrap();
    let t = Together::new(&path, s).unwrap();
    assert_eq!(titles(&t), ["Mail"]);
    let copy = t.at(place).unwrap().saved_copy().unwrap();
    assert!(Session::open_copy(&copy, &CopyKey::Passphrase(b"new one")).is_ok());
}

#[test]
fn an_entry_moves_between_servers_and_back() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    let id = add(t.main_mut(), "Payroll", "first");
    set(t.main_mut(), id, "second");
    home.sync(t.main_mut());
    let to = own(&t, place);
    let moved = t.move_entry(id, to).unwrap();
    assert_eq!(titles(&t), ["Payroll"]);
    assert_eq!(t.place_of(moved.added.entry).unwrap(), place);
    let there = t.with(moved.added.entry).unwrap();
    assert_eq!(password(there, moved.added.entry), "second");
    assert_ne!(moved.added.entry, id);
    assert!(matches!(
        t.move_entry(moved.added.entry, to),
        Err(Error::Exists)
    ));
    // Sent or not, one undo takes it back.
    work.sync(t.at_mut(place).unwrap());
    t.move_back(&moved).unwrap();
    assert_eq!(titles(&t), ["Payroll"]);
    assert_eq!(t.place_of(id).unwrap(), Place::MAIN);
    assert_eq!(password(t.main(), id), "second");
    assert!(t.main().seen().unwrap().is_empty());
    assert!(t.deleted().is_empty());

    // What was changed after the move isn't thrown away.
    let moved = t.move_entry(id, to).unwrap();
    let new = moved.added.entry;
    set(t.with_mut(new).unwrap(), new, "third");
    t.move_back(&moved).unwrap();
    assert_eq!(password(t.main(), id), "second");
    assert_eq!(t.deleted().len(), 1);
    assert_eq!(password(t.with(new).unwrap(), new), "third");
    for (p, lab) in [(Place::MAIN, &home), (place, &work)] {
        lab.sync(t.at_mut(p).unwrap());
    }
}

#[test]
fn what_colleagues_could_read_is_known_after_it_moves_back() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    let bo = work.person("bo", "Bo's computer");
    let s = t.at_mut(place).unwrap();
    let team = s.new_vault("Team").unwrap();
    s.share(
        &mut work.line(),
        team,
        &bo.person_code(),
        Role::Member,
        "Bo",
    )
    .unwrap();
    // Taken back before anything was sent, nobody saw it.
    let id = add(t.main_mut(), "Door", "1234");
    let moved = t.move_entry(id, team).unwrap();
    t.move_back(&moved).unwrap();
    assert!(t.main().seen().unwrap().is_empty());
    // Sent, they may have.
    let moved = t.move_entry(id, team).unwrap();
    work.sync(t.at_mut(place).unwrap());
    t.move_back(&moved).unwrap();
    assert_eq!(t.main().seen().unwrap(), [id]);
    // And so it is when it's simply moved out.
    let gate = t.with_vault(team).unwrap().add(team, |e| {
        e.set_text(field::TITLE, "Gate");
        e.set_text(field::PASSWORD, "g");
    });
    let to = own(&t, Place::MAIN);
    let moved = t.move_entry(gate.unwrap().entry, to).unwrap();
    assert!(t.main().seen().unwrap().contains(&moved.added.entry));
}

#[test]
fn other_computers_hear_about_servers() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    home.sync(t.main_mut());
    let s = home.pair(t.main_mut(), "Laptop");
    let mut laptop = Together::new(&home.path("Laptop"), s).unwrap();
    // It isn't an entry anybody sees.
    assert!(t.list().is_empty() && laptop.list().is_empty());
    let known = laptop.elsewhere();
    assert_eq!(known.len(), 1);
    assert_eq!((&*known[0].name, &*known[0].address), ("Work", WORK));
    assert_eq!(known[0].pin, [7; 32]);
    assert!(t.elsewhere().is_empty());
    t.rename(place, "The office").unwrap();
    home.sync(t.main_mut());
    home.sync(laptop.main_mut());
    assert_eq!(laptop.elsewhere()[0].name, "The office");
    // An ordinary entry can't be taken off that list, nor a stranger's.
    assert!(laptop.drop_elsewhere(EntryId([1; 16])).is_err());
    let bank = add(laptop.main_mut(), "Bank", "b");
    assert!(laptop.drop_elsewhere(bank).is_err());
    // It isn't said when the person doesn't want it to be.
    t.bring_servers(false).unwrap();
    home.sync(t.main_mut());
    home.sync(laptop.main_mut());
    assert!(laptop.elsewhere().is_empty());
    t.rename(place, "Work").unwrap();
    home.sync(t.main_mut());
    home.sync(laptop.main_mut());
    assert!(laptop.elsewhere().is_empty());
    t.bring_servers(true).unwrap();
    home.sync(t.main_mut());
    home.sync(laptop.main_mut());
    let id = laptop.elsewhere()[0].id;
    laptop.drop_elsewhere(id).unwrap();
    assert!(laptop.elsewhere().is_empty());
}

#[test]
fn a_server_moves_to_a_new_machine() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    home.sync(t.main_mut());
    let s = home.pair(t.main_mut(), "Laptop");
    let mut laptop = Together::new(&home.path("Laptop"), s).unwrap();
    let new = "https://new";

    // Another server doesn't get in, whatever certificate it has.
    let e = t.server_moved(place, &mut home.line(), WORK, &[8; 32], false);
    assert!(matches!(e, Err(Error::Refused(c)) if c == "another-server"));
    let link = |t: &Together, p| t.at(p).unwrap().link().unwrap().unwrap();
    assert_eq!(link(&t, place).pin, [7; 32]);

    t.server_moved(place, &mut work.line(), new, &[8; 32], false)
        .unwrap();
    let l = link(&t, place);
    assert_eq!((&*l.address, &l.pin[..]), (new, &[8; 32][..]));
    add(t.at_mut(place).unwrap(), "Badge", "b");
    work.sync(t.at_mut(place).unwrap());
    // The other computer hears where it is now, and of one server, not two.
    home.sync(t.main_mut());
    home.sync(laptop.main_mut());
    let known = laptop.elsewhere();
    assert_eq!(known.len(), 1);
    assert_eq!((&*known[0].address, &known[0].pin[..]), (new, &[8; 32][..]));

    // From its own certificate to whatever this computer trusts: only if a
    // person said so, since a network in between can have such a one too.
    let e = t.server_moved(place, &mut work.line(), new, &[], false);
    assert!(matches!(e, Err(Error::Refused(c)) if c == "own-certificate"));
    assert_eq!(link(&t, place).pin, [8; 32]);
    t.server_moved(place, &mut work.line(), new, &[], true)
        .unwrap();
    assert!(link(&t, place).pin.is_empty());

    // The main one too, and a vault without a server says so.
    t.server_moved(Place::MAIN, &mut home.line(), "https://home", &[], false)
        .unwrap();
    assert_eq!(link(&t, Place::MAIN).address, "https://home");
    let third = t.start("Third", "Computer A").unwrap();
    let e = t.server_moved(third, &mut home.line(), new, &[], false);
    assert!(matches!(e, Err(Error::NoServer)));
}

#[test]
fn others_cant_put_a_server_on_the_list() {
    let lab = Lab::new();
    let mut ann = lab.first();
    let mut bo = lab.person("bo", "Bo's computer");
    let v = ann.new_vault("Family").unwrap();
    ann.share(&mut lab.line(), v, &bo.person_code(), Role::Member, "Bo")
        .unwrap();
    lab.sync(&mut bo);
    bo.add(v, |e| {
        e.set_kind(Kind::Server);
        e.set_text(field::TITLE, "Work");
        e.set_sites(&["https://bo.example"]);
    })
    .unwrap();
    lab.sync(&mut bo);
    lab.sync(&mut ann);
    assert!(Together::from(ann).elsewhere().is_empty());
}

#[test]
fn names_are_names_and_differ() {
    let home = Lab::new();
    let mut t = Together::new(&home.path("a"), home.first()).unwrap();
    t.rename(Place::MAIN, "Home").unwrap();
    for bad in ["", "  ", "a\nb", &"x".repeat(81)] {
        assert!(matches!(t.start(bad, "A"), Err(Error::Refused(_))));
    }
    assert!(matches!(t.start(" home", "A"), Err(Error::Exists)));
    t.start("Work", "A").unwrap();
    assert!(matches!(t.start("work", "A"), Err(Error::Exists)));
    assert!(matches!(t.rename(Place::MAIN, "WORK"), Err(Error::Exists)));
    t.rename(Place::MAIN, "HOME").unwrap();
    assert_eq!(t.servers()[0].name, "HOME");
}

#[test]
fn a_start_that_was_stopped_leaves_nothing() {
    let home = Lab::new();
    let mut t = Together::new(&home.path("a"), home.first()).unwrap();
    // Stopped before there was a file, with one, and before it was connected.
    t.reserve("One").unwrap();
    let slot = t.reserve("Two").unwrap();
    drop(Session::create(&slot.path, slot.key.expose(), "A", COST).unwrap());
    t.start("Three", "A").unwrap();
    assert_eq!(files(&home), 3);
    drop(t);
    let t = open(&home.path("a"), PASS);
    assert_eq!(t.servers().len(), 1);
    assert_eq!(files(&home), 1);
}

#[test]
fn a_file_that_doesnt_open_keeps_nothing_else_closed() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    add(t.main_mut(), "Bank", "b");
    add(t.at_mut(place).unwrap(), "Mail", "m");
    drop(t);
    let dir = std::fs::read_dir(home.dir.path()).unwrap();
    let mut names = dir.map(|f| f.unwrap().path());
    let other = |p: &std::path::PathBuf| {
        let name = p.file_name().unwrap().to_string_lossy();
        name.starts_with("a-") && !name.ends_with("-owner")
    };
    let file = names.find(other).unwrap();
    let kept = std::fs::read(&file).unwrap();
    std::fs::write(&file, b"not a vault at all").unwrap();
    let t = open(&home.path("a"), PASS);
    assert_eq!(titles(&t), ["Bank"]);
    assert!(t.servers()[1].problem.is_some());
    assert_eq!(t.loss(place).unwrap(), Some("closed"));
    assert!(t.elsewhere().iter().all(|e| e.name == "Work"));
    drop(t);
    std::fs::remove_file(&file).unwrap();
    let t = open(&home.path("a"), PASS);
    assert!(t.servers()[1].problem.is_some());
    drop(t);
    // Put back, it opens again.
    std::fs::write(&file, kept).unwrap();
    assert_eq!(titles(&open(&home.path("a"), PASS)), ["Bank", "Mail"]);
}

#[test]
fn leaving_a_server_says_what_would_be_lost() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, place) = both(&home, &work);
    assert_eq!(t.loss(place).unwrap(), None);
    add(t.at_mut(place).unwrap(), "Mail", "m");
    assert_eq!(t.loss(place).unwrap(), Some("unsent"));
    work.sync(t.at_mut(place).unwrap());
    assert_eq!(t.loss(place).unwrap(), Some("alone"));
    t.at_mut(place)
        .unwrap()
        .add_recovery_code(Some(&mut work.line()))
        .unwrap();
    assert_eq!(t.loss(place).unwrap(), None);
    t.forget(place).unwrap();
    assert_eq!(files(&home), 1);
    // The person's other computers still use it, so it's still known.
    assert_eq!(t.elsewhere().len(), 1);
    assert!(matches!(t.forget(place), Err(Error::NotFound)));
    assert!(matches!(t.forget(Place::MAIN), Err(Error::NotFound)));
}

/// A shared vault on `home` with Bo in it, and a second server called Work
/// that has one entry of Ann's own.
fn with_work(home: &Lab, work: &Lab) -> (Together, Session, VaultId, Place, EntryId) {
    let mut ann = home.first();
    let mut bo = home.person("bo", "Bo's computer");
    let fam = ann.new_vault("Family").unwrap();
    ann.share(&mut home.line(), fam, &bo.person_code(), Role::Member, "Bo")
        .unwrap();
    home.sync(&mut bo);
    let mut t = Together::new(&home.path("a"), ann).unwrap();
    let place = t.start("Work", "A").unwrap();
    let code = work.server.borrow_mut().invite();
    let s = t.at_mut(place).unwrap();
    s.join(&mut work.line(), "https://work", &[7; 32], &code)
        .unwrap();
    let id = add(s, "Bank", "mine");
    work.sync(s);
    (t, bo, fam, place, id)
}

/// Put an entry with an ID of one's choice in a vault, as nobody honest would.
fn plant(s: &mut Session, vault: VaultId, id: EntryId) {
    let draft = Draft {
        id,
        changed: 1,
        fields: vec![
            (field::TITLE, 1, Value::text("Bank")),
            (field::PASSWORD, 1, Value::text("planted")),
        ],
        earlier: Vec::new(),
    };
    assert_eq!(s.import(vault, vec![draft]).unwrap(), [id]);
}

#[test]
fn nobody_can_put_an_entry_over_one_on_another_server() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, mut bo, fam, place, id) = with_work(&home, &work);
    plant(&mut bo, fam, id);
    home.sync(&mut bo);
    home.sync(t.main_mut());
    // Ann still sees hers and changes hers.
    assert_eq!(t.place_of(id).unwrap(), place);
    assert_eq!(t.list().iter().filter(|l| l.id == id).count(), 1);
    set(t.with_mut(id).unwrap(), id, "changed");
    home.sync(t.main_mut());
    home.sync(&mut bo);
    assert_eq!(password(&bo, id), "planted");
    assert_eq!(password(t.at(place).unwrap(), id), "changed");
    bo.purge(id).unwrap();
    home.sync(&mut bo);
    home.sync(t.main_mut());
    assert_eq!(password(t.with(id).unwrap(), id), "changed");
}

#[test]
fn the_same_entry_in_two_shared_vaults_is_nobodys() {
    let (home, work) = (Lab::new(), Lab::new());
    let (mut t, mut bo, fam, place, _) = with_work(&home, &work);
    let mut cy = work.person("cy", "Cy's computer");
    let s = t.at_mut(place).unwrap();
    let team = s.new_vault("Team").unwrap();
    s.share(
        &mut work.line(),
        team,
        &cy.person_code(),
        Role::Member,
        "Cy",
    )
    .unwrap();
    let id = EntryId([9; 16]);
    plant(s, team, id);
    work.sync(s);
    work.sync(&mut cy);
    plant(&mut bo, fam, id);
    home.sync(&mut bo);
    home.sync(t.main_mut());
    // Both are shown, and neither can be changed by mistake for the other.
    assert_eq!(t.list().iter().filter(|l| l.id == id).count(), 2);
    assert!(matches!(t.with_mut(id), Err(Error::Refused(_))));
    assert!(matches!(t.entry(id), Err(Error::Refused(_))));
    bo.purge(id).unwrap();
    home.sync(&mut bo);
    home.sync(t.main_mut());
    assert_eq!(t.place_of(id).unwrap(), place);
}

/// The program was stopped after a new server was joined, before it wrote that
/// down. If the file is lost later, that must be said.
#[test]
fn a_server_that_was_joined_counts_as_one() {
    let (home, work) = (Lab::new(), Lab::new());
    let mut t = Together::new(&home.path("a"), home.first()).unwrap();
    let slot = t.reserve("Work").unwrap();
    let mut s = Session::create(&slot.path, slot.key.expose(), "A", COST).unwrap();
    let code = work.server.borrow_mut().invite();
    s.join(&mut work.line(), "https://work", &[7; 32], &code)
        .unwrap();
    drop((s, t));
    let t = open(&home.path("a"), PASS);
    assert!(matches!(t.slot(slot.place), Err(Error::Exists)));
    drop(t);
    std::fs::remove_file(&slot.path).unwrap();
    let t = open(&home.path("a"), PASS);
    assert_eq!(t.servers().len(), 2);
    assert!(t.servers()[1].problem.is_some());
}

/// Someone in a shared vault sent a deleted entry with noise for contents. It
/// can be deleted forever like any other, which opening the vault does in time.
#[test]
fn noise_in_a_deleted_entry_stops_nothing() {
    let lab = Lab::new();
    let mut s = lab.first();
    let id = add(&mut s, "Old", "gone");
    s.delete(id).unwrap();
    drop(s);
    let db = rusqlite::Connection::open(lab.path("a")).unwrap();
    let n = db.execute(
        "UPDATE items SET secrets = zeroblob(300) WHERE entry = ?1",
        [&id.0[..]],
    );
    assert_eq!(n.unwrap(), 2);
    drop(db);
    let mut t = open(&lab.path("a"), PASS);
    assert!(t.entry(id).is_err());
    assert_eq!(t.deleted().len(), 1);
    t.main_mut().purge(id).unwrap();
    assert!(t.deleted().is_empty());
}
