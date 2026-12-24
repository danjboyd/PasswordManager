//! Copying a secret. A second copy of this program holds the clipboard and
//! leaves after 30 seconds, or as soon as something else is copied.

use arboard::{Clipboard, SetExtLinux};
use std::io::{self, BufRead, Read, Write};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};
use zeroize::Zeroizing;

/// How long a copied secret stays.
pub const SECONDS: u64 = 30;
/// How the second copy is started. Not for people.
pub const HOLD: &str = "hold-clipboard";

/// Copy a secret, then return while a second program keeps it available.
pub fn copy(secret: &[u8]) -> io::Result<()> {
    let mut child = Command::new(std::env::current_exe()?)
        .arg(HOLD)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    // Through a pipe, because other programs can read arguments.
    if let Some(mut pipe) = child.stdin.take() {
        pipe.write_all(secret)?;
    }
    let mut ready = String::new();
    if let Some(out) = child.stdout.take() {
        io::BufReader::new(out).read_line(&mut ready)?;
    }
    if ready.trim() == "ready" {
        Ok(())
    } else {
        Err(io::Error::other("there is no clipboard to copy to here"))
    }
}

/// Hold the clipboard. Runs in the second program.
pub fn hold() -> Result<(), Box<dyn std::error::Error>> {
    // Closing the terminal shouldn't take the clipboard with it.
    let _ = rustix::process::setsid();
    let mut secret = Zeroizing::new(String::new());
    io::stdin().read_to_string(&mut secret)?;
    let mut clipboard = Clipboard::new()?;
    // Marks it for clipboard managers with `x-kde-passwordManagerHint`.
    clipboard
        .set()
        .exclude_from_history()
        .text(secret.as_str())?;
    println!("ready");
    io::stdout().flush()?;
    let until = Instant::now()
        .checked_add(Duration::from_secs(SECONDS))
        .ok_or("time ran out")?;
    // Returns early when something else is copied.
    clipboard
        .set()
        .exclude_from_history()
        .wait_until(until)
        .text(secret.as_str())?;
    drop(secret);
    // Leaving without dropping the clipboard matters: dropping it hands the
    // secret to the clipboard manager to keep.
    #[allow(clippy::exit)]
    std::process::exit(0)
}
