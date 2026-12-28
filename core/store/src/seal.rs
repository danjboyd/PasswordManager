//! Turning an entry into a signed, sealed revision, and back.
//! See `format/FORMAT.md`, section 5.

use crate::Result;
use std::sync::Arc;
use vault_crypto::{
    DualSigningKey, LockedBuf, SEAL_OVERHEAD, derive, locked, locked_copy, open, open_unlocked,
    seal,
};
use vault_model::blob::Holder;
use vault_model::cbor::SliceSink;
use vault_model::entry::Seen;
use vault_model::{Blob, Entry, Secrets, Summary, Value, pad};
use vault_verify::item::REVISION_LABEL;
use vault_verify::{Fault, Header, Item};

/// Locked memory that [`Blob`]s can point into.
struct Locked(LockedBuf);

impl Holder for Locked {
    fn bytes(&self) -> &[u8] {
        self.0.as_slice()
    }
}

/// Put secret bytes in locked memory. The caller wipes its own copy.
///
/// # Errors
/// If locked memory runs out.
pub fn secret_blob(bytes: &[u8]) -> Result<Blob> {
    if bytes.is_empty() {
        return Ok(Blob::from(&b""[..]));
    }
    Ok(Blob::new(Arc::new(Locked(locked_copy(bytes)?))))
}

/// Hand over locked memory without copying it.
#[must_use]
pub fn locked_blob(buf: LockedBuf) -> Blob {
    Blob::new(Arc::new(Locked(buf)))
}

/// Secret text as a field value, in locked memory. Empty text is null.
///
/// # Errors
/// If locked memory runs out.
pub fn secret_text(text: &str) -> Result<Value> {
    if text.is_empty() {
        Ok(Value::Null)
    } else {
        secret_blob(text.as_bytes()).map(Value::Text)
    }
}

#[derive(Clone, Copy)]
enum Part {
    Summary = 1,
    Secrets = 2,
}

fn part_key(vault_key: &[u8], h: &Header, part: Part) -> Result<LockedBuf> {
    let context: [&[u8]; 3] = [&h.vault.0, &h.revision.0, &[part as u8]];
    Ok(derive(vault_key, "vault/revision-key/v1", &context, 32)?)
}

fn part_aad(h: &Header, part: Part) -> Vec<u8> {
    [
        &b"vault/part/v1"[..],
        &[1],
        &h.vault.0,
        &h.entry.0,
        &h.revision.0,
        &h.key_number.to_be_bytes(),
        &[part as u8],
    ]
    .concat()
}

fn seal_part(vault_key: &[u8], h: &Header, part: Part, contents: &Value) -> Result<Vec<u8>> {
    let len = contents.encoded_len();
    let mut plain = locked(pad::padded_len(len))?;
    contents.write(&mut SliceSink::new(plain.as_mut_slice()));
    if let Some(end) = plain.as_mut_slice().get_mut(len) {
        *end = 0x80;
    }
    let key = part_key(vault_key, h, part)?;
    Ok(seal(key.as_slice(), &part_aad(h, part), plain.as_slice())?)
}

/// Seal and sign an entry. `header` has everything but the parts' hashes.
///
/// # Errors
/// If the entry is too large, or cryptography fails.
pub fn seal_revision(
    mut header: Header,
    entry: &Entry,
    vault_key: &[u8],
    signer: &DualSigningKey,
) -> Result<Item> {
    let summary = seal_part(vault_key, &header, Part::Summary, &entry.summary.to_value())?;
    let secrets = if entry.summary.purged.is_some() {
        Vec::new()
    } else {
        let v = entry.secrets.to_value(&entry.summary.seen);
        seal_part(vault_key, &header, Part::Secrets, &v)?
    };
    let limit = pad::MAX_ENTRY.saturating_add(2 * SEAL_OVERHEAD);
    if summary.len().saturating_add(secrets.len()) > limit {
        return Err(crate::Error::TooLarge);
    }
    let hash = |p: &[u8]| (vault_crypto::sha512_256(&[p]), p.len() as u64);
    header.summary = hash(&summary);
    header.secrets = hash(&secrets);
    let bytes = header.encode();
    let signature = signer.sign(REVISION_LABEL, &bytes)?.encode();
    Ok(Item::Revision {
        header: bytes,
        signature,
        parts: Some((summary, secrets)),
    })
}

/// Sign a header whose contents were dropped.
///
/// # Errors
/// If cryptography fails.
pub fn sign_header(header: &Header, signer: &DualSigningKey) -> Result<Item> {
    let header = header.encode();
    let signature = signer.sign(REVISION_LABEL, &header)?.encode();
    Ok(Item::Revision {
        header,
        signature,
        parts: None,
    })
}

/// Open a revision's summary into memory that is wiped on drop.
///
/// # Errors
/// If it was changed, moved from elsewhere or breaks the format.
pub fn open_summary(h: &Header, vault_key: &[u8], sealed: &[u8]) -> Result<Summary> {
    let key = part_key(vault_key, h, Part::Summary)?;
    let plain = open_unlocked(key.as_slice(), &part_aad(h, Part::Summary), sealed)?;
    let len = pad::content_len(&plain)?;
    let blob = Blob::new(Arc::new(plain));
    let blob = blob.slice(0, len).ok_or(Fault::Malformed)?;
    Ok(Summary::decode(&blob)?)
}

std::thread_local! {
    static OPENED: core::cell::Cell<u64> = const { core::cell::Cell::new(0) };
}

/// How many revisions had their secrets opened on this thread. For tests.
#[doc(hidden)]
#[must_use]
pub fn opened() -> u64 {
    OPENED.get()
}

/// Open a revision's secrets into locked memory. `seen` is from its summary.
///
/// # Errors
/// If they were changed, moved from elsewhere or break the format.
pub fn open_secrets(h: &Header, vault_key: &[u8], seen: &Seen, sealed: &[u8]) -> Result<Secrets> {
    if h.secrets.1 == 0 {
        return Ok(Secrets::default());
    }
    OPENED.set(OPENED.get().wrapping_add(1));
    let key = part_key(vault_key, h, Part::Secrets)?;
    let plain = open(key.as_slice(), &part_aad(h, Part::Secrets), sealed)?;
    let len = pad::content_len(plain.as_slice())?;
    let blob = Blob::new(Arc::new(Locked(plain)));
    let blob = blob.slice(0, len).ok_or(Fault::Malformed)?;
    Ok(Secrets::decode(&blob, seen)?)
}
