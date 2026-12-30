//! Files from and for other password managers. Reading never changes the file.
//!
//! Other formats' libraries hold passwords in ordinary memory, so what's
//! opened here can't be locked. It's wiped or dropped as soon as it's converted.
//! The drafts made from it aren't locked either, only wiped: locking takes a page
//! for each secret, and Linux allows a program 2,048 pages.

pub mod codes;
pub mod csv;
pub mod keepass;

use vault_model::{Blob, EntryId, Kind, Value, VaultId, field};
use vault_store::{Draft, Session, onetime::Recipe};

/// Why a file couldn't be converted.
#[derive(Debug)]
pub enum Error {
    /// The password or key file is wrong.
    WrongKey,
    /// The file isn't what it should be. Says why.
    Unreadable(String),
    /// The vault refused.
    Vault(vault_store::Error),
}

impl core::fmt::Display for Error {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::WrongKey => f.write_str("that password doesn't open this file"),
            Self::Unreadable(why) => write!(f, "this file can't be read: {why}"),
            Self::Vault(e) => write!(f, "{e}"),
        }
    }
}

impl std::error::Error for Error {}

impl From<vault_store::Error> for Error {
    fn from(e: vault_store::Error) -> Self {
        Self::Vault(e)
    }
}

/// Result alias for this crate.
pub type Result<T> = core::result::Result<T, Error>;

/// What an import did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Imported {
    /// Entries added.
    pub added: usize,
    /// Entries this vault already had, or once had.
    pub already: usize,
    /// What couldn't come along, or came along differently.
    pub notes: Vec<String>,
}

/// Drafts read from a file, and what they leave out.
#[derive(Debug, Default)]
pub struct Read {
    /// The entries.
    pub drafts: Vec<Draft>,
    /// One-time codes from an authenticator.
    pub codes: Vec<Recipe>,
    /// What couldn't come along, or came along differently.
    pub notes: Vec<String>,
}

impl Read {
    /// Add the entries to a vault, all or none.
    ///
    /// # Errors
    /// [`Error::Vault`].
    pub fn import(self, session: &mut Session) -> Result<Imported> {
        if !self.codes.is_empty() {
            let mut done = codes::import(session, self.codes)?;
            done.notes.extend(self.notes);
            return Ok(done);
        }
        let vault = session.default_vault()?;
        let total = self.drafts.len();
        let added = bring(session, vault, self.drafts)?;
        Ok(Imported {
            added,
            already: total.saturating_sub(added),
            notes: self.notes,
        })
    }
}

/// Add those that this vault never held. The ID a reader made is mixed with a key
/// of the vault. Entries from before that was so are known by the reader's.
fn bring(session: &mut Session, vault: VaultId, mut drafts: Vec<Draft>) -> Result<usize> {
    for d in &mut drafts {
        if !session.has_held(d.id) {
            d.id = session.import_id(vault, &d.id.0)?;
        }
    }
    Ok(session.import(vault, drafts)?.len())
}

/// Secret text as a field value, in memory that's wiped. Empty text is null.
fn secret_text(text: &str) -> Value {
    if text.is_empty() {
        Value::Null
    } else {
        Value::Text(Blob::from(text.as_bytes()))
    }
}

/// Collects one entry's fields.
struct Builder {
    fields: Vec<(u64, u64, Value)>,
    time: u64,
}

impl Builder {
    fn new(kind: Kind, time: u64) -> Self {
        Self {
            fields: vec![(field::KIND, time, Value::Uint(kind as u64))],
            time,
        }
    }

    fn text(&mut self, f: u64, text: &str) -> Result<()> {
        self.text_at(f, text, self.time)
    }

    fn text_at(&mut self, f: u64, text: &str, time: u64) -> Result<()> {
        if text.is_empty() {
            return Ok(());
        }
        let v = if f >= field::FIRST_SECRET {
            secret_text(text)
        } else {
            Value::text(text)
        };
        self.fields.push((f, time, v));
        Ok(())
    }

    fn sites(&mut self, sites: &[String]) {
        if !sites.is_empty() {
            let v = sites.iter().map(|s| Value::text(s)).collect();
            self.fields.push((field::SITES, self.time, Value::Array(v)));
        }
    }

    fn build(self, id: EntryId, earlier: Vec<(u64, Value)>) -> Draft {
        Draft {
            id,
            changed: self.time,
            fields: self.fields,
            earlier,
        }
    }
}

/// `one thing` or `three things`, for reports.
fn count(n: usize, one: &str, many: &str) -> String {
    if n == 1 {
        format!("1 {one}")
    } else {
        format!("{n} {many}")
    }
}

/// A web address without what isn't part of the site, or the text as it is.
fn site(address: &str) -> String {
    let a = address.trim();
    let bare = a
        .strip_prefix("https://")
        .or_else(|| a.strip_prefix("http://"))
        .unwrap_or(a);
    bare.strip_suffix('/').unwrap_or(bare).to_owned()
}

/// Write a new file that only its owner can read: all of it or none, and never
/// over another file.
///
/// # Errors
/// If something is there already, or it can't be written.
pub fn save(path: &std::path::Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::{Error, ErrorKind, Write};
    let words = |e: Error| match e.kind() {
        ErrorKind::StorageFull => Error::new(e.kind(), "the disk is full, so nothing was written"),
        _ => e,
    };
    if path.exists() {
        return Err(ErrorKind::AlreadyExists.into());
    }
    let dir = path
        .parent()
        .filter(|d| !d.as_os_str().is_empty())
        .unwrap_or(std::path::Path::new("."));
    // Made with mode 0600.
    let mut f = tempfile::NamedTempFile::new_in(dir).map_err(words)?;
    f.write_all(bytes).map_err(words)?;
    f.as_file().sync_all().map_err(words)?;
    f.persist_noclobber(path)?;
    // So the name survives a power cut too. Windows can't open a folder.
    #[cfg(unix)]
    std::fs::File::open(dir)?.sync_all()?;
    Ok(())
}
