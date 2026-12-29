//! `vault`, the command-line tool. It does what the apps do.

mod ask;
mod server;
mod shared;

use lexopt::prelude::*;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use vault_clip as clip;
use vault_convert::{codes, csv, keepass, save};
use vault_crypto::passphrase::Cost;
use vault_model::entry::Editor;
use vault_model::{EntryId, Kind, Summary, Value, field};
use vault_store::copy::CopyKey;
use vault_store::session::read_recovery_code;
use vault_store::{Locked, Session, Together, generate, onetime};
use zeroize::Zeroizing;

type Failure = Box<dyn std::error::Error>;
type Outcome = Result<(), Failure>;

const HELP: &str = "\
vault: a password manager that keeps everything in one encrypted file.

  vault start [--from COPY]    Start a vault, or bring one back from a saved copy
  vault list [WORDS]           List entries. --deleted lists deleted ones
  vault get NAME [FIELD]       Copy a password for 30 seconds. --show prints it
  vault add NAME               Add an entry, with a password made for you
  vault edit NAME              Change an entry
  vault rm NAME                Delete an entry. It can be brought back for 30 days
  vault undelete NAME          Bring a deleted entry back
  vault import FILE            Bring in a KeePass or CSV file, or one-time codes
                               from GNOME Authenticator's backup
  vault export FILE            Write a .kdbx, .csv or .vaultcopy file
  vault check                  Verify every signature and hash
  vault open COPY [COMMAND]    Read a saved copy: list, get, export or check
  vault recovery-code          Make a recovery code and show it once
  vault passphrase             Change the passphrase
  vault generate               Print a new password

To use the same vault on several computers, through a server of your own:
  vault join                   Connect this vault to a server. Asks for the
                               invitation its administrator gave you
  vault sign-in [ADDRESS]      Connect with a work account, in your browser. Later,
                               without the address: sign in again when asked
  vault reconnect ADDRESS      After vault start --from: connect again with the
                               recovery code
  vault recover ADDRESS        On a new computer, if the others are lost: get
                               everything back with only the recovery code
  vault server-moved [ADDRESS] When your server is on a new machine: trust its new
                               certificate, once you've compared it
  vault sync                   Send and fetch changes. --server-was-restored
                               confirms that it lost some and sends them again
  vault pair ADDRESS           On a new computer: show a code and wait
  vault allow                  On a computer with the vault: type that code
  vault devices                List computers and recovery codes
  vault remove-device NAME     Shut one out. Change the passwords it knew
  vault send NAME CODE         Show a password on a computer that isn't yours. The
                               code is on that computer, on your server's own page

To give a program a password, on a computer with OpenVault's vaultctl set up:
  vault openvault NAME SECRET  Copy it to OpenVault under the name SECRET. If that
                               name is taken, programs get this one from now on

To use several servers, such as one at home and one at work:
  vault servers                List them, and those on your other computers
  vault join --as NAME         Use another server too, by any name you like. So
                               with sign-in, pair and recover. Your passphrase
                               opens them all, and neither knows of the other
  vault move ENTRY NAME        Move an entry to that server
  vault leave NAME             Stop using one on this computer
  vault rename-server NAME NEW
  vault bring-servers on|off   Whether your other computers hear about them
  Lists show what every server has. For the rest, --on NAME says which one.

To share with other people on that server:
  vault me                     Show your code. Others need it to share with you
  vault vaults                 List your vaults and who is in them
  vault new-vault NAME         Make a vault to share. Your own stays private
  vault share VAULT PERSON     Let someone in, by any name you like for them.
                               Asks for their code. --owner lets them share too
  vault unshare VAULT PERSON   Shut someone out, and list what they could see
  vault rename-vault VAULT NAME
  vault move ENTRY VAULT       Move an entry. Your own vault is called private

For companies, so that a vault outlives someone's passphrase:
  vault company-recovery start ADDRESS
                               Make recovery pieces, of which any two work.
                               Asks for an invitation. --pieces N makes N, not 3
  vault share VAULT PERSON --recovery
                               Allow it for a vault, with the code on the pieces
  vault company-recovery use ADDRESS
                               With two pieces, let someone into those vaults

For add: --in VAULT puts it in a shared vault.
For add and edit:
  --username TEXT   --site TEXT (repeat for more)   --category TEXT
  --kind login|wifi|card|note   --network TEXT   --title TEXT (edit)
  --password        Ask for a password instead of making one
  --generate        Make a new password (edit)
  --notes           Ask for notes
  --set FIELD       Ask for: code, security, card-name, card-number,
                    card-expiry, card-code or text

