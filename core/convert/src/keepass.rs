//! KeePass files: KDBX 3.1 and 4 in, 4.1 out.

use crate::secret_text;
use crate::{Builder, Error, Read, Result, count, site};
use chrono::{DateTime, NaiveDateTime};
use keepass::config::{DatabaseConfig, KdfConfig};
use keepass::db::{
    Entry as KpEntry, EntryRef, GroupId, GroupRef, History, Value as KpValue, fields,
};
use keepass::error::{DatabaseKeyError, DatabaseOpenError};
use keepass::{Database, DatabaseKey};
use std::collections::{BTreeMap, BTreeSet};
use vault_crypto::sha512_256;
use vault_model::{EntryId, Kind, Value, VaultId, field};
use vault_store::{Entries, onetime};
use zeroize::Zeroizing;

/// Our own names for what KeePass has no field for. An export read back in
/// finds them again.
const KIND: &str = "Vault kind";
const NAMES: [(u64, &str); 6] = [
    (field::NETWORK, "Network name"),
    (field::WIFI_SECURITY, "Security"),
    (field::CARD_NAME, "Name on card"),
    (field::CARD_NUMBER, "Card number"),
    (field::CARD_EXPIRY, "Expiry"),
    (field::CARD_CODE, "Security code"),
];
const KINDS: [(Kind, &str); 4] = [
    (Kind::Login, "Login"),
    (Kind::Wifi, "Wi-Fi"),
    (Kind::Card, "Card"),
    (Kind::Note, "Note"),
];
/// Where KeePassXC and `KeePass2Android` put more addresses.
const MORE_SITES: &str = "KP2A_URL";
/// The dash `KeePass` uses between groups when we join them.
const BETWEEN: &str = " / ";

fn seconds(t: Option<NaiveDateTime>) -> u64 {
    t.map_or(0, |t| t.and_utc().timestamp())
        .try_into()
        .unwrap_or(0)
}

fn date(seconds: u64) -> Option<NaiveDateTime> {
    DateTime::from_timestamp(i64::try_from(seconds).ok()?, 0).map(|t| t.naive_utc())
}

fn key(password: &str, key_file: Option<&[u8]>) -> Result<DatabaseKey> {
    let mut k = DatabaseKey::new();
    if !password.is_empty() || key_file.is_none() {
        k = k.with_password(password);
    }
    if let Some(mut f) = key_file {
        k = k
            .with_keyfile(&mut f)
            .map_err(|e| Error::Unreadable(e.to_string()))?;
    }
    Ok(k)
}

/// Whether a file looks like a KeePass file.
#[must_use]
pub fn is(file: &[u8]) -> bool {
    file.starts_with(&[0x03, 0xd9, 0xa2, 0x9a])
}

/// The most memory a file may ask for. `KeePassXC` offers 64 MB by default and
/// up to 1 GB for ordinary use.
const MOST_MEMORY: u64 = 2 << 30;
/// The most bytes to pass through in all, which takes minutes.
const MOST_WORK: u64 = 512 << 30;
/// The same for files that use AES, whose rounds are far shorter.
const MOST_ROUNDS: u64 = if cfg!(fuzzing) {
    1_000_000
} else {
    4_000_000_000
};

/// Take a piece with its length in front, in `N` bytes.
fn piece<'a, const N: usize>(b: &mut &'a [u8]) -> Option<&'a [u8]> {
    let (len, rest) = b.split_first_chunk::<N>()?;
    let len = len.iter().rfold(0usize, |n, b| n << 8 | usize::from(*b));
    let (piece, rest) = rest.split_at_checked(len)?;
    *b = rest;
    Some(piece)
}

/// What opening a file could take at most.
#[derive(Default)]
struct Cost {
    memory: u64,
    passes: u64,
    rounds: u64,
    lanes: u64,
    /// A number of another length than KeePass writes. The library would read
    /// the start of it.
    odd: bool,
}

