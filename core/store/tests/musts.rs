//! Requirements of the spec that no other test proves by itself. See docs/MUSTS.md.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

use std::collections::BTreeMap;
use vault_crypto::DualSigningKey;
use vault_model::entry::{Change, imported};
use vault_model::merge::{Merged, merge};
use vault_model::{DeviceId, Entry, EntryId, RevisionId, Secrets, Summary, Value, VaultId, field};
use vault_store::seal::{open_secrets, open_summary, seal_revision};
use vault_verify::item::{Header, Item, REVISION_LABEL};

const ANNA: DeviceId = DeviceId([1; 16]);
const BEN: DeviceId = DeviceId([2; 16]);

fn by(device: DeviceId, time: u64) -> Change {
    Change { device, time }
}

fn entry() -> Entry {
    let mut e = imported(by(ANNA, 1), Vec::new()).unwrap();
    e.set_text(field::TITLE, "Mail");
    e.set_text(field::PASSWORD, "invented");
    e.save().unwrap().unwrap()
}

fn header() -> Header {
    Header {
        vault: VaultId([3; 16]),
        entry: EntryId([4; 16]),
        revision: RevisionId([5; 16]),
        parents: Vec::new(),
        key_number: 1,
        author: ANNA,
        count: 1,
        previous: [0; 32],
        seen_number: 0,
        seen_hash: [0; 32],
        summary: ([0; 32], 0),
        secrets: ([0; 32], 0),
    }
}

/// "Unknown fields MUST be kept and written back, so an older app never damages a newer entry."
#[test]
fn what_a_newer_app_wrote_survives_an_older_one() {
    // What this version doesn't know: a field in each part, and more beside the fields.
    let newer = |mut e: Entry| {
        let set = e.summary.fields[&field::TITLE][0].clone();
        let new = |value: &str| {
            let mut s = set.clone();
            s.value = Value::text(value);
            vec![s]
        };
        e.summary.fields.insert(19, new("a colour"));
        e.secrets.fields.insert(77, new("a passport number"));
        e.summary.extra.insert(40, Value::text("beside the fields"));
        e.secrets
            .extra
            .insert(41, Value::text("beside the secrets"));
        e
    };
    let has_all = |e: &Entry| {
        assert_eq!(e.summary.text(19), "a colour");
        assert_eq!(
            e.secrets.get(77).unwrap().as_text(),
            Some("a passport number")
        );
        assert_eq!(e.summary.extra[&40], Value::text("beside the fields"));
        assert_eq!(e.secrets.extra[&41], Value::text("beside the secrets"));
    };
    let through_a_file = |e: &Entry| {
        let summary = Summary::decode(&e.summary.to_value().encode().into()).unwrap();
        let bytes = e.secrets.to_value(&e.summary.seen).encode().into();
        let secrets = Secrets::decode(&bytes, &summary.seen).unwrap();
        Entry { summary, secrets }
    };
    let first = through_a_file(&newer(entry()));
    has_all(&first);

    // An edit here, and one made apart on a device that knew nothing new either.
    let edit = |device, f, value: &str| {
        let mut e = first
            .clone()
            .change(by(device, 2), &[&first.summary])
            .unwrap();
        e.set_text(f, value);
        through_a_file(&e.save().unwrap().unwrap())
    };
    let (a, b) = (
        edit(ANNA, field::USERNAME, "anna"),
        edit(BEN, field::PASSWORD, "newer"),
    );
    has_all(&a);
    has_all(&b);
    let Merged::Here(both) = merge(&[&a, &b]) else {
        panic!("it's gone");
    };
    has_all(&through_a_file(&both));
    assert_eq!(both.summary.text(field::USERNAME), "anna");
}

/// "Both MUST verify." And: "Every signed message MUST start with a label naming its purpose."
#[test]
fn a_header_needs_both_signatures_and_its_label() {
    let key = DualSigningKey::generate().unwrap();
    let other = DualSigningKey::generate().unwrap();
    let message = b"a header";
    let good = key.sign(REVISION_LABEL, message).unwrap();
    let ok = |label: &str, message: &[u8], s: &vault_crypto::DualSignature| {
        vault_crypto::verify(key.public(), label, message, s).is_ok()
    };
    assert!(ok(REVISION_LABEL, message, &good));
    assert!(!ok("vault/another/v1", message, &good));
    assert!(!ok(REVISION_LABEL, b"another", &good));
    // One half good, the other from another key, or damaged, or for another message.
    let foreign = other.sign(REVISION_LABEL, message).unwrap();
    let elsewhere = key.sign(REVISION_LABEL, b"another").unwrap();
    for bad in [&foreign, &elsewhere] {
        let mut s = good.clone();
        s.ed25519 = bad.ed25519;
        assert!(
            !ok(REVISION_LABEL, message, &s),
            "the classic half alone is wrong"
        );
        let mut s = good.clone();
        s.mldsa65.clone_from(&bad.mldsa65);
        assert!(
            !ok(REVISION_LABEL, message, &s),
            "the post-quantum half alone is wrong"
        );
    }
}

/// "Every encryption MUST bind its context: format version, vault, entry, revision, vault key
/// number and part." The version is a constant in what's bound.
#[test]
fn contents_open_only_where_they_belong() {
    let key = DualSigningKey::generate().unwrap();
    let vault_key = [9; 32];
    let e = entry();
    let Item::Revision {
        header: bytes,
        parts: Some((summary, secrets)),
        ..
    } = seal_revision(header(), &e, &vault_key, &key).unwrap()
    else {
        panic!("not a revision with contents");
    };
    let h = Header::decode(&bytes).unwrap();
    let opened = open_summary(&h, &vault_key, &summary).unwrap();
    assert_eq!(opened, e.summary);
    assert_eq!(
        open_secrets(&h, &vault_key, &opened.seen, &secrets).unwrap(),
        e.secrets
    );

    let moved: BTreeMap<&str, fn(&mut Header)> = BTreeMap::from([
        ("vault", (|h| h.vault = VaultId([8; 16])) as fn(&mut Header)),
        ("entry", |h| h.entry = EntryId([8; 16])),
        ("revision", |h| h.revision = RevisionId([8; 16])),
        ("key number", |h| h.key_number = 2),
    ]);
    for (what, change) in moved {
        let mut other = h.clone();
        change(&mut other);
        assert!(
            open_summary(&other, &vault_key, &summary).is_err(),
            "{what}"
        );
        assert!(
            open_secrets(&other, &vault_key, &opened.seen, &secrets).is_err(),
            "{what}"
        );
    }
    // One part in the other's place.
    assert!(open_summary(&h, &vault_key, &secrets).is_err());
    assert!(open_secrets(&h, &vault_key, &opened.seen, &summary).is_err());
    assert!(open_summary(&h, &[7; 32], &summary).is_err());
}
