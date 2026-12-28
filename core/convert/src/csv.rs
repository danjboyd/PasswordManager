//! CSV files, for password managers that offer nothing better. A CSV file
//! isn't encrypted, so the app must warn before writing one.

use crate::{Builder, Error, Read, Result, count, site};
use std::collections::BTreeMap;
use vault_crypto::sha512_256;
use vault_model::{EntryId, Kind, Value, VaultId, field};
use vault_store::{Entries, now, onetime};
use zeroize::Zeroizing;

/// Column names other password managers use, in lower case.
const COLUMNS: [(&str, &[&str]); 8] = [
    (
        "title",
        &["title", "name", "account", "display name", "item name"],
    ),
    (
        "username",
        &[
            "username",
            "user name",
            "login_username",
            "login",
            "email",
            "login name",
            "user",
        ],
    ),
    ("password", &["password", "login_password", "pass"]),
    (
        "site",
        &[
            "url",
            "website",
            "login_uri",
            "web site",
            "site",
            "uri",
            "hostname",
        ],
    ),
    ("notes", &["notes", "note", "extra", "comments", "comment"]),
    (
        "category",
        &["category", "folder", "group", "grouping", "tags"],
    ),
    (
        "code",
        &["otpauth", "totp", "login_totp", "otp", "one-time code"],
    ),
    ("kind", &["kind"]),
];

/// Read a CSV file whose first row names its columns.
///
/// # Errors
/// [`Error::Unreadable`].
pub fn read(file: &[u8], vault: VaultId) -> Result<Read> {
    let file = file.strip_prefix(b"\xef\xbb\xbf").unwrap_or(file);
    let bad = |e: csv::Error| {
        // The crate's messages can quote a field, so say only where.
        let line = e.position().map_or(0, csv::Position::line);
        Error::Unreadable(format!("something is wrong near line {line}"))
    };
    let mut r = csv::ReaderBuilder::new().flexible(true).from_reader(file);
    let headers: Vec<String> = r
        .headers()
        .map_err(bad)?
        .iter()
        .map(|h| h.trim().to_owned())
        .collect();
    let mut at: BTreeMap<&str, usize> = BTreeMap::new();
    for (i, h) in headers.iter().enumerate() {
        let h = h.to_lowercase();
        if let Some((name, _)) = COLUMNS
            .iter()
            .find(|(_, names)| names.contains(&h.as_str()))
        {
            at.entry(name).or_insert(i);
        }
    }
    if !at.contains_key("password") || !(at.contains_key("title") || at.contains_key("site")) {
        return Err(Error::Unreadable(
            "its first row must name a password column, and a title or website column".into(),
        ));
    }
    let mut out = Read::default();
    let mut extra: BTreeMap<String, usize> = BTreeMap::new();
    let mut copies: BTreeMap<EntryId, u64> = BTreeMap::new();
    for row in r.records() {
        let row = row.map_err(bad)?;
        if row.iter().all(str::is_empty) {
            continue;
        }
        let get = |name: &str| at.get(name).and_then(|i| row.get(*i)).unwrap_or_default();
        let place = site(get("site"));
        let title = [get("title"), &place, "Untitled"]
            .into_iter()
            .find(|t| !t.is_empty())
            .unwrap_or_default()
            .to_owned();
        let kind = match get("kind") {
            "Wi-Fi" => Kind::Wifi,
            "Card" => Kind::Card,
            "Note" | "note" => Kind::Note,
            _ => Kind::Login,
        };
        let mut b = Builder::new(kind, now());
        b.text(field::TITLE, &title)?;
        b.text(field::CATEGORY, get("category"))?;
        b.text(field::USERNAME, get("username"))?;
        b.text(field::PASSWORD, get("password"))?;
        if !place.is_empty() {
            b.sites(&[place]);
        }
        let mut notes = Zeroizing::new(get("notes").to_owned());
        let code = get("code");
        if code.starts_with("otpauth://") {
            b.text(field::ONE_TIME_CODE, code)?;
        } else if !code.is_empty() {
            let secret: Zeroizing<String> = Zeroizing::new(
                code.chars()
                    .filter(|c| *c != ' ')
                    .collect::<String>()
                    .to_uppercase(),
            );
            let address = Zeroizing::new(format!("otpauth://totp/Imported?secret={}", *secret));
            b.text(field::ONE_TIME_CODE, &address)?;
        }
        for (i, v) in row.iter().enumerate() {
            if v.is_empty() || at.values().any(|a| *a == i) {
                continue;
            }
            let name = headers.get(i).map_or("Extra", String::as_str);
            if !notes.is_empty() {
                notes.push('\n');
            }
            notes.push_str(name);
            notes.push_str(": ");
            notes.push_str(v);
            let n = extra.entry(name.to_owned()).or_default();
            *n = n.saturating_add(1);
        }
        b.text(
            if kind == Kind::Note {
                field::TEXT
            } else {
                field::NOTES
            },
            &notes,
        )?;
        // The same row gives the same ID, and so does its second copy.
        let mut parts: Vec<Vec<u8>> = Vec::new();
        for v in &row {
            parts.push((v.len() as u64).to_be_bytes().to_vec());
            parts.push(v.as_bytes().to_vec());
        }
        let mut bytes = Zeroizing::new(parts.concat());
        parts.iter_mut().for_each(zeroize::Zeroize::zeroize);
        let id = |b: &[u8]| {
            let h = sha512_256(&[b"vault/import/csv/v1", &vault.0, b]);
            EntryId(h.first_chunk().copied().unwrap_or_default())
        };
        let n = copies.entry(id(&bytes)).or_default();
        *n = n.saturating_add(1);
        bytes.extend_from_slice(&n.to_be_bytes());
        out.drafts.push(b.build(id(&bytes), Vec::new()));
    }
    for (name, n) in extra {
        let n = count(n, "entry", "entries");
        out.notes
            .push(format!("The column “{name}” is now in the notes of {n}."));
    }
    Ok(out)
}

