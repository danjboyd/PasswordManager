//! See `include/vault_check.h`.

use qrcodegen::{QrCode, QrCodeEcc};
use std::collections::{BTreeMap, BTreeSet};
use std::panic::{AssertUnwindSafe, catch_unwind};
use vault_model::cbor::Fields;
use vault_model::{Blob, DeviceId, EntryId, RevisionId, Value, VaultId};
use vault_verify::session::{JOIN_LABEL, SESSION_LABEL, check, join_message, session_message};
use vault_verify::vault::People;
use vault_verify::{
    Chain, Fault, Hash, Header, Item, NO_HASH, Role, Shelf, UserLog, UserStatement, VaultLog,
};

type Result<T> = core::result::Result<T, Fault>;
const BAD: Fault = Fault::Malformed;

/// Most a request may hold.
const MOST: usize = 1000;

fn map(m: impl IntoIterator<Item = (u64, Value)>) -> Value {
    Value::Map(m.into_iter().collect())
}

fn row<const N: usize>(v: Value) -> Result<[Value; N]> {
    let Value::Array(a) = v else {
        return Err(BAD);
    };
    a.try_into().map_err(|_| BAD)
}

fn fixed<const N: usize>(v: &Value) -> Result<[u8; N]> {
    v.as_bytes().and_then(|b| b.try_into().ok()).ok_or(BAD)
}

fn list(m: &mut Fields, key: u64) -> Result<Vec<Value>> {
    let l = m.list(key)?;
    if l.len() > MOST { Err(BAD) } else { Ok(l) }
}

/// `[[statement, signature], …]`
fn signed(v: Vec<Value>) -> Result<Vec<(Vec<u8>, Vec<u8>)>> {
    v.into_iter()
        .map(|v| {
            let [s, sig] = row(v)?;
            let (s, sig) = s.as_bytes().zip(sig.as_bytes()).ok_or(BAD)?;
            Ok((s.to_vec(), sig.to_vec()))
        })
        .collect()
}

fn person(statements: &[(Vec<u8>, Vec<u8>)]) -> Result<UserLog> {
    UserLog::replay(statements.iter().map(|(s, sig)| (&s[..], &sig[..])))
}

/// In: `1` a person's statements from the first. Out: `1` user ID, `2` each
/// statement's hash, `3` current devices as `[ID, signing key]`, `4` IDs of
/// removed ones.
fn check_person(mut m: Fields) -> Result<Value> {
    let statements = signed(m.list(1)?)?;
    m.done()?;
    let log = person(&statements)?;
    let hashes = statements
        .iter()
        .map(|(s, _)| Value::bytes(&UserStatement::hash(s)));
    let devices = log
        .devices
        .values()
        .map(|d| Value::Array(vec![Value::bytes(&d.id.0), Value::bytes(&d.signing)]));
    let removed = log.removed.keys().map(|d| Value::bytes(&d.0));
    Ok(map([
        (1, Value::bytes(&log.id.0)),
        (2, Value::Array(hashes.collect())),
        (3, Value::Array(devices.collect())),
        (4, Value::Array(removed.collect())),
    ]))
}

fn items(v: Vec<Value>) -> Result<Vec<Item>> {
    v.into_iter().map(Item::from_value).collect()
}

fn founds(s: &vault_verify::VaultStatement) -> bool {
    s.nonce
        .is_some_and(|n| vault_verify::vault::vault_id(&n, s.author, &s.key_check) == s.vault)
}

