//! The commands that use a server.

use crate::{Args, Failure, Outcome, ask, computer_name, new_passphrase, vault_file};
use std::time::{Duration, Instant};
use vault_crypto::passphrase::Cost;
use vault_store::pairing::Pairing;
use vault_store::session::sync::Wire;
use vault_store::{Error, Session};
use vault_sync::{Https, Invitation};

/// How long a code can wait to be typed.
const WAIT: Duration = Duration::from_secs(600);

/// A connection to this vault's server, if it has one.
pub fn line(s: &Session) -> Result<Option<Https>, Failure> {
    let Some(l) = s.link()? else {
        return Ok(None);
    };
    Ok(Some(Https::new(&l.address, &l.pin)?))
}

pub fn wire(line: &mut Option<Https>) -> Option<&mut dyn Wire> {
    line.as_mut().map(|l| l as &mut dyn Wire)
}

fn need(s: &Session) -> Result<Https, Failure> {
    line(s)?.ok_or_else(|| "this vault has no server yet. Connect it with: vault join".into())
}

/// Read something that isn't a password but shouldn't be in an argument.
fn asked(prompt: &str) -> Result<zeroize::Zeroizing<String>, Failure> {
    let b = ask::secret(prompt)?;
    Ok(zeroize::Zeroizing::new(
        core::str::from_utf8(b.as_slice())?.trim().to_owned(),
    ))
}

pub fn join(s: &mut Session) -> Outcome {
    if let Some(l) = s.link()? {
        return Err(format!("this vault already uses {}", l.address).into());
    }
    let i = Invitation::read(&asked("Invitation")?)?;
    let mut w = Https::new(&i.address, &i.pin)?;
    s.join(&mut w, &i.address, &i.pin, &i.code)
        .map_err(|e| match e {
            Error::Refused(c) if c == "code" => {
                "that invitation has been used or has expired. Ask for a new one".into()
            }
            e => Failure::from(e),
        })?;
    println!("Connected to {}.", i.address);
    sync(s, false)
}

pub fn sync(s: &mut Session, restored: bool) -> Outcome {
    let mut w = need(s)?;
    let done = if restored {
        s.sync_restored(&mut w)
    } else {
        s.sync(&mut w)
    };
    match done {
        Ok(d) => {
            println!("Sent {} and fetched {}.", d.sent, d.fetched);
            Ok(())
        }
        Err(Error::Restored(n)) => Err(format!(
            "the server has {n} fewer changes than before. If its administrator put \
             back a backup, send them again with: vault sync --server-was-restored\n\
             If nobody did that, don't: something is wrong with the server."
        )
        .into()),
        Err(e) => Err(e.into()),
    }
}

pub fn pair(a: &Args, words: &[String]) -> Outcome {
    let path = vault_file(a)?;
    if path.exists() {
        return Err(format!("there is already a vault at {}", path.display()).into());
    }
    let at = words
        .first()
        .ok_or("which server? Give its address, as shown by the other computer")?;
    let (mut w, pin) = Https::meet(&vault_sync::address(at)?)?;
    if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
        std::fs::create_dir_all(dir)?;
    }
    let passphrase = new_passphrase()?;
    let cost = Cost::calibrate()?;
    let at = w.address().to_owned();
    let p = Pairing::start(&mut w, &at, &pin, &computer_name())?;
    println!("{}", p.code());
    eprintln!("On the computer that has the vault, run vault allow and type this code.");
    eprintln!("Waiting, for 10 minutes at most.");
    let end = Instant::now() + WAIT;
    let mut s = loop {
        match p.finish(&mut w, &path, passphrase.as_slice(), cost) {
            Ok(Some(s)) => break s,
            Ok(None) => {}
            Err(Error::Offline(_)) if Instant::now() < end => {}
            Err(e) => return Err(e.into()),
        }
        if Instant::now() >= end {
            return Err("nobody typed the code in time".into());
        }
        std::thread::sleep(Duration::from_secs(2));
    };
    s.sync(&mut w)?;
    println!("This computer has {} entries.", s.list().len());
    Ok(())
}

pub fn allow(s: &mut Session, yes: bool) -> Outcome {
    let mut w = need(s)?;
    let code = asked("Code on the new computer")?;
    let asking = s.asking(&mut w, &code).map_err(|e| match e {
        Error::Refused(c) if c == "not-found" => {
            "no computer is waiting with that code. Check it, or start again there".into()
        }
        e => Failure::from(e),
    })?;
    let question = format!("Let “{}” open everything in this vault?", asking.name);
    if !yes && !ask::yes(&question)? {
        return Err("not allowed in".into());
    }
    s.accept(&mut w, &asking)?;
    s.sync(&mut w)?;
    println!("“{}” is in.", asking.name);
    Ok(())
}

pub fn devices(s: &Session) -> Outcome {
    let own = s.device_id();
    for (d, name) in s.devices()? {
        let here = if Some(d.id) == own {
            "  (this computer)"
        } else {
            ""
        };
        println!("{name}{here}");
    }
    if let Some(l) = s.link()? {
        println!(
            "Server: {}. Waiting to be sent: {}.",
            l.address,
            s.unsent()?
        );
    }
    Ok(())
}

pub fn remove(s: &mut Session, words: &[String]) -> Outcome {
    let name = words.first().ok_or("which one? Give its name")?;
    let ids: Vec<_> = s
        .devices()?
        .iter()
        .filter(|(_, n)| n == name)
        .map(|(d, _)| d.id)
        .collect();
    let [id] = ids[..] else {
        return Err(format!("{} devices are called “{name}”", ids.len()).into());
    };
    if Some(id) == s.device_id() {
        return Err("this is that computer. Remove it from another one".into());
    }
    let mut line = line(s)?;
    s.remove_devices(&[id], wire(&mut line))?;
    println!("“{name}” is shut out of everything written from now on.");
    println!("It may still hold what it had, so change the passwords that matter.");
    Ok(())
}
