//! Runs the real command, with KeePassXC as the judge of KeePass files.
//! All data is invented.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic
)]

use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use vault_model::Value;
use vault_store::session::sync::Wire;

const PASS: &str = "invented passphrase";

fn run(
    program: &str,
    dir: &Path,
    args: &[&str],
    input: &(impl AsRef<[u8]> + ?Sized),
) -> (bool, String) {
    let mut c = Command::new(program)
        .args(args)
        .current_dir(dir)
        .env("VAULT_FILE", dir.join("v.db"))
        .env("LC_ALL", "C.UTF-8")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap_or_else(|e| panic!("{program}: {e}"));
    // A command that fails early may not read it all.
    let _ = c.stdin.take().unwrap().write_all(input.as_ref());
    let o = c.wait_with_output().unwrap();
    let mut out = String::from_utf8(o.stdout).unwrap();
    if !o.status.success() {
        out.push_str(&String::from_utf8_lossy(&o.stderr));
    }
    (o.status.success(), out)
}

struct Vault(tempfile::TempDir);

impl Vault {
    fn new() -> Self {
        let v = Self(tempfile::tempdir().unwrap());
        v.ok(&["start"], PASS);
        v
    }

    fn try_it(&self, args: &[&str], input: &(impl AsRef<[u8]> + ?Sized)) -> (bool, String) {
        run(env!("CARGO_BIN_EXE_vault"), self.0.path(), args, input)
    }

    fn ok(&self, args: &[&str], input: &str) -> String {
        let (ok, out) = self.try_it(args, input);
        assert!(ok, "vault {args:?}: {out}");
        out
    }

    fn unlocked(&self, args: &[&str], more: &str) -> String {
        self.ok(args, &format!("{PASS}\n{more}"))
    }

    fn keepassxc(&self, args: &[&str], input: &str) -> String {
        let (ok, out) = run("keepassxc-cli", self.0.path(), args, input);
        assert!(ok, "keepassxc-cli {args:?}: {out}");
        out
    }
}

fn have_keepassxc() -> bool {
    let have = Command::new("keepassxc-cli").arg("-v").output().is_ok();
    assert!(
        have || std::env::var_os("CI").is_none() || !cfg!(target_os = "linux"),
        "CI must have KeePassXC"
    );
    have
}

#[test]
fn a_day_at_the_command_line() {
    let v = Vault::new();
    let args = [
        "add",
        "Example Bank",
        "--username",
        "ada",
        "--site",
        "bank.example",
    ];
    assert!(v.unlocked(&args, "").contains("new password"));
    let made = v.unlocked(&["get", "bank", "--show"], "");
    assert_eq!(made.trim().split('-').count(), 5);
    v.unlocked(
        &["add", "Home", "--kind", "wifi", "--network", "attic"],
        "invented-wifi\n",
    );
    assert_eq!(
        v.unlocked(&["get", "attic", "--show"], ""),
        "invented-wifi\n"
    );
    v.unlocked(
        &["add", "Safe", "--kind", "note"],
        "first line\nsecond line\n",
    );
    assert_eq!(
        v.unlocked(&["get", "Safe", "--show"], ""),
        "first line\nsecond line\n"
    );
    v.unlocked(&["edit", "bank", "--password"], "typed-by-hand\n");
    assert_eq!(
        v.unlocked(&["get", "bank", "--show"], ""),
        "typed-by-hand\n"
    );
    assert_eq!(v.unlocked(&["get", "bank", "earlier", "--show"], ""), made);
    assert_eq!(v.unlocked(&["list"], "").lines().count(), 3);
    assert_eq!(v.unlocked(&["list", "ada"], "").lines().count(), 1);
    v.unlocked(&["rm", "bank"], "");
    assert_eq!(v.unlocked(&["list"], "").lines().count(), 2);
    v.unlocked(&["undelete", "bank"], "");
    assert_eq!(
        v.unlocked(&["get", "bank", "--show"], ""),
        "typed-by-hand\n"
    );
    assert!(v.unlocked(&["check"], "").contains("as it was signed"));
    let (ok, out) = v.try_it(&["list"], "wrong");
    assert!(!ok && out.contains("doesn't open"), "{out}");

    // A saved copy opens alone, and brings everything back.
    let code = v.unlocked(&["recovery-code"], "");
    v.unlocked(&["export", "c.vaultcopy"], "");
    assert!(
        !v.try_it(&["export", "c.vaultcopy"], PASS).0,
        "wrote over a file"
    );
    let copy = ["open", "c.vaultcopy", "get", "bank", "--show"];
    assert_eq!(v.ok(&copy, PASS), "typed-by-hand\n");
    let copy = ["open", "c.vaultcopy", "--recovery", "check"];
    assert!(v.ok(&copy, &code).contains("as it was signed"));
    std::fs::remove_file(v.0.path().join("v.db")).unwrap();
    v.ok(
        &["start", "--from", "c.vaultcopy"],
        &format!("{}\nanother one\n", code.trim()),
    );
    assert_eq!(
        v.ok(&["get", "bank", "--show"], "another one"),
        "typed-by-hand\n"
    );
    v.ok(&["passphrase"], "another one\nthird one\n");
    assert!(!v.try_it(&["list"], "another one").0);
    assert_eq!(v.ok(&["list"], "third one").lines().count(), 3);
}

