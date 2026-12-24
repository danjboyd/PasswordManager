//! A server that answers anything. The vault must stay whole, whatever it says.
//!
//! Signing in gets a proper answer unless the input says otherwise, so that the
//! rest is reached. The input is a list of answers: status, length, body.
#![no_main]
use libfuzzer_sys::fuzz_target;
use std::collections::BTreeMap;
use std::sync::Mutex;
use vault_model::Value;
use vault_crypto::passphrase::Cost;
use vault_store::session::{Locked, Session};
use vault_store::session::sync::{Reply, Wire};
use vault_store::{Error, Result};

struct Hostile<'a> {
    rest: &'a [u8],
    asked: u32,
}

impl Wire for Hostile<'_> {
    fn send(
        &mut self,
        _: &str,
        path: &str,
        _: Option<&[u8; 32]>,
        _: Option<&Value>,
    ) -> Result<Reply> {
        self.asked += 1;
        assert!(self.asked < 5000, "it never stops asking");
        let Some((&first, rest)) = self.rest.split_first() else {
            return Err(Error::Offline(String::new()));
        };
        let usual = match path {
            "/v1/server" => Some((2, vec![9; 16])),
            "/v1/session/challenge" | "/v1/session" => Some((1, vec![9; 32])),
            _ => None,
        };
        if let (Some((key, b)), true) = (usual, first != 255) {
            let m = Value::Map(BTreeMap::from([(key, Value::bytes(&b))]));
            return Ok(Reply { status: 200, body: m.encode() });
        }
        let Some((&[a, b], rest)) = rest.split_first_chunk::<2>() else {
            return Err(Error::Offline(String::new()));
        };
        let (body, rest) = rest.split_at(usize::from(u16::from_le_bytes([a, b])).min(rest.len()));
        self.rest = rest;
        let status = [200, 200, 200, 200, 400, 401, 404, 500][usize::from(first % 8)];
        Ok(Reply { status, body: body.to_vec() })
    }
}

/// Unlocking takes far longer than an input, so one vault serves many.
struct Kept {
    dir: tempfile::TempDir,
    session: Option<Session>,
    used: u32,
}

static KEPT: Mutex<Option<Kept>> = Mutex::new(None);

fuzz_target!(|b: &[u8]| {
    let mut kept = KEPT.lock().unwrap();
    let k = kept.get_or_insert_with(|| {
        let dir = tempfile::tempdir_in("/dev/shm").unwrap();
        let path = dir.path().join("v");
        let mut s = Session::create(&path, b"pass", "Test", Cost::MINIMUM).unwrap();
        let mut w = Hostile { rest: &[0, 1, 0, 0xa0, 0, 1, 0, 0xa0], asked: 0 };
        s.join(&mut w, "https://test", &[], "0000-0000-0000-0000-0000").unwrap();
        Kept { dir, session: Some(s), used: 0 }
    });
    let s = k.session.as_mut().unwrap();
    let mut w = Hostile { rest: b, asked: 0 };
    drop(s.sync(&mut w));
    drop(s.sync_restored(&mut w));
    drop(s.asking(&mut w, "0000-0000-0000-0000-0000"));
    assert!(s.check().unwrap().problems.is_empty());
    k.used += 1;
    if k.used % 5000 == 0 {
        k.session = None;
        let l = Locked::open(&k.dir.path().join("v")).unwrap();
        let s = l.unlock(b"pass").map_err(|(_, e)| e).unwrap();
        k.session = Some(s);
    }
});