/// In: `1` items. Out: `1` one row for each: `[vault, hash, revision, entry,
/// author, count, number seen, parents]`, or `[vault, hash]` for a statement; `2` is
/// there if the first item founds its vault, which its ID shows.
fn inspect(mut m: Fields) -> Result<Value> {
    let items = items(list(&mut m, 1)?)?;
    m.done()?;
    let mut rows = Vec::new();
    let mut bare: BTreeSet<RevisionId> = BTreeSet::new();
    for item in &items {
        let hash = Value::bytes(&item.hash());
        rows.push(Value::Array(match item {
            Item::Revision { header, parts, .. } => {
                let h = Header::decode(header)?;
                for p in &h.parents {
                    bare.remove(p);
                }
                if parts.is_none() {
                    bare.insert(h.revision);
                }
                vec![
                    Value::bytes(&h.vault.0),
                    hash,
                    Value::bytes(&h.revision.0),
                    Value::bytes(&h.entry.0),
                    Value::bytes(&h.author.0),
                    Value::Uint(h.count),
                    Value::Uint(h.seen_number),
                    Value::Array(h.parents.iter().map(|p| Value::bytes(&p.0)).collect()),
                ]
            }
            Item::Statement { statement, .. } => {
                let s = vault_verify::VaultStatement::decode(statement)?;
                vec![Value::bytes(&s.vault.0), hash]
            }
        }));
    }
    // Contents may be missing only where a later change here replaced them.
    // Otherwise other devices would be left without a current version.
    if bare.is_empty() {
        let founds = matches!(items.first(), Some(Item::Statement { statement, .. })
            if founds(&vault_verify::VaultStatement::decode(statement)?));
        let mut m = map([(1, Value::Array(rows))]);
        if let (true, Value::Map(m)) = (founds, &mut m) {
            m.insert(2, Value::Uint(1));
        }
        Ok(m)
    } else {
        Err(BAD)
    }
}

/// What the caller looked up, and what this request has added since.
#[derive(Debug, Default)]
struct Found {
    hashes: BTreeMap<u64, Hash>,
    entries: BTreeMap<RevisionId, EntryId>,
}

impl Shelf for Found {
    fn hash_at(&self, number: u64) -> Result<Option<Hash>> {
        Ok(if number == 0 {
            Some(NO_HASH)
        } else {
            self.hashes.get(&number).copied()
        })
    }

    fn entry_of(&self, revision: RevisionId) -> Result<Option<EntryId>> {
        Ok(self.entries.get(&revision).copied())
    }
}

