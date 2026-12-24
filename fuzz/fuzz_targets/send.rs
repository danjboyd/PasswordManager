//! Send to computer: codes that people scan, and what reaches the page, even
//! from a sender who breaks the format.
#![no_main]
use libfuzzer_sys::fuzz_target;
use vault_crypto::keys::seal_to;
use vault_send::{Code, Page};

fuzz_target!(|b: &[u8]| {
    let Some((kind, b)) = b.split_first() else {
        return;
    };
    if kind % 8 != 0 {
        // What's read can be written, and reads back as the same.
        if let Ok(text) = core::str::from_utf8(b)
            && let Ok(code) = Code::read(text)
        {
            assert!(code.words().contains(' '));
            assert_eq!(Code::read(&code.text()).unwrap(), code);
        }
        return;
    }
    // There's no sealing nothing, or without end.
    if b.is_empty() || b.len() > 8192 {
        return;
    }
    let page = Page::new().unwrap();
    let code = page.code("https://x.example", [7; 16]);
    let context = [&b"vault/send/v1"[..], &code.id, &code.hash].concat();
    let sealed = seal_to(page.key(), &context, b).unwrap();
    if let Ok(shown) = page.open(&code, &sealed) {
        let len = shown.username().len() + shown.password().len();
        assert_eq!(
            b[2..2 + shown.username().len()],
            *shown.username().as_bytes()
        );
        assert!(len + 2 < b.len() && b[len + 2] == 0x80);
    }
});
