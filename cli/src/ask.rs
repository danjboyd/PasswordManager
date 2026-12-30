//! Questions on the terminal. Secrets are read here and nowhere else, never
//! from the command's arguments.

use std::io::{self, IsTerminal, Read, Write};
use vault_crypto::LockedBuf;
use vault_model::{Blob, Value};
use vault_store::seal::locked_blob;

/// The longest answer. Notes have their own way in.
const MOST: usize = 4096;
const NOT_TEXT: &str = if cfg!(windows) {
    "that isn't UTF-8 text. In cmd, type chcp 65001 first, or use PowerShell 7"
} else {
    "that isn't UTF-8 text"
};

/// Whether someone is at the keyboard.
pub fn is_terminal() -> bool {
    io::stdin().is_terminal()
}

/// Read up to the end of a line, or of the input. Reads byte by byte, because
/// a buffered reader would keep a copy of the secret.
fn read(whole: bool) -> io::Result<Blob> {
    let locked = |e: vault_crypto::Error| io::Error::other(e.to_string());
    let most = if whole { 65536 } else { MOST };
    let mut buf: LockedBuf = vault_crypto::locked(most).map_err(locked)?;
    let mut at = 0usize;
    let mut byte = [0u8; 1];
    let mut input = system::input()?;
    loop {
        if input.read(&mut byte)? == 0 {
            if at == 0 && !whole {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
            break;
        }
        if byte[0] == b'\n' && !whole {
            break;
        }
        // Windows ends each line with two characters. A note has one.
        if byte[0] == b'\n' && whole && at > 0 && buf.as_slice().get(at - 1) == Some(&b'\r') {
            at -= 1;
        }
        let slot = buf
            .as_mut_slice()
            .get_mut(at)
            .ok_or_else(|| io::Error::other("that's too long"))?;
        *slot = byte[0];
        at = at.saturating_add(1);
    }
    // The newline that ends the last line isn't part of the text.
    if whole && at > 0 && buf.as_slice().get(at - 1) == Some(&b'\n') {
        at -= 1;
    }
    zeroize::Zeroize::zeroize(&mut byte);
    let all = locked_blob(buf);
    let end = all.as_slice().get(..at).unwrap_or_default();
    let end = end.strip_suffix(b"\n").unwrap_or(end);
    let end = end.strip_suffix(b"\r").unwrap_or(end);
    // PowerShell can put this invisible mark in front of what it pipes. Kept in
    // a passphrase, it made a vault that nobody could open by typing.
    let start = if end.starts_with("\u{feff}".as_bytes()) {
        3
    } else {
        0
    };
    let end = end.len();
    Ok(all.slice(start, end).unwrap_or(all))
}

/// Ask for a secret without showing it.
pub fn secret(prompt: &str) -> io::Result<Blob> {
    let quiet = is_terminal().then(system::Quiet::new).flatten();
    if quiet.is_some() {
        eprint!("{prompt}: ");
        io::stderr().flush()?;
    }
    read(false)
}

/// Ask for a new secret, twice when someone is typing it.
pub fn new_secret(prompt: &str) -> io::Result<Blob> {
    loop {
        let first = secret(prompt)?;
        // cmd pipes "ü" in an alphabet from DOS. Nobody could type that again.
        if core::str::from_utf8(first.as_slice()).is_err() {
            return Err(io::Error::other(NOT_TEXT));
        }
        if !is_terminal() || first == secret("The same again")? {
            return Ok(first);
        }
        eprintln!("Those were different. Try again.");
    }
}

/// Read several lines, up to the end of the input.
pub fn text(prompt: &str) -> io::Result<Value> {
    if is_terminal() {
        let end = if cfg!(windows) {
            "Ctrl-Z and Enter"
        } else {
            "Ctrl-D"
        };
        eprintln!("{prompt} (finish with {end} on its own line):");
    }
    value(read(true)?)
}

/// A secret as a field's value.
pub fn value(b: Blob) -> io::Result<Value> {
    if core::str::from_utf8(b.as_slice()).is_err() {
        return Err(io::Error::other(NOT_TEXT));
    }
    Ok(Value::Text(b))
}

/// Ask a yes-or-no question. Nobody at the keyboard means no.
pub fn yes(question: &str) -> io::Result<bool> {
    if !is_terminal() {
        return Ok(false);
    }
    eprint!("{question} [y/N] ");
    io::stderr().flush()?;
    let a = read(false)?;
    Ok(matches!(a.as_slice(), b"y" | b"Y" | b"yes"))
}

#[cfg(unix)]
mod system {
    use rustix::termios::{LocalModes, OptionalActions, Termios, tcgetattr, tcsetattr};
    use std::io;

    /// Turns the terminal's echo back on, whatever happens.
    pub struct Quiet(Termios);

    impl Quiet {
        pub fn new() -> Option<Self> {
            let old = tcgetattr(io::stdin()).ok()?;
            let mut t = old.clone();
            t.local_modes.remove(LocalModes::ECHO);
            t.local_modes.insert(LocalModes::ECHONL);
            tcsetattr(io::stdin(), OptionalActions::Flush, &t).ok()?;
            Some(Self(old))
        }
    }

    impl Drop for Quiet {
        fn drop(&mut self) {
            let _ = tcsetattr(io::stdin(), OptionalActions::Now, &self.0);
        }
    }

    /// A `File` isn't buffered; `Stdin` is.
    pub fn input() -> io::Result<impl io::Read> {
        Ok(std::fs::File::from(rustix::io::dup(io::stdin())?))
    }
}

#[cfg(windows)]
mod system {
    use std::io::{self, IsTerminal, Read};
    use std::os::windows::io::AsHandle;
    use winapi_util::HandleRef;
    use winapi_util::console::{mode, set_mode};

    const ECHO: u32 = 4;

    /// Turns the console's echo back on, whatever happens.
    pub struct Quiet(u32);

    impl Quiet {
        pub fn new() -> Option<Self> {
            let old = mode(HandleRef::stdin()).ok()?;
            set_mode(HandleRef::stdin(), old & !ECHO).ok()?;
            Some(Self(old))
        }
    }

    impl Drop for Quiet {
        fn drop(&mut self) {
            let _ = set_mode(HandleRef::stdin(), self.0);
            eprintln!();
        }
    }

    /// Only the standard library reads all letters from a console, and it
    /// keeps a copy of the last line. A pipe is read without one.
    pub fn input() -> io::Result<Box<dyn Read>> {
        let stdin = io::stdin();
        if stdin.is_terminal() {
            return Ok(Box::new(stdin));
        }
        let own = stdin.as_handle().try_clone_to_owned()?;
        Ok(Box::new(std::fs::File::from(own)))
    }
}
