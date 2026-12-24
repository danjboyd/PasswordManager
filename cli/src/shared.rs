//! The commands for vaults that several people are in.

use crate::server::{asked, meet, need};
use crate::{Args, Failure, Outcome, ask, plain, short};
use std::collections::BTreeMap;
use std::io::IsTerminal;
use vault_model::{VaultId, field};
use vault_store::session::shared::{Member, VaultInfo, person_code};
use vault_store::{Error, Session, company};
use vault_sync::{Https, Invitation};
use vault_verify::Role;

const PRIVATE: &str = "private";

fn title(v: &VaultInfo) -> String {
    match &v.name {
        _ if v.private => PRIVATE.into(),
        Some(n) => plain(n),
        // Someone's own vault, which company recovery let us into.
        None => format!("private vault {}", tag(v.id)),
    }
}

/// Enough of a vault's ID to tell it apart.
fn tag(id: VaultId) -> String {
    id.0.iter()
        .take(4)
        .fold("+".to_owned(), |s, b| s + &format!("{b:02x}"))
}

fn called(m: &Member) -> String {
    match &m.name {
        _ if m.me => "you".into(),
        Some(n) => format!("{} ({})", plain(n), person_code(m.id)),
        None => person_code(m.id),
    }
}

/// Find a vault by its name, or by its `+` code.
pub fn pick(s: &Session, name: &str) -> Result<VaultInfo, Failure> {
    let all = s.vaults();
    let want = name.to_lowercase();
    let found: Vec<&VaultInfo> = all
        .iter()
        .filter(|v| tag(v.id) == name || title(v).to_lowercase() == want)
        .collect();
    match found[..] {
        [] => Err(format!("no vault is called “{name}”. See vault vaults").into()),
        [one] => Ok(one.clone()),
        _ => Err(format!(
            "{} vaults are called “{name}”. Give the + code from vault vaults",
            found.len()
        )
        .into()),
    }
}

/// What to put after entries that aren't in the private vault.
pub fn labels(s: &Session) -> BTreeMap<VaultId, String> {
    let all = s.vaults().into_iter().filter(|v| !v.private);
    all.map(|v| (v.id, format!("  [{}]", title(&v)))).collect()
}

/// Say which vaults aren't up to date.
pub fn warn(s: &Session) {
    for v in s.vaults() {
        if let Some(why) = &v.stopped {
            eprintln!("“{}” isn't syncing: {}.", title(&v), plain(why));
        }
    }
    if !s.closed().is_empty() {
        eprintln!("{} vaults don't open any more.", s.closed().len());
    }
}

pub fn me(s: &Session) -> Outcome {
    println!("{}", s.person_code());
    eprintln!("Read this out to someone who wants to share a vault with you, or send it");
    eprintln!("in a way you both trust. It isn't secret, but it must arrive unchanged.");
    Ok(())
}

pub fn vaults(s: &Session) -> Outcome {
    for v in s.vaults() {
        let count = s.list().iter().filter(|l| l.vault == v.id).count();
        let entries = if count == 1 { "entry" } else { "entries" };
        let left = if v.left {
            "  (you are no longer in it)"
        } else {
            ""
        };
        println!("{}  {}  {count} {entries}{left}", tag(v.id), title(&v));
        if v.members.len() < 2 {
            continue;
        }
        for m in &v.members {
            let role = match m.role {
                Role::Owner => "owner",
                Role::Member => "member",
                Role::Recovery => "company recovery",
            };
            let how = if m.recovered {
                ", let in by company recovery"
            } else {
                ""
            };
            println!("    {}: {role}{how}", called(m));
        }
    }
    warn(s);
    Ok(())
}

fn word<'a>(words: &'a [String], at: usize, what: &str) -> Result<&'a str, Failure> {
    let w = words.get(at).map(|w| w.trim()).filter(|w| !w.is_empty());
    w.ok_or_else(|| what.into())
}

pub fn new(s: &mut Session, words: &[String]) -> Outcome {
    let name = word(words, 0, "what should it be called?")?;
    if pick(s, name).is_ok() || name.eq_ignore_ascii_case(PRIVATE) {
        return Err(format!("there is already a vault called “{name}”").into());
    }
    s.new_vault(name)?;
    println!("Made “{name}”. Let someone in with: vault share \"{name}\" PERSON");
    Ok(())
}

