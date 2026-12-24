//! Questions on the terminal. Secrets are read here and nowhere else, never
//! from the command's arguments.

use rustix::termios::{LocalModes, OptionalActions, isatty, tcgetattr, tcsetattr};
use std::io::{self, Read, Write};
use vault_crypto::LockedBuf;
use vault_model::{Blob, Value};
use vault_store::seal::locked_blob;

/// The longest answer. Notes have their own way in.
const MOST: usize = 4096;

/// Turns the terminal's echo back on, whatever happens.
struct Quiet(rustix::termios::Termios);

impl Quiet {
    fn new() -> Option<Self> {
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

/// Whether someone is at the keyboard.
pub fn is_terminal() -> bool {
    isatty(io::stdin())
}

/// Read up to the end of a line, or of the input. Reads byte by byte, because
/// a buffered reader would keep a copy of the secret.
fn read(whole: bool) -> io::Result<Blob> {
    let locked = |e: vault_crypto::Error| io::Error::other(e.to_string());
    let most = if whole { 65536 } else { MOST };
    let mut buf: LockedBuf = vault_crypto::locked(most).map_err(locked)?;
    let mut at = 0usize;
    let mut byte = [0u8; 1];
    // A `File` isn't buffered; `Stdin` is.
    let mut input = std::fs::File::from(rustix::io::dup(io::stdin())?);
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
    let end = end.strip_suffix(b"\r").unwrap_or(end).len();
    Ok(all.slice(0, end).unwrap_or(all))
}

/// Ask for a secret without showing it.
pub fn secret(prompt: &str) -> io::Result<Blob> {
    let quiet = is_terminal().then(Quiet::new).flatten();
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
        if !is_terminal() || first == secret("The same again")? {
            return Ok(first);
        }
        eprintln!("Those were different. Try again.");
    }
}

/// Read several lines, up to the end of the input.
pub fn text(prompt: &str) -> io::Result<Value> {
    if is_terminal() {
        eprintln!("{prompt} (finish with Ctrl-D on its own line):");
    }
    value(read(true)?)
}

/// A secret as a field's value.
pub fn value(b: Blob) -> io::Result<Value> {
    if core::str::from_utf8(b.as_slice()).is_err() {
        return Err(io::Error::other("that isn't UTF-8 text"));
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
