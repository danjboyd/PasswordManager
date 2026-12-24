//! What the server's checks are given: anything a stranger can send.
#![no_main]
use libfuzzer_sys::fuzz_target;

fuzz_target!(|b: &[u8]| {
    if let Some((kind, b)) = b.split_first() {
        drop(vault_server_check::run(i32::from(kind % 8), b));
    }
});
