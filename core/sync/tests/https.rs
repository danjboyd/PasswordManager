//! Which servers are trusted.
#![allow(clippy::unwrap_used, clippy::indexing_slicing, clippy::panic)]
mod support;
use std::io::{Read, Write};
use std::net::TcpListener;
use support::Proxy;
use vault_store::Error;
use vault_store::session::sync::Wire;
use vault_sync::{Https, Invitation, address};

/// Answers every request with one fixed reply.
fn fixed(reply: &'static [u8]) -> u16 {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    std::thread::spawn(move || {
        for c in l.incoming() {
            let mut c = c.unwrap();
            std::thread::spawn(move || {
                let mut buf = [0; 4096];
                while c.read(&mut buf).is_ok_and(|n| n > 0) {
                    let _ = c.write_all(reply);
                }
            });
        }
    });
    port
}

const OK: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\n\xa0";

fn ask(w: &mut Https) -> Result<(u16, Vec<u8>), String> {
    match w.send("GET", "/v1/server", None, None) {
        Ok(r) => Ok((r.status, r.body)),
        Err(Error::Offline(why)) => Err(why),
        Err(e) => panic!("{e}"),
    }
}

#[test]
fn only_the_named_certificate_is_trusted() {
    let port = fixed(OK);
    let (one, two) = (Proxy::to(port), Proxy::to(port));
    let good = Ok((200, vec![0xa0]));
    let mut w = Https::new(&one.address, &one.pin).unwrap();
    assert_eq!(ask(&mut w), good);
    assert_eq!(ask(&mut w), good);
    // Another server's certificate, and no pin at all.
    for (pin, says) in [
        (&two.pin[..], "another certificate"),
        (&[], "one this vault trusts"),
    ] {
        let why = ask(&mut Https::new(&one.address, pin).unwrap()).unwrap_err();
        assert!(why.contains(says), "{why}");
    }
    assert!(Https::new(&one.address, &[1, 2]).is_err());
    // Meeting finds the fingerprint, for the other computer to confirm.
    let (mut met, pin) = Https::meet(&two.address).unwrap();
    assert_eq!(pin, two.pin);
    assert_eq!(ask(&mut met), good);
}

#[test]
fn a_redirect_isnt_followed_and_a_dead_server_is_offline() {
    let port =
        fixed(b"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/\r\nContent-Length: 0\r\n\r\n");
    let mut w = Https::new(&format!("http://127.0.0.1:{port}"), &[]).unwrap();
    assert_eq!(ask(&mut w).unwrap().0, 302);
    assert!(ask(&mut Https::new("http://127.0.0.1:1", &[]).unwrap()).is_err());
}

#[test]
fn addresses_and_invitations() {
    for (from, to) in [
        ("Passwords.Example", "https://passwords.example"),
        (" https://a.example:8443/ ", "https://a.example:8443"),
        ("http://localhost:7443", "http://localhost:7443"),
    ] {
        assert_eq!(address(from).unwrap(), to);
    }
    for bad in [
        "",
        "http://a.example",
        "ftp://a",
        "https://a/b",
        "https://a@b",
        "https://a?x",
        "https://a#b",
    ] {
        assert!(address(bad).is_err(), "{bad}");
    }
    let i = Invitation::read("https://a.example#ABCD-EFGH").unwrap();
    assert_eq!((&i.code[..], i.pin.len()), ("ABCD-EFGH", 0));
    let text = format!("a.example#ABCD.{}", "0f".repeat(32));
    assert_eq!(Invitation::read(&text).unwrap().pin, [15; 32]);
    for bad in ["a.example", "a.example#A.0f", "a.example#A.é"] {
        assert!(Invitation::read(bad).is_err(), "{bad}");
    }
}
