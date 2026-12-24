//! Stop the program at every step that changes a file: the vault must open
//! afterwards with each change either whole or absent. Then look for planted
//! passwords, titles and names in every file, and in memory after locking.
#![cfg(target_os = "linux")]
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]

use std::io::{BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use vault_crypto::passphrase::Cost;
use vault_model::{Kind, Value, field};
use vault_store::seal::secret_blob;
use vault_store::{Error, Locked, Session};

/// What the child plants, turned so that this program's own files and the
/// child's code don't contain it.
const PLANTED: [&str; 6] = [
    "Planted-Password-Alpha-7731",
    "Planted-Password-Bravo-7732",
    "Planted Title Charlie 7733",
    "planted-user-delta-7734",
    "planted-site-echo-7735.test",
    "Planted note foxtrot 7736",
];
const TURNED: [&[u8]; 6] = [
    &[
        5, 57, 52, 59, 33, 48, 49, 120, 5, 52, 38, 38, 34, 58, 39, 49, 120, 20, 57, 37, 61, 52,
        120, 98, 98, 102, 100,
    ],
    &[
        5, 57, 52, 59, 33, 48, 49, 120, 5, 52, 38, 38, 34, 58, 39, 49, 120, 23, 39, 52, 35, 58,
        120, 98, 98, 102, 103,
    ],
    &[
        5, 57, 52, 59, 33, 48, 49, 117, 1, 60, 33, 57, 48, 117, 22, 61, 52, 39, 57, 60, 48, 117,
        98, 98, 102, 102,
    ],
    &[
        37, 57, 52, 59, 33, 48, 49, 120, 32, 38, 48, 39, 120, 49, 48, 57, 33, 52, 120, 98, 98, 102,
        97,
    ],
    &[
        37, 57, 52, 59, 33, 48, 49, 120, 38, 60, 33, 48, 120, 48, 54, 61, 58, 120, 98, 98, 102, 96,
        123, 33, 48, 38, 33,
    ],
    &[
        5, 57, 52, 59, 33, 48, 49, 117, 59, 58, 33, 48, 117, 51, 58, 45, 33, 39, 58, 33, 117, 98,
        98, 102, 99,
    ],
];

fn turn(i: usize) -> vault_model::Blob {
    let mut b = zeroize::Zeroizing::new(TURNED[i].to_vec());
    b.iter_mut().for_each(|b| *b ^= 0x55);
    secret_blob(&b).unwrap()
}

fn text(i: usize) -> Value {
    Value::Text(turn(i))
}

/// The changes, one at a time. Returns how many there are.
fn work(path: &Path, done: &mut dyn FnMut(usize)) -> Session {
    let mut s = Session::create(path, b"invented", "Child", Cost::MINIMUM).unwrap();
    done(0);
    let v = s.default_vault().unwrap();
    let id = s
        .add(v, |e| {
            e.set_kind(Kind::Login);
            e.set(field::TITLE, text(2));
            e.set(field::USERNAME, text(3));
            e.set(field::SITES, Value::Array(vec![text(4)]));
            e.set(field::PASSWORD, text(0));
            e.set(field::NOTES, text(5));
        })
        .unwrap()
        .entry;
    done(1);
    s.edit(id, |e| e.set(field::PASSWORD, text(1))).unwrap();
    done(2);
    let undo = s.delete(id).unwrap();
    done(3);
    s.undo(&undo).unwrap();
    done(4);
    s.set_setting("draft", turn(5).as_slice()).unwrap();
    done(5);
    s.add_recovery_code(None).unwrap();
    done(6);
    s.set_passphrase(b"invented", Cost::MINIMUM).unwrap();
    done(7);
    let devices = s.devices().unwrap();
    let recovery = devices
        .iter()
        .find(|d| d.1.starts_with("Recovery code"))
        .unwrap()
        .0
        .id;
    s.remove_devices(&[recovery], None).unwrap();
    done(8);
    assert_eq!(s.list().len(), 1);
    s
}

/// What must be true once `n` changes have happened.
fn state(s: &Session) -> usize {
    let list = s.list();
    let recovery = s.has_recovery_code();
    let draft = s.setting("draft").unwrap().is_some();
    let revisions = s.check().unwrap();
    assert_eq!(revisions.problems, Vec::<String>::new());
    match (list.len(), revisions.revisions, draft, recovery) {
        (0, 0, false, false) => 0,
        (1, 1, false, false) => 1,
        (1, 2, false, false) => 2,
        (0, 3, false, false) => 3,
        (1, 4, false, false) => 4,
        (1, 4, true, false) if revisions.statements == 2 => 5,
        (1, 4, true, true) => 6, // or 7, which looks the same
        (1, 4, true, false) => 8,
        other => panic!("a half-made change: {other:?}"),
    }
}

/// Not a test of its own: the other tests run this as a separate program.
#[test]
fn child() {
    let Ok(path) = std::env::var("CHILD_VAULT") else {
        return;
    };
    let s = work(Path::new(&path), &mut |n| {
        println!("done {n}");
        std::io::stdout().flush().unwrap();
    });
    if std::env::var("CHILD_LOCKS").is_ok() {
        let say = |what: &str| {
            println!("{what}");
            std::io::stdout().flush().unwrap();
            let mut line = String::new();
            std::io::stdin().read_line(&mut line).unwrap();
        };
        let id = s.list()[0].id;
        let open = s.entry(id).unwrap();
        say("unlocked");
        drop(open);
        let locked = s.lock().unwrap();
        say("locked");
        drop(locked);
    }
}

fn run_child(path: &Path) -> Command {
    let mut c = Command::new(std::env::current_exe().unwrap());
    c.args(["--exact", "child", "--nocapture"])
        .env("CHILD_VAULT", path);
    c
}

fn build_stopper(dir: &Path) -> PathBuf {
    let so = dir.join("stop.so");
    let src = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/stop.c");
    let built = Command::new("cc")
        .args(["-shared", "-fPIC", "-O1", "-o"])
        .arg(&so)
        .arg(src)
        .arg("-ldl")
        .status();
    assert!(built.unwrap().success());
    so
}

fn assert_clean(dir: &Path, when: &str) {
    for f in std::fs::read_dir(dir).unwrap() {
        let path = f.unwrap().path();
        if path.extension().is_some_and(|e| e == "so") {
            continue;
        }
        let bytes = std::fs::read(&path).unwrap();
        for p in PLANTED {
            assert!(
                !contains(&bytes, p.as_bytes()),
                "{when}: {p} is in {}",
                path.display()
            );
        }
    }
}

fn contains(hay: &[u8], needle: &[u8]) -> bool {
    hay.windows(needle.len())
        .any(|w| w[0] == needle[0] && w == needle)
}

#[test]
fn stopping_at_any_step_leaves_a_vault_that_opens() {
    for (i, p) in PLANTED.iter().enumerate() {
        assert_eq!(turn(i).as_slice(), p.as_bytes());
    }
    let dir = tempfile::tempdir().unwrap();
    let so = build_stopper(dir.path());
    let mut stops = 0;
    for halfway in ["0", "1"] {
        for at in 0.. {
            let here = tempfile::tempdir_in(dir.path()).unwrap();
            let path = here.path().join("v.vault");
            let out = run_child(&path)
                .env("LD_PRELOAD", &so)
                .env("STOP_AT", at.to_string())
                .env("STOP_HALFWAY", halfway)
                .output()
                .unwrap();
            let said = String::from_utf8_lossy(&out.stdout);
            let done = said.lines().filter(|l| l.contains("done ")).count();
            if out.status.success() {
                assert_eq!(done, 9);
                assert!(at > 50, "only {at} steps: the stopper isn't working");
                break;
            }
            assert_eq!(out.status.code(), Some(99), "{said}");
            stops += 1;
            // The rollback journal is still there, so look now.
            assert_clean(here.path(), &format!("stopped at {at}"));
            let when = format!("stopped at {at} (halfway {halfway}) after {done} changes");
            match Locked::open(&path) {
                Ok(l) => {
                    let s = l.unlock(b"invented").map_err(|e| e.1).expect(&when);
                    let n = state(&s);
                    // `done` changes were reported, and one more may have landed.
                    let fits = n + 1 == done || n == done || (n == 6 && (7..=8).contains(&done));
                    assert!(fits, "{when}: found {n}");
                }
                Err(Error::NotFound) => {
                    assert_eq!(done, 0, "{when}");
                    // Start works again as if nothing had happened.
                    Session::create(&path, b"x", "Again", Cost::MINIMUM).expect(&when);
                }
                Err(e) => panic!("{when}: {e}"),
            }
        }
    }
    println!("stopped {stops} times");
}

fn planted_in_memory(pid: u32) -> Vec<&'static str> {
    let maps = std::fs::read_to_string(format!("/proc/{pid}/maps")).unwrap();
    let mut mem = std::fs::File::open(format!("/proc/{pid}/mem")).unwrap();
    let mut found = Vec::new();
    for line in maps.lines() {
        let mut cols = line.split_whitespace();
        let (range, perms) = (cols.next().unwrap(), cols.next().unwrap());
        // The test's own read-only strings sit in the program file. Only
        // memory the program can write can hold something it left behind.
        if !perms.starts_with("rw") {
            continue;
        }
        let (a, b) = range.split_once('-').unwrap();
        let (a, b) = (
            u64::from_str_radix(a, 16).unwrap(),
            u64::from_str_radix(b, 16).unwrap(),
        );
        let mut buf = vec![0; (b - a) as usize];
        if mem.seek(SeekFrom::Start(a)).is_ok() && mem.read_exact(&mut buf).is_ok() {
            found.extend(PLANTED.iter().filter(|p| contains(&buf, p.as_bytes())));
        }
    }
    found
}

#[test]
fn nothing_planted_is_in_files_or_in_memory_after_locking() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("v.vault");
    let mut child = run_child(&path)
        .env("CHILD_LOCKS", "1")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut out = BufReader::new(child.stdout.take().unwrap()).lines();
    let mut wait_for = |what: &str| {
        for l in out.by_ref() {
            let l = l.unwrap();
            assert!(PLANTED.iter().all(|p| !l.contains(p)));
            if l.contains(what) {
                return;
            }
        }
        panic!("the child stopped early");
    };
    wait_for("unlocked");
    // First prove that the search finds what is really there.
    let found = planted_in_memory(child.id());
    assert!(
        found.contains(&PLANTED[1]) && found.contains(&PLANTED[2]),
        "{found:?}"
    );
    let mut stdin = child.stdin.take().unwrap();
    stdin.write_all(b"\n").unwrap();
    wait_for("locked");
    let left = planted_in_memory(child.id());
    assert!(left.is_empty(), "left in memory after locking: {left:?}");
    assert_clean(dir.path(), "locked");
    stdin.write_all(b"\n").unwrap();
    assert!(child.wait().unwrap().success());
}
