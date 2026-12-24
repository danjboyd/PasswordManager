//! What an entry looks like when devices have changed it apart.
//!
//! [`merge`] takes the *heads*: every revision of an entry that no other
//! revision replaces. It works on all of them at once, so the order they
//! arrived in can't matter. Clocks decide nothing.

use crate::Value;
use crate::entry::{Dot, Entry, Past, Register, Registers, Secrets, Seen, Set, Summary};
use std::collections::BTreeMap;

/// A merged entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Merged<T> {
    /// It exists, though it may be in Recently deleted.
    Here(T),
    /// It was deleted forever.
    Gone,
}

/// For each field, keep a value unless another head had seen it and replaced it.
fn registers<'a>(heads: &[(&'a Seen, &'a Registers)]) -> Registers {
    let mut all: BTreeMap<u64, BTreeMap<Dot, &'a Set>> = BTreeMap::new();
    for (_, fields) in heads {
        for (f, reg) in *fields {
            let sets = all.entry(*f).or_default();
            for s in reg {
                // One change can't set two values; if a broken or hostile
                // device claims so, everyone keeps the same one.
                sets.entry(s.dot)
                    .and_modify(|old| *old = (*old).max(s))
                    .or_insert(s);
            }
        }
    }
    let mut out = Registers::new();
    for (f, sets) in all {
        let holds = |fields: &Registers, dot: Dot| {
            fields
                .get(&f)
                .is_some_and(|r| r.iter().any(|s| s.dot == dot))
        };
        let mut kept: Register = sets
            .values()
            .rev()
            .filter(|s| {
                heads
                    .iter()
                    .all(|(seen, fields)| !seen.covers(s.dot) || holds(fields, s.dot))
            })
            .map(|s| (*s).clone())
            .collect();
        // Honest devices never get here, but no value may simply vanish.
        if kept.is_empty() {
            kept.extend(sets.values().next_back().map(|s| (*s).clone()));
        }
        out.insert(f, kept);
    }
    out
}

fn extras<'a>(maps: impl Iterator<Item = &'a BTreeMap<u64, Value>>) -> BTreeMap<u64, Value> {
    let mut out: BTreeMap<u64, Value> = BTreeMap::new();
    for (k, v) in maps.flatten() {
        out.entry(*k)
            .and_modify(|old| {
                if v > old {
                    *old = v.clone();
                }
            })
            .or_insert_with(|| v.clone());
    }
    out
}

/// Which heads decide the result: indexes into `heads`, or none if the entry
/// is gone. A head that deleted the entry forever counts only while no other
/// head holds an edit it hadn't seen.
#[must_use]
pub fn deciding(heads: &[&Summary]) -> Vec<usize> {
    let live: Vec<usize> = (0..heads.len())
        .filter(|i| heads.get(*i).is_some_and(|h| h.purged.is_none()))
        .collect();
    let purges: Vec<&Summary> = heads
        .iter()
        .copied()
        .filter(|h| h.purged.is_some())
        .collect();
    if purges.is_empty() {
        return live;
    }
    let chosen: Vec<&Summary> = live.iter().filter_map(|i| heads.get(*i).copied()).collect();
    let merged = join_summaries(&chosen);
    let unseen_edit = merged
        .fields
        .get(&crate::field::CHANGED)
        .into_iter()
        .flatten()
        .any(|c| purges.iter().all(|p| !p.seen.covers(c.dot)));
    if unseen_edit && !merged.is_deleted() {
        live
    } else {
        Vec::new()
    }
}

fn join_summaries(heads: &[&Summary]) -> Summary {
    let mut seen = Seen::default();
    heads.iter().for_each(|h| seen.absorb(&h.seen));
    let parts: Vec<_> = heads.iter().map(|h| (&h.seen, &h.fields)).collect();
    Summary {
        seen,
        fields: registers(&parts),
        purged: None,
        extra: extras(heads.iter().map(|h| &h.extra)),
    }
}

/// Merge only the summaries, for the list.
#[must_use]
pub fn merge_summaries(heads: &[&Summary]) -> Merged<Summary> {
    let chosen: Vec<&Summary> = deciding(heads)
        .into_iter()
        .filter_map(|i| heads.get(i).copied())
        .collect();
    if chosen.is_empty() {
        Merged::Gone
    } else {
        Merged::Here(join_summaries(&chosen))
    }
}

/// Merge whole entries.
#[must_use]
pub fn merge(heads: &[&Entry]) -> Merged<Entry> {
    let summaries: Vec<&Summary> = heads.iter().map(|h| &h.summary).collect();
    let chosen: Vec<&Entry> = deciding(&summaries)
        .into_iter()
        .filter_map(|i| heads.get(i).copied())
        .collect();
    if chosen.is_empty() {
        return Merged::Gone;
    }
    let summaries: Vec<&Summary> = chosen.iter().map(|h| &h.summary).collect();
    let parts: Vec<_> = chosen
        .iter()
        .map(|h| (&h.summary.seen, &h.secrets.fields))
        .collect();
    let mut secrets = Secrets {
        fields: registers(&parts),
        history: chosen
            .iter()
            .flat_map(|h| h.secrets.history.iter().cloned())
            .collect::<Vec<Past>>(),
        extra: extras(chosen.iter().map(|h| &h.secrets.extra)),
    };
    secrets.tidy();
    Merged::Here(Entry {
        summary: join_summaries(&summaries),
        secrets,
    })
}

/// The highest change number any of these versions had seen, for
/// [`Entry::change`].
#[must_use]
pub fn highest(heads: &[&Summary]) -> u64 {
    heads.iter().map(|h| h.seen.highest()).max().unwrap_or(0)
}
