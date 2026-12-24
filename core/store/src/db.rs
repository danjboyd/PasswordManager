//! The SQLite file. It holds signed items as they were made or received, and
//! this device's own keys and settings sealed under the local key.

use crate::{Error, Result};
use rusqlite::{Connection, OptionalExtension, Transaction, params};
use std::path::Path;
use vault_model::{EntryId, RevisionId, VaultId};
use vault_verify::{Hash, Header, Item};

/// Written into the file's header, so other SQLite files are refused.
const APPLICATION_ID: i32 = 0x5641_554c; // "VAUL"
const SCHEMA: i32 = 1;

impl From<rusqlite::Error> for Error {
    fn from(e: rusqlite::Error) -> Self {
        match e.sqlite_error_code() {
            Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked) => {
                Self::InUse
            }
            Some(rusqlite::ErrorCode::NotADatabase) => Self::NotAVault,
            // SQLite's own words name tables and codes, never contents.
            _ => Self::Storage(e.to_string()),
        }
    }
}

/// An open vault file.
#[derive(Debug)]
pub struct Db(Connection);

/// A person's ID, and one of their statements with its signature.
pub type UserItem = ([u8; 32], Vec<u8>, Vec<u8>);

/// One stored item.
#[derive(Debug, Clone)]
pub struct Row {
    /// Its place in the file.
    pub id: i64,
    /// Its log number, once the server has given it one.
    pub number: Option<u64>,
    /// The item.
    pub item: Item,
}

fn number(n: u64) -> Result<i64> {
    i64::try_from(n).map_err(|_| Error::Damaged(vault_verify::Fault::Malformed))
}

impl Db {
    /// Create a new file that only this user can read, with its first contents.
    /// Everything happens in one transaction, so a file that was never
    /// finished counts as no file at all.
    ///
    /// # Errors
    /// [`Error::Exists`] if a vault or anything else is there.
    pub fn create(path: &Path, fill: impl FnOnce(&Tx<'_>) -> Result<()>) -> Result<Self> {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let new = match options.open(path) {
            Ok(_) => true,
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => false,
            Err(e) => return Err(Error::Storage(e.to_string())),
        };
        let c = match Self::connect(path) {
            Ok(db) if new || db.is_unfinished()? => db.0,
            Ok(_) | Err(Error::NotAVault | Error::InUse) => return Err(Error::Exists),
            Err(e) => return Err(e),
        };
        let made = Self::set_up(Self(c), fill);
        if made.is_err() && new {
            // Ours, made a moment ago, and it holds nothing.
            let _ = std::fs::remove_file(path);
        }
        made
    }

