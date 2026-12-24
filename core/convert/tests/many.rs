//! A long list comes in, though a program may lock only so much memory.
#![allow(clippy::unwrap_used)]

use std::fmt::Write;
use vault_convert::csv;
use vault_crypto::passphrase::Cost;
use vault_store::Session;

#[test]
fn five_thousand_entries() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = Session::create(&dir.path().join("v"), b"invented", "A", Cost::MINIMUM).unwrap();
    let mut file = String::from("name,url,username,password,note\n");
    for i in 0..5000 {
        writeln!(file, "Place {i},place{i}.test,sam{i},Velvet-{i},Note {i}").unwrap();
    }
    let vault = s.default_vault().unwrap();
    let done = csv::read(file.as_bytes(), vault)
        .unwrap()
        .import(&mut s)
        .unwrap();
    assert_eq!((done.added, done.already), (5000, 0));
    assert_eq!(s.list().len(), 5000);
}
