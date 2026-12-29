//! One-time codes that count, used on two devices at once.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]
mod support;
use support::lab::Lab;
use vault_model::{EntryId, Kind, field};
use vault_store::onetime::{self, Moves};
use vault_store::{Session, seal::secret_text};

const TOKEN: &str = "otpauth://hotp/x?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=0";
const ANOTHER: &str = "otpauth://hotp/x?secret=MFRGGZDFMZTWQ2LK&counter=0";

fn two() -> (Lab, Session, Session, EntryId) {
    let lab = Lab::new();
    let mut a = lab.first();
    let v = a.default_vault().unwrap();
    let id = a
        .add(v, |e| {
            e.set_kind(Kind::Login);
            e.set_text(field::TITLE, "Invented Bank");
            e.set(field::ONE_TIME_CODE, secret_text(TOKEN).unwrap());
        })
        .unwrap()
        .entry;
    lab.sync(&mut a);
    let b = lab.pair(&mut a, "b");
    (lab, a, b, id)
}

fn count(s: &Session, id: EntryId) -> u64 {
    match onetime::recipe(&s.entry(id).unwrap().secrets)
        .unwrap()
        .moves
    {
        Moves::Count(n) => n,
        Moves::Time(_) => unreachable!("it counts"),
    }
}

#[test]
fn an_entry_that_moves_keeps_the_higher_count() {
    let (lab, mut a, mut b, id) = two();
    for _ in 0..5 {
        a.next_code(id).unwrap();
    }
    // Later changes on the other device, but fewer codes.
    for i in 0..8 {
        b.edit(id, |e| e.set_text(field::USERNAME, &format!("u{i}")))
            .unwrap();
    }
    b.next_code(id).unwrap();
    lab.sync(&mut a);
    lab.sync(&mut b);
    lab.sync(&mut a);
    assert_eq!(count(&a, id), 5);
    let team = a.new_vault("Invented Team").unwrap();
    let new = a.move_entry(id, team).unwrap();
    assert_eq!(count(&a, new), 5);
}

#[test]
fn a_new_token_counts_from_its_own_start() {
    let (lab, mut a, mut b, id) = two();
    for _ in 0..40 {
        b.next_code(id).unwrap();
    }
    a.edit(id, |e| {
        e.set(field::ONE_TIME_CODE, secret_text(ANOTHER).unwrap());
    })
    .unwrap();
    a.next_code(id).unwrap();
    lab.sync(&mut b);
    lab.sync(&mut a);
    lab.sync(&mut b);
    assert_eq!((count(&a, id), count(&b, id)), (1, 1));
}

/// The same file gives the same IDs on every device, also after one was removed
/// and the vault has new keys.
#[test]
fn imports_get_the_same_ids_everywhere() {
    let (lab, mut a, b, _) = two();
    let v = a.default_vault().unwrap();
    let id = a.import_id(v, b"a row").unwrap();
    assert_eq!(b.import_id(v, b"a row").unwrap(), id);
    assert_ne!(a.import_id(v, b"another").unwrap(), id);
    let gone = b.device_id().unwrap();
    a.remove_devices(&[gone], Some(&mut lab.line())).unwrap();
    assert_eq!(a.import_id(v, b"a row").unwrap(), id);
    lab.sync(&mut a);
    let c = lab.pair(&mut a, "c");
    assert_eq!(c.import_id(v, b"a row").unwrap(), id);
}
