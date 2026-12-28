//! One-time codes from other authenticators, and pictures of QR codes.
#![no_main]
use libfuzzer_sys::fuzz_target;
use vault_convert::codes;
use vault_store::onetime::Recipe;

fuzz_target!(init: {
    std::panic::set_hook(Box::new(|i| eprintln!("{i}")));
}, |b: &[u8]| {
    let Some((kind, b)) = b.split_first() else {
        return;
    };
    if kind % 3 == 0 {
        let Some((width, grey)) = b.split_first() else {
            return;
        };
        drop(codes::squares(grey, usize::from(*width)));
        if let Some((grey, width)) = codes::bitmap(b) {
            assert_eq!(grey.len() % width, 0);
        }
    } else if let Ok(s) = std::str::from_utf8(b) {
        if kind % 3 == 1 {
            drop(codes::read(s));
        }
        // What we write for a code, we read as the same code.
        if let Some(r) = Recipe::read(s) {
            assert!(Recipe::read(&r.address()).is_some_and(|a| {
                a.secret == r.secret && a.moves == r.moves && a.digits == r.digits
            }));
        }
    }
});
