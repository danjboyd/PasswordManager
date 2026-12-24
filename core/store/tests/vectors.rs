//! The core still reads what `format/vectors` holds. If this fails, the format
//! has changed, and files people already have won't open.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]

use serde_json::Value as Json;
use vault_model::merge::{Merged, merge};
use vault_model::{Entry, Secrets, Summary, Value, field};
use vault_store::Session;
use vault_store::copy::CopyKey;
use vault_store::session::read_recovery_code;

fn load(name: &str) -> Json {
    let path = format!("{}/../../format/vectors/{name}", env!("CARGO_MANIFEST_DIR"));
    serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap()
}

fn unhex(v: &Json) -> Vec<u8> {
    let s = v.as_str().unwrap();
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap())
        .collect()
}

fn entry(parts: &Json) -> Entry {
    let summary = Summary::decode(&unhex(&parts[0]).into()).unwrap();
    let secrets = match &parts[1] {
        Json::Null => Secrets::default(),
        s => Secrets::decode(&unhex(s).into(), &summary.seen).unwrap(),
    };
    Entry { summary, secrets }
}

#[test]
fn merges() {
    for case in load("merge.json").as_array().unwrap() {
        let heads: Vec<Entry> = case["heads"]
            .as_array()
            .unwrap()
            .iter()
            .map(entry)
            .collect();
        let want = match &case["result"] {
            Json::Null => Merged::Gone,
            r => Merged::Here(entry(r)),
        };
        assert!(
            merge(&heads.iter().collect::<Vec<_>>()) == want,
            "{}",
            case["seed"]
        );
    }
}

#[test]
fn sealed_wrapped_and_signed() {
    let v = load("crypto.json");
    let (key, m) = (unhex(&v["key"]), unhex(&v["message"]));
    let opened = vault_crypto::open(
        &key,
        &unhex(&v["seal"]["aad"]),
        &unhex(&v["seal"]["sealed"]),
    );
    assert_eq!(opened.unwrap().as_slice(), m);
    let kem = vault_crypto::keys::KemSecret::from_seed(&unhex(&v["wrap"]["seed"])).unwrap();
    let opened = kem.open(&unhex(&v["wrap"]["info"]), &unhex(&v["wrap"]["wrapped"]));
    assert_eq!(opened.unwrap().as_slice(), m);
    let public = vault_crypto::DualPublicKey::decode(&unhex(&v["sign"]["public"])).unwrap();
    let sig = vault_crypto::DualSignature::decode(&unhex(&v["sign"]["signature"])).unwrap();
    vault_crypto::verify(&public, "vault/test/v1", &m, &sig).unwrap();
}

#[test]
fn saved_copy() {
    let path = format!(
        "{}/../../format/vectors/sample.vaultcopy",
        env!("CARGO_MANIFEST_DIR")
    );
    let file = std::fs::read(path).unwrap();
    let want = load("sample.json");
    let code = read_recovery_code(want["recovery_code"].as_str().unwrap()).unwrap();
    let pass = want["passphrase"].as_str().unwrap();
    for key in [
        CopyKey::Recovery(code.as_slice()),
        CopyKey::Passphrase(pass.as_bytes()),
    ] {
        let s = Session::open_copy(&file, &key).unwrap();
        assert_eq!(s.check().unwrap().problems, Vec::<String>::new());
        let all: Vec<_> = s.list().into_iter().chain(s.deleted()).collect();
        let entries = want["entries"].as_array().unwrap();
        assert_eq!(all.len(), entries.len());
        for e in entries {
            let l = all.iter().find(|l| e["id"] == l.id.to_string()).unwrap();
            assert_eq!(l.summary.text(field::TITLE), e["fields"]["1"]);
            let secrets = s.entry(l.id).unwrap().secrets;
            let password = secrets.get(field::PASSWORD).and_then(Value::as_text);
            assert_eq!(password, e["fields"]["20"].as_str());
        }
    }
}