/// PowerShell can put an invisible mark in front, and ends lines its own way.
#[test]
fn what_powershell_pipes_is_what_was_typed() {
    let v = Vault(tempfile::tempdir().unwrap());
    v.ok(&["start"], &format!("\u{feff}{PASS}\r\n{PASS}\r\n"));
    v.ok(&["check"], PASS);
    v.ok(&["check"], &format!("\u{feff}{PASS}\r\n"));
    assert!(!v.try_it(&["check"], "\u{feff}").0);
    v.unlocked(&["add", "Boiler", "--notes"], "first\r\nsecond, grün\r\n");
    let notes = v.unlocked(&["get", "Boiler", "notes", "--show"], "");
    assert_eq!(notes, "first\nsecond, grün\n");
}

/// What cmd pipes on a German computer. A vault made with it would never open
/// for anyone who types the same words.
#[test]
fn a_new_passphrase_is_text() {
    let v = Vault(tempfile::tempdir().unwrap());
    let old = b"gr\x81n und blau\r\n";
    let (ok, why) = v.try_it(&["start"], old);
    assert!(!ok && why.contains("UTF-8"), "{why}");
    assert!(!v.0.path().join("v.db").exists());
    v.ok(&["start"], "grün und blau");
    assert!(!v.try_it(&["check"], old).0);
    v.ok(&["check"], "grün und blau\r\n");
}

#[test]
fn csv_in_and_out() {
    let v = Vault::new();
    let csv = "\u{feff}name,url,username,password,note,PIN\n\
        Shop,https://shop.example/,ada,\"has \"\"quotes\"\", and comma\",\"two\nlines\",1234\n\
        Shop,https://shop.example/,ada,\"has \"\"quotes\"\", and comma\",\"two\nlines\",1234\n\
        ,https://only-site.example,bo,x,,\n";
    std::fs::write(v.0.path().join("in.csv"), csv).unwrap();
    let out = v.unlocked(&["import", "in.csv"], "");
    assert!(out.contains("Added 3") && out.contains("“PIN”"), "{out}");
    assert!(
        v.unlocked(&["import", "in.csv"], "")
            .contains("Added 0. Already here: 3")
    );
    assert_eq!(v.unlocked(&["get", "only-site", "--show"], ""), "x\n");
    v.unlocked(&["export", "out.csv"], "");
    // Its own file reads back the same into another vault.
    let w = Vault::new();
    std::fs::copy(v.0.path().join("out.csv"), w.0.path().join("in.csv")).unwrap();
    assert!(w.unlocked(&["import", "in.csv"], "").contains("Added 3"));
    let id = w.unlocked(&["list", "shop"], "")[..9].to_owned();
    assert_eq!(
        w.unlocked(&["get", &id, "--show"], ""),
        "has \"quotes\", and comma\n"
    );
    assert_eq!(
        w.unlocked(&["get", &id, "notes", "--show"], ""),
        "two\nlines\nPIN: 1234\n"
    );
}

