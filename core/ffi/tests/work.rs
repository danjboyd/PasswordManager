//! Signing in to a work account through the C interface, with the real server
//! and a stand-in for a company's sign-in. All data is invented.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic,
    clippy::undocumented_unsafe_blocks
)]
#[path = "../../sync/tests/support/mod.rs"]
mod support;
use core::ffi::{CStr, c_char, c_void};
use core::ptr::{null, null_mut};
use std::ffi::CString;
use support::provider::{CLIENT, Provider};
use support::real::{PASS, Server, browser};
use vault_ffi as _;

#[repr(C)]
#[derive(Clone, Copy)]
struct Bytes {
    data: *const u8,
    length: usize,
}

// As in `vault.h`, with every pointer to an object untyped.
unsafe extern "C" {
    fn vault_create(p: *const c_char, pass: Bytes, d: *const c_char, out: *mut *mut c_void) -> i32;
    fn vault_session_free(s: *mut c_void);
    fn vault_server_new(s: *const c_void, place: *const c_void, out: *mut *mut c_void) -> i32;
    fn vault_server_free(s: *mut c_void);
    fn vault_server_sync(s: *const c_void, restored: bool, out: *mut c_void) -> i32;
    fn vault_server_reason(s: *const c_void, out: *mut *mut c_void) -> i32;
    fn vault_text_bytes(t: *const c_void) -> Bytes;
    fn vault_text_free(t: *mut c_void);
    fn vault_sign_in_start(
        s: *const c_void,
        at: *const c_char,
        pin: *const c_char,
        out: *mut *mut c_void,
    ) -> i32;
    fn vault_sign_in_url(f: *const c_void) -> Bytes;
    fn vault_sign_in_finish(s: *const c_void, f: *const c_void) -> i32;
    fn vault_sign_in_stop(f: *const c_void);
    fn vault_sign_in_free(f: *mut c_void);
}

const REFUSED: i32 = 17;

fn text(b: Bytes) -> String {
    let b = unsafe { core::slice::from_raw_parts(b.data, b.length) };
    String::from_utf8(b.to_vec()).unwrap()
}

fn reason(server: *const c_void) -> String {
    let mut t = null_mut();
    unsafe {
        assert_eq!(vault_server_reason(server, &raw mut t), 0);
        let s = text(vault_text_bytes(t));
        vault_text_free(t);
        s
    }
}

/// Sign in with a browser, or stop waiting without one.
fn sign_in(server: *const c_void, to: Option<(&CStr, &CStr)>, with_browser: bool) -> i32 {
    let (at, pin) = to.map_or((null(), null()), |(a, p)| (a.as_ptr(), p.as_ptr()));
    let mut flow = null_mut();
    unsafe {
        assert_eq!(vault_sign_in_start(server, at, pin, &raw mut flow), 0);
        let url = text(vault_sign_in_url(flow));
        let there = flow as usize;
        let other = std::thread::spawn(move || {
            if with_browser {
                let dir = tempfile::tempdir().unwrap();
                browser(&url, &dir.path().join("jar"), true);
            } else {
                vault_sign_in_stop(there as *const c_void);
            }
        });
        let r = vault_sign_in_finish(server, flow);
        other.join().unwrap();
        // It works once.
        assert_eq!(vault_sign_in_finish(server, flow), 11);
        vault_sign_in_free(flow);
        r
    }
}

#[test]
fn a_work_account_connects_a_vault_and_keeps_it_connected() {
    let provider = Provider::start();
    let dir = tempfile::tempdir().unwrap();
    let cert = dir.path().join("ca.pem");
    std::fs::write(&cert, &provider.pem).unwrap();
    let Some(s) = Server::trusting(Some(&cert)) else {
        return;
    };
    s.must(&["sign-in", &provider.issuer, CLIENT, "company.example"]);
    let at = CString::new(s.proxy.address.clone()).unwrap();
    let pin: String = s.proxy.pin.iter().map(|b| format!("{b:02X}")).collect();
    let pin = CString::new(pin).unwrap();
    let path = CString::new(dir.path().join("v").to_str().unwrap()).unwrap();
    let pass = Bytes {
        data: PASS.as_ptr(),
        length: PASS.len(),
    };
    let (mut session, mut server) = (null_mut(), null_mut());
    let mut done = [0u64; 3];
    let mut sync = |server| unsafe { vault_server_sync(server, false, done.as_mut_ptr().cast()) };
    unsafe {
        assert_eq!(
            vault_create(path.as_ptr(), pass, c"A".as_ptr(), &raw mut session),
            0
        );
        assert_eq!(
            vault_server_new(session, std::ptr::null(), &raw mut server),
            0
        );
        let mut none = null_mut();
        // Without a server there's nothing to sign in to again.
        assert_eq!(
            vault_sign_in_start(server, null(), null(), &raw mut none),
            20
        );
        assert!(none.is_null());
    }
    let to = Some((at.as_c_str(), pin.as_c_str()));
    assert_eq!(sign_in(server, to, false), REFUSED);
    assert_eq!(reason(server), "sign-in-stopped");
    assert_eq!(sync(server), 20);
    assert_eq!(sign_in(server, to, true), 0);
    assert_eq!(sync(server), 0);

    // A month later it says so, and signing in again is enough. Another
    // account isn't.
    s.sql("UPDATE users SET signed_in = now() - interval '31 days'; DELETE FROM sessions");
    assert_eq!(sync(server), REFUSED);
    assert_eq!(reason(server), "sign-in");
    provider.now(|p| p.person = "person-2".into());
    assert_eq!(sign_in(server, None, true), REFUSED);
    assert_eq!(reason(server), "linked");
    provider.now(|p| p.person = "person-1".into());
    assert_eq!(sign_in(server, None, true), 0);
    assert_eq!(sync(server), 0);
    unsafe {
        vault_server_free(server);
        vault_session_free(session);
    }
}