/// Say what went wrong in the words of this command.
fn why(e: Error) -> Failure {
    match e {
        Error::Refused(c) => match c.as_str() {
            "code" => "that isn't a whole code. Ask them for: vault me".into(),
            "not-found" => "nobody on this server has that code. Check it with them".into(),
            "role" => "company recovery goes with --recovery, and nobody else does".into(),
            "choice" => "that entry has two values for something. Choose one first".into(),
            _ => Error::Refused(c).into(),
        },
        Error::ReadOnly => "only an owner of a shared vault can do that".into(),
        Error::Exists => "they are in it already".into(),
        e => e.into(),
    }
}

pub fn share(s: &mut Session, a: &Args, words: &[String]) -> Outcome {
    let vault = pick(s, word(words, 0, "which vault? See vault vaults")?)?;
    let name = word(words, 1, "who? Give any name you like for them")?;
    if vault.private && !a.recovery {
        return Err(
            "that vault stays yours alone. Make one to share with: vault new-vault NAME".into(),
        );
    }
    let mut w = need(s)?;
    let known = vault
        .members
        .iter()
        .find(|m| !m.me && m.name.as_deref() == Some(name));
    let code = match known {
        Some(m) => person_code(m.id),
        None => asked(&format!("{name}'s code"))?.to_string(),
    };
    let (role, can) = match (a.recovery, a.owner) {
        (true, _) => (
            Role::Recovery,
            "let someone else into it, if two of its administrators agree",
        ),
        (_, true) => (
            Role::Owner,
            "read and change everything in it, and share it",
        ),
        _ => (Role::Member, "read and change everything in it"),
    };
    let question = format!("Let “{name}” {can}?");
    if !a.yes && !ask::yes(&question)? {
        return Err("not shared".into());
    }
    s.share(&mut w, vault.id, &code, role, name).map_err(why)?;
    println!("“{name}” is in “{}”.", title(&vault));
    Ok(())
}

pub fn unshare(s: &mut Session, words: &[String]) -> Outcome {
    let vault = pick(s, word(words, 0, "which vault? See vault vaults")?)?;
    let name = word(words, 1, "who? Give their name or code from vault vaults")?;
    let found: Vec<&Member> = vault
        .members
        .iter()
        .filter(|m| !m.me && (m.name.as_deref() == Some(name) || person_code(m.id) == name))
        .collect();
    let [who] = found[..] else {
        return Err(if found.is_empty() {
            format!("“{name}” isn't in it. See vault vaults").into()
        } else {
            format!("more than one is called “{name}”. Give the code from vault vaults").into()
        });
    };
    let mut w = need(s)?;
    let seen = s.unshare(&mut w, vault.id, who.id).map_err(why)?;
    println!("“{name}” is shut out of everything written from now on.");
    if seen.is_empty() || who.role == Role::Recovery {
        return Ok(());
    }
    println!("They could read these, so change the passwords that matter:");
    for l in s.list().iter().filter(|l| seen.contains(&l.id)) {
        println!("  {}  {}", short(l.id), plain(l.summary.text(field::TITLE)));
    }
    Ok(())
}

pub fn rename(s: &mut Session, words: &[String]) -> Outcome {
    let vault = pick(s, word(words, 0, "which vault? See vault vaults")?)?;
    let name = word(words, 1, "what should it be called?")?;
    let mut w = need(s)?;
    s.rename_vault(&mut w, vault.id, name).map_err(why)?;
    println!("It's called “{name}” now.");
    Ok(())
}

pub fn move_entry(s: &mut Session, words: &[String]) -> Outcome {
    let id = crate::pick(&s.list(), words)?;
    let to = pick(s, word(words, 1, "to which vault? See vault vaults")?)?;
    let from = s.list().iter().find(|l| l.id == id).map(|l| l.vault);
    if from == Some(to.id) {
        println!("It's there already.");
        return Ok(());
    }
    let others = s.vaults().into_iter().find(|v| Some(v.id) == from);
    let id = s.move_entry(id, to.id).map_err(why)?;
    println!("Moved to “{}”. It's {} now.", title(&to), short(id));
    if others.is_some_and(|v| v.members.len() > 1) {
        println!("Those in the vault it came from have seen it, so change its password.");
    }
    Ok(())
}

// ---- Company recovery ------------------------------------------------------