/// In: `1` vault, `2` statements of each person ever in it, `3` the vault's own
/// as `[number, statement, signature]`, `4` each author's `[device, count, last
/// hash, number seen]`, `5` the last
/// number and `6` its log hash, `7` items to add, `8` `[number, log hash]` and
/// `9` `[revision, entry]` as looked up.
/// Out: `1` `[number, log hash, number seen]` for each item added, in order, `2`
/// the verdict on the first one refused, if any, and `3` who is a member now, as
/// `[user, 1 if only for recovery]`.
fn append(mut m: Fields) -> Result<Value> {
    let id = VaultId(m.array(1)?);
    let mut people = People::new();
    for p in m.list(2)? {
        let Value::Array(p) = p else {
            return Err(BAD);
        };
        let log = person(&signed(p)?)?;
        people.insert(log.id, log);
    }
    let mut log = VaultLog::empty(id);
    for v in m.list(3)? {
        let [number, statement, signature] = row(v)?;
        let number = number.as_uint().ok_or(BAD)?;
        let (statement, signature) = statement.as_bytes().zip(signature.as_bytes()).ok_or(BAD)?;
        let item = Item::Statement {
            statement: statement.to_vec(),
            signature: signature.to_vec(),
        };
        // Where it stands matters if it says that a server was restored.
        log.number = number.checked_sub(1).ok_or(BAD)?;
        log.apply(&item, &people, false)?;
    }
    for c in m.list(4)? {
        let [device, count, hash, seen] = row(c)?;
        let chain = Chain {
            count: count.as_uint().ok_or(BAD)?,
            last: fixed(&hash)?,
            seen: seen.as_uint().ok_or(BAD)?,
        };
        log.chains.insert(DeviceId(fixed(&device)?), chain);
    }
    log.number = m.uint(5)?;
    log.hash = m.array(6)?;
    let items = items(list(&mut m, 7)?)?;
    let mut found = Found::default();
    for v in m.list(8)? {
        let [n, hash] = row(v)?;
        found.hashes.insert(n.as_uint().ok_or(BAD)?, fixed(&hash)?);
    }
    for v in m.list(9)? {
        let [revision, entry] = row(v)?;
        found
            .entries
            .insert(RevisionId(fixed(&revision)?), EntryId(fixed(&entry)?));
    }
    m.done()?;
    found.hashes.insert(log.number, log.hash);
    let mut places = Vec::new();
    let mut verdict = None;
    for item in &items {
        match vault_verify::append(&mut log, &people, item, &found) {
            Ok((n, hash)) => {
                found.hashes.insert(n, hash);
                let mut seen = 0;
                if let Item::Revision { header, .. } = item {
                    let h = Header::decode(header)?;
                    found.entries.insert(h.revision, h.entry);
                    seen = log.chains.get(&h.author).map_or(0, |c| c.seen);
                }
                places.push(Value::Array(vec![
                    Value::Uint(n),
                    Value::bytes(&hash),
                    Value::Uint(seen),
                ]));
            }
            Err(f) => {
                verdict = Some(Value::Uint(code(f).unsigned_abs().into()));
                break;
            }
        }
    }
    let members = log
        .members
        .iter()
        .map(|(u, r)| {
            let recovery = u64::from(*r == Role::Recovery);
            Value::Array(vec![Value::bytes(&u.0), Value::Uint(recovery)])
        })
        .collect();
    let mut out = vec![(1, Value::Array(places)), (3, Value::Array(members))];
    out.extend(verdict.map(|v| (2, v)));
    Ok(map(out))
}

/// In: `1` server, `2` user, `3` device, `4` code, `5` signature, `6` the
/// device's signing key. Out: an empty map.
fn join(mut m: Fields) -> Result<Value> {
    let message = join_message(
        &m.array(1)?,
        vault_model::UserId(m.array(2)?),
        DeviceId(m.array(3)?),
        &m.bytes(4)?,
    );
    check(JOIN_LABEL, &message, &m.bytes(5)?, &m.bytes(6)?)?;
    m.done()?;
    Ok(map([]))
}

/// In: `1` server, `2` challenge, `3` device, `4` signature, `5` the device's
/// signing key. Out: an empty map.
fn session(mut m: Fields) -> Result<Value> {
    let message = session_message(&m.array(1)?, &m.array(2)?, DeviceId(m.array(3)?));
    check(SESSION_LABEL, &message, &m.bytes(4)?, &m.bytes(5)?)?;
    m.done()?;
    Ok(map([]))
}

/// In: `1` text. Out: `1` a QR code of it for a terminal, two rows to a line.
/// The colours are set, since many cameras can't read light on dark.
fn qr(mut m: Fields) -> Result<Value> {
    const QUIET: i32 = 4;
    let text = m.take(1)?;
    m.done()?;
    let code =
        QrCode::encode_text(text.as_text().ok_or(BAD)?, QrCodeEcc::Medium).map_err(|_| BAD)?;
    let around = -QUIET..code.size().saturating_add(QUIET);
    let mut out = String::new();
    for y in around.clone().step_by(2) {
        out.push_str("\x1b[30;107m");
        for x in around.clone() {
            // Outside the code, everything is light.
            let below = code.get_module(x, y.saturating_add(1));
            out.push(match (code.get_module(x, y), below) {
                (true, true) => '█',
                (true, false) => '▀',
                (false, true) => '▄',
                (false, false) => ' ',
            });
        }
        out.push_str("\x1b[0m\n");
    }
    Ok(map([(1, Value::text(&out))]))
}