impl Cost {
    /// The file says so itself, before any password is checked. It may say so
    /// more than once.
    fn of(file: &[u8]) -> Self {
        let mut c = Self::default();
        let Some((start, mut rest)) = file.split_first_chunk::<12>() else {
            return c;
        };
        // KeePass 1 has no fields, only places.
        if start[4..8] == [0x65, 0xfb, 0x4b, 0xb5] {
            c.rounds = file
                .get(120..124)
                .map_or(0, |b| c.number(&[b, &[0; 4]].concat()));
            return c;
        }
        let new = start[10] >= 4;
        while let Some((&id, after)) = rest.split_first() {
            rest = after;
            let field = if new {
                piece::<4>(&mut rest)
            } else {
                piece::<2>(&mut rest)
            };
            let Some(field) = field.filter(|_| id != 0) else {
                break;
            };
            if !new {
                if id == 6 {
                    c.rounds = c.rounds.max(c.number(field));
                }
                continue;
            }
            let mut d = field.get(2..).filter(|_| id == 11).unwrap_or_default();
            while let Some((_, after)) = d.split_first() {
                d = after;
                let (Some(name), Some(value)) = (piece::<4>(&mut d), piece::<4>(&mut d)) else {
                    break;
                };
                match name {
                    b"M" => c.memory = c.memory.max(c.number(value)),
                    b"I" => c.passes = c.passes.max(c.number(value)),
                    b"R" => c.rounds = c.rounds.max(c.number(value)),
                    b"P" => {
                        let four = value.first_chunk().filter(|_| value.len() == 4);
                        c.odd |= four.is_none();
                        let lanes = four.map_or(0, |b| u32::from_le_bytes(*b));
                        c.lanes = c.lanes.max(lanes.into());
                    }
                    _ => {}
                }
            }
        }
        c
    }

    fn number(&mut self, b: &[u8]) -> u64 {
        let eight = b.try_into().map(u64::from_le_bytes);
        self.odd |= eight.is_err();
        eight.unwrap_or(0)
    }
}

/// Read a KeePass file. The same file always gives the same entry IDs.
///
/// # Errors
/// [`Error::WrongKey`] or [`Error::Unreadable`].
pub fn read(file: &[u8], password: &str, key_file: Option<&[u8]>, vault: VaultId) -> Result<Read> {
    let cost = Cost::of(file);
    if cost.odd {
        return Err(Error::Unreadable("it is damaged".into()));
    }
    // Each is a thread. KeePass's own programs offer 128 at most.
    if cost.lanes > 128 {
        return Err(Error::Unreadable(
            "opening it would take too many threads at once. Lower that in KeePass first".into(),
        ));
    }
    if cost.memory.saturating_mul(cost.passes) > MOST_WORK || cost.rounds > MOST_ROUNDS {
        return Err(Error::Unreadable(
            "opening it would take far too long. Lower its key settings in KeePass first".into(),
        ));
    }
    if cost.memory > MOST_MEMORY {
        return Err(Error::Unreadable(
            "opening it would take more than 2 GB of memory. Lower that in KeePass first".into(),
        ));
    }
    // The library panics on some damaged files. It shares nothing with us, so
    // there's nothing half done to worry about.
    let key = key(password, key_file)?;
    let parse = std::panic::AssertUnwindSafe(|| Database::parse(file, key));
    let db = std::panic::catch_unwind(parse)
        .map_err(|_| Error::Unreadable("it is damaged".into()))?
        .map_err(|e| match e {
            // The older format has no check of its own, so a wrong password shows
            // up as contents that don't decrypt.
            DatabaseOpenError::Key(DatabaseKeyError::IncorrectKey)
            | DatabaseOpenError::Cryptography(_) => Error::WrongKey,
            e => Error::Unreadable(e.to_string()),
        })?;
    let mut out = Read::default();
    let mut tally = Tally::default();
    let bin = db.recycle_bin().map(|g| g.id());
    walk(&db.root(), &[], bin, vault, &mut out, &mut tally)?;
    out.notes = tally.notes();
    Ok(out)
}