pub fn company(a: &Args, words: &[String]) -> Outcome {
    let at = word(words, 1, "which server? Give its address");
    match words.first().map(String::as_str) {
        Some("start") => begin(a, at?),
        Some("use") => rescue(a, at?),
        _ => Err("either: vault company-recovery start, or: vault company-recovery use".into()),
    }
}

fn begin(a: &Args, at: &str) -> Outcome {
    let i = Invitation::read(&asked("Invitation")?)?;
    // The invitation says which server, and vouches for its certificate.
    if i.address != vault_sync::address(at)? {
        return Err(format!("that invitation is for {}", i.address).into());
    }
    let mut w = Https::new(&i.address, &i.pin)?;
    let n = a.pieces.unwrap_or(3);
    let (s, pieces) =
        company::start(&mut w, &i.address, &i.pin, &i.code, n).map_err(|e| match e {
            Error::Refused(c) if c == "pieces" => format!(
                "there can be from {} to {} pieces",
                company::NEEDED,
                company::MOST
            )
            .into(),
            Error::Refused(c) if c == "code" => {
                "that invitation has been used or has expired. Ask for a new one".into()
            }
            e => Failure::from(e),
        })?;
    let alone = std::io::stdin().is_terminal() && std::io::stdout().is_terminal();
    for (n, p) in (1..).zip(&pieces) {
        println!("Company recovery, piece {n} of {}", pieces.len());
        println!("Code   {}", s.person_code());
        println!("Piece  {}", **p);
        if alone {
            eprintln!("For one administrator to write down, whole, while nobody else looks.");
            while !ask::yes("Is it written down?")? {}
            // This screen, and what can be scrolled back to.
            print!("\x1b[H\x1b[2J\x1b[3J");
        }
    }
    eprintln!("Any two pieces can let someone into the vaults that allow it. They exist");
    eprintln!("nowhere else. The code isn't secret: owners of vaults need it, for");
    eprintln!("vault share VAULT Company --recovery");
    Ok(())
}

fn rescue(a: &Args, at: &str) -> Outcome {
    let (mut w, pin) = meet(at, a.yes)?;
    let at = w.address().to_owned();
    let code = asked("Code on the pieces")?;
    let mut pieces = Vec::new();
    for which in ["First piece", "Second piece"] {
        let p = company::read_piece(&asked(which)?);
        pieces.push(p.map_err(|_| "that isn't a whole piece. Check it, and start again")?);
    }
    let mut s = company::open(&mut w, &at, &pin, &code, &pieces).map_err(|e| match e {
        Error::WrongKey => "those pieces don't belong together, or to that code".into(),
        e => Failure::from(e),
    })?;
    let all = s.vaults();
    if all.is_empty() {
        return Err("no vault allows it yet".into());
    }
    for v in &all {
        let who: Vec<String> = v
            .members
            .iter()
            .filter(|m| !m.me)
            .map(|m| person_code(m.id))
            .collect();
        println!("{}  {}  {}", tag(v.id), title(v), who.join(", "));
    }
    let lost = asked("Whose vaults? Their code")?;
    let new = asked("Who should get them? The code from vault me")?;
    let of: Vec<&VaultInfo> = all
        .iter()
        .filter(|v| v.members.iter().any(|m| same(&person_code(m.id), &lost)))
        .collect();
    if of.is_empty() {
        return Err("none of those are theirs".into());
    }
    let question = format!(
        "Let {} into {} as an owner? Everyone in them will see it.",
        *new,
        of.iter().map(|v| tag(v.id)).collect::<Vec<_>>().join(", ")
    );
    if !a.yes && !ask::yes(&question)? {
        return Err("nothing was changed".into());
    }
    for v in of {
        match s.rescue(&mut w, v.id, &new) {
            Ok(_) => println!("{}: they are in.", tag(v.id)),
            Err(Error::Exists) => println!("{}: they were in already.", tag(v.id)),
            Err(e) => return Err(why(e)),
        }
    }
    println!("They'll find the vaults after vault sync.");
    Ok(())
}

/// Whether two codes are one, however they were typed.
fn same(a: &str, b: &str) -> bool {
    let read = |c| vault_crypto::passphrase::read_short_code(c).ok();
    match (read(a), read(b)) {
        (Some(a), Some(b)) => a.as_slice() == b.as_slice(),
        _ => false,
    }
}