    /// A vault that exists only in memory, for reading a saved copy.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn in_memory(fill: impl FnOnce(&Tx<'_>) -> Result<()>) -> Result<Self> {
        Self::set_up(Self::configure(Connection::open_in_memory()?)?, fill)
    }

    fn connect(path: &Path) -> Result<Self> {
        let flags =
            rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX;
        Self::configure(Connection::open_with_flags(path, flags)?)
    }

    fn is_unfinished(&self) -> Result<bool> {
        let id: i32 = self
            .0
            .query_row("PRAGMA application_id", [], |r| r.get(0))?;
        let things: i64 = self
            .0
            .query_row("SELECT count(*) FROM sqlite_schema", [], |r| r.get(0))?;
        Ok(id == 0 && things == 0)
    }

    fn set_up(mut db: Self, fill: impl FnOnce(&Tx<'_>) -> Result<()>) -> Result<Self> {
        let tx = db.begin()?;
        tx.0.execute_batch(&format!(
            "CREATE TABLE meta (key TEXT PRIMARY KEY, value BLOB NOT NULL) WITHOUT ROWID;
             CREATE TABLE settings (key TEXT PRIMARY KEY, value BLOB NOT NULL) WITHOUT ROWID;
             CREATE TABLE user_items (
                user BLOB NOT NULL, number INTEGER NOT NULL,
                statement BLOB NOT NULL, signature BLOB NOT NULL,
                PRIMARY KEY (user, number)) WITHOUT ROWID;
             CREATE TABLE items (
                id INTEGER PRIMARY KEY,
                vault BLOB NOT NULL,
                number INTEGER, log_hash BLOB,
                entry BLOB, revision BLOB UNIQUE,
                author BLOB, count INTEGER,
                body BLOB NOT NULL, signature BLOB NOT NULL,
                summary BLOB, secrets BLOB,
                time INTEGER NOT NULL,
                head INTEGER NOT NULL DEFAULT 0,
                UNIQUE (vault, number));
             CREATE INDEX heads ON items (vault) WHERE head = 1;
             CREATE INDEX statements ON items (vault) WHERE revision IS NULL;
             CREATE INDEX unsent ON items (vault) WHERE number IS NULL;
             CREATE UNIQUE INDEX chains ON items (vault, author, count) WHERE revision IS NOT NULL;
             CREATE INDEX entries ON items (entry);
             PRAGMA application_id = {APPLICATION_ID};
             PRAGMA user_version = {SCHEMA};"
        ))?;
        fill(&tx)?;
        tx.commit()?;
        Ok(db)
    }

    /// Open an existing file. Only one program may have it open.
    ///
    /// # Errors
    /// [`Error::NotFound`], [`Error::InUse`] or [`Error::NotAVault`].
    pub fn open(path: &Path) -> Result<Self> {
        if !path.is_file() {
            return Err(Error::NotFound);
        }
        let db = Self::connect(path)?;
        if db.is_unfinished()? {
            return Err(Error::NotFound);
        }
        let id: i32 = db.0.query_row("PRAGMA application_id", [], |r| r.get(0))?;
        let version: i32 = db.0.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if id != APPLICATION_ID || version != SCHEMA {
            return Err(Error::NotAVault);
        }
        Ok(db)
    }

    fn configure(c: Connection) -> Result<Self> {
        c.busy_timeout(std::time::Duration::from_millis(200))?;
        // Hold the file for as long as it's open, survive power cuts, and
        // overwrite what's deleted.
        c.execute_batch(
            "PRAGMA locking_mode = EXCLUSIVE;
             PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = EXTRA;
             PRAGMA secure_delete = ON;
             PRAGMA temp_store = MEMORY;
             PRAGMA trusted_schema = OFF;
             PRAGMA cell_size_check = ON;
             BEGIN EXCLUSIVE; COMMIT;",
        )?;
        Ok(Self(c))
    }

    /// Start a transaction. Nothing is kept unless it's committed.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn begin(&mut self) -> Result<Tx<'_>> {
        Ok(Tx(self.0.transaction()?))
    }

    /// A value this program needs before unlocking.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn meta(&self, key: &str) -> Result<Option<Vec<u8>>> {
        Ok(self
            .0
            .query_row("SELECT value FROM meta WHERE key = ?1", [key], |r| r.get(0))
            .optional()?)
    }

    /// A sealed setting.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn setting(&self, key: &str) -> Result<Option<Vec<u8>>> {
        Ok(self
            .0
            .query_row("SELECT value FROM settings WHERE key = ?1", [key], |r| {
                r.get(0)
            })
            .optional()?)
    }

    /// Every known person's statements, in order: `(user, statement, signature)`.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn user_items(&self) -> Result<Vec<UserItem>> {
        let mut q = self
            .0
            .prepare("SELECT user, statement, signature FROM user_items ORDER BY user, number")?;
        let rows = q.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The vaults in this file.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn vaults(&self) -> Result<Vec<VaultId>> {
        let mut q = self
            .0
            .prepare("SELECT vault FROM items GROUP BY vault ORDER BY min(id)")?;
        let rows = q.query_map([], |r| r.get(0).map(VaultId))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    fn items(&self, filter: &str, vault: VaultId) -> Result<Vec<Row>> {
        let mut q = self.0.prepare(&format!(
            "SELECT id, number, revision IS NULL, body, signature, summary, secrets
             FROM items WHERE vault = ?1 AND {filter} ORDER BY number IS NULL, number, id"
        ))?;
        let rows = q.query_map([vault.0], |r| {
            let (body, signature) = (r.get(3)?, r.get(4)?);
            let item = if r.get(2)? {
                Item::Statement {
                    statement: body,
                    signature,
                }
            } else {
                let parts: (Option<Vec<u8>>, Option<Vec<u8>>) = (r.get(5)?, r.get(6)?);
                Item::Revision {
                    header: body,
                    signature,
                    parts: parts.0.zip(parts.1),
                }
            };
            Ok(Row {
                id: r.get(0)?,
                number: r.get::<_, Option<i64>>(1)?.and_then(|n| n.try_into().ok()),
                item,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Everything in a vault: numbered items first, then those not yet sent.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn all(&self, vault: VaultId) -> Result<Vec<Row>> {
        self.items("1", vault)
    }

    /// Statements about members and keys.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn statements(&self, vault: VaultId) -> Result<Vec<Row>> {
        self.items("revision IS NULL", vault)
    }

    /// Items the server doesn't have yet, oldest first.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn unsent(&self, vault: VaultId) -> Result<Vec<Row>> {
        self.items("number IS NULL", vault)
    }

    /// Revisions that nothing replaces: `(header, sealed summary)`.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn heads(&self, vault: VaultId) -> Result<Vec<(Vec<u8>, Vec<u8>)>> {
        let mut q = self
            .0
            .prepare("SELECT body, summary FROM items WHERE vault = ?1 AND head = 1")?;
        let rows = q.query_map([vault.0], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// One revision: `(header, summary, secrets)`. Contents may have been dropped.
    ///
    /// # Errors
    /// [`Error::NotFound`].
    #[allow(clippy::type_complexity)]
    pub fn revision(&self, id: RevisionId) -> Result<(Vec<u8>, Option<(Vec<u8>, Vec<u8>)>)> {
        self.0
            .query_row(
                "SELECT body, summary, secrets FROM items WHERE revision = ?1",
                [id.0],
                |r| {
                    let (a, b): (Option<_>, Option<_>) = (r.get(1)?, r.get(2)?);
                    Ok((r.get(0)?, a.zip(b)))
                },
            )
            .optional()?
            .ok_or(Error::NotFound)
    }

    /// The last header of each device in a vault: `(header)`.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn last_headers(&self, vault: VaultId) -> Result<Vec<Vec<u8>>> {
        let mut q = self.0.prepare(
            "SELECT body, max(count) FROM items
             WHERE vault = ?1 AND revision IS NOT NULL GROUP BY author",
        )?;
        let rows = q.query_map([vault.0], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The last log number and hash this device has.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn log_end(&self, vault: VaultId) -> Result<(u64, Hash)> {
        let end: Option<(i64, Hash)> = self
            .0
            .query_row(
                "SELECT number, log_hash FROM items
                 WHERE vault = ?1 AND number IS NOT NULL ORDER BY number DESC LIMIT 1",
                [vault.0],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        Ok(match end {
            Some((n, h)) => (n.try_into().unwrap_or(0), h),
            None => (0, vault_verify::NO_HASH),
        })
    }

    /// Whether SQLite finds its own file sound.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn is_sound(&self) -> Result<bool> {
        let s: String = self
            .0
            .query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
        Ok(s == "ok")
    }
}

/// Changes that happen together or not at all.
#[derive(Debug)]
pub struct Tx<'a>(Transaction<'a>);

impl Tx<'_> {
    /// Keep the changes.
    ///
    /// # Errors
    /// If SQLite fails; nothing is then kept.
    pub fn commit(self) -> Result<()> {
        Ok(self.0.commit()?)
    }

    /// Store a value this program needs before unlocking.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn set_meta(&self, key: &str, value: &[u8]) -> Result<()> {
        self.0.execute(
            "INSERT OR REPLACE INTO meta (key, value) VALUES (?1, ?2)",
            params![key, value],
        )?;
        Ok(())
    }

    /// Store a sealed setting, or remove it.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn set_setting(&self, key: &str, value: Option<&[u8]>) -> Result<()> {
        match value {
            Some(v) => self.0.execute(
                "INSERT OR REPLACE INTO settings (key, value) VALUES (?1, ?2)",
                params![key, v],
            )?,
            None => self
                .0
                .execute("DELETE FROM settings WHERE key = ?1", [key])?,
        };
        Ok(())
    }

    /// Remove every setting, when the key that sealed them is lost.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn clear_settings(&self) -> Result<()> {
        self.0.execute("DELETE FROM settings", [])?;
        Ok(())
    }

    /// Store a person's statement.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn add_user_item(
        &self,
        user: &[u8; 32],
        n: u64,
        statement: &[u8],
        signature: &[u8],
    ) -> Result<()> {
        self.0.execute(
            "INSERT INTO user_items (user, number, statement, signature) VALUES (?1, ?2, ?3, ?4)",
            params![user, number(n)?, statement, signature],
        )?;
        Ok(())
    }

    /// Store an item that has been checked. `place` is its log number and hash.
    ///
    /// # Errors
    /// If it names a revision to replace that isn't here, or SQLite fails.
    pub fn add_item(&self, vault: VaultId, item: &Item, place: Option<(u64, Hash)>) -> Result<()> {
        let time = number(crate::now())?;
        let (n, hash) = match place {
            Some((n, h)) => (Some(number(n)?), Some(h)),
            None => (None, None),
        };
        match item {
            Item::Statement {
                statement,
                signature,
            } => {
                self.0.execute(
                    "INSERT INTO items (vault, number, log_hash, body, signature, time)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                    params![vault.0, n, hash, statement, signature, time],
                )?;
            }
            Item::Revision {
                header,
                signature,
                parts,
            } => {
                let h = Header::decode(header)?;
                self.replace(h.entry, &h.parents)?;
                let (summary, secrets) = parts.as_ref().map(|(a, b)| (a, b)).unzip();
                self.0.execute(
                    "INSERT INTO items (vault, number, log_hash, entry, revision, author, count,
                                        body, signature, summary, secrets, time, head)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, 1)",
                    params![
                        vault.0,
                        n,
                        hash,
                        h.entry.0,
                        h.revision.0,
                        h.author.0,
                        number(h.count)?,
                        header,
                        signature,
                        summary,
                        secrets,
                        time
                    ],
                )?;
            }
        }
        Ok(())
    }

    fn replace(&self, entry: EntryId, parents: &[RevisionId]) -> Result<()> {
        for p in parents {
            let found = self.0.execute(
                "UPDATE items SET head = 0 WHERE revision = ?1 AND entry = ?2",
                params![p.0, entry.0],
            )?;
            if found != 1 {
                return Err(vault_verify::Fault::Chain.into());
            }
        }
        Ok(())
    }

    /// Drop what replaced revisions hold, keeping their headers: for one entry,
    /// or for all entries when replaced before `before`.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn drop_contents(&self, entry: Option<EntryId>, before: u64) -> Result<usize> {
        Ok(self.0.execute(
            "UPDATE items SET summary = NULL, secrets = NULL
             WHERE head = 0 AND summary IS NOT NULL AND time <= ?2 AND (?1 IS NULL OR entry = ?1)",
            params![entry.map(|e| e.0), number(before)?],
        )?)
    }

    /// The server has given an unsent item its place in the log.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn set_place(&self, id: i64, n: u64, hash: &Hash) -> Result<()> {
        self.0.execute(
            "UPDATE items SET number = ?2, log_hash = ?3 WHERE id = ?1",
            params![id, number(n)?, hash],
        )?;
        Ok(())
    }
}
