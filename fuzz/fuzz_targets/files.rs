//! What people type, paste or bring in.
#![no_main]
use libfuzzer_sys::fuzz_target;
use vault_model::VaultId;

fuzz_target!(init: {
    // A panic that our code catches is fine. One that it doesn't still ends
    // the run, after this.
    std::panic::set_hook(Box::new(|i| eprintln!("{i}")));
}, |b: &[u8]| {
    let Some((kind, b)) = b.split_first() else {
        return;
    };
    match kind % 5 {
        0 => drop(vault_convert::csv::read(b, VaultId([7; 16]))),
        1 => drop(vault_store::copy::Copy::decode(b)),
        2 => {
            if let Ok(s) = std::str::from_utf8(b) {
                drop(vault_sync::Invitation::read(s));
                drop(vault_store::session::read_recovery_code(s));
            }
        }
        3 => {
            if let Ok(s) = std::str::from_utf8(b) {
                drop(vault_store::onetime::code(s, 1_800_000_000));
            }
        }
        _ => drop(vault_convert::keepass::read(b, "x", None, VaultId([7; 16]))),
    }
});