#[derive(Default)]
struct Tally {
    binned: usize,
    attachments: Vec<String>,
    moved: Vec<String>,
    tags: usize,
    expiring: usize,
    icons: usize,
    codes: Vec<String>,
}

impl Tally {
    fn notes(self) -> Vec<String> {
        let mut v = Vec::new();
        if self.binned > 0 {
            let n = count(self.binned, "entry", "entries");
            v.push(format!("{n} in the recycle bin stayed behind."));
        }
        for a in self.attachments {
            v.push(format!("The attachments of {a} stayed behind."));
        }
        for m in self.moved {
            v.push(format!("Extra fields of {m} are now in its notes."));
        }
        for c in self.codes {
            v.push(format!(
                "The one-time code of {c} couldn't be read. Its settings are now in its notes."
            ));
        }
        if self.tags > 0 {
            v.push(format!(
                "Tags on {} stayed behind.",
                count(self.tags, "entry", "entries")
            ));
        }
        if self.expiring > 0 {
            v.push(format!(
                "Expiry dates on {} stayed behind.",
                count(self.expiring, "entry", "entries")
            ));
        }
        if self.icons > 0 {
            v.push(format!(
                "Custom icons on {} stayed behind.",
                count(self.icons, "entry", "entries")
            ));
        }
        v
    }
}

fn walk(
    group: &GroupRef<'_>,
    path: &[String],
    bin: Option<GroupId>,
    vault: VaultId,
    out: &mut Read,
    tally: &mut Tally,
) -> Result<()> {
    if Some(group.id()) == bin {
        tally.binned = tally.binned.saturating_add(all_entries(group));
        return Ok(());
    }
    let category = path.join(BETWEEN);
    for e in group.entries() {
        out.drafts.push(entry(&e, &category, vault, tally)?);
    }
    for g in group.groups() {
        let mut path = path.to_vec();
        path.push(g.name.clone());
        walk(&g, &path, bin, vault, out, tally)?;
    }
    Ok(())
}

fn all_entries(g: &GroupRef<'_>) -> usize {
    g.groups()
        .map(|g| all_entries(&g))
        .fold(g.entries().count(), usize::saturating_add)
}

