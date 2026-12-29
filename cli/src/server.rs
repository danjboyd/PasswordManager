//! The commands that use a server.

use crate::{Args, Failure, Outcome, ask, computer_name, new_passphrase, pick, plain, vault_file};
use std::time::{Duration, Instant};
use vault_crypto::passphrase::Cost;
use vault_model::{DeviceId, field};
use vault_store::pairing::Pairing;
use vault_store::session::sync::{Synced, Wire};
use vault_store::{Error, Place, Session, Together};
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

/// Which server `--on` names, or the main one.
pub fn which(t: &Together, a: &Args) -> Result<Place, Failure> {
    a.on.as_deref().map_or(Ok(Place::MAIN), |n| named(t, n))
}

pub fn on<'a>(t: &'a mut Together, a: &Args) -> Result<&'a mut Session, Failure> {
    let place = which(t, a)?;
    Ok(t.at_mut(place)?)
}

/// A server by its name or address.
fn named(t: &Together, name: &str) -> Result<Place, Failure> {
    let want = name.trim().to_lowercase();
    let all = t.servers();
    all.iter()
        .find(|s| s.name.to_lowercase() == want || s.address.as_deref() == Some(name.trim()))
        .map(|s| s.place)
        .ok_or_else(|| format!("no server is called “{}”. See vault servers", plain(name)).into())
}

fn name_error(e: Error) -> Failure {
    match e {
        Error::Exists => "you call another server that. Give a different name".into(),
        Error::Refused(c) if c == "name" => "that can't be a name".into(),
        Error::TooLarge => "that's more servers than one vault can have".into(),
        e => e.into(),
    }
}

/// Connect the main vault, or with `--as` a new one beside it.
fn connect(
    t: &mut Together,
    a: &Args,
    go: impl FnOnce(&mut Session) -> vault_store::Result<()>,
) -> Result<Place, Failure> {
    let Some(name) = &a.called else {
        go(t.main_mut())?;
        return Ok(Place::MAIN);
    };
    let place = t.start(name, &computer_name()).map_err(name_error)?;
    if let Err(e) = go(t.at_mut(place)?) {
        t.forget(place)?;
        return Err(e.into());
    }
    t.tell(place)?;
    Ok(place)
}

/// Whether there's room for one more connection, before anything is asked.
fn free(t: &Together, a: &Args) -> Outcome {
    match (t.main().link()?, &a.called) {
        (Some(l), None) => Err(format!(
            "this vault already uses {}. To use another server too, name it: --as NAME",
            l.address
        )
        .into()),
        _ => Ok(()),
    }
}

pub fn join(t: &mut Together, a: &Args) -> Outcome {
    free(t, a)?;
    let i = Invitation::read(&asked("Invitation")?)?;
    let mut w = Https::new(&i.address, &i.pin)?;
    let mut used = false;
    let place = connect(t, a, |s| {
        s.join(&mut w, &i.address, &i.pin, &i.code)
            .inspect_err(|e| used = matches!(e, Error::Refused(c) if c == "code"))
    });
    if used {
        return Err("that invitation has been used or has expired. Ask for a new one".into());
    }
    let place = place?;
    println!("Connected to {}.", i.address);
    sync(t.at_mut(place)?, false)
}

/// Sync every server, or the one `--on` names.
pub fn sync_all(t: &mut Together, a: &Args) -> Outcome {
    if a.on.is_some() || a.restored || t.servers().len() == 1 {
        return sync(on(t, a)?, a.restored);
    }
    let mut failed = 0_usize;
    for server in t.servers() {
        let Ok(s) = t.at_mut(server.place) else {
            failed += 1;
            continue;
        };
        if server.address.is_none() {
            continue;
        }
        print!("{}: ", title(&server));
        if let Err(e) = sync(s, false) {
            println!("not synced");
            eprintln!("  {e}");
            failed += 1;
        }
    }
    if failed > 0 {
        return Err(format!("{failed} of your servers didn't sync").into());
    }
    Ok(())
}

pub fn title(s: &vault_store::session::together::Server) -> String {
    match (s.name.as_str(), &s.address) {
        ("", Some(a)) => a.clone(),
        ("", None) => "this computer".into(),
        (n, _) => plain(n),
    }
}

pub fn servers(t: &Together) -> Outcome {
    for s in t.servers() {
        let at = s.address.as_deref().unwrap_or("not connected");
        let what = match &s.problem {
            Some(why) => format!("not open: {why}"),
            None => match t.at(s.place)?.unsent()? {
                0 => at.to_owned(),
                n if s.address.is_some() => format!("{at}  ({n} to send)"),
                _ => at.to_owned(),
            },
        };
        println!("{}  {what}", title(&s));
    }
    let away = t.elsewhere();
    if !away.is_empty() {
        println!("On your other devices:");
    }
    for e in away {
        let (name, at) = (plain(&e.name), plain(&e.address));
        println!("{name}  {at}  Use it here: vault pair {at} --as \"{name}\"");
    }
    Ok(())
}

