//! Advice about passwords, worked out on this computer. Nothing is sent.
//!
//! `zxcvbn` makes ordinary copies of the password while it looks at it, which
//! can't be wiped. That's the price of its advice, so it only sees passwords
//! that are being typed or checked for [`Health`].

pub mod site;

use std::collections::BTreeMap;
use vault_crypto::{Hash, rng, sha512_256};
use vault_model::{Entry, EntryId, Value, field};

/// Older than this and a password is listed as old: three years.
pub const OLD: u64 = 3 * 365 * 86400;

/// How hard a password is to guess, from 0 (at once) to 4 (not in a lifetime).
/// `known` is what a guesser would try first, such as the entry's name.
#[must_use]
pub fn strength(password: &str, known: &[&str]) -> u8 {
    // It takes longer with length, and past this it can only be a 4.
    let end = password.char_indices().nth(64);
    let start = end.and_then(|(at, _)| password.get(..at));
    let e = zxcvbn::zxcvbn(start.unwrap_or(password), known);
    let score: u8 = e.score().into();
    // Its best score starts at 10^10 guesses: two words and a number. That's a
    // day's work for whoever has stolen a site's list.
    if e.guesses_log10() < 14.0 {
        score.min(3)
    } else {
        score
    }
}

/// Below this it's called weak.
pub const ENOUGH: u8 = 3;

/// What there is to say about one entry's password.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Risk {
    /// The entry.
    pub id: EntryId,
    /// Another entry has the same one.
    pub reused: bool,
    /// The same number for all that share a password, from 1; 0 for the others.
    pub same: u32,
    /// It's easy to guess.
    pub weak: bool,
    /// It hasn't changed in [`OLD`] seconds.
    pub old: bool,
}

/// Looks at one entry at a time and keeps none of their passwords.
#[derive(Debug)]
pub struct Health {
    salt: [u8; 32],
    now: u64,
    found: Vec<(EntryId, Hash, bool, bool)>,
}

impl Health {
    /// `now` is in seconds since 1970.
    #[must_use]
    pub fn new(now: u64) -> Self {
        Self {
            salt: rng::array(),
            now,
            found: Vec::new(),
        }
    }

    /// Look at an entry. Those without a password don't count.
    pub fn look(&mut self, id: EntryId, e: &Entry) {
        let Some(p) = e.secrets.get(field::PASSWORD).and_then(Value::as_text) else {
            return;
        };
        if p.is_empty() {
            return;
        }
        let known = [
            e.summary.text(field::TITLE),
            e.summary.text(field::USERNAME),
            e.summary.text(field::NETWORK),
        ];
        let changed = e.summary.time(field::PASSWORD_CHANGED).unwrap_or(0);
        self.found.push((
            id,
            sha512_256(&[&self.salt, p.as_bytes()]),
            strength(p, &known) < ENOUGH,
            changed > 0 && self.now.saturating_sub(changed) > OLD,
        ));
    }

    /// Those with something to say, in the order they were looked at.
    #[must_use]
    pub fn done(self) -> Vec<Risk> {
        // How often each was seen, and its number.
        let mut times: BTreeMap<Hash, (usize, u32)> = BTreeMap::new();
        for (_, h, _, _) in &self.found {
            let next = u32::try_from(times.len() + 1).unwrap_or(u32::MAX);
            times.entry(*h).or_insert((0, next)).0 += 1;
        }
        let same = |h: &Hash| times.get(h).filter(|(n, _)| *n > 1).map_or(0, |(_, i)| *i);
        self.found
            .iter()
            .map(|(id, h, weak, old)| Risk {
                id: *id,
                reused: same(h) != 0,
                same: same(h),
                weak: *weak,
                old: *old,
            })
            .filter(|r| r.reused || r.weak || r.old)
            .collect()
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::indexing_slicing)]
mod tests {
    use super::*;
    use vault_crypto::passphrase::Cost;
    use vault_model::Kind;
    use vault_store::seal::secret_text;
    use vault_store::{Session, generate};

    #[test]
    fn strength_goes_the_right_way() {
        assert_eq!(strength("", &[]), 0);
        assert_eq!(strength("password1", &[]), 0);
        assert!(strength("Bookshop2024", &["Bookshop"]) < ENOUGH);
        assert_eq!(strength("tall orange boat river", &[]), 4);
        // Every password the vault makes is called strong.
        for _ in 0..200 {
            let v = generate::words().unwrap();
            assert!(strength(v.as_text().unwrap(), &[]) >= ENOUGH);
        }
        // A very long one doesn't take long.
        let start = std::time::Instant::now();
        let _ = strength(&"aB3$".repeat(4000), &[]);
        assert!(start.elapsed().as_secs() < 2);
    }

    #[test]
    fn health_finds_each_kind() {
        let dir = tempfile::tempdir().unwrap();
        let mut s =
            Session::create(&dir.path().join("v"), b"invented", "A", Cost::MINIMUM).unwrap();
        let v = s.default_vault().unwrap();
        let mut add = |title: &str, password: &str, kind| {
            s.add(v, |e| {
                e.set_kind(kind);
                e.set_text(field::TITLE, title);
                if !password.is_empty() {
                    e.set(field::PASSWORD, secret_text(password).unwrap());
                }
            })
            .unwrap()
            .entry
        };
        let one = add("One", "Velvet-Summit-Raven-83", Kind::Login);
        let two = add("Two", "Velvet-Summit-Raven-83", Kind::Wifi);
        let weak = add("Library", "library7", Kind::Login);
        add("Good", "Juniper-Poplar-Quill-99", Kind::Login);
        add("None", "", Kind::Login);
        let look = |s: &Session, now| {
            let mut h = Health::new(now);
            for l in s.list() {
                h.look(l.id, &s.entry(l.id).unwrap());
            }
            h.done()
        };
        let now = std::time::UNIX_EPOCH.elapsed().unwrap().as_secs();
        let r = look(&s, now);
        assert_eq!(r.len(), 3);
        for r in &r {
            assert_eq!(r.reused, [one, two].contains(&r.id));
            assert_eq!(r.weak, r.id == weak);
            assert_eq!(r.same != 0, r.reused);
            assert!(!r.old);
        }
        let of = |id| r.iter().find(|r| r.id == id).unwrap().same;
        assert_eq!(of(one), of(two));
        let later = look(&s, now + OLD + 86400);
        assert_eq!(later.len(), 4);
        assert!(later.iter().all(|r| r.old));
    }
}
