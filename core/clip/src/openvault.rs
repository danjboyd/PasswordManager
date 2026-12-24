//! Copy one secret to OpenVault, for programs to use. Its own `vaultctl` does
//! it, with the rules and approvals set there. Nothing stays linked.

use std::env;
use std::io::{self, Read as _, Write as _};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};

/// What `vaultctl` needs to know, or it can't reach a vault.
const SETTINGS: [&str; 5] = [
    "OPENVAULT_ADDR",
    "OPENVAULT_NAME",
    "OPENVAULT_CA",
    "OPENVAULT_CERT",
    "OPENVAULT_KEY",
];
/// The largest secret it takes.
const LARGEST: usize = 64 * 1024;

/// Where `vaultctl` is, if this computer has it and it's set up.
#[must_use]
pub fn tool() -> Option<PathBuf> {
    let set = |name| env::var_os(name).is_some_and(|v| !v.is_empty());
    if !SETTINGS.into_iter().all(set) {
        return None;
    }
    env::split_paths(&env::var_os("PATH")?)
        // Never from whichever folder happens to be the current one.
        .filter(|dir| dir.is_absolute())
        .map(|dir| dir.join(format!("vaultctl{}", env::consts::EXE_SUFFIX)))
        .find(|file| file.is_file())
}

/// Whether OpenVault takes this as a secret's name, such as `web/database`.
#[must_use]
pub fn is_name(name: &str) -> bool {
    let plain = |b: u8| b.is_ascii_lowercase() || b.is_ascii_digit();
    name.len() <= 255
        && name.bytes().next().is_some_and(plain)
        && name.bytes().all(|b| plain(b) || b"._/-".contains(&b))
}

/// A copy on its way.
#[derive(Debug)]
pub struct Sending(Child);

/// Hand a secret to `vaultctl`. This is quick; [`Sending::finish`] waits.
///
/// # Errors
/// If `vaultctl` isn't set up, or the name or the secret doesn't suit it.
pub fn start(name: &str, secret: &[u8]) -> io::Result<Sending> {
    let bad = |why| io::Error::new(io::ErrorKind::InvalidInput, why);
    if !is_name(name) {
        return Err(bad(
            "OpenVault's names have small letters, digits and . _ / - only, and begin with a letter or digit",
        ));
    }
    if secret.is_empty() || secret.len() > LARGEST {
        let why = "OpenVault takes secrets of 1 byte to 64 KB";
        return Err(io::Error::new(io::ErrorKind::FileTooLarge, why));
    }
    let tool = tool().ok_or_else(|| io::Error::other("vaultctl isn't set up on this computer"))?;
    let mut put = Command::new(tool);
    crate::quiet(&mut put);
    let mut child = put
        .args(["put", name])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()?;
    if let Some(mut pipe) = child.stdin.take() {
        // If it has given up already, `finish` has its reason.
        let _ = pipe.write_all(secret);
    }
    Ok(Sending(child))
}

impl Sending {
    /// Wait until OpenVault has it.
    ///
    /// # Errors
    /// With what `vaultctl` said, if it has not.
    pub fn finish(mut self) -> io::Result<()> {
        let mut said = Vec::new();
        if let Some(e) = self.0.stderr.take() {
            e.take(4096).read_to_end(&mut said)?;
        }
        if self.0.wait()?.success() {
            return Ok(());
        }
        let said = String::from_utf8_lossy(&said);
        let line = said.lines().next().unwrap_or_default();
        let line = line.strip_prefix("vaultctl: ").unwrap_or(line);
        let line: String = line.chars().filter(|c| !c.is_control()).take(300).collect();
        Err(io::Error::other(if line.is_empty() {
            "OpenVault didn't take it, and vaultctl gave no reason".to_owned()
        } else {
            format!("OpenVault didn't take it: {line}")
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::is_name;

    #[test]
    fn names_are_openvaults() {
        for good in ["a", "web/database", "0.x_y-z/9"] {
            assert!(is_name(good), "{good}");
        }
        let long = "a".repeat(256);
        for bad in ["", "Web", "-H", "/a", "a b", "a\n", "\u{e9}", &long] {
            assert!(!is_name(bad), "{bad}");
        }
    }
}