Fields for get: password (usual), code-address, username, notes, text,
  security, card-name, card-number, card-expiry, card-code, earlier.

For import: --key-file FILE for KeePass files that need one.
For open: --recovery to use the recovery code instead of the passphrase.

--file PATH chooses the vault file, and so does VAULT_FILE.
Secrets are always asked for. When input isn't a terminal, they're read from
it, one per line.
";

/// Copy one secret to OpenVault. Nothing is read back.
fn openvault(s: &Together, words: &[String]) -> Outcome {
    let [name, to] = words else {
        return Err("say which entry, and what OpenVault should call it".into());
    };
    let entry = s.entry(pick(&s.list(), std::slice::from_ref(name))?)?;
    let f = named_field(main_name(entry.summary.kind()))?;
    if entry.secrets.choices(f).len() > 1 {
        return Err("two devices changed this. Set it again with vault edit to keep one".into());
    }
    let secret = entry.secrets.get(f).and_then(Value::as_text);
    let secret = secret
        .filter(|t| !t.is_empty())
        .ok_or("there is nothing to copy")?;
    vault_clip::openvault::start(to, secret.as_bytes())?.finish()?;
    println!(
        "OpenVault has a copy of “{}” as {to}. Changing it here won't change it there.",
        entry.summary.text(field::TITLE)
    );
    Ok(())
}

/// Names for the fields people can ask for.
const FIELDS: [(&str, u64, &str); 10] = [
    ("password", field::PASSWORD, "Password"),
    (
        "code",
        field::ONE_TIME_CODE,
        "One-time code address (otpauth://…)",
    ),
    (
        "code-address",
        field::ONE_TIME_CODE,
        "One-time code address",
    ),
    ("notes", field::NOTES, "Notes"),
    ("text", field::TEXT, "Text"),
    ("security", field::WIFI_SECURITY, "Security"),
    ("card-name", field::CARD_NAME, "Name on card"),
    ("card-number", field::CARD_NUMBER, "Card number"),
    ("card-expiry", field::CARD_EXPIRY, "Expiry"),
    ("card-code", field::CARD_CODE, "Security code"),
];

#[derive(Default)]
struct Args {
    file: Option<PathBuf>,
    words: Vec<String>,
    from: Option<PathBuf>,
    key_file: Option<PathBuf>,
    title: Option<String>,
    username: Option<String>,
    category: Option<String>,
    network: Option<String>,
    sites: Vec<String>,
    kind: Option<Kind>,
    ask: Vec<u64>,
    show: bool,
    deleted: bool,
    recovery: bool,
    generate: bool,
    help: bool,
    restored: bool,
    yes: bool,
    within: Option<String>,
    owner: bool,
    pieces: Option<u8>,
    on: Option<String>,
    called: Option<String>,
}

fn args() -> Result<Args, Failure> {
    let mut a = Args::default();
    let mut p = lexopt::Parser::from_env();
    while let Some(arg) = p.next()? {
        match arg {
            Value(v) => a.words.push(v.string()?),
            Short('h') | Long("help") => a.help = true,
            Long("file") => a.file = Some(p.value()?.into()),
            Long("from") => a.from = Some(p.value()?.into()),
            Long("key-file") => a.key_file = Some(p.value()?.into()),
            Long("title") => a.title = Some(p.value()?.string()?),
            Long("username") => a.username = Some(p.value()?.string()?),
            Long("category") => a.category = Some(p.value()?.string()?),
            Long("network") => a.network = Some(p.value()?.string()?),
            Long("site") => a.sites.push(p.value()?.string()?),
            Long("kind") => a.kind = Some(kind(&p.value()?.string()?)?),
            Long("password") => a.ask.push(field::PASSWORD),
            Long("notes") => a.ask.push(field::NOTES),
            Long("set") => a.ask.push(named_field(&p.value()?.string()?)?),
            Long("show") => a.show = true,
            Long("deleted") => a.deleted = true,
            Long("recovery") => a.recovery = true,
            Long("generate") => a.generate = true,
            Long("server-was-restored") => a.restored = true,
            Long("yes") => a.yes = true,
            Long("in") => a.within = Some(p.value()?.string()?),
            Long("owner") => a.owner = true,
            Long("on") => a.on = Some(p.value()?.string()?),
            Long("as") => a.called = Some(p.value()?.string()?),
            Long("pieces") => a.pieces = Some(p.value()?.parse()?),
            _ => return Err(arg.unexpected().into()),
        }
    }
    Ok(a)
}