fn entry(
    e: &EntryRef<'_>,
    category: &str,
    vault: VaultId,
    tally: &mut Tally,
) -> Result<vault_store::Draft> {
    let title = match e.get_title().unwrap_or_default() {
        "" => e
            .get_url()
            .map(site)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "Untitled".into()),
        t => t.to_owned(),
    };
    let named = format!("“{title}”");
    let kind = e
        .get(KIND)
        .and_then(|k| KINDS.iter().find(|(_, name)| *name == k))
        .map(|(k, _)| *k);
    let password = e.get_password().unwrap_or_default();
    let mut notes = Zeroizing::new(e.get(fields::NOTES).unwrap_or_default().to_owned());
    // KeePass users keep notes as entries with nothing but notes.
    let bare = password.is_empty()
        && e.get_username().unwrap_or_default().is_empty()
        && e.get_url().unwrap_or_default().is_empty()
        && e.get_raw_otp_value().is_none();
    let kind = kind.unwrap_or(if bare && !notes.is_empty() {
        Kind::Note
    } else {
        Kind::Login
    });

    let changed = seconds(e.times.last_modification);
    let mut b = Builder::new(kind, changed);
    b.text(field::TITLE, &title)?;
    b.text(field::CATEGORY, category)?;
    b.text(field::USERNAME, e.get_username().unwrap_or_default())?;

    let mut known: BTreeSet<&str> = fields::KNOWN_FIELDS.into_iter().chain([KIND]).collect();
    let mut sites: Vec<String> = e.get_url().map(site).into_iter().collect();
    let custom: BTreeMap<&str, &KpValue<String>> =
        e.fields.iter().map(|(k, v)| (k.as_str(), v)).collect();
    for (name, v) in &custom {
        if name.starts_with(MORE_SITES) {
            sites.push(site(v.get()));
            known.insert(name);
        }
    }
    sites.retain(|s| !s.is_empty());
    let mut seen = BTreeSet::new();
    sites.retain(|s| seen.insert(s.clone()));
    b.sites(&sites);

    for (f, name) in NAMES {
        // Someone else's field may have the same name; only trust our own files.
        if e.get(KIND).is_some()
            && let Some(v) = e.get(name)
        {
            b.text(f, v)?;
            known.insert(name);
        }
    }

    let (code, used, broken) = one_time_code(&custom);
    if broken {
        tally.codes.push(named.clone());
    } else {
        known.extend(used);
    }
    if let Some(c) = code {
        b.text(field::ONE_TIME_CODE, &c)?;
    }

    // Everything else goes to the notes, where it can still be found.
    let mut moved = false;
    for (name, v) in &custom {
        if known.contains(name) || v.get().is_empty() {
            continue;
        }
        if !notes.is_empty() {
            notes.push('\n');
        }
        notes.push_str(name);
        notes.push_str(": ");
        notes.push_str(v.get());
        moved = true;
    }
    if moved && !broken {
        tally.moved.push(named.clone());
    }
    b.text(
        if kind == Kind::Note {
            field::TEXT
        } else {
            field::NOTES
        },
        &notes,
    )?;

    let (since, earlier) = passwords(e, password, changed)?;
    b.text_at(field::PASSWORD, password, since)?;

    if e.attachments().next().is_some() {
        tally.attachments.push(named);
    }
    tally.tags = tally.tags.saturating_add(usize::from(!e.tags.is_empty()));
    let expires = e.times.expires.unwrap_or(false);
    tally.expiring = tally.expiring.saturating_add(usize::from(expires));
    let icon = e.custom_icon().is_some();
    tally.icons = tally.icons.saturating_add(usize::from(icon));

    let uuid = e.id().uuid();
    let id = sha512_256(&[b"vault/import/keepass/v1", &vault.0, uuid.as_bytes()]);
    let id = id.first_chunk().copied().unwrap_or_default();
    Ok(b.build(EntryId(id), earlier))
}

/// When the current password was set, and the ones before it, oldest first.
fn passwords(e: &KpEntry, current: &str, changed: u64) -> Result<(u64, Vec<(u64, Value)>)> {
    let mut versions: Vec<(u64, &str)> = e
        .history
        .iter()
        .flat_map(|h| h.get_entries())
        .map(|h| {
            (
                seconds(h.times.last_modification),
                h.get_password().unwrap_or_default(),
            )
        })
        .collect();
    versions.sort_by_key(|(t, _)| *t);
    versions.push((changed, current));
    // Keep the first version of each run with the same password.
    versions.dedup_by(|b, a| a.1 == b.1);
    let since = versions.pop().map_or(changed, |(t, _)| t);
    let start = versions
        .len()
        .saturating_sub(field::history(field::PASSWORD));
    let earlier = versions
        .into_iter()
        .skip(start)
        .filter(|(_, p)| !p.is_empty())
        .map(|(t, p)| Ok((t, secret_text(p))))
        .collect::<Result<_>>()?;
    Ok((since, earlier))
}

