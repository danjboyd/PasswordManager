//! The commands that use a server.

use crate::{Args, Failure, Outcome, ask, computer_name, new_passphrase, pick, plain, vault_file};
use std::time::{Duration, Instant};
use vault_crypto::passphrase::Cost;
use vault_model::{DeviceId, field};
use vault_store::pairing::Pairing;
use vault_store::session::sync::{Synced, Wire};
use vault_store::{Error, Session};
use vault_sync::signin::{SignIn, SignedIn};
use vault_sync::{Https, Invitation};
use vault_verify::DeviceType;

/// How long a code can wait to be typed.
const WAIT: Duration = Duration::from_secs(600);
/// How long the server remembers a sign-in in a browser.
const BROWSER: Duration = Duration::from_secs(300);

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

pub fn need(s: &Session) -> Result<Https, Failure> {
    line(s)?.ok_or_else(|| "this vault has no server yet. Connect it with: vault join".into())
}

/// Read something that isn't a password but shouldn't be in an argument.
pub fn asked(prompt: &str) -> Result<zeroize::Zeroizing<String>, Failure> {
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

/// Open a page in the person's browser. If that fails, they can do it.
fn browse(url: &str) {
    let mut c = if cfg!(target_os = "macos") {
        std::process::Command::new("open")
    } else if cfg!(windows) {
        let mut c = std::process::Command::new("rundll32");
        c.arg("url.dll,FileProtocolHandler");
        c
    } else {
        std::process::Command::new("xdg-open")
    };
    let quiet = std::process::Stdio::null;
    let _ = c
        .arg(url)
        .stdin(quiet())
        .stdout(quiet())
        .stderr(quiet())
        .spawn();
}

/// Use a work account: to connect this vault, or to go on using it.
pub fn sign_in(s: &mut Session, words: &[String]) -> Outcome {
    let had = s.link()?;
    let at = match (&had, words.first()) {
        (Some(l), None) => l.address.clone(),
        (None, Some(at)) => vault_sync::address(at)?,
        (Some(l), Some(_)) => {
            return Err(format!(
                "this vault already uses {}. Leave out the address",
                l.address
            )
            .into());
        }
        (None, None) => return Err("which server? Give its address".into()),
    };
    let pin = had.as_ref().map_or(&[][..], |l| &l.pin);
    let mut w = Https::new(&at, pin)?;
    let got = at_work(&at)?;
    if had.is_some() {
        s.signed_in_again(&mut w, &got.code, &got.secret)?;
        println!("Signed in.");
    } else {
        s.join_signed_in(&mut w, &at, pin, &got.code, &got.secret)?;
        println!("Connected to {at}.");
    }
    sync(s, false)
}

/// Sign in to a work account in a browser.
fn at_work(at: &str) -> Result<SignedIn, Failure> {
    let flow = SignIn::start(at)?;
    println!("{}", flow.url());
    eprintln!("Sign in on the page that opens, or open that address yourself on this computer.");
    eprintln!("Waiting, for 5 minutes at most.");
    browse(flow.url());
    let start = Instant::now();
    flow.wait(&mut || start.elapsed() < BROWSER)
        .map_err(|e| match e {
            Error::Refused(c) if c == "sign-in-stopped" => "nobody signed in in time".into(),
            e => Failure::from(e),
        })
}

/// Start on a new computer with nothing but the recovery code.
pub fn recover(a: &Args, words: &[String]) -> Outcome {
    let path = vault_file(a)?;
    if path.exists() {
        return Err(format!("there is already a vault at {}", path.display()).into());
    }
    let at = words
        .first()
        .ok_or("which server? Give the address you connected your computers to")?;
    let (mut w, pin) = meet(at, a.yes)?;
    let at = w.address().to_owned();
    let typed = asked("Recovery code")?;
    let code = vault_store::session::read_recovery_code(&typed)?;
    if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
        std::fs::create_dir_all(dir)?;
    }
    let passphrase = new_passphrase()?;
    let mut go = |work| {
        Session::from_server(
            &path,
            &mut w,
            &at,
            &pin,
            code.as_slice(),
            work,
            &computer_name(),
            passphrase.as_slice(),
            || Cost::calibrate().map_err(Into::into),
        )
    };
    let mut s = match go(None) {
        Err(Error::Refused(c)) if c == "sign-in" => {
            let got = at_work(&at)?;
            go(Some((&got.code, &got.secret)))?
        }
        Err(Error::Refused(c)) if c == "auth" => {
            return Err(
                "the server doesn't know that recovery code. Check it, and the address".into(),
            );
        }
        r => r?,
    };
    s.sync(&mut w)?;
    println!("This computer has {} entries.", s.list().len());
    let own = s.device_id();
    let others: Vec<String> = s
        .devices()?
        .into_iter()
        .filter(|(d, _)| Some(d.id) != own && d.kind == DeviceType::App)
        .map(|(_, name)| name)
        .collect();
    if !others.is_empty() {
        println!("These can still open everything:");
        for name in &others {
            println!("  {name}");
        }
        println!("Shut out what you lost, with: vault remove-device NAME");
        println!("Then change your most important passwords.");
    }
    Ok(())
}

