//! Writes the test vectors in `format/vectors`. Run it only when the format
//! changes: `cargo run --release -p vault-store --example make_vectors`.
#![allow(clippy::unwrap_used, clippy::indexing_slicing)]

use serde_json::{Value as Json, json};
use vault_crypto::keys::{KemSecret, seal_to};
use vault_crypto::passphrase::{Cost, stretch, to_code};
use vault_crypto::{DualSigningKey, derive, key_check, mac, seal, sha512_256};
use vault_model::merge::Merged;
use vault_model::{Entry, Kind, Value, field, sim};
use vault_store::Session;
use vault_store::seal::secret_text;

fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

fn parts(e: &Entry) -> Json {
    if e.summary.purged.is_some() {
        return json!([hex(&e.summary.to_value().encode()), null]);
    }
    json!([
        hex(&e.summary.to_value().encode()),
        hex(&e.secrets.to_value(&e.summary.seen).encode())
    ])
}

fn crypto() -> Json {
    let key = [7u8; 32];
    let sign = DualSigningKey::from_seeds(&[9; 64]).unwrap();
    let kem = KemSecret::from_seed(&[5; 32]).unwrap();
    let message = b"an invented message";
    json!({
        "message": hex(message),
        "key": hex(&key),
        "hash": hex(&sha512_256(&[message])),
        "hmac": hex(&mac::hmac_sha512(&key, &[message])),
        "derive": { "info": hex(b"vault/test/v1more"),
                    "out": hex(derive(&key, "vault/test/v1", &[b"more"], 80).unwrap().as_slice()) },
        "seal": { "aad": hex(b"context"), "sealed": hex(&seal(&key, b"context", message).unwrap()) },
        "check": { "label": "vault/vault-key/v1", "out": hex(&key_check(&key, "vault/vault-key/v1").unwrap()) },
        "stretch": { "salt": hex(&[3; 16]), "memory_kib": 65536, "passes": 3, "lanes": 4,
                     "out": hex(stretch(message, &[3; 16], Cost::MINIMUM).unwrap().as_slice()) },
        "sign": { "public": hex(&sign.public().encode()), "label": "vault/test/v1",
                  "signature": hex(&sign.sign("vault/test/v1", message).unwrap().encode()) },
        "wrap": { "seed": hex(&[5; 32]), "public": hex(&kem.public().unwrap()), "info": hex(b"vault/test/v1"),
                  "wrapped": hex(&seal_to(&kem.public().unwrap(), b"vault/test/v1", message).unwrap()) },
        "code": { "bytes": hex(&[0xa5; 20]), "text": to_code(&[0xa5; 20]) },
    })
}

fn merges() -> Json {
    let mut out = Vec::new();
    for seed in 0.. {
        let o = sim::run(seed);
        // Every case with a purge, and enough of the rest.
        let purge = o.heads.iter().any(|h| h.summary.purged.is_some());
        if o.heads.len() < 2 || (!purge && out.len() % 3 == 0) {
            continue;
        }
        out.push(json!({
            "seed": seed,
            "heads": o.heads.iter().map(parts).collect::<Vec<_>>(),
            "result": match &o.result { Merged::Here(e) => parts(e), Merged::Gone => Json::Null },
        }));
        if out.len() == 90 {
            break;
        }
    }
    Json::Array(out)
}

fn field_json(v: &Value) -> Json {
    match v {
        Value::Text(_) => json!(v.as_text().unwrap()),
        Value::Uint(n) => json!(n),
        Value::Array(a) => a.iter().map(field_json).collect(),
        _ => Json::Null,
    }
}

fn saved_copy() -> (Vec<u8>, Json) {
    let dir = tempfile::tempdir().unwrap();
    let pass = "an invented passphrase, ünïcode too";
    let mut s = Session::create(
        &dir.path().join("v"),
        pass.as_bytes(),
        "Vector computer",
        Cost::MINIMUM,
    )
    .unwrap();
    let v = s.default_vault().unwrap();
    let secret = |t: &str| secret_text(t).unwrap();
    let mail = s
        .add(v, |e| {
            e.set_kind(Kind::Login);
            e.set_text(field::TITLE, "Mail");
            e.set_text(field::USERNAME, "sam@example.test");
            e.set_sites(&["mail.example.test", "example.test"]);
            e.set(field::PASSWORD, secret("Velvet-Summit-Raven-83"));
        })
        .unwrap()
        .entry;
    s.add(v, |e| {
        e.set_kind(Kind::Wifi);
        e.set_text(field::TITLE, "Café über WLAN");
        e.set_text(field::NETWORK, "café-guest");
        e.set(field::PASSWORD, secret("pa$$wörd ☕"));
        e.set(field::WIFI_SECURITY, secret("WPA"));
    })
    .unwrap();
    s.add(v, |e| {
        e.set_kind(Kind::Card);
        e.set_text(field::TITLE, "Test card");
        e.set(field::CARD_NUMBER, secret("4111111111111111"));
        e.set(field::CARD_EXPIRY, secret("2031-05"));
        e.set(field::CARD_CODE, secret("123"));
    })
    .unwrap();
    s.add(v, |e| {
        e.set_kind(Kind::Note);
        e.set_text(field::TITLE, "Long note");
        e.set(
            field::TEXT,
            secret(&"A line of an invented note.\n".repeat(200)),
        );
    })
    .unwrap();
    s.edit(mail, |e| {
        e.set(field::PASSWORD, secret("Copper-Harbor-Willow-41"))
    })
    .unwrap();
    s.edit(mail, |e| e.set_text(field::CATEGORY, "Home"))
        .unwrap();
    let code = s.add_recovery_code(None).unwrap();
    for (title, forever) in [("In recently deleted", false), ("Gone forever", true)] {
        let id = s
            .add(v, |e| {
                e.set_kind(Kind::Login);
                e.set_text(field::TITLE, title);
            })
            .unwrap()
            .entry;
        s.delete(id).unwrap();
        if forever {
            s.purge(id).unwrap();
        }
    }
    let mut entries = Vec::new();
    for l in s.list().into_iter().chain(s.deleted()) {
        let e = s.entry(l.id).unwrap();
        let mut fields = serde_json::Map::new();
        for (f, r) in e.summary.fields.iter().chain(&e.secrets.fields) {
            if *f != field::CHANGED && *f != field::DELETED && *f != field::PASSWORD_CHANGED {
                fields.insert(f.to_string(), field_json(&r[0].value));
            }
        }
        let earlier: Vec<Json> = e
            .secrets
            .earlier(field::PASSWORD)
            .map(|s| field_json(&s.value))
            .collect();
        entries.push(
            json!({ "id": l.id.to_string(), "deleted": e.summary.is_deleted(),
                             "fields": fields, "earlier_passwords": earlier }),
        );
    }
    let expected =
        json!({ "passphrase": pass, "recovery_code": code.as_str(), "entries": entries });
    (s.saved_copy().unwrap(), expected)
}

fn main() {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../format/vectors");
    let write = |name: &str, v: &Json| {
        let text = serde_json::to_string_pretty(v).unwrap() + "\n";
        std::fs::write(dir.join(name), text).unwrap();
    };
    write("crypto.json", &crypto());
    write("merge.json", &merges());
    let (file, expected) = saved_copy();
    std::fs::write(dir.join("sample.vaultcopy"), file).unwrap();
    write("sample.json", &expected);
}