/// Write every entry that isn't deleted. Anyone can read the result.
///
/// # Errors
/// If an entry can't be opened.
pub fn write(session: &impl Entries) -> Result<Zeroizing<Vec<u8>>> {
    let mut w = csv::Writer::from_writer(Vec::new());
    let bad = |_| Error::Unreadable("the file couldn't be made".into());
    w.write_record([
        "Title",
        "Username",
        "Password",
        "URL",
        "Notes",
        "Category",
        "OTPAuth",
        "Kind",
        "Network name",
        "Security",
        "Name on card",
        "Card number",
        "Expiry",
        "Security code",
    ])
    .map_err(bad)?;
    for l in session.list() {
        let e = session.entry(l.id)?;
        let secret = |f| {
            e.secrets
                .get(f)
                .and_then(Value::as_text)
                .unwrap_or_default()
        };
        let s = l.summary;
        let (text, notes) = (secret(field::TEXT), secret(field::NOTES));
        let both = Zeroizing::new(match (text, notes) {
            ("", n) => n.to_owned(),
            (t, "") => t.to_owned(),
            (t, n) => format!("{t}\n\n{n}"),
        });
        let sites = s.sites();
        w.write_record([
            s.text(field::TITLE),
            s.text(field::USERNAME),
            secret(field::PASSWORD),
            sites.first().copied().unwrap_or_default(),
            &both,
            s.text(field::CATEGORY),
            &onetime::kept(&e.secrets),
            match s.kind() {
                Kind::Login => "Login",
                Kind::Wifi => "Wi-Fi",
                Kind::Card => "Card",
                Kind::Note | Kind::Server => "Note",
            },
            s.text(field::NETWORK),
            secret(field::WIFI_SECURITY),
            secret(field::CARD_NAME),
            secret(field::CARD_NUMBER),
            secret(field::CARD_EXPIRY),
            secret(field::CARD_CODE),
        ])
        .map_err(bad)?;
    }
    w.into_inner()
        .map(Zeroizing::new)
        .map_err(|_| Error::Unreadable("the file couldn't be made".into()))
}
