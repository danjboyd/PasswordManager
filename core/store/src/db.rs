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
/// How long to wait where a file is shared.
const WAIT_FOR_OTHERS: std::time::Duration = std::time::Duration::from_secs(2);

impl From<rusqlite::Error> for Error {
    fn from(e: rusqlite::Error) -> Self {
        match e.sqlite_error_code() {
            Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked) => {
                Self::InUse
            }
            // Two changes with one ID, one number or one place in a chain.
            Some(rusqlite::ErrorCode::ConstraintViolation) => {
                Self::Damaged(vault_verify::Fault::Chain)
            }
            Some(rusqlite::ErrorCode::NotADatabase) => Self::NotAVault,
            Some(rusqlite::ErrorCode::ReadOnly) => Self::ReadOnly,
            Some(rusqlite::ErrorCode::DiskFull) => {
                Self::Storage("the disk is full, so nothing was changed".into())
            }
            // SQLite's own words name tables and codes, never contents.
            _ => Self::Storage(e.to_string()),
        }
    }
}

/// An open vault file.
#[derive(Debug)]
pub struct Db(Connection, Option<std::fs::File>);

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

/// The file beside a vault that says which program may write it, on a Mac.
fn owner_file(path: &Path) -> std::path::PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push("-owner");
    name.into()
}

/// Remove a closed vault that nobody can open any more, and what's beside it.
/// It's only noise without its key, so nothing is lost if this fails.
pub fn remove(path: &Path) {
    let _ = std::fs::remove_file(path);
    let _ = std::fs::remove_file(owner_file(path));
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
        let db = match Self::connect(path) {
            Ok(db) if new || db.is_unfinished()? => db,
            Ok(_) | Err(Error::NotAVault | Error::InUse) => return Err(Error::Exists),
            Err(e) => return Err(e),
        };
        let made = Self::set_up(db, fill);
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
        let c = Connection::open_with_flags(path, flags)?;
        // On a phone the filling extension reads the file while the app has it
        // open, and iOS stops an app that keeps a file locked while it sleeps.
        // No second app can open it there anyway.
        if cfg!(target_os = "ios") {
            return Self::configure_as(c, "NORMAL", WAIT_FOR_OTHERS);
        }
        // A Mac has such an extension too, but also other programs.
        if cfg!(target_os = "macos") {
            return Self::share(c, path);
        }
        Self::configure(c)
    }

    /// Let others read the file, but only this program write it.
    fn share(c: Connection, path: &Path) -> Result<Self> {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create(true).truncate(false);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let owner = options
            .open(owner_file(path))
            .map_err(|e| Error::Storage(e.to_string()))?;
        // A vault that just locked lets go of its file once the last thread is
        // done with it. SQLite waits for that, so this does too.
        let start = std::time::Instant::now();
        loop {
            match owner.try_lock() {
                Ok(()) => break,
                Err(std::fs::TryLockError::WouldBlock) if start.elapsed() < WAIT_FOR_OTHERS => {
                    std::thread::sleep(std::time::Duration::from_millis(5));
                }
                Err(std::fs::TryLockError::WouldBlock) => return Err(Error::InUse),
                Err(std::fs::TryLockError::Error(e)) => return Err(Error::Storage(e.to_string())),
            }
        }
        let mut db = Self::configure_as(c, "NORMAL", WAIT_FOR_OTHERS)?;
        db.1 = Some(owner);
        Ok(db)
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
             CREATE TABLE originals (
                revision BLOB PRIMARY KEY, replacement BLOB NOT NULL,
                body BLOB NOT NULL, signature BLOB NOT NULL,
                summary BLOB, secrets BLOB) WITHOUT ROWID;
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
        Self::connect(path)?.checked()
    }

    /// Open an existing file to read it, though a program that shares it may
    /// have it open. What's read until [`Db::done`] is from one moment.
    ///
    /// # Errors
    /// [`Error::NotFound`], [`Error::NotAVault`], or [`Error::InUse`] also when
    /// a write was cut short: only the app may put that right.
    pub fn open_to_read(path: &Path) -> Result<Self> {
        if !path.is_file() {
            return Err(Error::NotFound);
        }
        let flags =
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let read = || {
            let c = Connection::open_with_flags(path, flags)?;
            c.busy_timeout(WAIT_FOR_OTHERS)?;
            c.execute_batch(
                "PRAGMA temp_store = MEMORY;
                 PRAGMA trusted_schema = OFF;
                 PRAGMA cell_size_check = ON;
                 BEGIN;",
            )?;
            Self(c, None).checked()
        };
        read().map_err(|e| match e {
            Error::ReadOnly => Error::InUse,
            e => e,
        })
    }

    /// Let the others write again.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn done(&self) -> Result<()> {
        if !self.0.is_autocommit() {
            self.0.execute_batch("COMMIT")?;
        }
        Ok(())
    }

    fn checked(self) -> Result<Self> {
        let db = self;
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
        Self::configure_as(c, "EXCLUSIVE", std::time::Duration::from_millis(200))
    }

    /// Open a file the way a Mac does, for tests elsewhere.
    ///
    /// # Errors
    /// As [`Db::open`].
    #[doc(hidden)]
    pub fn open_shared(path: &Path) -> Result<Self> {
        let flags =
            rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let c = Connection::open_with_flags(path, flags)?;
        Self::share(c, path)?.checked()
    }

    fn configure_as(c: Connection, locking: &str, wait: std::time::Duration) -> Result<Self> {
        c.busy_timeout(wait)?;
        // Hold the file for as long as it's open, survive power cuts, and
        // overwrite what's deleted.
        c.execute_batch(&format!(
            "PRAGMA locking_mode = {locking};
             PRAGMA journal_mode = DELETE;
             PRAGMA synchronous = EXTRA;
             PRAGMA secure_delete = ON;
             PRAGMA temp_store = MEMORY;
             PRAGMA trusted_schema = OFF;
             PRAGMA cell_size_check = ON;
             BEGIN EXCLUSIVE; COMMIT;"
        ))?;
        Ok(Self(c, None))
    }

    /// Whether it was opened only to read.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn only_reads(&self) -> Result<bool> {
        Ok(self.0.is_readonly("main")?)
    }

    /// Start a transaction. Nothing is kept unless it's committed.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn begin(&mut self) -> Result<Tx<'_>> {
        Ok(Tx(self.0.transaction()?))
    }
}

