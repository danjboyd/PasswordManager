//! The PIN against a software TPM (`swtpm`), including its lockout and a
//! restart. Run with `--features tpm`; without `swtpm` it says so and stops.
#![cfg(all(target_os = "linux", feature = "tpm"))]
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use std::net::TcpListener;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use vault_crypto::passphrase::Cost;
use vault_pin::Tpm;
use vault_store::session::pin::{ChipError, TRIES};
use vault_store::{Error, Locked, Session};

struct Soft {
    run: Child,
    port: u16,
    boots: u8,
}

impl Soft {
    fn start(state: &Path) -> Option<Self> {
        // Two free ports beside each other: commands and control.
        let port = (0..200).find_map(|_| {
            let a = TcpListener::bind("127.0.0.1:0")
                .ok()?
                .local_addr()
                .ok()?
                .port();
            TcpListener::bind(("127.0.0.1", a.checked_add(1)?)).ok()?;
            Some(a)
        })?;
        let run = Self::run(state, port, "clear")?;
        Some(Self {
            run,
            port,
            boots: 1,
        })
    }

    fn run(state: &Path, port: u16, how: &str) -> Option<Child> {
        let run = Command::new("swtpm")
            .args(["socket", "--tpm2", "--flags"])
            .arg(format!("not-need-init,startup-{how}"))
            .arg("--tpmstate")
            .arg(format!("dir={}", state.display()))
            .arg("--server")
            .arg(format!("type=tcp,port={port}"))
            .arg("--ctrl")
            .arg(format!("type=tcp,port={}", port + 1))
            .stdout(Stdio::null())
            .spawn()
            .ok()?;
        std::thread::sleep(std::time::Duration::from_millis(500));
        Some(run)
    }

    fn restart(&mut self, state: &Path) {
        self.run.kill().unwrap();
        self.run.wait().unwrap();
        self.run = Self::run(state, self.port, "clear").unwrap();
        self.boots += 1;
    }

    /// Get ready to sleep, as Linux has it do, and lose power. Then wake, or
    /// start afresh with someone else's system, which can claim any boot ID.
    fn sleep(&mut self, state: &Path, wakes: bool) {
        let at = format!("swtpm:host=127.0.0.1,port={}", self.port);
        let mut c = (0..50)
            .find_map(|_| {
                std::thread::sleep(std::time::Duration::from_millis(100));
                tss_esapi::Context::new(at.parse().unwrap()).ok()
            })
            .unwrap();
        c.shutdown(tss_esapi::constants::StartupType::State)
            .unwrap();
        drop(c);
        self.run.kill().unwrap();
        self.run.wait().unwrap();
        let how = if wakes { "state" } else { "clear" };
        self.run = Self::run(state, self.port, how).unwrap();
    }