#[test]
fn keepass_in_and_out_judged_by_keepassxc() {
    if !have_keepassxc() {
        return;
    }
    let v = Vault::new();
    let kp = "invented keepass";
    let xml = include_str!("keepass.xml");
    std::fs::write(v.0.path().join("in.xml"), xml).unwrap();
    v.keepassxc(
        &["import", "-p", "in.xml", "in.kdbx"],
        &format!("{kp}\n{kp}\n"),
    );
    std::fs::write(v.0.path().join("a.txt"), "attached").unwrap();
    v.keepassxc(
        &["attachment-import", "in.kdbx", "Web/Mail", "a.txt", "a.txt"],
        kp,
    );
    let before = std::fs::read(v.0.path().join("in.kdbx")).unwrap();

    let (ok, out) = v.try_it(&["import", "in.kdbx"], &format!("{PASS}\nwrong"));
    assert!(!ok && out.contains("password doesn't open"), "{out}");
    let out = v.unlocked(&["import", "in.kdbx"], kp);
    assert!(out.contains("Added 4"), "{out}");
    for note in [
        "attachments of “Mail”",
        "Extra fields of “Mail”",
        "1 entry in the recycle bin",
    ] {
        assert!(out.contains(note), "{note}: {out}");
    }
    assert!(
        v.unlocked(&["import", "in.kdbx"], kp)
            .contains("Added 0. Already here: 4")
    );
    assert_eq!(std::fs::read(v.0.path().join("in.kdbx")).unwrap(), before);
    assert_eq!(v.unlocked(&["get", "Mail", "--show"], ""), "p<&>\"ss ü\n");
    assert_eq!(
        v.unlocked(&["get", "Mail", "earlier", "--show"], ""),
        "second\nfirst\n"
    );
    assert!(
        v.unlocked(&["get", "Mail", "notes", "--show"], "")
            .contains("Badge: 77")
    );
    assert!(v.unlocked(&["list", "Forum"], "").contains("Web / Deep"));
    assert_eq!(
        v.unlocked(&["get", "Only text", "--show"], ""),
        "just words\n"
    );
    v.unlocked(
        &["add", "Visa", "--kind", "card", "--set", "card-code"],
        "4000 0000\n123\n",
    );

    // Out again: KeePassXC opens it and agrees on every value.
    v.unlocked(&["export", "out.kdbx"], &format!("{kp}\n"));
    let names = v.keepassxc(&["ls", "-R", "-f", "out.kdbx"], kp);
    assert!(names.contains("Web/Mail"), "{names}");
    let show =
        |field: &str, entry: &str| v.keepassxc(&["show", "-s", "-a", field, "out.kdbx", entry], kp);
    assert_eq!(show("Password", "Web/Mail"), "p<&>\"ss ü\n");
    assert_eq!(show("UserName", "Web/Mail"), "ada@mail.example\n");
    assert_eq!(show("URL", "Web/Mail"), "https://mail.example\n");
    assert_eq!(show("KP2A_URL", "Web/Mail"), "https://webmail.example\n");
    assert_eq!(show("Card number", "Visa"), "4000 0000\n");
    assert_eq!(show("Notes", "Only text"), "just words\n");
    let code = |f: &str| v.keepassxc(&["show", "-t", f, "Web/Mail"], kp);
    // Codes change every 30 seconds, so allow one change between the two.
    assert!((0..3).any(|_| code("in.kdbx") == code("out.kdbx")));
    // Ours is the same code, worked out by our own core.
    let ours = || v.unlocked(&["get", "Mail", "code", "--show"], "");
    assert!((0..3).any(|_| ours() == code("in.kdbx")));
    let back = v.keepassxc(&["export", "-f", "xml", "out.kdbx"], kp);
    assert!(
        back.contains("<Value ProtectInMemory=\"True\">second</Value>"),
        "{back}"
    );

    // KeePassXC can change it and save it again.
    v.keepassxc(&["edit", "-u", "changed", "out.kdbx", "Web/Mail"], kp);

    // And a fresh vault reads our own export without losing a kind or field.
    let w = Vault::new();
    std::fs::copy(v.0.path().join("out.kdbx"), w.0.path().join("out.kdbx")).unwrap();
    let out = w.unlocked(&["import", "out.kdbx"], kp);
    assert!(
        out.contains("Added 5") && out.contains("Everything in the file"),
        "{out}"
    );
    assert_eq!(
        w.unlocked(&["get", "Visa", "card-code", "--show"], ""),
        "123\n"
    );
    assert_eq!(
        w.unlocked(&["get", "Mail", "earlier", "--show"], ""),
        "second\nfirst\n"
    );
}

/// Needs the real server; see `core/sync/tests/real_server.rs`.
/// A real server, with a database of its own.
struct Serving {
    child: std::process::Child,
    dir: String,
    at: String,
}