fn code(f: Fault) -> i32 {
    match f {
        Fault::Malformed => 1,
        Fault::Forged => 2,
        Fault::NotAllowed => 3,
        Fault::Chain => 4,
        Fault::LogHash => 5,
        Fault::KeyNumber => 6,
        Fault::Internal => 7,
    }
}

/// The checks without the C around them.
///
/// # Errors
/// Any [`Fault`].
pub fn run(kind: i32, input: &[u8]) -> Result<Vec<u8>> {
    if kind == 5 {
        return Ok(vault_crypto::sha512_256(&[input]).to_vec());
    }
    let value = Value::decode(&Blob::from(input))?;
    if kind == 1 {
        return Ok(Vec::new());
    }
    let m = Fields::from_value(value)?;
    let out = match kind {
        2 => check_person(m),
        3 => inspect(m),
        4 => append(m),
        6 => join(m),
        7 => session(m),
        8 => qr(m),
        _ => Err(BAD),
    }?;
    Ok(out.encode())
}

/// See the header.
///
/// # Safety
/// `input` must point to `len` readable bytes, and `out` and `out_len` must be
/// writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vs_check(
    kind: i32,
    input: *const u8,
    len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    if out.is_null() || out_len.is_null() || (input.is_null() && len > 0) {
        return code(BAD);
    }
    let input = if len == 0 {
        &[][..]
    } else {
        // SAFETY: not null, and the caller promises `len` readable bytes.
        unsafe { core::slice::from_raw_parts(input, len) }
    };
    let done = catch_unwind(AssertUnwindSafe(|| run(kind, input))).unwrap_or(Err(Fault::Internal));
    let (verdict, bytes) = match done {
        Ok(b) => (0, b.into_boxed_slice()),
        Err(f) => (code(f), Box::default()),
    };
    // SAFETY: both are writable, by the caller's promise.
    unsafe {
        *out_len = bytes.len();
        *out = if verdict == 0 {
            Box::into_raw(bytes).cast::<u8>()
        } else {
            core::ptr::null_mut()
        };
    }
    verdict
}

/// Free an answer.
///
/// # Safety
/// `out` and `len` must come from one [`vs_check`], and not be freed twice.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vs_free(out: *mut u8, len: usize) {
    if !out.is_null() {
        // SAFETY: this is the box `vs_check` gave away.
        drop(unsafe { Box::from_raw(core::ptr::slice_from_raw_parts_mut(out, len)) });
    }
}

#[cfg(test)]
#[test]
fn a_qr_code_is_drawn_as_it_is() {
    let text = "https://vault.example#ABCDE-FGHJK";
    let Ok(Value::Map(m)) = qr_of(text) else {
        unreachable!()
    };
    let drawn = m.get(&1).and_then(Value::as_text).unwrap_or_default();
    let rows: Vec<Vec<char>> = drawn
        .lines()
        .map(|l| {
            l.trim_start_matches("\x1b[30;107m")
                .trim_end_matches("\x1b[0m")
                .chars()
                .collect()
        })
        .collect();
    let code = QrCode::encode_text(text, QrCodeEcc::Medium);
    let code = code.as_ref().ok();
    let size = code.map_or(0, QrCode::size);
    assert!(size > 20);
    for y in -4..size + 4 {
        for x in -4..size + 4 {
            let (row, column) = ((y + 4) as usize, (x + 4) as usize);
            let c = rows.get(row / 2).and_then(|r| r.get(column));
            let dark = match c {
                Some('█') => true,
                Some('▀') => row % 2 == 0,
                Some('▄') => row % 2 == 1,
                Some(' ') => false,
                _ => unreachable!("{row} {column}"),
            };
            assert_eq!(Some(dark), code.map(|q| q.get_module(x, y)));
        }
    }
}

#[cfg(test)]
fn qr_of(text: &str) -> Result<Value> {
    qr(Fields::from_value(map([(1, Value::text(text))])).map_err(|_| BAD)?)
}
