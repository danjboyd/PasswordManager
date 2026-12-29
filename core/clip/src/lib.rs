//! Copying a secret. A second program holds the clipboard and leaves after 30
//! seconds, or as soon as something else is copied. When it leaves, its memory
//! goes with it, and it still clears the clipboard if the app has crashed.

pub mod openvault;
mod picture;

pub use picture::picture;

use arboard::Clipboard;
#[cfg(target_os = "macos")]
use arboard::SetExtApple as _;
#[cfg(target_os = "linux")]
use arboard::SetExtLinux as _;
#[cfg(windows)]
use arboard::SetExtWindows as _;
use std::io::{self, BufRead, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use zeroize::Zeroizing;

/// How long a copied secret stays.
pub const SECONDS: u64 = 30;
/// The argument that makes the `vault` command hold the clipboard.
pub const HOLD: &str = "hold-clipboard";
/// The argument that makes it print the text on the clipboard.
pub const READ: &str = "read-clipboard";
/// The `vault` command, once [`read_through`] named it.
static READER: OnceLock<PathBuf> = OnceLock::new();
/// Nobody pastes more than this into a password manager.
const MOST: u64 = 1 << 20;

/// Copy a secret, then return while a second program keeps it available.
/// `vault` is the path of the `vault` command.
///
/// # Errors
/// If the program can't be started, or there's no clipboard.
pub fn copy(vault: &Path, secret: &[u8]) -> io::Result<()> {
    let mut holder = Command::new(vault);
    quiet(&mut holder);
    let mut child = holder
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
        // Collect it when it leaves, so an app doesn't gather dead children.
        std::thread::spawn(move || child.wait());
        Ok(())
    } else {
        Err(io::Error::other("there is no clipboard to copy to here"))
    }
}

/// On Windows an app that starts a command gets a black window with it.
#[allow(clippy::missing_const_for_fn, unused_variables)]
pub(crate) fn quiet(c: &mut Command) {
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(c, 0x0800_0000); // CREATE_NO_WINDOW
}

/// From now on, have the `vault` command read the clipboard for [`text`].
/// A second program fetches it, and ends.
pub fn read_through(vault: &Path) {
    let _ = READER.set(vault.to_owned());
}

/// Print the text on the clipboard. Runs in the second program.
///
/// # Errors
/// If there's no clipboard, or no text on it.
pub fn read() -> Result<(), Box<dyn std::error::Error>> {
    let text = text(false)?;
    let mut out = io::stdout().lock();
    out.write_all(text.as_bytes())?;
    out.flush()?;
    Ok(())
}

fn text_through(vault: &Path) -> io::Result<Zeroizing<String>> {
    let mut reader = Command::new(vault);
    quiet(&mut reader);
    let mut child = reader
        .arg(READ)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    // All its room at once, since text that moves leaves a copy behind.
    let room = usize::try_from(MOST).unwrap_or_default();
    let mut text = Zeroizing::new(String::with_capacity(room.saturating_add(64)));
    let read = child
        .stdout
        .take()
        .map_or(Ok(0), |out| out.take(MOST).read_to_string(&mut text));
    let ended = child.wait()?;
    read?;
    if ended.success() {
        Ok(text)
    } else {
        Err(io::Error::other("no text on the clipboard"))
    }
}

/// The text that was copied, or on Linux what's selected somewhere, for the
/// middle button. No other program is asked to fetch it, so none keeps it.
///
/// # Errors
/// If there's no clipboard, or no text on it.
pub fn text(selected: bool) -> Result<Zeroizing<String>, arboard::Error> {
    if let (false, Some(vault)) = (selected, READER.get()) {
        return text_through(vault).map_err(|_| arboard::Error::ContentNotAvailable);
    }
    let mut clipboard = Clipboard::new()?;
    let get = clipboard.get();
    #[cfg(target_os = "linux")]
    let get = arboard::GetExtLinux::clipboard(
        get,
        if selected {
            arboard::LinuxClipboardKind::Primary
        } else {
            arboard::LinuxClipboardKind::Clipboard
        },
    );
    #[cfg(not(target_os = "linux"))]
    if selected {
        return Err(arboard::Error::ContentNotAvailable);
    }
    get.text().map(Zeroizing::new)
}

/// Hold the clipboard. Runs in the second program.
///
/// # Errors
/// If there's no clipboard. Doesn't return otherwise.
pub fn hold() -> Result<(), Box<dyn std::error::Error>> {
    // Closing the terminal shouldn't take the clipboard with it.
    #[cfg(target_os = "linux")]
    let _ = rustix::process::setsid();
    let mut secret = Zeroizing::new(String::new());
    io::stdin().read_to_string(&mut secret)?;
    let mut clipboard = Clipboard::new()?;
    // Marks it for clipboard managers, each system in its own way.
    let set = clipboard.set().exclude_from_history();
    #[cfg(windows)]
    let set = set.exclude_from_cloud().exclude_from_monitoring();
    set.text(secret.as_str())?;
    #[cfg(not(target_os = "linux"))]
    let ours = changes();
    println!("ready");
    io::stdout().flush()?;
    let until = Instant::now()
        .checked_add(Duration::from_secs(SECONDS))
        .ok_or("time ran out")?;
    // Returns early when something else is copied.
    #[cfg(target_os = "linux")]
    clipboard
        .set()
        .exclude_from_history()
        .wait_until(until)
        .text(secret.as_str())?;
    // Elsewhere the system keeps it, so it's cleared if it's still there.
    #[cfg(not(target_os = "linux"))]
    {
        while changes() == ours && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(200));
        }
        if changes() == ours {
            clipboard.clear()?;
        }
    }
    drop(secret);
    // Leaving without dropping the clipboard matters: dropping it hands the
    // secret to the clipboard manager to keep.
    #[allow(clippy::exit)]
    std::process::exit(0)
}

/// How often the clipboard has changed. Looking at what it holds instead would
/// read what other programs copied.
#[cfg(target_os = "macos")]
fn changes() -> isize {
    objc2_app_kit::NSPasteboard::generalPasteboard().changeCount()
}

#[cfg(windows)]
fn changes() -> Option<core::num::NonZeroU32> {
    clipboard_win::raw::seq_num()
}

/// Keep other programs of this user from reading this program's memory, and
/// keep it out of crash dumps.
///
/// # Errors
/// If the system refuses.
pub fn protect_process() -> io::Result<()> {
    #[cfg(target_os = "linux")]
    rustix::process::set_dumpable_behavior(rustix::process::DumpableBehavior::NotDumpable)?;
    Ok(())
}