impl Serving {
    fn start(offset: u32) -> Option<Self> {
        let Some(script) = std::env::var_os("VAULT_SERVER_TEST") else {
            eprintln!("SKIPPED: VAULT_SERVER_TEST isn't set");
            return None;
        };
        let port = 19000 + std::process::id() % 900 + offset;
        let mut child = Command::new(&script)
            .arg(port.to_string())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let mut dir = String::new();
        BufReader::new(child.stdout.take().unwrap())
            .read_line(&mut dir)
            .unwrap();
        Some(Self {
            child,
            dir: dir.trim().to_owned(),
            at: format!("http://127.0.0.1:{port}"),
        })
    }
    fn invite(&self) -> String {
        let bin = Path::new(env!("CARGO_MANIFEST_DIR")).join("../server/build/vaultserver");
        let db = format!("host={} user=vault dbname=postgres", self.dir);
        let o = Command::new(bin)
            .arg("invite")
            .env("ARLEN_DATABASE_URL", db)
            .output()
            .unwrap();
        let link = String::from_utf8(o.stdout).unwrap();
        link.replace("https://localhost", &self.at)
    }
    fn stop(&mut self) {
        if self.child.stdin.take().is_some() {
            self.child.wait().unwrap();
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }
}

impl Drop for Serving {
    fn drop(&mut self) {
        self.stop();
    }
}

#[test]
fn sharing_and_company_recovery_at_the_command_line() {
    let Some(server) = Serving::start(1000) else {
        return;
    };
    let [ann, bo, cy] = [Vault::new(), Vault::new(), Vault::new()];
    for v in [&ann, &bo, &cy] {
        v.unlocked(&["join"], &server.invite());
    }
    let bos = bo.unlocked(&["me"], "");
    assert_eq!(bos.trim().len(), 24);
    ann.unlocked(&["add", "Mine", "--password"], "invented-1\n");
    ann.unlocked(&["new-vault", "Family"], "");
    let no = |v: &Vault, args: &[&str], more: &str, want: &str| {
        let (ok, why) = v.try_it(args, &format!("{PASS}\n{more}"));
        assert!(!ok && why.contains(want), "{args:?}: {why}");
    };
    no(&ann, &["new-vault", "family"], "", "already");
    no(&ann, &["share", "private", "Bo"], &bos, "yours alone");
    no(
        &ann,
        &["share", "Family", "Bo", "--yes"],
        "x\n",
        "whole code",
    );
    let wrong = "AAAA-AAAA-AAAA-AAAA-AAAA\n";
    no(&ann, &["share", "Family", "Bo", "--yes"], wrong, "nobody");
    ann.unlocked(&["share", "Family", "Bo", "--yes"], &bos);
    no(&ann, &["add", "Door", "--in", "Famly"], "", "no vault");
    let door = ["add", "Door", "--in", "Family", "--password"];
    ann.unlocked(&door, "invented-2\n");
    ann.unlocked(&["move", "Mine", "Family"], "");
    ann.unlocked(&["add", "Mail", "--password"], "invented-3\n");
    ann.unlocked(&["sync"], "");
    bo.unlocked(&["sync"], "");
    let list = bo.unlocked(&["list"], "");
    assert!(list.contains("Door  [Family]") && list.contains("Mine  [Family]"));
    assert!(!list.contains("Mail"));
    assert_eq!(bo.unlocked(&["get", "Mine", "--show"], ""), "invented-1\n");
    no(
        &bo,
        &["share", "Family", "Cy", "--yes"],
        &cy.unlocked(&["me"], ""),
        "only an owner",
    );
    let who = ann.unlocked(&["vaults"], "");
    assert!(
        who.contains("Family  2 entries") && who.contains("you: owner"),
        "{who}"
    );
    assert!(
        who.contains(&format!("Bo ({}): member", bos.trim())),
        "{who}"
    );
    ann.unlocked(&["rename-vault", "Family", "Home"], "");
    let seen = ann.unlocked(&["unshare", "Home", "Bo"], "");
    assert!(seen.contains("Door") && seen.contains("Mine"), "{seen}");
    bo.unlocked(&["sync"], "");
    assert!(bo.unlocked(&["vaults"], "").contains("no longer in it"));

    // The company's pieces, and what they do when Ann is gone.
    let begin = ["company-recovery", "start", &server.at];
    let (ok, said) = ann.try_it(&begin, &server.invite());
    assert!(ok, "{said}");
    let part = |what: &str| -> Vec<String> {
        let rows = said.lines().filter_map(|l| l.strip_prefix(what));
        rows.map(|l| l.trim().to_owned()).collect()
    };
    let (code, pieces) = (&part("Code ")[0], part("Piece "));
    assert_eq!(pieces.len(), 3);
    let allow = ["share", "private", "Company", "--recovery", "--yes"];
    ann.unlocked(&allow, &format!("{code}\n"));
    assert!(ann.unlocked(&["vaults"], "").contains("company recovery"));
    let (anns, cys) = (ann.unlocked(&["me"], ""), cy.unlocked(&["me"], ""));
    let rescue = ["company-recovery", "use", &server.at, "--yes"];
    let with = |a: &str, b: &str| {
        let typed = format!("{code}\n{a}\n{b}\n{anns}{cys}");
        ann.try_it(&rescue, &typed)
    };
    let (ok, why) = with(&pieces[1], &pieces[1]);
    assert!(!ok && why.contains("don't belong together"), "{why}");
    let (ok, why) = with(&pieces[1], &pieces[0][1..]);
    assert!(!ok && why.contains("isn't a whole piece"), "{why}");
    let (ok, said) = with(&pieces[2], &pieces[0]);
    assert!(ok && said.contains("they are in"), "{said}");
    cy.unlocked(&["sync"], "");
    assert_eq!(cy.unlocked(&["get", "Mail", "--show"], ""), "invented-3\n");
    ann.unlocked(&["sync"], "");
    let who = ann.unlocked(&["vaults"], "");
    assert!(who.contains("owner, let in by company recovery"), "{who}");
}

#[test]
fn two_computers_and_a_server_at_the_command_line() {
    let Some(mut server) = Serving::start(0) else {
        return;
    };
    let at = server.at.clone();
    let invite = server.invite();

    let a = Vault::new();
    a.unlocked(&["add", "Mail", "--password"], "invented-1\n");
    assert!(a.unlocked(&["join"], &invite).contains("Sent 2"));
    let (ok, why) = a.try_it(&["join"], &format!("{PASS}\n{invite}"));
    assert!(!ok && why.contains("already uses"), "{why}");

    // The new computer shows a code, and the first one types it.
    let b = tempfile::tempdir().unwrap();
    let mut pair = Command::new(env!("CARGO_BIN_EXE_vault"))
        .args(["pair", &at])
        .env("VAULT_FILE", b.path().join("v.db"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    pair.stdin
        .take()
        .unwrap()
        .write_all(format!("{PASS}\n").as_bytes())
        .unwrap();
    let mut out = BufReader::new(pair.stdout.take().unwrap()).lines();
    let code = out.next().unwrap().unwrap();
    let (ok, why) = a.try_it(&["allow"], &format!("{PASS}\nAAAA-AAAA-AAAA-AAAA-AAAA\n"));
    assert!(!ok && why.contains("no device is waiting"), "{why}");
    a.unlocked(&["allow", "--yes"], &format!("{code}\n"));
    assert_eq!(out.next().unwrap().unwrap(), "This computer has 1 entry.");
    assert!(pair.wait().unwrap().success());
    let b = Vault(b);
    assert_eq!(b.unlocked(&["get", "Mail", "--show"], ""), "invented-1\n");
    b.unlocked(&["add", "Bank", "--password"], "invented-2\n");
    assert!(
        b.unlocked(&["devices"], "")
            .contains("Waiting to be sent: 1")
    );
    b.unlocked(&["sync"], "");
    a.unlocked(&["sync"], "");
    assert_eq!(a.unlocked(&["get", "Bank", "--show"], ""), "invented-2\n");

    // A third computer comes back from a saved copy, after the list of computers
    // changed: the first one is removed by name.
    let code = a.unlocked(&["recovery-code"], "");
    let copy = a.0.path().join("c.vaultcopy");
    a.unlocked(&["export", copy.to_str().unwrap()], "");
    b.unlocked(&["sync"], "");
    let names = b.unlocked(&["devices"], "");
    let other = |l: &&str| l.starts_with('+') && !l.contains("(this") && !l.contains("Recovery");
    let other = names.lines().find(other).unwrap();
    let (other, name) = other.split_once("  ").unwrap();
    let c = Vault(tempfile::tempdir().unwrap());
    let (ok, why) = c.try_it(
        &["start", "--from", copy.to_str().unwrap()],
        &format!("{code}{PASS}\n"),
    );
    assert!(ok, "{why}");
    c.unlocked(&["add", "Phone", "--password"], "invented-3\n");
    // Both computers in this test have this machine's name.
    let (ok, why) = b.try_it(&["remove-device", name], &format!("{PASS}\n"));
    assert!(!ok && why.contains("2 are called"), "{why}");
    b.unlocked(&["remove-device", other], "");
    let names = b.unlocked(&["devices"], "");
    assert!(names.contains("Recovery code") && names.contains(name));
    assert!(!names.contains(other), "{names}");
    let (ok, why) = c.try_it(
        &["reconnect", &at],
        &format!("{PASS}\n{}", "AAAA-".repeat(8)),
    );
    assert!(!ok && !why.contains("Connected"), "{why}");
    assert!(
        c.unlocked(&["reconnect", &at], &code)
            .contains("Connected to")
    );
    b.unlocked(&["sync"], "");
    assert_eq!(b.unlocked(&["get", "Phone", "--show"], ""), "invented-3\n");
    assert_eq!(c.unlocked(&["get", "Bank", "--show"], ""), "invented-2\n");
    let (ok, _) = a.try_it(&["sync"], &format!("{PASS}\n"));
    assert!(!ok);

    // A fourth has nothing but the address and the code.
    let d = Vault(tempfile::tempdir().unwrap());
    let recover = |v: &Vault, code: &str| v.try_it(&["recover", &at], &format!("{code}{PASS}\n"));
    let (ok, why) = recover(&d, &format!("{}\n", "AAAA-".repeat(8)));
    assert!(!ok && !d.0.path().join("v.db").exists(), "{why}");
    let (ok, said) = recover(&d, &code);
    assert!(ok && said.contains("has 3 entries"), "{said}");
    assert!(
        said.contains("can still open everything") && said.contains(name),
        "{said}"
    );
    assert_eq!(d.unlocked(&["get", "Phone", "--show"], ""), "invented-3\n");
    let (ok, why) = recover(&d, &code);
    assert!(!ok && why.contains("already a vault"), "{why}");

    // Offline, everything here still works.
    server.stop();
    a.unlocked(&["add", "Later"], "");
    let (ok, _) = a.try_it(&["sync"], &format!("{PASS}\n"));
    assert!(!ok);
    assert!(a.unlocked(&["list"], "").contains("Later"));
}

#[test]
fn two_servers_at_the_command_line() {
    let (Some(home), Some(work)) = (Serving::start(5000), Serving::start(6000)) else {
        return;
    };
    let a = Vault::new();
    a.unlocked(&["add", "Bank", "--password"], "invented-1\n");
    a.unlocked(&["join"], &home.invite());
    let invite = work.invite();
    let (ok, why) = a.try_it(&["join"], &format!("{PASS}\n{invite}"));
    assert!(!ok && why.contains("--as NAME"), "{why}");
    let out = a.unlocked(&["join", "--as", "Work"], &invite);
    assert!(out.contains("Connected to"), "{out}");
    let (ok, why) = a.try_it(&["join", "--as", "work"], &format!("{PASS}\n{invite}"));
    assert!(!ok && why.contains("another server that"), "{why}");
    // A used invitation leaves nothing behind.
    let (ok, why) = a.try_it(&["join", "--as", "Other"], &format!("{PASS}\n{invite}"));
    assert!(!ok && why.contains("has been used"), "{why}");
    let out = a.unlocked(&["servers"], "");
    assert!(out.contains(&format!("Work  {}", work.at)), "{out}");
    assert_eq!(out.lines().count(), 2, "{out}");

    // One list of everything, with the server as a word.
    a.unlocked(
        &["add", "Mail", "--password", "--on", "work"],
        "invented-2\n",
    );
    let out = a.unlocked(&["list"], "");
    assert!(
        out.contains("Bank\n") && out.contains("Mail  [Work]"),
        "{out}"
    );
    assert_eq!(a.unlocked(&["get", "Mail", "--show"], ""), "invented-2\n");
    assert!(
        a.unlocked(&["move", "Bank", "Work"], "")
            .contains("Moved to “Work”")
    );
    assert_eq!(a.unlocked(&["get", "Bank", "--show"], ""), "invented-1\n");
    a.unlocked(&["move", "Bank", "private"], "");
    a.unlocked(&["new-vault", "Team", "--on", "Work"], "");
    a.unlocked(&["move", "Mail", "Work/Team"], "");
    assert!(a.unlocked(&["list"], "").contains("Mail  [Work/Team]"));
    a.unlocked(&["export", "all.csv"], "");
    let csv = std::fs::read_to_string(a.0.path().join("all.csv")).unwrap();
    assert!(csv.contains("invented-1") && csv.contains("invented-2"));
    let out = a.unlocked(&["sync"], "");
    assert!(out.contains("Work: Sent"), "{out}");
    let out = a.unlocked(&["devices"], "");
    assert_eq!(out.matches("(this computer)").count(), 2, "{out}");

    // Another computer hears of the second server, and pairs with it too.
    let home_code = a.unlocked(&["recovery-code"], "");
    let work_code = a.unlocked(&["recovery-code", "--on", "Work"], "");
    a.unlocked(&["sync"], "");
    let b = Vault(tempfile::tempdir().unwrap());
    let (ok, why) = b.try_it(&["recover", &home.at], &format!("{home_code}{PASS}\n"));
    assert!(ok, "{why}");
    assert!(!b.unlocked(&["list"], "").contains("Mail"));
    let out = b.unlocked(&["servers"], "");
    assert!(
        out.contains(&format!("vault pair {} --as \"Work\"", work.at)),
        "{out}"
    );
    b.unlocked(&["recover", &work.at, "--as", "Work"], &work_code);
    assert_eq!(b.unlocked(&["get", "Mail", "--show"], ""), "invented-2\n");
    assert_eq!(b.unlocked(&["servers"], "").lines().count(), 2);
    b.unlocked(&["check"], "");

    // Leaving takes it off this computer only.
    b.unlocked(&["leave", "Work", "--yes"], "");
    assert!(!b.unlocked(&["list"], "").contains("Mail"));
    assert!(a.unlocked(&["list"], "").contains("Mail"));
}

/// The provider and the server's side of this are tested in `core/sync`. Here
/// a script takes the browser's place and puts a finished sign-in in the database.
#[cfg(target_os = "linux")]
#[test]
fn signing_in_with_a_work_account_at_the_command_line() {
    use std::os::unix::fs::PermissionsExt;
    let Some(server) = Serving::start(3000) else {
        return;
    };
    let bin = tempfile::tempdir().unwrap();
    let open = bin.path().join("xdg-open");
    let script = r#"#!/bin/sh
set -e
part() { echo "$1" | sed "s/.*[?&]$2=\([^&]*\).*/\1/"; }
back="http://127.0.0.1:$(part "$1" port)/?state=$(part "$1" state)"
if [ "$ANSWER" = no ]; then exec curl -s --noproxy '*' "$back&error=admission_denied"; fi
hash=$(printf 'vault/invitation/v1\0\0\0\0\0\0\0\0\0\0\0\0\0' | openssl dgst -sha512-256 -r | cut -c1-64)
psql -XAtq -d "host=$DIR user=vault dbname=postgres" -c "INSERT INTO sign_in_codes VALUES
  ('\\x$hash', '$(part "$1" challenge)', 'https://company.example person-1', 'Ada', now() + interval '1 minute')"
exec curl -s --noproxy '*' "$back&code=0000-0000-0000-0000-0000"
"#;
    std::fs::write(&open, script).unwrap();
    std::fs::set_permissions(&open, PermissionsExt::from_mode(0o755)).unwrap();
    let path = format!(
        "{}:{}",
        bin.path().display(),
        std::env::var("PATH").unwrap()
    );
    let v = Vault::new();
    let go = |args: &[&str], answer: &str| {
        let mut all = vec![
            format!("PATH={path}"),
            format!("DIR={}", server.dir),
            format!("ANSWER={answer}"),
            env!("CARGO_BIN_EXE_vault").to_owned(),
            "sign-in".to_owned(),
        ];
        all.extend(args.iter().map(|a| (*a).to_owned()));
        let all: Vec<&str> = all.iter().map(String::as_str).collect();
        run("env", v.0.path(), &all, &format!("{PASS}\n"))
    };
    v.unlocked(&["add", "Example Bank"], "");
    let (ok, said) = go(&[], "yes");
    assert!(!ok && said.contains("which server?"), "{said}");
    let (ok, said) = go(&[&server.at], "no");
    assert!(
        !ok && said.contains("doesn't accept that account"),
        "{said}"
    );
    let (ok, said) = go(&[&server.at], "yes");
    assert!(
        ok && said.contains("Connected to") && said.contains("Sent"),
        "{said}"
    );
    let (ok, said) = go(&[&server.at], "yes");
    assert!(!ok && said.contains("Leave out the address"), "{said}");
    let (ok, said) = go(&[], "yes");
    assert!(ok && said.contains("Signed in."), "{said}");
}

#[test]
fn sending_a_password_to_another_computer() {
    let Some(server) = Serving::start(4000) else {
        return;
    };
    let v = Vault::new();
    v.unlocked(&["add", "Example Bank", "--username", "ada"], "");
    v.unlocked(&["join"], &format!("{}\n", server.invite()));
    let mut w = vault_sync::Https::new(&server.at, &[]).unwrap();
    let mut ask = |path: &str, value: Value| {
        let body = Value::Map([(1, value)].into());
        let r = w.send("POST", path, None, Some(&body)).unwrap();
        assert_eq!(r.status, 200);
        let m = Value::decode(&vault_model::Blob::from(r.body)).unwrap();
        vault_model::cbor::Fields::from_value(m).unwrap()
    };
    let page = vault_send::Page::new().unwrap();
    let mut m = ask("/v1/sends", Value::bytes(page.key()));
    let code = page.code(&server.at, m.array(1).unwrap());
    let text = code.text();
    let (ok, said) = v.try_it(&["send", "bank", &text], &format!("{PASS}\nn\n"));
    assert!(
        !ok && said.contains(&code.words()) && said.contains("nothing was sent"),
        "{said}"
    );
    let said = v.unlocked(&["send", "bank", &text, "--yes"], "");
    assert!(said.contains("Sent."), "{said}");
    let id: String = code.id.iter().map(|b| format!("{b:02x}")).collect();
    let sealed = ask(&format!("/v1/sends/{id}"), m.take(2).unwrap())
        .bytes(1)
        .unwrap();
    let shown = page.open(&code, &sealed).unwrap();
    assert_eq!(shown.username(), "ada");
    let kept = v.unlocked(&["get", "bank", "--show"], "");
    assert_eq!(shown.password(), kept.trim());
    let (ok, said) = v.try_it(&["send", "bank", &text, "--yes"], &format!("{PASS}\n"));
    assert!(!ok && said.contains("Load the page again"), "{said}");
    let (ok, said) = v.try_it(&["send", "bank", "hello", "--yes"], &format!("{PASS}\n"));
    assert!(!ok && said.contains("isn't a code"), "{said}");
}

/// With a stand-in for `vaultctl`; `server/openvault.sh` tries the real one.
#[cfg(unix)]
#[test]
fn a_password_copied_to_openvault() {
    use std::os::unix::fs::PermissionsExt as _;
    let v = Vault::new();
    let dir = v.0.path().join("bin");
    std::fs::create_dir(&dir).unwrap();
    let tool = dir.join("vaultctl");
    let script = "#!/bin/sh\necho \"$@\" >\"$0.args\"\nread -r x\n[ \"$2\" != no ] || { echo 'vaultctl: vault error 2: denied' >&2; exit 1; }\nprintf %s \"$x\" >\"$0.got\"\n";
    std::fs::write(&tool, script).unwrap();
    std::fs::set_permissions(&tool, std::fs::Permissions::from_mode(0o755)).unwrap();
    v.unlocked(&["add", "Database", "--password"], "invented-secret\n");
    let copy = |set: bool, name: &str| {
        let mut c = Command::new(env!("CARGO_BIN_EXE_vault"));
        c.args(["openvault", "database", name])
            .env("VAULT_FILE", v.0.path().join("v.db"))
            .env("PATH", format!("{}:/usr/bin:/bin", dir.display()))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        for k in ["ADDR", "NAME", "CA", "CERT", "KEY"] {
            let k = format!("OPENVAULT_{k}");
            if set {
                c.env(k, "x")
            } else {
                c.env_remove(k)
            };
        }
        let mut c = c.spawn().unwrap();
        let _ = writeln!(c.stdin.take().unwrap(), "{PASS}");
        let o = c.wait_with_output().unwrap();
        let said = [o.stdout, o.stderr].concat();
        (o.status.success(), String::from_utf8(said).unwrap())
    };
    let (ok, said) = copy(false, "web/db");
    assert!(!ok && said.contains("isn't set up"), "{said}");
    let (ok, said) = copy(true, "-H");
    assert!(!ok && !dir.join("vaultctl.args").exists(), "{said}");
    let (ok, said) = copy(true, "Web");
    assert!(!ok && said.contains("small letters"), "{said}");
    let (ok, said) = copy(true, "no");
    assert!(!ok && said.contains("vault error 2: denied"), "{said}");
    let (ok, said) = copy(true, "web/db");
    assert!(ok && said.contains("as web/db"), "{said}");
    // The secret went through the pipe, and only the name was an argument.
    let read = |f: &str| std::fs::read_to_string(dir.join(f)).unwrap();
    assert_eq!(read("vaultctl.args"), "put web/db\n");
    assert_eq!(read("vaultctl.got"), "invented-secret");
}

#[test]
fn codes_from_an_authenticator_app() {
    let v = Vault::new();
    let kept = "otpauth://hotp/Invented%20Bank:anna?counter=1\
        &secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Invented%20Bank\n\
        otpauth://totp/Books:anna?secret=MFRGGZDFMZTWQ2LK&issuer=Books\n";
    std::fs::write(v.0.path().join("backup.txt"), kept).unwrap();
    let said = v.unlocked(&["import", "backup.txt"], "");
    assert!(said.contains("Added 2. Already here: 0."), "{said}");
    assert!(said.contains("can make your codes"), "{said}");
    let said = v.unlocked(&["import", "backup.txt"], "");
    assert!(said.contains("Added 0. Already here: 2."), "{said}");
    // RFC 4226's own codes, each given once.
    for one in ["287082\n", "359152\n", "969429\n"] {
        assert_eq!(v.unlocked(&["get", "Bank", "code", "--show"], ""), one);
    }
    assert_eq!(v.unlocked(&["get", "Books", "code", "--show"], "").len(), 7);
}
