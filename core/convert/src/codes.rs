//! One-time codes from other authenticators: what Google Authenticator puts
//! into the QR codes of its export, and the plain file GNOME Authenticator and
//! FreeOTP+ write, with an `otpauth://` address on each line.

use crate::{Builder, Error, Imported, Read, Result, bring, count};
use std::collections::{BTreeMap, BTreeSet};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::mpsc::sync_channel;
use std::thread;
use std::time::Duration;
use vault_crypto::mac::CodeHash;
use vault_crypto::sha512_256;
use vault_model::{EntryId, Kind, VaultId, field};
use vault_store::onetime::{Moves, Recipe, plain, recipe};
use vault_store::{Session, now, seal::secret_text};
use zeroize::Zeroizing;

const GOOGLE: &str = "otpauth-migration://offline?";
/// No name is longer than this, and no secret.
const LONGEST: usize = 300;

/// Whether a file starts like one of these.
#[must_use]
pub fn is(file: &[u8]) -> bool {
    let file = file.strip_prefix(b"\xef\xbb\xbf").unwrap_or(file);
    let start = file.trim_ascii_start();
    ["otpauth://", "otpauth-migration://"].iter().any(|s| {
        start
            .get(..s.len())
            .is_some_and(|f| f.eq_ignore_ascii_case(s.as_bytes()))
    })
}

/// Read addresses, one on each line. For Google's, all the QR codes it showed.
///
/// # Errors
/// [`Error::Unreadable`] if there's no code in it at all.
pub fn read(text: &str) -> Result<Read> {
    let mut out = Read::default();
    let (mut strange, mut other) = (0usize, 0usize);
    let mut sets: BTreeMap<u64, (u64, BTreeSet<u64>)> = BTreeMap::new();
    for line in text.trim_start_matches('\u{feff}').lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let google = line
            .get(..GOOGLE.len())
            .is_some_and(|s| s.eq_ignore_ascii_case(GOOGLE));
        if google {
            let Some(p) = line
                .get(GOOGLE.len()..)
                .and_then(Payload::from_query)
                .filter(|p| p.size <= 1000)
            else {
                strange = strange.saturating_add(1);
                continue;
            };
            let set = sets.entry(p.id).or_default();
            set.0 = set.0.max(p.size);
            set.1.insert(p.index);
            other = other.saturating_add(p.other);
            out.codes.extend(p.codes);
        } else if let Some(r) = Recipe::read(line).filter(|_| is(line.as_bytes())) {
            if fits(&r) {
                out.codes.push(r);
            } else {
                strange = strange.saturating_add(1);
            }
        } else if is(line.as_bytes()) {
            other = other.saturating_add(1);
        } else {
            strange = strange.saturating_add(1);
        }
    }
    if other > 0 {
        let n = count(other, "code is", "codes are");
        out.notes.push(format!(
            "{n} of a kind Vault can’t make, such as Steam’s, and stayed behind."
        ));
    }
    if out.codes.is_empty() && other == 0 {
        return Err(Error::Unreadable("there’s no one-time code in it".into()));
    }
    if strange > 0 {
        let n = count(strange, "line", "lines");
        out.notes
            .push(format!("{n} couldn’t be read as a one-time code."));
    }
    for (size, seen) in sets.into_values() {
        let missing = (0..size).filter(|i| !seen.contains(i)).count();
        if missing > 0 {
            out.notes.push(format!(
                "Google Authenticator showed {size} QR codes, and {} here. Bring in the others too: nothing comes twice.",
                if missing == 1 { "one isn’t".to_owned() } else { format!("{missing} aren’t") }
            ));
        }
    }
    Ok(out)
}

/// The largest picture that's looked at, in points.
pub const PICTURE: usize = 100_000_000;

/// Nobody waits longer than this for a picture. An ordinary one takes a tenth
/// of a second, but one that's full of false corners takes hours.
const PATIENCE: Duration = Duration::from_secs(4);
/// Readers that nobody waits for any more. They can't be stopped.
static LATE: AtomicUsize = AtomicUsize::new(0);