/// Connect to a server that no invitation or computer has vouched for.
pub fn meet(at: &str, yes: bool) -> Result<(Https, Vec<u8>), Failure> {
    let (w, pin) = Https::meet(&vault_sync::address(at)?)?;
    if !pin.is_empty() {
        // Nothing else vouches for this certificate, so a person must.
        let print: String = pin.iter().map(|b| format!("{b:02X}")).collect();
        eprintln!(
            "{} has its own certificate, with this fingerprint:",
            w.address()
        );
        eprintln!("  {print}");
        eprintln!("It should match the end of any invitation from its administrator.");
        if !yes && !ask::yes("Is it the right one?")? {
            return Err("not connected".into());
        }
    }
    Ok((w, pin))
}

/// Connect a vault again that was brought back with the recovery code.
pub fn reconnect(s: &mut Session, a: &Args, words: &[String]) -> Outcome {
    if let Some(l) = s.link()? {
        return Err(format!("this vault already uses {}", l.address).into());
    }
    let at = words
        .first()
        .ok_or("which server? Give its address, as shown by your other computers")?;
    let (mut w, pin) = meet(at, a.yes)?;
    let typed = asked("Recovery code")?;
    let code = vault_store::session::read_recovery_code(&typed)?;
    let at = w.address().to_owned();
    let done = s.reconnect(&mut w, &at, &pin, code.as_slice(), a.restored);
    if let Err(Error::Refused(c)) = &done
        && c == "auth"
    {
        return Err(
            "the server doesn't know this vault, or the recovery code was removed there. \
             Ask its administrator for an invitation, or pair this computer as a new one"
                .into(),
        );
    }
    told(done, "vault reconnect ADDRESS --server-was-restored")?;
    println!("Connected to {at}.");
    Ok(())
}

pub fn sync(s: &mut Session, restored: bool) -> Outcome {
    let mut w = need(s)?;
    let done = if restored {
        s.sync_restored(&mut w)
    } else {
        s.sync(&mut w)
    };
    told(done, "vault sync --server-was-restored")
}

fn told(done: vault_store::Result<Synced>, again: &str) -> Outcome {
    match done {
        Ok(d) => {
            println!("Sent {} and fetched {}.", d.sent, d.fetched);
            Ok(())
        }
        Err(Error::Restored(n)) => Err(format!(
            "the server has {n} fewer changes than before. If its administrator put \
             back a backup, send them again with: {again}\n\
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

/// Show one password on a computer that isn't this person's.
pub fn send(s: &mut Session, yes: bool, words: &[String]) -> Outcome {
    let id = pick(&s.list(), words)?;
    let code = words
        .get(1)
        .ok_or("give the code from the other computer too. It's on your server's own page there")?;
    let code = vault_send::Code::read(code)?;
    let mut w = need(s)?;
    let to = s.look_at_send(&mut w, &code).map_err(|e| match e {
        Error::Refused(c) if c == "not-found" => {
            "that code has been used or is over two minutes old. Load the page again".into()
        }
        e => Failure::from(e),
    })?;
    let name = s.summary(id)?.text(field::TITLE);
    eprintln!("The other computer should show: {}", to.words());
    eprintln!(
        "It will show the username and password of “{}”.",
        plain(name)
    );
    eprintln!("If you can't see that computer yourself, stop: someone may have sent you the code.");
    if !yes && !ask::yes("Send it?")? {
        return Err("nothing was sent".into());
    }
    s.send_to(&mut w, &to, id).map_err(|e| match e {
        Error::NotFound => "that entry has no password".into(),
        e => Failure::from(e),
    })?;
    println!("Sent. That computer has seen it, so change the password when you can.");
    Ok(())
}

/// Two computers may have one name, as when one is brought back.
fn short(id: DeviceId) -> String {
    id.0.iter()
        .take(4)
        .fold("+".to_owned(), |s, b| s + &format!("{b:02x}"))
}

pub fn devices(s: &Session) -> Outcome {
    let own = s.device_id();
    for (d, name) in s.devices()? {
        let here = if Some(d.id) == own {
            "  (this computer)"
        } else {
            ""
        };
        println!("{}  {name}{here}", short(d.id));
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
    let name = words
        .first()
        .ok_or("which one? Give its name, or its + code from vault devices")?;
    let ids: Vec<_> = s
        .devices()?
        .iter()
        .filter(|(d, n)| n == name || short(d.id) == *name)
        .map(|(d, _)| d.id)
        .collect();
    let [id] = ids[..] else {
        return Err(if ids.is_empty() {
            format!("nothing is called “{name}”. See vault devices")
        } else {
            format!(
                "{} are called “{name}”. Give the + code from vault devices",
                ids.len()
            )
        }
        .into());
    };
    if Some(id) == s.device_id() {
        return Err("this is that computer. Remove it from another one".into());
    }
    let mut line = line(s)?;
    let others = s.let_in_by(id);
    s.remove_devices(&[id], wire(&mut line))?;
    println!("“{name}” is shut out of everything written from now on.");
    println!("It may still hold what it had, so change the passwords that matter.");
    for (d, n) in s.devices()?.iter().filter(|(d, _)| others.contains(&d.id)) {
        println!(
            "It let in “{n}” ({}). If you don't know that one, remove it too.",
            short(d.id)
        );
    }
    Ok(())
}