fn bytes<'a>(r: &'a rusqlite::Row<'_>, column: usize) -> Result<&'a [u8]> {
    let v = r.get_ref(column)?;
    v.as_blob()
        .map_err(|_| crate::Error::Damaged(vault_verify::Fault::Malformed))
}

/// Reading, both outside a transaction and inside one, where it sees the
/// changes made so far.
pub trait Reads {
    /// The connection.
    #[doc(hidden)]
    fn c(&self) -> &Connection;

    /// A value this program needs before unlocking.
    ///
    /// # Errors
    /// If SQLite fails.
    fn meta(&self, key: &str) -> Result<Option<Vec<u8>>> {
        Ok(self
            .c()
            .query_row("SELECT value FROM meta WHERE key = ?1", [key], |r| r.get(0))
            .optional()?)
    }

    /// A sealed setting.
    ///
    /// # Errors
    /// If SQLite fails.
    fn setting(&self, key: &str) -> Result<Option<Vec<u8>>> {
        Ok(self
            .c()
            .query_row("SELECT value FROM settings WHERE key = ?1", [key], |r| {
                r.get(0)
            })
            .optional()?)
    }

    /// Every known person's statements, in order: `(user, statement, signature)`.
    ///
    /// # Errors
    /// If SQLite fails.
    fn user_items(&self) -> Result<Vec<UserItem>> {
        let mut q = self
            .c()
            .prepare("SELECT user, statement, signature FROM user_items ORDER BY user, number")?;
        let rows = q.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The vaults in this file.
    ///
    /// # Errors
    /// If SQLite fails.
    fn vaults(&self) -> Result<Vec<VaultId>> {
        let mut q = self
            .c()
            .prepare("SELECT vault FROM items GROUP BY vault ORDER BY min(id)")?;
        let rows = q.query_map([], |r| r.get(0).map(VaultId))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    #[doc(hidden)]
    fn items(&self, filter: &str, vault: VaultId) -> Result<Vec<Row>> {
        let mut q = self.c().prepare(&format!(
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
    fn all(&self, vault: VaultId) -> Result<Vec<Row>> {
        self.items("1", vault)
    }

    /// Statements about members and keys.
    ///
    /// # Errors
    /// If SQLite fails.
    fn statements(&self, vault: VaultId) -> Result<Vec<Row>> {
        self.items("revision IS NULL", vault)
    }

    /// Items the server doesn't have yet, oldest first.
    ///
    /// # Errors
    /// If SQLite fails.
    fn unsent(&self, vault: VaultId) -> Result<Vec<Row>> {
        self.items("number IS NULL", vault)
    }

    /// Revisions that nothing replaces: header and sealed summary. One at a
    /// time, because with their signatures they take more than all that's kept.
    ///
    /// # Errors
    /// If SQLite fails.
    fn each_head(
        &self,
        vault: VaultId,
        mut f: impl FnMut(&[u8], &[u8]) -> Result<()>,
    ) -> Result<()> {
        let mut q = self.c().prepare(
            "SELECT body, coalesce(summary, x'') FROM items WHERE vault = ?1 AND head = 1",
        )?;
        let mut rows = q.query([vault.0])?;
        while let Some(r) = rows.next()? {
            f(bytes(r, 0)?, bytes(r, 1)?)?;
        }
        Ok(())
    }

    /// One revision: `(header, summary, secrets)`. Contents may have been dropped.
    ///
    /// # Errors
    /// [`Error::NotFound`].
    #[allow(clippy::type_complexity)]
    fn revision(&self, id: RevisionId) -> Result<(Vec<u8>, Option<(Vec<u8>, Vec<u8>)>)> {
        self.c()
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

    /// The last header of each device in a vault, counting changes not yet sent
    /// or only those with a number.
    ///
    /// # Errors
    /// If SQLite fails.
    fn last_headers(&self, vault: VaultId, unsent: bool) -> Result<Vec<Vec<u8>>> {
        let mut q = self.c().prepare(
            "SELECT body, max(count) FROM items
             WHERE vault = ?1 AND revision IS NOT NULL AND (?2 OR number IS NOT NULL)
             GROUP BY author",
        )?;
        let rows = q.query_map(params![vault.0, unsent], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The last log number and hash this device has.
    ///
    /// # Errors
    /// If SQLite fails.
    fn log_end(&self, vault: VaultId) -> Result<(u64, Hash)> {
        let end: Option<(i64, Hash)> = self
            .c()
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

    /// The log hash at a number, if this device has it. At 0 it's 32 zeros.
    ///
    /// # Errors
    /// If SQLite fails.
    fn hash_at(&self, vault: VaultId, n: u64) -> Result<Option<Hash>> {
        if n == 0 {
            return Ok(Some(vault_verify::NO_HASH));
        }
        Ok(self
            .c()
            .query_row(
                "SELECT log_hash FROM items WHERE vault = ?1 AND number = ?2",
                params![vault.0, number(n)?],
                |r| r.get(0),
            )
            .optional()?)
    }

    /// The entry a numbered revision belongs to.
    ///
    /// # Errors
    /// If SQLite fails.
    fn entry_of(&self, vault: VaultId, revision: RevisionId) -> Result<Option<EntryId>> {
        Ok(self
            .c()
            .query_row(
                "SELECT entry FROM items
                 WHERE revision = ?1 AND vault = ?2 AND number IS NOT NULL",
                params![revision.0, vault.0],
                |r| r.get(0).map(EntryId),
            )
            .optional()?)
    }

    /// Whether SQLite finds its own file sound.
    ///
    /// # Errors
    /// If SQLite fails.
    fn is_sound(&self) -> Result<bool> {
        let s: String = self
            .c()
            .query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
        Ok(s == "ok")
    }
}

impl Reads for Db {
    fn c(&self) -> &Connection {
        &self.0
    }
}

impl Reads for Tx<'_> {
    fn c(&self) -> &Connection {
        &self.0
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

    /// Forget a person's statements, to store their list again.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn clear_user(&self, user: &[u8; 32]) -> Result<()> {
        self.0
            .execute("DELETE FROM user_items WHERE user = ?1", [&user[..]])?;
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
    pub fn add_item(&self, vault: VaultId, item: &Item, place: Option<(u64, Hash)>) -> Result<i64> {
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
        Ok(self.0.last_insert_rowid())
    }

    /// An unsent item of ours that is exactly this one.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn find(&self, vault: VaultId, item: &Item) -> Result<Option<i64>> {
        let body = match item {
            Item::Revision { header, .. } => header,
            Item::Statement { statement, .. } => statement,
        };
        Ok(self
            .0
            .query_row(
                "SELECT id FROM items WHERE vault = ?1 AND number IS NULL AND body = ?2",
                params![vault.0, body],
                |r| r.get(0),
            )
            .optional()?)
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

    /// Try something that can be taken back without losing what came before.
    ///
    /// # Errors
    /// If SQLite fails. What `what` returns is passed on.
    pub fn attempt<T>(&self, what: impl FnOnce() -> Result<T>) -> Result<Result<T>> {
        self.0.execute_batch("SAVEPOINT attempt")?;
        let done = what();
        if done.is_err() {
            self.0.execute_batch("ROLLBACK TO attempt")?;
        }
        self.0.execute_batch("RELEASE attempt")?;
        Ok(done)
    }

    /// Drop what replaced revisions hold, keeping their headers: for one entry,
    /// or for all entries when replaced before `before`.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn drop_contents(&self, entry: Option<(VaultId, EntryId)>, before: u64) -> Result<usize> {
        Ok(self.0.execute(
            "UPDATE items SET summary = NULL, secrets = NULL
             WHERE head = 0 AND summary IS NOT NULL AND time <= ?2 AND (?1 IS NULL OR (entry = ?1 AND vault = ?3))",
            params![
                entry.map(|(_, e)| e.0),
                number(before)?,
                entry.map(|(v, _)| v.0)
            ],
        )?)
    }

    /// The server has given an unsent item its place in the log. If it stood in
    /// for a change made under an old key, the original goes now.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn set_place(&self, id: i64, n: u64, hash: &Hash) -> Result<()> {
        self.0.execute(
            "UPDATE items SET number = ?2, log_hash = ?3 WHERE id = ?1",
            params![id, number(n)?, hash],
        )?;
        self.0.execute(
            "DELETE FROM originals WHERE replacement = (SELECT revision FROM items WHERE id = ?1)",
            [id],
        )?;
        Ok(())
    }

    /// Put a change in place of an unsent one that the server refused because
    /// the vault key moved on. The original is kept aside.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn rewrite(&self, id: i64, item: &Item) -> Result<()> {
        let Item::Revision {
            header,
            signature,
            parts,
        } = item
        else {
            return Err(vault_verify::Fault::Malformed.into());
        };
        let h = Header::decode(header)?;
        let (summary, secrets) = parts.as_ref().map(|(a, b)| (a, b)).unzip();
        // If the replacement is itself replaced, the first original stays.
        let first = self.0.execute(
            "UPDATE originals SET replacement = ?2
             WHERE replacement = (SELECT revision FROM items WHERE id = ?1)",
            params![id, h.revision.0],
        )?;
        if first == 0 {
            self.0.execute(
                "INSERT INTO originals (revision, replacement, body, signature, summary, secrets)
                 SELECT revision, ?2, body, signature, summary, secrets FROM items WHERE id = ?1",
                params![id, h.revision.0],
            )?;
        }
        self.0.execute(
            "UPDATE items SET revision = ?2, body = ?3, signature = ?4, summary = ?5, secrets = ?6
             WHERE id = ?1",
            params![id, h.revision.0, header, signature, summary, secrets],
        )?;
        Ok(())
    }

    /// Take back the numbers after `n`, because a restored server lost them.
    /// Those items wait to be sent again, ahead of anything newer.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn unplace(&self, vault: VaultId, n: u64) -> Result<()> {
        let mut rows = self.items("(number IS NULL OR number > 0)", vault)?;
        rows.retain(|r| r.number.is_none_or(|m| m > n));
        self.reorder(&rows.iter().map(|r| r.id).collect::<Vec<_>>())
    }

    /// Make these items unsent, in this order.
    ///
    /// # Errors
    /// If SQLite fails.
    pub fn reorder(&self, ids: &[i64]) -> Result<()> {
        for id in ids {
            self.0.execute(
                "UPDATE items SET number = NULL, log_hash = NULL,
                                  id = (SELECT max(id) + 1 FROM items) WHERE id = ?1",
                [id],
            )?;
        }
        Ok(())
    }
}