/// What the QR codes in a picture say, one on each line. None without any, or
/// if it takes too long. It takes a byte for each point, 0 black and 255 white,
/// row by row.
#[must_use]
pub fn squares(grey: &[u8], width: usize) -> Option<Zeroizing<String>> {
    let height = grey.len().checked_div(width)?;
    if height == 0 || grey.len() > PICTURE || LATE.load(Ordering::Relaxed) >= 3 {
        return None;
    }
    let grey = Zeroizing::new(grey.to_vec());
    let (say, hear) = sync_channel(0);
    LATE.fetch_add(1, Ordering::Relaxed);
    let started = thread::Builder::new().stack_size(8 << 20).spawn(move || {
        let found = look(&grey, width, height);
        drop(grey);
        LATE.fetch_sub(1, Ordering::Relaxed);
        // Nobody may be listening by now. Then the text is wiped here.
        drop(say.send(found));
    });
    if started.is_err() {
        LATE.fetch_sub(1, Ordering::Relaxed);
        return None;
    }
    hear.recv_timeout(PATIENCE).ok().flatten()
}

fn look(grey: &[u8], width: usize, height: usize) -> Option<Zeroizing<String>> {
    let at = |x: usize, y: usize| {
        let i = y.saturating_mul(width).saturating_add(x);
        grey.get(i).copied().unwrap_or(255)
    };
    // The library panics on some damaged pictures. What it read before that
    // stays, and the damaged one is no code.
    let mut all = Zeroizing::new(String::new());
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let mut picture = rqrr::PreparedImage::prepare_from_greyscale(width, height, at);
        for grid in picture.detect_grids() {
            if let Ok(Ok((_, text))) = catch_unwind(AssertUnwindSafe(|| grid.decode())) {
                let text = Zeroizing::new(text);
                all.push_str(text.trim());
                all.push('\n');
            }
        }
    }));
    (!all.is_empty()).then_some(all)
}

/// The points of a BMP file without compression, as [`squares`] takes them, and
/// how wide it is. That's what Windows has on its clipboard.
#[must_use]
pub fn bitmap(file: &[u8]) -> Option<(Zeroizing<Vec<u8>>, usize)> {
    let long = |at: usize| {
        let b = file.get(at..at.checked_add(4)?)?.first_chunk()?;
        Some(u32::from_le_bytes(*b))
    };
    let size = |at| usize::try_from(long(at)?).ok();
    if !file.starts_with(b"BM") || long(30)? != 0 {
        return None;
    }
    let (start, width) = (size(10)?, size(18)?);
    // Below zero, its rows start at the top.
    let height = i32::from_le_bytes(long(22)?.to_le_bytes());
    let rows = usize::try_from(height.unsigned_abs()).ok()?;
    let point = match file.get(28..30)? {
        [24, 0] => 3,
        [32, 0] => 4,
        _ => return None,
    };
    let total = width.checked_mul(rows).filter(|n| *n <= PICTURE)?;
    let line = width.checked_mul(point)?.checked_next_multiple_of(4)?;
    if total == 0 || file.len() < start.checked_add(line.checked_mul(rows)?)? {
        return None;
    }
    let mut grey = Zeroizing::new(Vec::with_capacity(total));
    for y in 0..rows {
        let y = if height > 0 { rows - 1 - y } else { y };
        let row = file.get(start + y * line..)?.get(..width * point)?;
        grey.extend(row.chunks_exact(point).map(|c| {
            let at = |i: usize| c.get(i).copied().map_or(0, u32::from);
            u8::try_from((at(0) + at(1) * 6 + at(2) * 3) / 10).unwrap_or(255)
        }));
    }
    Some((grey, width))
}

fn fits(r: &Recipe) -> bool {
    r.secret.len() <= LONGEST && r.issuer.len() <= LONGEST && r.account.len() <= LONGEST
}

/// One QR code of Google's.
struct Payload {
    codes: Vec<Recipe>,
    /// Codes of kinds that aren't known.
    other: usize,
    size: u64,
    index: u64,
    id: u64,
}