    fn open(&self) -> Tpm {
        // It serves one program at a time, and notices late that one has left.
        for _ in 0..50 {
            let at = format!("swtpm:host=127.0.0.1,port={}", self.port);
            if let Some(t) = Tpm::open(&at, vec![self.boots]) {
                return t;
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        panic!("the software TPM doesn't answer");
    }
}

impl Drop for Soft {
    fn drop(&mut self) {
        let _ = self.run.kill();
        let _ = self.run.wait();
    }
}

fn soft(state: &Path) -> Option<Soft> {
    let s = Soft::start(state);
    if s.is_none() {
        eprintln!("SKIPPED: swtpm isn't installed");
    }
    s
}

const PASS: &[u8] = b"invented passphrase";
const PIN: &[u8] = b"275916";

fn wrong(file: &Path, pin: &[u8], chip: &mut Tpm) -> Error {
    match Locked::open(file).unwrap().unlock_with_pin(pin, chip) {
        Ok(_) => panic!("{pin:?} opened it"),
        Err((_, e)) => e,
    }
}

#[test]
fn a_pin_opens_the_vault_until_a_restart_or_too_many_wrong_ones() {
    let dir = tempfile::tempdir().unwrap();
    let Some(mut tpm) = soft(dir.path()) else {
        return;
    };
    let file = dir.path().join("Vault.db");
    let mut chip = tpm.open();
    let mut s = Session::create(&file, PASS, "Desk", Cost::MINIMUM).unwrap();
    assert!(!s.has_pin().unwrap());
    assert!(matches!(
        s.set_pin(b"12345", &mut chip),
        Err(Error::TooShort)
    ));
    s.set_pin(PIN, &mut chip).unwrap();
    assert!(s.has_pin().unwrap());
    drop(s);

    // The right one opens it, any number of times.
    for _ in 0..3 {
        let locked = Locked::open(&file).unwrap();
        assert!(locked.takes_pin(&chip).unwrap());
        drop(
            locked
                .unlock_with_pin(PIN, &mut chip)
                .map_err(|(_, e)| e)
                .unwrap(),
        );
    }
    // A wrong one doesn't, and the right one after it starts the count again.
    assert!(matches!(
        wrong(&file, b"275917", &mut chip),
        Error::WrongKey
    ));
    let locked = Locked::open(&file).unwrap();
    drop(
        locked
            .unlock_with_pin(PIN, &mut chip)
            .map_err(|(_, e)| e)
            .unwrap(),
    );

    // A restart makes the chip forget. The vault doesn't even ask.
    drop(chip);
    tpm.restart(dir.path());
    let mut chip = tpm.open();
    assert!(!Locked::open(&file).unwrap().takes_pin(&chip).unwrap());
    assert!(matches!(wrong(&file, PIN, &mut chip), Error::PinOver));
    // The passphrase opens it, and the same PIN works again.
    let mut s = Locked::open(&file)
        .unwrap()
        .unlock(PASS)
        .map_err(|(_, e)| e)
        .unwrap();
    s.renew_pin(&mut chip).unwrap();
    drop(s);
    let locked = Locked::open(&file).unwrap();
    let mut s = locked
        .unlock_with_pin(PIN, &mut chip)
        .map_err(|(_, e)| e)
        .unwrap();

    // Without a PIN there's nothing left to open.
    s.drop_pin().unwrap();
    s.renew_pin(&mut chip).unwrap();
    drop(s);
    assert!(!Locked::open(&file).unwrap().takes_pin(&chip).unwrap());
    assert!(matches!(wrong(&file, PIN, &mut chip), Error::PinOver));
}

/// Someone who copied the disk puts the old file back after every wrong try,
/// so the vault's own count never grows. The chip's does.
#[test]
fn the_chip_itself_stops_guessing() {
    let dir = tempfile::tempdir().unwrap();
    let Some(tpm) = soft(dir.path()) else {
        return;
    };
    let file = dir.path().join("Vault.db");
    let mut chip = tpm.open();
    let mut s = Session::create(&file, PASS, "Desk", Cost::MINIMUM).unwrap();
    s.set_pin(PIN, &mut chip).unwrap();
    drop(s);
    let before = std::fs::read(&file).unwrap();
    let mut tries = 0;
    let end = loop {
        tries += 1;
        assert!(tries < 40, "it never stops");
        match wrong(&file, format!("{tries:06}").as_bytes(), &mut chip) {
            Error::WrongKey => std::fs::write(&file, &before).unwrap(),
            e => break e,
        }
    };
    assert!(matches!(end, Error::PinOver), "{end}");
    // And now not even the right one, on the untouched file.
    std::fs::write(&file, &before).unwrap();
    assert!(matches!(wrong(&file, PIN, &mut chip), Error::PinOver));
    // The passphrase needs no chip.
    assert!(Locked::open(&file).unwrap().unlock(PASS).is_ok());
}

/// The vault's own limit, for a chip that is more patient. The chip here only
/// ever says that the PIN is wrong.
#[test]
fn five_wrong_ones_ask_for_the_passphrase() {
    struct Patient(Tpm);
    impl vault_store::session::pin::Chip for Patient {
        fn boot(&self) -> Vec<u8> {
            self.0.boot()
        }
        fn keep(&mut self, a: &[u8], s: &[u8]) -> Result<Vec<u8>, ChipError> {
            self.0.keep(a, s)
        }
        fn give(&mut self, _: &[u8], _: &[u8]) -> Result<vault_crypto::LockedBuf, ChipError> {
            Err(ChipError::Wrong)
        }
    }
    let dir = tempfile::tempdir().unwrap();
    let Some(tpm) = soft(dir.path()) else {
        return;
    };
    let file = dir.path().join("Vault.db");
    let mut chip = Patient(tpm.open());
    let mut s = Session::create(&file, PASS, "Desk", Cost::MINIMUM).unwrap();
    s.set_pin(PIN, &mut chip).unwrap();
    drop(s);
    for n in 1..=TRIES {
        let e = match Locked::open(&file).unwrap().unlock_with_pin(PIN, &mut chip) {
            Ok(_) => panic!("opened"),
            Err((_, e)) => e,
        };
        assert_eq!(matches!(e, Error::PinOver), n == TRIES, "try {n}: {e}");
    }
    assert!(!Locked::open(&file).unwrap().takes_pin(&chip).unwrap());
}

/// What's in the file is of no use to another computer's chip.
#[test]
fn another_chip_cannot_open_it() {
    let (a, b) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let (Some(one), Some(two)) = (soft(a.path()), soft(b.path())) else {
        return;
    };
    let file = a.path().join("Vault.db");
    let mut s = Session::create(&file, PASS, "Desk", Cost::MINIMUM).unwrap();
    s.set_pin(PIN, &mut one.open()).unwrap();
    drop(s);
    assert!(matches!(wrong(&file, PIN, &mut two.open()), Error::PinOver));
}

/// A laptop that sleeps keeps its PIN when it wakes. If a thief cuts the power
/// instead and starts another system, the chip has forgotten it.
#[test]
fn sleep_keeps_the_pin_and_a_power_cut_in_sleep_ends_it() {
    let dir = tempfile::tempdir().unwrap();
    let Some(mut tpm) = soft(dir.path()) else {
        return;
    };
    let file = dir.path().join("Vault.db");
    let mut chip = tpm.open();
    let mut s = Session::create(&file, PASS, "Desk", Cost::MINIMUM).unwrap();
    s.set_pin(PIN, &mut chip).unwrap();
    drop((s, chip));
    tpm.sleep(dir.path(), true);
    let mut chip = tpm.open();
    let s = Locked::open(&file).unwrap().unlock_with_pin(PIN, &mut chip);
    drop((s.map_err(|(_, e)| e).unwrap(), chip));
    tpm.sleep(dir.path(), false);
    let mut chip = tpm.open();
    assert!(Locked::open(&file).unwrap().takes_pin(&chip).unwrap());
    assert!(matches!(wrong(&file, PIN, &mut chip), Error::PinOver));
}

/// The recovery code makes this a new device, and the old PIN isn't its.
#[test]
fn recovery_leaves_no_pin() {
    let dir = tempfile::tempdir().unwrap();
    let Some(tpm) = soft(dir.path()) else {
        return;
    };
    let file = dir.path().join("Vault.db");
    let mut chip = tpm.open();
    let mut s = Session::create(&file, PASS, "Desk", Cost::MINIMUM).unwrap();
    s.set_pin(PIN, &mut chip).unwrap();
    let code = s.add_recovery_code(None).unwrap();
    drop(s);
    let code = vault_store::session::read_recovery_code(&code).unwrap();
    let locked = Locked::open(&file).unwrap();
    let s = locked.recover(code.as_slice(), b"new", "Desk", Cost::MINIMUM);
    assert!(!s.map_err(|(_, e)| e).unwrap().has_pin().unwrap());
    assert!(!Locked::open(&file).unwrap().has_slot().unwrap());
}