/// A one-time code as an `otpauth://` address, the fields that held it, and
/// whether there was something we couldn't read.
fn one_time_code<'a>(
    custom: &BTreeMap<&'a str, &KpValue<String>>,
) -> (Option<Zeroizing<String>>, Vec<&'a str>, bool) {
    let get = |k: &str| {
        custom
            .get(k)
            .map(|v| v.get().trim())
            .filter(|v| !v.is_empty())
    };
    let clean = |s: &str| -> Option<Zeroizing<String>> {
        let s: Zeroizing<String> = Zeroizing::new(
            s.chars()
                .filter(|c| !matches!(c, ' ' | '-' | '='))
                .collect::<String>()
                .to_uppercase(),
        );
        let ok = !s.is_empty() && s.bytes().all(|b| matches!(b, b'A'..=b'Z' | b'2'..=b'7'));
        ok.then_some(s)
    };
    let address = |secret: &str, rest: &str| {
        Zeroizing::new(format!("otpauth://totp/Imported?secret={secret}{rest}"))
    };
    let names =
        |v: &[&str]| -> Vec<&'a str> { custom.keys().filter(|k| v.contains(k)).copied().collect() };
    if let Some(otp) = get(fields::OTP) {
        // KeePassXC writes an address; older plug-ins wrote `key=…&step=…`.
        if otp.starts_with("otpauth://") {
            return (
                Some(Zeroizing::new(otp.to_owned())),
                names(&[fields::OTP]),
                false,
            );
        }
        let part = |name: &str| otp.split('&').find_map(|p| p.strip_prefix(name));
        return match part("key=").and_then(clean) {
            Some(secret) => {
                let mut rest = Zeroizing::new(String::new());
                for (from, to) in [("step=", "&period="), ("size=", "&digits=")] {
                    if let Some(v) = part(from).and_then(|v| v.parse::<u32>().ok()) {
                        rest.push_str(&format!("{to}{v}"));
                    }
                }
                (Some(address(&secret, &rest)), names(&[fields::OTP]), false)
            }
            None => (None, Vec::new(), true),
        };
    }
    // KeeTrayTOTP and older KeePassXC: "30;6" beside the secret.
    if let Some(seed) = get("TOTP Seed") {
        let settings = get("TOTP Settings").unwrap_or("30;6");
        let mut s = settings.split(';');
        let step = s.next().and_then(|v| v.parse::<u32>().ok());
        let digits = s.next().and_then(|v| v.parse::<u32>().ok());
        return match (clean(seed), step, digits) {
            (Some(secret), Some(step), Some(digits)) => {
                let rest = format!("&period={step}&digits={digits}");
                (
                    Some(address(&secret, &rest)),
                    names(&["TOTP Seed", "TOTP Settings"]),
                    false,
                )
            }
            // Steam and other special kinds.
            _ => (None, Vec::new(), true),
        };
    }
    // KeePass 2.47 and later.
    if let Some(secret) = get("TimeOtp-Secret-Base32") {
        let mut rest = String::new();
        for (from, to) in [
            ("TimeOtp-Period", "&period="),
            ("TimeOtp-Length", "&digits="),
        ] {
            if let Some(v) = get(from).and_then(|v| v.parse::<u32>().ok()) {
                rest.push_str(&format!("{to}{v}"));
            }
        }
        match get("TimeOtp-Algorithm") {
            Some("HMAC-SHA-256") => rest.push_str("&algorithm=SHA256"),
            Some("HMAC-SHA-512") => rest.push_str("&algorithm=SHA512"),
            _ => {}
        }
        let used = names(&[
            "TimeOtp-Secret-Base32",
            "TimeOtp-Period",
            "TimeOtp-Length",
            "TimeOtp-Algorithm",
        ]);
        return match clean(secret) {
            Some(secret) => (Some(address(&secret, &rest)), used, false),
            None => (None, Vec::new(), true),
        };
    }
    (None, Vec::new(), false)
}