impl Payload {
    fn from_query(query: &str) -> Option<Self> {
        let data = query.split('&').find_map(|p| p.strip_prefix("data="))?;
        let bytes = base64(&plain(data))?;
        let mut out = Self {
            codes: Vec::new(),
            other: 0,
            size: 0,
            index: 0,
            id: 0,
        };
        for f in Fields(&bytes) {
            match f? {
                (1, Field::Bytes(b)) => match code(b)? {
                    Some(r) if fits(&r) => out.codes.push(r),
                    _ => out.other = out.other.saturating_add(1),
                },
                (3, Field::Number(n)) => out.size = n,
                (4, Field::Number(n)) => out.index = n,
                (5, Field::Number(n)) => out.id = n,
                _ => {}
            }
        }
        Some(out)
    }
}

/// One account of Google's. The outer None is for something damaged.
#[allow(clippy::option_option)]
fn code(bytes: &[u8]) -> Option<Option<Recipe>> {
    let text = |b: &[u8]| core::str::from_utf8(b).ok().map(|s| s.trim().to_owned());
    let mut secret = Zeroizing::new(Vec::new());
    let (mut account, mut issuer) = (String::new(), String::new());
    let (mut hash, mut digits, mut kind, mut uses) = (0, 0, 0, 0);
    for f in Fields(bytes) {
        match f? {
            (1, Field::Bytes(b)) => secret = Zeroizing::new(b.to_vec()),
            (2, Field::Bytes(b)) => account = text(b)?,
            (3, Field::Bytes(b)) => issuer = text(b)?,
            (4, Field::Number(n)) => hash = n,
            (5, Field::Number(n)) => digits = n,
            (6, Field::Number(n)) => kind = n,
            (7, Field::Number(n)) => uses = n,
            _ => {}
        }
    }
    // Often "Shop:anna", with the issuer or without.
    if let Some((i, a)) = account.clone().split_once(':')
        && (issuer.is_empty() || issuer.eq_ignore_ascii_case(i.trim()))
    {
        a.trim().clone_into(&mut account);
        if issuer.is_empty() {
            i.trim().clone_into(&mut issuer);
        }
    }
    let known = || {
        Recipe {
            secret,
            hash: match hash {
                0 | 1 => CodeHash::Sha1,
                2 => CodeHash::Sha256,
                3 => CodeHash::Sha512,
                _ => return None,
            },
            digits: match digits {
                0 | 1 => 6,
                2 => 8,
                _ => return None,
            },
            moves: match kind {
                1 => Moves::Count(uses),
                2 => Moves::Time(30),
                _ => return None,
            },
            issuer,
            account,
        }
        .checked()
    };
    Some(known())
}

enum Field<'a> {
    Number(u64),
    Bytes(&'a [u8]),
}

/// The fields of a Protocol Buffers message, as far as Google uses them.
struct Fields<'a>(&'a [u8]);

impl<'a> Fields<'a> {
    fn number(&mut self) -> Option<u64> {
        let mut n = 0u64;
        for shift in (0..64).step_by(7) {
            let (b, rest) = self.0.split_first()?;
            self.0 = rest;
            n |= u64::from(b & 0x7f) << shift;
            if b & 0x80 == 0 {
                return Some(n);
            }
        }
        None
    }

    fn field(&mut self) -> Option<(u64, Field<'a>)> {
        let tag = self.number()?;
        let mut take = |n: u64| {
            let (a, b) = self.0.split_at_checked(usize::try_from(n).ok()?)?;
            self.0 = b;
            Some(a)
        };
        let value = match tag & 7 {
            1 => Field::Bytes(take(8)?),
            5 => Field::Bytes(take(4)?),
            0 => Field::Number(self.number()?),
            2 => {
                let n = self.number()?;
                let (a, b) = self.0.split_at_checked(usize::try_from(n).ok()?)?;
                self.0 = b;
                Field::Bytes(a)
            }
            _ => return None,
        };
        Some((tag >> 3, value))
    }
}

/// Each field, or None once something is damaged.
impl<'a> Iterator for Fields<'a> {
    type Item = Option<(u64, Field<'a>)>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.0.is_empty() {
            return None;
        }
        let f = self.field();
        if f.is_none() {
            self.0 = &[];
        }
        Some(f)
    }
}