fn kind(name: &str) -> Result<Kind, Failure> {
    Ok(match name {
        "login" => Kind::Login,
        "wifi" | "wi-fi" => Kind::Wifi,
        "card" => Kind::Card,
        "note" => Kind::Note,
        _ => return Err("the kinds are login, wifi, card and note".into()),
    })
}

fn named_field(name: &str) -> Result<u64, Failure> {
    FIELDS
        .iter()
        .find(|(n, ..)| *n == name)
        .map(|(_, f, _)| *f)
        .ok_or_else(|| format!("there is no field called {name}").into())
}

fn vault_file(a: &Args) -> Result<PathBuf, Failure> {
    if let Some(f) = a
        .file
        .clone()
        .or_else(|| std::env::var_os("VAULT_FILE").map(Into::into))
    {
        return Ok(f);
    }
    let folder = |name| std::env::var_os(name).map(PathBuf::from);
    // This computer's own folder, which Windows doesn't copy to others.
    #[cfg(windows)]
    let data = folder("LOCALAPPDATA").filter(|p| p.is_absolute());
    #[cfg(not(windows))]
    let data = folder("XDG_DATA_HOME")
        .filter(|p| p.is_absolute())
        .or_else(|| Some(folder("HOME")?.join(".local/share")));
    Ok(data
        .ok_or("no home folder; use --file")?
        .join("Vault")
        .join("Vault.db"))
}

fn unlock(a: &Args) -> Result<Together, Failure> {
    let path = vault_file(a)?;
    let locked = Locked::open(&path).map_err(|e| match e {
        vault_store::Error::NotFound => format!(
            "there is no vault at {}. Make one with: vault start",
            path.display()
        )
        .into(),
        e => Failure::from(e),
    })?;
    let session = locked
        .unlock(ask::secret("Passphrase")?.as_slice())
        .map_err(|(_, e)| e)?;
    let mut all = Together::new(&path, session)?;
    for (_, s) in all.all_mut() {
        // It's done again next time. Nothing in here may keep the vault closed.
        let _ = s.tidy();
    }
    for s in all.servers() {
        if let Some(why) = s.problem {
            eprintln!("The vault for “{}” isn't open: {why}.", plain(&s.name));
        }
    }
    Ok(all)
}