/// Write every entry that isn't deleted to a new KeePass 4.1 file.
///
/// # Errors
/// If an entry can't be opened, or the file can't be made.
pub fn write(session: &impl Entries, password: &str) -> Result<Vec<u8>> {
    let mut config = DatabaseConfig::default();
    // Above KeePassXC's own default.
    if let KdfConfig::Argon2 {
        iterations, memory, ..
    } = &mut config.kdf_config
    {
        *iterations = 10;
        *memory = 64 * 1024 * 1024;
    }
    let mut db = Database::with_config(config);
    db.meta.database_name = Some("Vault".into());
    db.meta.generator = Some("Vault".into());
    db.root_mut().edit(|g| g.name = "Vault".into());
    let mut groups: BTreeMap<String, GroupId> = BTreeMap::new();
    for l in session.list() {
        let e = session.entry(l.id)?;
        let category = l.summary.text(field::CATEGORY).to_owned();
        let group = if category.is_empty() {
            db.root().id()
        } else {
            *groups.entry(category.clone()).or_insert_with(|| {
                let mut root = db.root_mut();
                let mut g = root.add_group();
                g.name = category;
                g.id()
            })
        };
        let Some(mut group) = db.group_mut(group) else {
            continue;
        };
        let mut out = group.add_entry();
        fill(&mut out, &e, l.summary);
        let mut history = History::default();
        let earlier: Vec<_> = e.secrets.earlier(field::PASSWORD).collect();
        // KeePass keeps the newest first, as we do, but adds to the front.
        for old in earlier.iter().rev() {
            let mut past: KpEntry = (*out.as_ref()).clone();
            past.set_protected(fields::PASSWORD, old.value.as_text().unwrap_or_default());
            past.times.last_modification = date(old.time);
            past.history = None;
            history.add_entry(past);
        }
        if !earlier.is_empty() {
            out.history = Some(history);
        }
    }
    let mut file = Vec::new();
    db.save(&mut file, key(password, None)?)
        .map_err(|e| Error::Unreadable(e.to_string()))?;
    Ok(file)
}

fn fill(out: &mut KpEntry, e: &vault_model::Entry, s: &vault_model::Summary) {
    let secret = |f| {
        e.secrets
            .get(f)
            .and_then(Value::as_text)
            .unwrap_or_default()
    };
    out.set_unprotected(fields::TITLE, s.text(field::TITLE));
    out.set_unprotected(fields::USERNAME, s.text(field::USERNAME));
    out.set_protected(fields::PASSWORD, secret(field::PASSWORD));
    for (i, site) in s.sites().into_iter().enumerate() {
        let address = if site.contains("://") {
            site.to_owned()
        } else {
            format!("https://{site}")
        };
        match i {
            0 => out.set_unprotected(fields::URL, address),
            1 => out.set_unprotected(MORE_SITES, address),
            n => out.set_unprotected(format!("{MORE_SITES}_{}", n.saturating_sub(1)), address),
        }
    }
    // A note's own text goes where KeePass shows it. If a changed kind left
    // both behind, the hidden one follows.
    let (text, notes) = (secret(field::TEXT), secret(field::NOTES));
    let both = if text.is_empty() || notes.is_empty() {
        Zeroizing::new([text, notes].concat())
    } else {
        Zeroizing::new(format!("{text}\n\n{notes}"))
    };
    out.set_unprotected(fields::NOTES, both.as_str());
    let code = onetime::kept(&e.secrets);
    if !code.is_empty() {
        out.set_protected(fields::OTP, code.as_str());
    }
    let kind = s.kind();
    let mut ours = kind != Kind::Login;
    for (f, name) in NAMES {
        let v = if f < field::FIRST_SECRET {
            s.text(f)
        } else {
            secret(f)
        };
        if !v.is_empty() {
            ours = true;
            if f < field::FIRST_SECRET {
                out.set_unprotected(name, v);
            } else {
                out.set_protected(name, v);
            }
        }
    }
    if ours && let Some((_, name)) = KINDS.iter().find(|(k, _)| *k == kind) {
        out.set_unprotected(KIND, *name);
    }
    let changed = s.time(field::CHANGED).and_then(date);
    out.times.creation = changed;
    out.times.last_modification = changed;
}
