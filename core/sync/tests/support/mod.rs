//! A TLS proxy with a certificate of its own, in front of any local port.
#![allow(dead_code)]
use rustls::pki_types::PrivateKeyDer;
use rustls::{ServerConfig, ServerConnection, StreamOwned};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};

pub mod provider;
pub mod real;

pub struct Proxy {
    pub address: String,
    pub pin: Vec<u8>,
    /// Who it says is asking, if it says so.
    pub from: Arc<Mutex<Option<String>>>,
}

/// A new certificate for this computer.
pub fn tls() -> (Arc<ServerConfig>, Vec<u8>) {
    let made = rcgen::generate_simple_self_signed(vec!["localhost".into()]).unwrap();
    let cert = made.cert.der().clone();
    let der = cert.to_vec();
    let key = PrivateKeyDer::try_from(made.signing_key.serialize_der()).unwrap();
    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let config = ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .unwrap();
    (Arc::new(config), der)
}

/// Read one HTTP message whose length is given, or `None` at the end.
fn message(from: &mut impl Read) -> Option<Vec<u8>> {
    let mut all = Vec::new();
    let mut byte = [0];
    while !all.ends_with(b"\r\n\r\n") {
        if from.read(&mut byte).ok()? == 0 {
            return None;
        }
        all.push(byte[0]);
    }
    let head = String::from_utf8_lossy(&all).to_lowercase();
    let length = head
        .lines()
        .find_map(|l| l.strip_prefix("content-length:"))
        .map_or(0, |n| n.trim().parse().unwrap());
    let mut body = vec![0; length];
    from.read_exact(&mut body).ok()?;
    all.extend(body);
    Some(all)
}

impl Proxy {
    pub fn to(port: u16) -> Self {
        let (config, cert) = tls();
        let pin = aws_lc_rs::digest::digest(&aws_lc_rs::digest::SHA256, &cert);
        let pin = pin.as_ref().to_vec();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = format!(
            "https://localhost:{}",
            listener.local_addr().unwrap().port()
        );
        let from = Arc::new(Mutex::new(Some("192.0.2.1".to_owned())));
        let says = from.clone();
        std::thread::spawn(move || {
            for client in listener.incoming() {
                let (client, config) = (client.unwrap(), config.clone());
                let says = says.clone();
                std::thread::spawn(move || {
                    let conn = ServerConnection::new(config).unwrap();
                    let mut client = StreamOwned::new(conn, client);
                    let mut server = TcpStream::connect(("127.0.0.1", port)).unwrap();
                    while let Some(mut m) = message(&mut client) {
                        if let Some(who) = &*says.lock().unwrap() {
                            let at = m.windows(2).position(|w| w == b"\r\n").unwrap() + 2;
                            let line = format!("X-Forwarded-For: {who}\r\n");
                            m.splice(at..at, line.into_bytes());
                        }
                        server.write_all(&m).unwrap();
                        let Some(m) = message(&mut server) else {
                            return;
                        };
                        let stays = m.windows(17).any(|w| w == b"text/event-stream");
                        if client.write_all(&m).and_then(|()| client.flush()).is_err() {
                            return;
                        }
                        let mut some = [0; 4096];
                        if !stays {
                            continue;
                        }
                        loop {
                            let n = server.read(&mut some).unwrap_or(0);
                            if n == 0
                                || client.write_all(&some[..n]).is_err()
                                || client.flush().is_err()
                            {
                                return;
                            }
                        }
                    }
                });
            }
        });
        Self { address, pin, from }
    }
}