/// Find one entry by its title, or by part of its title, site or username.
fn find(rows: &[vault_store::Listed<'_>], name: &str) -> Result<EntryId, Failure> {
    let want = name.to_lowercase();
    let exact: Vec<_> = rows
        .iter()
        .filter(|l| l.summary.text(field::TITLE).to_lowercase() == want)
        .collect();
    let found = if exact.is_empty() {
        rows.iter().filter(|l| matches(l.summary, &want)).collect()
    } else {
        exact
    };
    match found[..] {
        [] => Err(format!("nothing matches “{name}”").into()),
        [one] => Ok(one.id),
        _ => {
            let mut all = format!("more than one entry matches “{name}”. Use its number:");
            for l in found {
                all.push_str(&format!("\n  {}  {}", short(l.id), line(l.summary)));
            }
            Err(all.into())
        }
    }
}

/// Enough of an entry's ID to tell it apart.
fn short(id: EntryId) -> String {
    let mut s = String::from("+");
    for b in id.0.iter().take(4) {
        s.push_str(&format!("{b:02x}"));
    }
    s
}

fn pick(rows: &[vault_store::Listed<'_>], words: &[String]) -> Result<EntryId, Failure> {
    let name = words.first().ok_or("which entry? Give its name")?;
    if let Some(l) = rows.iter().find(|l| short(l.id) == *name) {
        return Ok(l.id);
    }
    find(rows, name)
}

fn matches(s: &Summary, want: &str) -> bool {
    [
        field::TITLE,
        field::USERNAME,
        field::CATEGORY,
        field::NETWORK,
    ]
    .into_iter()
    .map(|f| s.text(f))
    .chain(s.sites())
    .any(|t| t.to_lowercase().contains(want))
}

fn line(s: &Summary) -> String {
    let mut parts = vec![s.text(field::TITLE)];
    let sites = s.sites();
    parts.extend([
        s.text(field::USERNAME),
        s.text(field::NETWORK),
        sites.first().copied().unwrap_or_default(),
        s.text(field::CATEGORY),
    ]);
    parts.retain(|p| !p.is_empty());
    plain(&parts.join("  ·  "))
}

/// Other people's text must not reach the terminal as commands to it.
fn plain(text: &str) -> String {
    text.replace(char::is_control, " ")
}

fn list(s: &Together, a: &Args, words: &[String]) -> Outcome {
    let rows = if a.deleted { s.deleted() } else { s.list() };
    let want: Vec<String> = words.iter().map(|w| w.to_lowercase()).collect();
    let names = shared::labels(s);
    let mut out = io::stdout().lock();
    for l in rows {
        if want.iter().all(|w| matches(l.summary, w)) {
            let choice = if s.with(l.id)?.needs_choice(l.id)? {
                "  (choose a value)"
            } else {
                ""
            };
            let within = names.get(&l.vault).map_or("", String::as_str);
            writeln!(out, "{}  {}{within}{choice}", short(l.id), line(l.summary))?;
        }
    }
    let unreadable: usize = s.all().map(|(_, s)| s.unreadable().len()).sum();
    if unreadable > 0 {
        eprintln!(
            "A newer version of Vault is needed for {}.",
            entries(unreadable)
        );
    }
    shared::warn(s);
    Ok(())
}

/// What people mean by an entry's secret.
const fn main_name(kind: Kind) -> &'static str {
    match kind {
        Kind::Note => "text",
        Kind::Card => "card-number",
        _ => "password",
    }
}

/// Print a secret with --show, or copy it.
fn hand_over(a: &Args, text: &str) -> Outcome {
    if a.show {
        writeln!(io::stdout().lock(), "{text}")?;
    } else {
        clip::copy(&std::env::current_exe()?, text.as_bytes())?;
        eprintln!(
            "Copied. It leaves the clipboard in {} seconds.",
            clip::SECONDS
        );
    }
    Ok(())
}

fn get(s: &mut Together, a: &Args, words: &[String]) -> Outcome {
    let id = pick(&s.list(), words)?;
    let entry = s.entry(id)?;
    let what = words
        .get(1)
        .map_or(main_name(entry.summary.kind()), String::as_str);
    if what == "username" {
        println!("{}", entry.summary.text(field::USERNAME));
        return Ok(());
    }
    if what == "earlier" {
        if !a.show {
            return Err("earlier passwords are only printed: add --show".into());
        }
        let mut out = io::stdout().lock();
        for old in entry.secrets.earlier(field::PASSWORD) {
            writeln!(out, "{}", old.value.as_text().unwrap_or_default())?;
        }
        return Ok(());
    }
    let f = named_field(what)?;
    let counts = what == "code"
        && onetime::recipe(&entry.secrets)
            .is_some_and(|r| matches!(r.moves, onetime::Moves::Count(_)));
    if counts {
        // Each use takes the next one, so that the site's count is kept.
        return hand_over(a, &s.with_mut(id)?.next_code(id)?);
    }
    let choices = entry.secrets.choices(f);
    let two = choices.len() > 1;
    let values: Vec<&Value> = if two {
        choices.iter().map(|c| &c.value).collect()
    } else {
        entry.secrets.get(f).into_iter().collect()
    };
    if two {
        eprintln!("Two devices changed this. Set it again with vault edit to keep one:");
        if !a.show {
            return Err("add --show to see both".into());
        }
    }
    let mut any = false;
    for v in values {
        let mut text = Zeroizing::new(v.as_text().unwrap_or_default().to_owned());
        any = true;
        if what == "code" {
            let now = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)?
                .as_secs();
            text = onetime::code(&text, now)
                .ok_or("this kind of one-time code isn't known")?
                .digits;
        }
        hand_over(a, &text)?;
    }
    if any {
        Ok(())
    } else {
        Err(format!("this entry has no {what}").into())
    }
}

/// Everything asked for on the command line, gathered before the change.
fn asked(a: &Args) -> Result<Vec<(u64, Value)>, Failure> {
    let mut v = Vec::new();
    for f in &a.ask {
        let name = FIELDS
            .iter()
            .find(|(_, n, _)| n == f)
            .map_or("Value", |(.., l)| l);
        let value = if matches!(*f, field::NOTES | field::TEXT) {
            ask::text(name)?
        } else {
            ask::value(ask::new_secret(name)?)?
        };
        v.push((*f, value));
    }
    if a.generate {
        v.push((field::PASSWORD, generate::words()?));
    }
    Ok(v)
}

