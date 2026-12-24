//! What the /get page can't do in JavaScript: make the one-time key, name the
//! send and open what arrives. `web/page.js` calls these. It writes what it has
//! to say into `input` and reads the answer from `output`.
//!
//! A page has one thread and does one send, so there is one state.

use std::cell::RefCell;
use std::collections::BTreeMap;
use vault_model::cbor::Fields;
use vault_model::{Blob, Value};
use vault_send::{Code, Page, Shown};
use zeroize::Zeroizing;

#[derive(Default)]
struct State {
    input: Zeroizing<Vec<u8>>,
    output: Zeroizing<Vec<u8>>,
    page: Option<Page>,
    code: Option<Code>,
    secret: Option<Value>,
    shown: Option<Shown>,
}

thread_local! {
    static STATE: RefCell<State> = RefCell::default();
}

fn with<T>(f: impl FnOnce(&mut State) -> T) -> T {
    STATE.with_borrow_mut(f)
}

#[cfg(target_family = "wasm")]
mod random {
    #[link(wasm_import_module = "page")]
    unsafe extern "C" {
        /// `crypto.getRandomValues`. Returns 1 if it worked.
        fn random(at: *mut u8, len: usize) -> i32;
    }

    /// Where `getrandom` asks when its back end is `custom` (see build.sh).
    #[unsafe(no_mangle)]
    unsafe extern "Rust" fn __getrandom_v03_custom(
        dest: *mut u8,
        len: usize,
    ) -> Result<(), getrandom::Error> {
        // SAFETY: getrandom gives a buffer of `len` bytes that we may fill.
        match unsafe { random(dest, len) } {
            1 => Ok(()),
            _ => Err(getrandom::Error::UNSUPPORTED),
        }
    }
}

/// Room for `len` bytes of input.
#[unsafe(no_mangle)]
pub extern "C" fn input(len: usize) -> *mut u8 {
    with(|s| {
        s.input = Zeroizing::new(vec![0; len.min(64 * 1024)]);
        s.input.as_mut_ptr()
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn output() -> *const u8 {
    with(|s| s.output.as_ptr())
}

#[unsafe(no_mangle)]
pub extern "C" fn output_len() -> usize {
    with(|s| s.output.len())
}

fn body(value: Value) -> Zeroizing<Vec<u8>> {
    Zeroizing::new(Value::Map(BTreeMap::from([(1, value)])).encode())
}

/// Make the key. The output is the body for `POST /v1/sends`.
#[unsafe(no_mangle)]
pub extern "C" fn begin() -> i32 {
    with(|s| {
        *s = State::default();
        let Ok(page) = Page::new() else { return 0 };
        s.output = body(Value::bytes(page.key()));
        s.page = Some(page);
        1
    })
}

/// The input is the server's address, `address_len` bytes, then its reply. The
/// output is lines: the ID, the code, its words, and the QR code's rows.
#[unsafe(no_mangle)]
pub extern "C" fn named(address_len: usize) -> i32 {
    with(|s| {
        let mut read = || {
            let (address, reply) = s.input.split_at_checked(address_len)?;
            let mut m = Fields::decode(&Blob::from(reply.to_vec())).ok()?;
            let address = std::str::from_utf8(address).ok()?;
            let code = s.page.as_ref()?.code(address, m.array(1).ok()?);
            // The page the phone would open. The project has no domain yet.
            let link = format!("{address}/get#{}", code.text());
            let qr = qrcodegen::QrCode::encode_text(&link, qrcodegen::QrCodeEcc::Medium).ok()?;
            let id: String = code.id.iter().map(|b| format!("{b:02x}")).collect();
            let mut out = format!("{id}\n{}\n{}", code.text(), code.words());
            for y in 0..qr.size() {
                out.push('\n');
                out.extend((0..qr.size()).map(|x| if qr.get_module(x, y) { '1' } else { '0' }));
            }
            s.secret = Some(m.take(2).ok()?);
            s.code = Some(code);
            s.output = Zeroizing::new(out.into_bytes());
            Some(())
        };
        i32::from(read().is_some())
    })
}

/// The output is the body for `POST /v1/sends/{ID}`.
#[unsafe(no_mangle)]
pub extern "C" fn asking() -> i32 {
    with(|s| {
        let Some(secret) = s.secret.clone() else {
            return 0;
        };
        s.output = body(secret);
        1
    })
}

/// The input is the reply to that. 0 if nothing has come, 1 if it was opened,
/// and 2 if what came is no good.
#[unsafe(no_mangle)]
pub extern "C" fn arrived() -> i32 {
    with(|s| {
        let Ok(mut m) = Fields::decode(&Blob::from(s.input.to_vec())) else {
            return 2;
        };
        let Ok(sealed) = m.bytes(1) else { return 0 };
        s.secret = None;
        // The key works once, whatever comes of it.
        let (Some(page), Some(code)) = (s.page.take(), &s.code) else {
            return 2;
        };
        s.shown = page.open(code, &sealed).ok();
        if s.shown.is_some() { 1 } else { 2 }
    })
}

/// The output is the username, or with 1 the password.
#[unsafe(no_mangle)]
pub extern "C" fn show(password: i32) {
    with(|s| {
        let text = s.shown.as_ref().map_or("", |w| match password {
            1 => w.password(),
            _ => w.username(),
        });
        s.output = Zeroizing::new(text.as_bytes().to_vec());
    });
}

/// Wipe everything.
#[unsafe(no_mangle)]
pub extern "C" fn forget() {
    with(|s| *s = State::default());
}