/// Base 64, in either alphabet.
fn base64(text: &str) -> Option<Zeroizing<Vec<u8>>> {
    let mut out = Zeroizing::new(Vec::with_capacity(text.len()));
    let (mut held, mut bits) = (0u32, 0u32);
    for c in text.trim_end_matches('=').bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            // A plus that a web address turned into a space.
            b'+' | b'-' | b' ' => 62,
            b'/' | b'_' => 63,
            _ => return None,
        };
        held = ((held << 6) | u32::from(v)) & 0xffff;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(u8::try_from((held >> bits) & 0xff).ok()?);
        }
    }
    Some(out)
}

/// Whether a login is for whoever asks for this code: the same name to sign in
/// with, and the issuer is its title or in its site.
fn belongs(r: &Recipe, title: &str, username: &str, sites: &[&str]) -> bool {
    let bare = |s: &str| {
        s.chars()
            .filter(|c| c.is_alphanumeric())
            .flat_map(char::to_lowercase)
            .collect::<String>()
    };
    let issuer = bare(&r.issuer);
    let hosts = || {
        sites
            .iter()
            .filter_map(|s| s.split('/').next())
            .flat_map(|h| h.split('.'))
    };
    !issuer.is_empty()
        && !r.account.is_empty()
        && r.account.to_lowercase() == username.trim().to_lowercase()
        && (bare(title) == issuer || hosts().any(|part| bare(part) == issuer))
}

/// Bring codes in. A code this vault holds already stays as it is. One that
/// belongs to exactly one login goes there, unless others see that login too.
/// The rest become entries of their own.
pub(crate) fn import(session: &mut Session, codes: Vec<Recipe>) -> Result<Imported> {
    let vault = session.default_vault()?;
    let mark = |r: &Recipe| sha512_256(&[&r.secret]);
    let mut have = BTreeSet::new();
    let mut logins = Vec::new();
    for l in session.list() {
        if l.summary.has_code() {
            let e = session.entry(l.id)?;
            have.extend(recipe(&e.secrets).iter().map(mark));
        } else if l.summary.kind() == Kind::Login && l.vault == vault {
            logins.push(l.id);
        }
    }
    let mut done = Imported::default();
    let mut drafts = Vec::new();
    for r in codes {
        if !have.insert(mark(&r)) {
            done.already = done.already.saturating_add(1);
            continue;
        }
        let mut fit = Vec::new();
        for id in &logins {
            let s = session.summary(*id)?;
            if belongs(
                &r,
                s.text(field::TITLE),
                s.text(field::USERNAME),
                &s.sites(),
            ) {
                fit.push(*id);
            }
        }
        if let [id] = *fit {
            let e = session.entry(id)?;
            // One from before entries had the mark.
            if e.secrets.get(field::ONE_TIME_CODE).is_none() {
                let title = e.summary.text(field::TITLE).to_owned();
                let address = secret_text(&r.address())?;
                session.edit(id, |e| e.set(field::ONE_TIME_CODE, address))?;
                logins.retain(|l| *l != id);
                done.added = done.added.saturating_add(1);
                done.notes
                    .push(format!("The code for “{title}” is in that login now."));
                continue;
            }
        }
        drafts.push(draft(&r, vault)?);
    }
    let total = drafts.len();
    let added = bring(session, vault, drafts)?;
    done.added = done.added.saturating_add(added);
    done.already = done.already.saturating_add(total.saturating_sub(added));
    Ok(done)
}

fn draft(r: &Recipe, vault: VaultId) -> Result<vault_store::Draft> {
    let mut b = Builder::new(Kind::Login, now());
    let title = [&r.issuer, &r.account]
        .into_iter()
        .find(|t| !t.is_empty())
        .map_or("One-time code", String::as_str);
    b.text(field::TITLE, title)?;
    if !r.issuer.is_empty() {
        b.text(field::USERNAME, &r.account)?;
    }
    b.text(field::ONE_TIME_CODE, &r.address())?;
    // The same code gives the same ID, whichever app it came from.
    let h = sha512_256(&[b"vault/import/code/v1", &vault.0, &r.secret]);
    let id = EntryId(h.first_chunk().copied().unwrap_or_default());
    Ok(b.build(id, Vec::new()))
}