pub fn rename(t: &mut Together, words: &[String]) -> Outcome {
    let [old, new] = words else {
        return Err("give its name or address, and the new name".into());
    };
    let place = named(t, old)?;
    t.rename(place, new).map_err(name_error)?;
    println!("It's called “{}” now.", plain(new));
    Ok(())
}

pub fn bring(t: &mut Together, words: &[String]) -> Outcome {
    let on = match words.first().map(String::as_str) {
        Some("on") => true,
        Some("off") => false,
        None => {
            println!("{}", if t.brings_servers() { "on" } else { "off" });
            return Ok(());
        }
        Some(_) => return Err("either on or off".into()),
    };
    t.bring_servers(on)?;
    if on {
        println!("Your other devices will know your servers, and still need pairing with each.");
    } else {
        println!("Your list of servers stays on this computer.");
    }
    Ok(())
}

pub fn leave(t: &mut Together, a: &Args, words: &[String]) -> Outcome {
    let name = words.first().ok_or("which one? See vault servers")?;
    let away = t.elsewhere();
    if let Some(e) = away.iter().find(|e| e.name == *name || e.address == *name) {
        t.drop_elsewhere(e.id)?;
        println!(
            "“{}” is off your list. Computers that use it still do.",
            plain(name)
        );
        return Ok(());
    }
    let place = named(t, name)?;
    if place == Place::MAIN {
        return Err("that's the one your vault started with, so it stays".into());
    }
    let what = match t.loss(place)? {
        None => "It stays on the server, and on your other devices",
        Some("unsent") => {
            "Some changes haven't reached the server. They'd be LOST. Try vault sync first"
        }
        Some("alone") => {
            "No other device and no recovery code opens what's there. It would be LOST. Make \
             a code first, with vault recovery-code --on NAME"
        }
        Some(_) => "It doesn't open now, and couldn't be mended afterwards",
    };
    eprintln!("{what}.");
    let question = format!("Remove “{}” from this computer?", plain(name));
    if !a.yes && !ask::yes(&question)? {
        return Err("nothing was removed".into());
    }
    t.forget(place)?;
    println!("Removed. To shut this computer out there too, remove it from another one.");
    Ok(())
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
pub fn sign_in(t: &mut Together, a: &Args, words: &[String]) -> Outcome {
    let Some(at) = words.first() else {
        let s = on(t, a)?;
        let l = s
            .link()?
            .ok_or("which server? Give its address")
            .map_err(Failure::from)?;
        let got = at_work(&l.address)?;
        let mut w = Https::new(&l.address, &l.pin)?;
        s.signed_in_again(&mut w, &got.code, &got.secret)?;
        println!("Signed in.");
        return sync(s, false);
    };
    let at = vault_sync::address(at)?;
    if t.servers().iter().any(|s| s.address.as_ref() == Some(&at)) {
        return Err(format!("you use {at} already. Leave out the address to sign in again").into());
    }
    free(t, a)?;
    let mut w = Https::new(&at, &[])?;
    let got = at_work(&at)?;
    let place = connect(t, a, |s| {
        s.join_signed_in(&mut w, &at, &[], &got.code, &got.secret)
    })?;
    println!("Connected to {at}.");
    sync(t.at_mut(place)?, false)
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

/// Where a vault that comes from a server goes, and its passphrase: a file of
/// its own, or with `--as` one beside the vault that's here.
enum Target {
    New(std::path::PathBuf),
    Beside(Box<Together>, vault_store::session::together::Slot),
}

impl Target {
    fn choose(a: &Args) -> Result<Self, Failure> {
        let path = vault_file(a)?;
        if let Some(name) = &a.called {
            let mut t = crate::unlock(a)?;
            let slot = t.reserve(name).map_err(name_error)?;
            return Ok(Self::Beside(Box::new(t), slot));
        }
        if path.exists() {
            let what = "To use another server too, name it: --as NAME";
            return Err(format!("there is already a vault at {}. {what}", path.display()).into());
        }
        if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
            std::fs::create_dir_all(dir)?;
        }
        Ok(Self::New(path))
    }

    fn path(&self) -> &std::path::Path {
        match self {
            Self::New(path) => path,
            Self::Beside(_, slot) => &slot.path,
        }
    }

    /// Its passphrase, asked for if a person must choose it, and its cost.
    fn key(&self) -> Result<(vault_model::Blob, Cost), Failure> {
        Ok(match self {
            Self::New(_) => (new_passphrase()?, Cost::calibrate()?),
            Self::Beside(_, slot) => (slot.key.expose()[..].into(), Cost::MINIMUM),
        })
    }

    /// Put it with the others, or tidy up what didn't work.
    fn done(self, made: Result<Session, Failure>) -> Result<Together, Failure> {
        match self {
            Self::New(path) => Ok(Together::new(&path, made?)?),
            Self::Beside(mut t, slot) => match made.and_then(|s| Ok(t.fill(slot.place, s)?)) {
                Ok(()) => Ok(*t),
                Err(e) => {
                    t.forget(slot.place)?;
                    Err(e)
                }
            },
        }
    }
}

/// Start on a new computer with nothing but the recovery code.
pub fn recover(a: &Args, words: &[String]) -> Outcome {
    let at = words
        .first()
        .ok_or("which server? Give the address you connected your devices to")?;
    let to = Target::choose(a)?;
    let made = recover_to(&to, a, at);
    let t = to.done(made)?;
    let s = newest(&t)?;
    println!("This computer has {}.", crate::entries(s.list().len()));
    let own = s.device_id();
    let others: Vec<String> = s
        .devices()?
        .into_iter()
        .filter(|(d, _)| Some(d.id) != own && d.kind == DeviceType::App)
        .map(|(d, name)| format!("{}  {}", short(d.id), plain(&name)))
        .collect();
    if !others.is_empty() {
        println!("These can still open everything:");
        for name in &others {
            println!("  {name}");
        }
        println!("Shut out what you lost, with: vault remove-device, and its name or + code");
        println!("Then change your most important passwords.");
    }
    Ok(())
}

/// The vault that was added last, or the only one.
fn newest(t: &Together) -> Result<&Session, Failure> {
    let all = t.servers();
    Ok(t.at(all.last().map_or(Place::MAIN, |s| s.place))?)
}

fn recover_to(to: &Target, a: &Args, at: &str) -> Result<Session, Failure> {
    let (mut w, pin) = meet(at, a.yes)?;
    let at = w.address().to_owned();
    let typed = asked("Recovery code")?;
    let code = vault_store::session::read_recovery_code(&typed)?;
    let (pass, cost) = to.key()?;
    let mut go = |work| {
        Session::from_server(
            to.path(),
            &mut w,
            &at,
            &pin,
            code.as_slice(),
            work,
            &computer_name(),
            pass.as_slice(),
            || Ok(cost),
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
    Ok(s)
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
        .ok_or("which server? Give its address, as shown by your other devices")?;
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

/// The same server, on another machine or at another address.
pub fn moved(t: &mut Together, a: &Args, words: &[String]) -> Outcome {
    let place = which(t, a)?;
    let old = t
        .at(place)?
        .link()?
        .ok_or("this vault has no server yet. Connect it with: vault join")?;
    let at = words.first().unwrap_or(&old.address);
    let (mut w, pin) = meet(at, a.yes)?;
    let at = w.address().to_owned();
    let public = pin.is_empty() && !old.pin.is_empty();
    if public {
        eprintln!("Your server had a certificate of its own. What answers now has a public one.");
        eprintln!("If whoever runs it didn't tell you so, someone may be in between.");
        if !a.yes && !ask::yes("Did they tell you?")? {
            return Err("nothing was changed".into());
        }
    }
    t.server_moved(place, &mut w, &at, &pin, public)?;
    println!("This vault now trusts the server at {at}. Next: vault sync");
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
    let at = words
        .first()
        .ok_or("which server? Give its address, as shown by the other device")?;
    let to = Target::choose(a)?;
    let made = pair_to(&to, at);
    let t = to.done(made)?;
    println!(
        "This computer has {}.",
        crate::entries(newest(&t)?.list().len())
    );
    let away = t.elsewhere();
    if !away.is_empty() {
        println!("Your other devices use other servers too. See: vault servers");
    }
    Ok(())
}

fn pair_to(to: &Target, at: &str) -> Result<Session, Failure> {
    let (mut w, pin) = Https::meet(&vault_sync::address(at)?)?;
    let (pass, cost) = to.key()?;
    let at = w.address().to_owned();
    let p = Pairing::start(&mut w, &at, &pin, &computer_name())?;
    println!("{}", p.code());
    eprintln!("On a device that has the vault, choose to let a device in and type this code.");
    eprintln!("In a terminal there, that's: vault allow");
    eprintln!("Waiting, for 10 minutes at most.");
    let end = Instant::now() + WAIT;
    let mut s = loop {
        match p.finish(&mut w, to.path(), pass.as_slice(), cost) {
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
    Ok(s)
}

pub fn allow(s: &mut Session, yes: bool) -> Outcome {
    let mut w = need(s)?;
    let code = asked("Code on the new device")?;
    let asking = s.asking(&mut w, &code).map_err(|e| match e {
        Error::Refused(c) if c == "not-found" => {
            "no device is waiting with that code. Check it, or start again there".into()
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
pub fn send(t: &mut Together, yes: bool, words: &[String]) -> Outcome {
    let id = pick(&t.list(), words)?;
    let s = t.with_mut(id)?;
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
    eprintln!("The other device should show: {}", to.words());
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

pub fn devices(t: &Together, a: &Args) -> Outcome {
    let only = a.on.as_ref().map(|_| which(t, a)).transpose()?;
    let all = t.servers();
    for server in all.iter().filter(|s| only.is_none_or(|p| p == s.place)) {
        if all.len() > 1 {
            println!("{}:", title(server));
        }
        if let Ok(s) = t.at(server.place) {
            devices_of(s)?;
        }
    }
    Ok(())
}

fn devices_of(s: &Session) -> Outcome {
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
        return Err("this is that device. Remove it from another one".into());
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