fn apply(a: &Args, e: &mut Editor, secrets: Vec<(u64, Value)>) {
    for (f, v) in [
        (field::TITLE, &a.title),
        (field::USERNAME, &a.username),
        (field::CATEGORY, &a.category),
        (field::NETWORK, &a.network),
    ] {
        if let Some(v) = v {
            e.set_text(f, v);
        }
    }
    if let Some(k) = a.kind {
        e.set_kind(k);
    }
    if !a.sites.is_empty() {
        e.set_sites(&a.sites);
    }
    for (f, v) in secrets {
        e.set(f, v);
    }
}

/// "1 entry", "2 entries".
pub(crate) fn entries(n: usize) -> String {
    format!("{n} {}", if n == 1 { "entry" } else { "entries" })
}

fn add(s: &mut Together, mut a: Args) -> Outcome {
    let name = a.words.get(1).cloned().ok_or("what should it be called?")?;
    let kind = a.kind.unwrap_or(Kind::Login);
    a.kind = Some(kind);
    a.title = Some(name);
    match kind {
        Kind::Login if !a.ask.contains(&field::PASSWORD) => a.generate = true,
        Kind::Wifi if !a.ask.contains(&field::PASSWORD) => a.ask.insert(0, field::PASSWORD),
        Kind::Note if !a.ask.contains(&field::TEXT) => a.ask.push(field::TEXT),
        Kind::Card if !a.ask.contains(&field::CARD_NUMBER) => a.ask.insert(0, field::CARD_NUMBER),
        _ => {}
    }
    // A wrong name should be found before anything is typed.
    let vault = match &a.within {
        Some(name) => shared::pick(s, &a, name)?.1.id,
        None => s.at(server::which(s, &a)?)?.default_vault()?,
    };
    let secrets = asked(&a)?;
    let made = a.generate;
    let done = s.with_vault(vault)?.add(vault, |e| apply(&a, e, secrets))?;
    println!("Added {}.", short(done.entry));
    if made {
        println!(
            "It has a new password. Copy it with: vault get {}",
            short(done.entry)
        );
    }
    Ok(())
}

fn edit(s: &mut Together, a: &Args) -> Outcome {
    let id = pick(&s.list(), a.words.get(1..).unwrap_or_default())?;
    let secrets = asked(a)?;
    match s.with_mut(id)?.edit(id, |e| apply(a, e, secrets))? {
        Some(_) => println!("Changed."),
        None => println!("Nothing changed. See vault --help for what edit can change."),
    }
    Ok(())
}

fn import(s: &mut Together, a: &Args) -> Outcome {
    let path = Path::new(a.words.get(1).ok_or("which file?")?);
    let file = Zeroizing::new(std::fs::read(path)?);
    let place = server::which(s, a)?;
    let s = s.at_mut(place)?;
    let vault = s.default_vault()?;
    let read = if codes::is(&file) {
        codes::read(core::str::from_utf8(&file)?)?
    } else if keepass::is(&file) {
        let password = ask::secret("KeePass password")?;
        let password = core::str::from_utf8(password.as_slice())?;
        let key = a.key_file.as_ref().map(std::fs::read).transpose()?;
        keepass::read(&file, password, key.as_deref(), vault)?
    } else {
        csv::read(&file, vault)?
    };
    let done = read.import(s)?;
    println!("Added {}. Already here: {}.", done.added, done.already);
    if done.notes.is_empty() {
        println!("Everything in the file came along.");
    } else {
        println!("Not everything came along:");
        for n in done.notes {
            println!("  {}", n.replace(char::is_control, " "));
        }
    }
    if path
        .extension()
        .is_some_and(|e| e.eq_ignore_ascii_case("csv"))
    {
        println!("The CSV file isn't encrypted. Delete it once you've checked the entries.");
    } else if codes::is(&file) {
        println!("Anyone with that file can make your codes. Delete it once you've checked them.");
    }
    Ok(())
}

