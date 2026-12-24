//! Runs the real `web/page.wasm` in an interpreter, with this test in the
//! place of page.js, the server and the phone. Run build.sh first.
#![allow(clippy::unwrap_used)]

use std::collections::BTreeMap;
use vault_model::cbor::Fields;
use vault_model::{Blob, Value};
use vault_send::Code;
use wasmi::{Caller, Engine, Extern, Instance, Linker, Module, Store, WasmParams, WasmResults};

struct Wasm {
    store: Store<u8>,
    instance: Instance,
}

impl Wasm {
    fn new() -> Self {
        let bytes = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/web/page.wasm")).unwrap();
        let engine = Engine::default();
        let module = Module::new(&engine, &bytes[..]).unwrap();
        // It can ask for random numbers and nothing else.
        assert_eq!(module.imports().count(), 1);
        let mut linker = Linker::new(&engine);
        let random = |mut c: Caller<'_, u8>, at: u32, len: u32| -> i32 {
            let Some(Extern::Memory(m)) = c.get_export("memory") else {
                return 0;
            };
            let mut b = vec![0; len as usize];
            vault_crypto::rng::fill(&mut b);
            i32::from(m.write(&mut c, at as usize, &b).is_ok())
        };
        linker.func_wrap("page", "random", random).unwrap();
        let mut store = Store::new(&engine, 0);
        let instance = linker.instantiate_and_start(&mut store, &module).unwrap();
        Self { store, instance }
    }
    fn call<P: WasmParams, R: WasmResults>(&mut self, name: &str, with: P) -> R {
        let f = self.instance.get_typed_func::<P, R>(&self.store, name);
        f.unwrap().call(&mut self.store, with).unwrap()
    }
    fn give(&mut self, bytes: &[u8]) {
        let at: u32 = self.call("input", bytes.len() as u32);
        let memory = self.instance.get_memory(&self.store, "memory").unwrap();
        memory.write(&mut self.store, at as usize, bytes).unwrap();
    }
    fn take(&mut self) -> Vec<u8> {
        let (at, len): (u32, u32) = (self.call("output", ()), self.call("output_len", ()));
        let memory = self.instance.get_memory(&self.store, "memory").unwrap();
        memory.data(&self.store)[at as usize..(at + len) as usize].to_vec()
    }
    fn holds(&self, what: &[u8]) -> bool {
        let memory = self.instance.get_memory(&self.store, "memory").unwrap();
        memory
            .data(&self.store)
            .windows(what.len())
            .any(|w| w == what)
    }
}

fn map(of: &[(u64, &[u8])]) -> Vec<u8> {
    let m: BTreeMap<u64, Value> = of.iter().map(|(k, v)| (*k, Value::bytes(v))).collect();
    Value::Map(m).encode()
}

fn read(b: Vec<u8>) -> Fields {
    Fields::decode(&Blob::from(b)).unwrap()
}

const AT: &str = "https://passwords.example";

/// Get as far as showing the code.
fn ready(w: &mut Wasm) -> (Vec<u8>, Code) {
    assert_eq!(w.call::<_, i32>("begin", ()), 1);
    let key = read(w.take()).bytes(1).unwrap();
    let mut said = AT.as_bytes().to_vec();
    said.extend(map(&[(1, &[7; 16]), (2, &[9; 32])]));
    w.give(&said);
    assert_eq!(w.call::<_, i32>("named", AT.len() as u32), 1);
    let text = String::from_utf8(w.take()).unwrap();
    let lines: Vec<&str> = text.lines().collect();
    assert_eq!(lines[0], "07".repeat(16));
    let code = Code::read(lines[1]).unwrap();
    assert_eq!(
        (code.address.as_str(), code.words().as_str()),
        (AT, lines[2])
    );
    let rows = &lines[3..];
    assert!(rows.len() > 40 && rows.iter().all(|r| r.len() == rows.len()));
    assert!(rows[0].starts_with("11111110"));
    (key, code)
}

#[test]
fn a_password_sealed_by_an_app_is_shown_and_then_wiped() {
    let mut w = Wasm::new();
    let (key, code) = ready(&mut w);
    assert_eq!(w.call::<_, i32>("asking", ()), 1);
    assert_eq!(read(w.take()).bytes(1).unwrap(), [9; 32]);
    w.give(&map(&[]));
    assert_eq!(w.call::<_, i32>("arrived", ()), 0);

    let password = "Invented-Pässword-47";
    let sealed = code.seal(&key, b"ada", password.as_bytes()).unwrap();
    w.give(&map(&[(1, &sealed)]));
    assert_eq!(w.call::<_, i32>("arrived", ()), 1);
    w.call::<_, ()>("show", 0);
    assert_eq!(w.take(), b"ada");
    w.call::<_, ()>("show", 1);
    assert_eq!(w.take(), password.as_bytes());
    assert!(w.holds(password.as_bytes()));
    w.call::<_, ()>("forget", ());
    assert!(!w.holds(password.as_bytes()));

    // Another key each time.
    let (again, _) = ready(&mut w);
    assert_ne!(again, key);
}

#[test]
fn what_was_changed_is_refused_and_ends_it() {
    let mut w = Wasm::new();
    let (key, code) = ready(&mut w);
    let good = code.seal(&key, b"", b"x").unwrap();
    let mut bad = good.clone();
    bad[60] ^= 1;
    w.give(&map(&[(1, &bad)]));
    assert_eq!(w.call::<_, i32>("arrived", ()), 2);
    w.give(&map(&[(1, &good)]));
    assert_eq!(w.call::<_, i32>("arrived", ()), 2);
    w.give(b"nonsense");
    assert_eq!(w.call::<_, i32>("arrived", ()), 2);
    assert_eq!(w.call::<_, i32>("named", 9999), 0);
}
