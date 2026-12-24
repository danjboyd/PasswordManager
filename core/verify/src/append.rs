//! Adding an item to a log. The server uses this for what devices send, and a
//! device uses it again for what the server returns.

use crate::vault::People;
use crate::{Fault, Hash, Header, Item, Result, VaultLog};
use vault_model::{EntryId, RevisionId};

/// What must be looked up in the stored log.
pub trait Shelf {
    /// The log hash at a number.
    ///
    /// # Errors
    /// If it can't be looked up.
    fn hash_at(&self, number: u64) -> Result<Option<Hash>>;

    /// The entry a numbered revision belongs to.
    ///
    /// # Errors
    /// If it can't be looked up.
    fn entry_of(&self, revision: RevisionId) -> Result<Option<EntryId>>;
}

/// Check an item in full and give it the next number. Returns that number and
/// the log hash there.
///
/// # Errors
/// Any [`Fault`]. `log` is then unchanged.
pub fn append(
    log: &mut VaultLog,
    people: &People,
    item: &Item,
    shelf: &impl Shelf,
) -> Result<(u64, Hash)> {
    let mut seen = None;
    if let Item::Revision { header, .. } = item {
        let h = Header::decode(header)?;
        for p in &h.parents {
            if shelf.entry_of(*p)? != Some(h.entry) {
                return Err(Fault::Chain);
            }
        }
        seen = Some((h.author, log.check_seen(&h, shelf.hash_at(h.seen_number)?)?));
    }
    log.apply(item, people, true)?;
    if let Some((author, seen)) = seen
        && let Some(chain) = log.chains.get_mut(&author)
    {
        chain.seen = seen;
    }
    Ok((log.number, log.hash))
}