fn export(s: &Together, a: &Args, words: &[String]) -> Outcome {
    let path = Path::new(words.first().ok_or("write to which file?")?);
    if path.exists() {
        return Err(format!("{} already exists", path.display()).into());
    }
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default();
    match ext.to_lowercase().as_str() {
        "kdbx" => {
            let password = ask::new_secret("Password for the KeePass file")?;
            if password.is_empty() {
                return Err("a KeePass file needs a password".into());
            }
            save(
                path,
                &keepass::write(s, core::str::from_utf8(password.as_slice())?)?,
            )?;
        }
        "csv" => {
            eprintln!("Anyone who gets a CSV file can read every password in it.");
            if ask::is_terminal() && !ask::yes("Write it anyway?")? {
                return Err("nothing was written".into());
            }
            save(path, &csv::write(s)?)?;
        }
        "vaultcopy" => {
            save(path, &s.at(server::which(s, a)?)?.saved_copy()?)?;
            if a.on.is_none() && s.servers().len() > 1 {
                eprintln!("A saved copy is of one server. For another, add: --on NAME");
            }
        }
        _ => return Err("the file's name must end in .kdbx, .csv or .vaultcopy".into()),
    }
    println!("Wrote {}.", path.display());
    Ok(())
}

fn check(all: &Together) -> Outcome {
    let mut r = vault_store::session::Report::default();
    for (_, s) in all.all() {
        let one = s.check()?;
        r.entries += one.entries;
        r.revisions += one.revisions;
        r.statements += one.statements;
        r.problems.extend(one.problems);
    }
    println!(
        "Checked {}, {} changes and {} statements.",
        entries(r.entries),
        r.revisions,
        r.statements
    );
    if r.problems.is_empty() {
        println!("Everything is as it was signed.");
        return Ok(());
    }
    for p in &r.problems {
        println!("  {p}");
    }
    Err("this vault has problems".into())
}

fn open(a: &Args) -> Outcome {
    let file = std::fs::read(a.words.get(1).ok_or("open which saved copy?")?)?;
    let s = if a.recovery {
        let typed = ask::secret("Recovery code")?;
        let code = read_recovery_code(core::str::from_utf8(typed.as_slice())?)?;
        Session::open_copy(&file, &CopyKey::Recovery(code.as_slice()))?
    } else {
        let typed = ask::secret("Passphrase")?;
        Session::open_copy(&file, &CopyKey::Passphrase(typed.as_slice()))?
    };
    let mut s = Together::from(s);
    let rest = a.words.get(3..).unwrap_or_default();
    match a.words.get(2).map_or("list", String::as_str) {
        "list" => list(&s, a, rest),
        "get" => get(&mut s, a, rest),
        "export" => export(&s, a, rest),
        "check" => check(&s),
        other => Err(format!("a saved copy can only be read, so there is no {other}").into()),
    }
}

fn new_passphrase() -> Result<vault_model::Blob, Failure> {
    let p = ask::new_secret("New passphrase")?;
    if p.is_empty() {
        return Err("a passphrase can't be empty".into());
    }
    Ok(p)
}

/// What to call this computer in the list of devices.
fn computer_name() -> String {
    let name = std::fs::read_to_string("/etc/hostname").unwrap_or_default();
    match name.trim() {
        "" => "This computer".to_owned(),
        n => n.to_owned(),
    }
}

fn start(a: &Args) -> Outcome {
    let path = vault_file(a)?;
    if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
        std::fs::create_dir_all(dir)?;
    }
    let name = &computer_name();
    if let Some(from) = &a.from {
        let file = std::fs::read(from)?;
        let typed = ask::secret("Recovery code")?;
        let code = read_recovery_code(core::str::from_utf8(typed.as_slice())?)?;
        let p = new_passphrase()?;
        let cost = Cost::calibrate()?;
        let s = Session::restore_copy(&path, &file, code.as_slice(), p.as_slice(), name, cost)?;
        println!(
            "Brought back {} to {}.",
            entries(s.list().len()),
            path.display()
        );
        println!("If they were on a server, connect to it again with: vault reconnect ADDRESS");
        return Ok(());
    }
    let p = new_passphrase()?;
    Session::create(&path, p.as_slice(), name, Cost::calibrate()?)?;
    println!("Started a vault at {}.", path.display());
    println!("If you lose this computer or forget the passphrase, only a recovery code and a");
    println!("saved copy kept somewhere else can bring it back:");
    println!("  vault recovery-code");
    println!("  vault export Vault.vaultcopy");
    Ok(())
}

fn run() -> Outcome {
    let a = args()?;
    let command = a.words.first().map_or("help", String::as_str).to_owned();
    if a.help || command == "help" {
        print!("{HELP}");
        return Ok(());
    }
    clip::protect_process()?;
    let rest = a.words.get(1..).unwrap_or_default();
    match command.as_str() {
        clip::HOLD => clip::hold(),
        clip::READ => clip::read(),
        "start" => start(&a),
        "open" => open(&a),
        "generate" => {
            println!("{}", generate::words()?.as_text().unwrap_or_default());
            Ok(())
        }
        "list" | "ls" => list(&unlock(&a)?, &a, rest),
        "get" => get(&mut unlock(&a)?, &a, rest),
        "export" => export(&unlock(&a)?, &a, rest),
        "check" => check(&unlock(&a)?),
        "add" => add(&mut unlock(&a)?, a),
        "edit" => edit(&mut unlock(&a)?, &a),
        "import" => import(&mut unlock(&a)?, &a),
        "rm" => {
            let mut s = unlock(&a)?;
            let id = pick(&s.list(), rest)?;
            s.with_mut(id)?.delete(id)?;
            println!(
                "Deleted. Bring it back within 30 days with: vault undelete {}",
                short(id)
            );
            Ok(())
        }
        "undelete" => {
            let mut s = unlock(&a)?;
            let id = pick(&s.deleted(), rest)?;
            s.with_mut(id)?.restore(id)?;
            println!("It's back.");
            Ok(())
        }
        "recovery-code" => {
            let mut s = unlock(&a)?;
            let s = server::on(&mut s, &a)?;
            let mut line = server::line(s)?;
            println!("{}", *s.add_recovery_code(server::wire(&mut line))?);
            eprintln!("Write this down and keep it away from this computer. It isn't shown again.");
            eprintln!("Older saved copies don't know this code, so make a new one.");
            Ok(())
        }
        "passphrase" => {
            let mut s = unlock(&a)?;
            let p = new_passphrase()?;
            s.set_passphrase(p.as_slice(), Cost::calibrate()?)?;
            println!("Changed. Saved copies made before still open with the old one.");
            Ok(())
        }
        "join" => server::join(&mut unlock(&a)?, &a),
        "sign-in" => server::sign_in(&mut unlock(&a)?, &a, rest),
        "reconnect" => {
            let mut s = unlock(&a)?;
            server::reconnect(server::on(&mut s, &a)?, &a, rest)
        }
        "server-moved" => server::moved(&mut unlock(&a)?, &a, rest),
        "sync" => server::sync_all(&mut unlock(&a)?, &a),
        "pair" => server::pair(&a, rest),
        "recover" => server::recover(&a, rest),
        "servers" => server::servers(&unlock(&a)?),
        "rename-server" => server::rename(&mut unlock(&a)?, rest),
        "leave" => server::leave(&mut unlock(&a)?, &a, rest),
        "bring-servers" => server::bring(&mut unlock(&a)?, rest),
        "allow" => {
            let mut s = unlock(&a)?;
            server::allow(server::on(&mut s, &a)?, a.yes)
        }
        "devices" => server::devices(&unlock(&a)?, &a),
        "openvault" => {
            if vault_clip::openvault::tool().is_none() {
                return Err(
                    "vaultctl isn't set up on this computer. OpenVault's own guide says how".into(),
                );
            }
            openvault(&unlock(&a)?, rest)
        }
        "send" => server::send(&mut unlock(&a)?, a.yes, rest),
        "me" => {
            let mut s = unlock(&a)?;
            shared::me(server::on(&mut s, &a)?)
        }
        "vaults" => shared::vaults(&unlock(&a)?),
        "new-vault" => shared::new(&mut unlock(&a)?, &a, rest),
        "share" => shared::share(&mut unlock(&a)?, &a, rest),
        "unshare" => shared::unshare(&mut unlock(&a)?, &a, rest),
        "rename-vault" => shared::rename(&mut unlock(&a)?, &a, rest),
        "move" => shared::move_entry(&mut unlock(&a)?, &a, rest),
        "company-recovery" => shared::company(&a, rest),
        "remove-device" => {
            let mut s = unlock(&a)?;
            server::remove(server::on(&mut s, &a)?, rest)
        }
        other => Err(format!("there is no command called {other}. See vault --help").into()),
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("vault: {e}");
            ExitCode::FAILURE
        }
    }
}
