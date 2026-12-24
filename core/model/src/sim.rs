//! Two to five simulated devices editing one entry apart, in any order, and
//! the promises that must hold afterwards. For tests only.
#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing,
    missing_docs
)]

use crate::entry::{Change, Dot, Editor, Seen, field};
use crate::merge::{Merged, merge, merge_summaries};
use crate::{Blob, DeviceId, Entry, Kind, Secrets, Summary, Value};
use std::collections::BTreeSet;

/// A small, repeatable random source.
#[derive(Debug, Clone)]
pub struct Rand(u64);

impl Rand {
    #[must_use]
    pub fn new(seed: u64) -> Self {
        Self(seed.wrapping_mul(0x9e37_79b9_7f4a_7c15) ^ 0x6a09_e667_f3bc_c909)
    }

    /// `SplitMix64`.
    pub fn number(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    pub fn below(&mut self, n: usize) -> usize {
        (self.number() % n as u64) as usize
    }

    pub fn chance(&mut self, percent: usize) -> bool {
        self.below(100) < percent
    }

    pub fn shuffle<T>(&mut self, v: &mut [T]) {
        for i in (1..v.len()).rev() {
            v.swap(i, self.below(i + 1));
        }
    }
}

struct Revision {
    entry: Entry,
    parents: Vec<usize>,
}

/// What happened, for checking that nothing was lost.
enum Event {
    /// A password was set.
    Password(Dot, Value),
    /// Something other than a delete.
    Edit(Dot),
    /// A delete, and what it had seen.
    Delete(Seen),
    /// A delete forever, and what it had seen.
    Purge(Seen),
}

struct Device {
    id: DeviceId,
    /// Revisions it holds, always with all their ancestors.
    has: BTreeSet<usize>,
}

/// One finished run.
#[derive(Debug)]
pub struct Outcome {
    /// The versions nothing replaces.
    pub heads: Vec<Entry>,
    /// What every device ends up with.
    pub result: Merged<Entry>,
}

fn heads(all: &[Revision], has: &BTreeSet<usize>) -> Vec<usize> {
    let replaced: BTreeSet<usize> = has.iter().flat_map(|r| all[*r].parents.clone()).collect();
    has.difference(&replaced).copied().collect()
}

fn join(all: &[Revision], ids: &[usize]) -> Merged<Entry> {
    merge(&ids.iter().map(|i| &all[*i].entry).collect::<Vec<_>>())
}

fn random_edit(r: &mut Rand, e: &mut Editor, serial: &mut u64) {
    for _ in 0..=r.below(3) {
        *serial += 1;
        // Mostly different values, sometimes the same one on two devices.
        let n = if r.chance(15) {
            r.number() % 3
        } else {
            *serial + 100
        };
        let v = Value::text(&format!("v{n}"));
        match r.below(12) {
            0..=4 => {
                let choices = e.entry().secrets.choices(field::PASSWORD);
                let v = if !choices.is_empty() && r.chance(60) {
                    choices[r.below(choices.len())].value.clone()
                } else {
                    v
                };
                e.set(field::PASSWORD, v);
            }
            5 => e.set(field::CARD_NUMBER, v),
            6 => e.set(field::TITLE, v),
            7 => e.set(field::USERNAME, if r.chance(30) { Value::Null } else { v }),
            8 => e.set(field::NOTES, v),
            9 => e.set_kind([Kind::Login, Kind::Wifi, Kind::Card, Kind::Note][r.below(4)]),
            10 => e.set(field::SITES, Value::Array(vec![v])),
            // Fields from a newer version, in either part.
            _ => e.set([15, 77][r.below(2)], v),
        }
    }
}

/// Run one simulation and check every promise.
///
/// # Panics
/// If a promise is broken. The message starts with the seed.
#[must_use]
pub fn run(seed: u64) -> Outcome {
    let mut r = Rand::new(seed);
    let count = 2 + r.below(4);
    let mut all: Vec<Revision> = Vec::new();
    let mut events: Vec<Event> = Vec::new();
    let mut serial = 0u64;
    let mut devices: Vec<Device> = (0..count)
        .map(|_| {
            let mut id = [0; 16];
            id[..8].copy_from_slice(&r.number().to_be_bytes());
            Device {
                id: DeviceId(id),
                has: BTreeSet::new(),
            }
        })
        .collect();

    // The first device makes the entry, and everyone gets it.
    let by = Change {
        device: devices[0].id,
        time: 1,
    };
    let mut e = Entry::default().change(by, &[]).unwrap();
    e.set_kind(Kind::Login);
    e.set_text(field::TITLE, "first");
    e.set_text(field::PASSWORD, "p0");
    let first = Dot {
        number: 1,
        device: by.device,
    };
    events.push(Event::Password(first, Value::text("p0")));
    events.push(Event::Edit(first));
    all.push(Revision {
        entry: e.save().unwrap().unwrap(),
        parents: vec![],
    });
    devices.iter_mut().for_each(|d| {
        d.has.insert(0);
    });

    for step in 0..3 + r.below(14) {
        let d = r.below(count);
        if r.chance(25) {
            // One device fetches from another, perhaps only part of it: any
            // set that includes the ancestors of everything in it.
            let from = r.below(count);
            let mut got: Vec<usize> = devices[from].has.iter().copied().collect();
            got.truncate(1 + r.below(got.len()));
            for g in got {
                if all[g].parents.iter().all(|p| devices[d].has.contains(p)) {
                    devices[d].has.insert(g);
                }
            }
            continue;
        }
        let parents = heads(&all, &devices[d].has);
        let summaries: Vec<&Summary> = parents.iter().map(|p| &all[*p].entry.summary).collect();
        let Merged::Here(now) = join(&all, &parents) else {
            continue;
        };
        // Clocks are wrong on purpose. They must not matter.
        let by = Change {
            device: devices[d].id,
            time: r.number() % 1000,
        };
        let deleted = now.summary.is_deleted();
        let mut e = now.change(by, &summaries).unwrap();
        let dot = Dot {
            number: e.entry().summary.seen.0[&by.device],
            device: by.device,
        };
        let entry = match r.below(20) {
            0..=2 if !deleted => {
                let e = e.delete().unwrap();
                events.push(Event::Delete(e.summary.seen.clone()));
                e
            }
            3 if step > 3 => {
                let e = e.purge();
                events.push(Event::Purge(e.summary.seen.clone()));
                e
            }
            4..=8 if deleted => {
                events.push(Event::Edit(dot));
                e.restore().unwrap()
            }
            _ => {
                random_edit(&mut r, &mut e, &mut serial);
                let Some(e) = e.save().unwrap() else { continue };
                if let Some(s) = e.secrets.fields[&field::PASSWORD].first()
                    && s.dot == dot
                {
                    events.push(Event::Password(dot, s.value.clone()));
                }
                events.push(Event::Edit(dot));
                e
            }
        };
        all.push(Revision { entry, parents });
        let new = all.len() - 1;
        devices[d].has.insert(new);
    }

    // Everyone receives everything, each in an order of their own.
    let everything: BTreeSet<usize> = (0..all.len()).collect();
    let mut order = heads(&all, &everything);
    let result = join(&all, &order);
    for _ in 0..count {
        r.shuffle(&mut order);
        let mut twice = order.clone();
        twice.extend(order.iter().take(r.below(order.len() + 1)));
        assert!(
            join(&all, &twice) == result,
            "seed {seed}: order changed the result"
        );
    }
    let entries: Vec<Entry> = order.iter().map(|i| all[*i].entry.clone()).collect();
    check_grouping(seed, &entries, &result);
    check_summaries(seed, &entries, &result);
    check_nothing_lost(seed, &events, &result);
    if let Merged::Here(e) = &result {
        check_encoding(seed, e);
    }
    Outcome {
        heads: entries,
        result,
    }
}

/// Merging in any grouping gives the same. (A purge is a rule about the whole
/// set of heads, so groups are only compared without one.)
fn check_grouping(seed: u64, heads: &[Entry], result: &Merged<Entry>) {
    if heads.iter().any(|h| h.summary.purged.is_some()) {
        return;
    }
    let mut left = heads[0].clone();
    for h in &heads[1..] {
        let Merged::Here(m) = merge(&[&left, h]) else {
            panic!("seed {seed}: a merge lost the entry")
        };
        left = m;
    }
    assert!(
        Merged::Here(left) == *result,
        "seed {seed}: grouping changed the result"
    );
}

/// The list shows what the open entry shows.
fn check_summaries(seed: u64, heads: &[Entry], result: &Merged<Entry>) {
    let s = merge_summaries(&heads.iter().map(|h| &h.summary).collect::<Vec<_>>());
    let same = match (&s, result) {
        (Merged::Here(s), Merged::Here(e)) => *s == e.summary,
        (Merged::Gone, Merged::Gone) => true,
        _ => false,
    };
    assert!(same, "seed {seed}: the list differs from the entry");
}

fn check_nothing_lost(seed: u64, events: &[Event], result: &Merged<Entry>) {
    // An edit nobody deleting had seen must bring the entry back.
    let unseen_edit = events.iter().any(|e| match e {
        Event::Edit(dot) => !events.iter().any(|d| match d {
            Event::Delete(seen) | Event::Purge(seen) => seen.covers(*dot),
            _ => false,
        }),
        _ => false,
    });
    let entry = match result {
        Merged::Gone => {
            assert!(!unseen_edit, "seed {seed}: an edit was lost to a purge");
            return;
        }
        Merged::Here(e) => e,
    };
    if unseen_edit {
        assert!(
            !entry.summary.is_deleted(),
            "seed {seed}: an edit was lost to a delete"
        );
    }
    // A delete that had seen every edit still holds.
    let total = events.iter().any(|d| match d {
        Event::Delete(seen) => events.iter().all(|e| match e {
            Event::Edit(dot) => seen.covers(*dot),
            _ => true,
        }),
        _ => false,
    });
    if total {
        assert!(
            entry.summary.is_deleted(),
            "seed {seed}: a delete was forgotten"
        );
    }
    let s = &entry.secrets;
    let current = &s.fields[&field::PASSWORD];
    let earlier: Vec<_> = s.earlier(field::PASSWORD).collect();
    for e in events {
        let Event::Password(dot, value) = e else {
            continue;
        };
        let purged = events
            .iter()
            .any(|p| matches!(p, Event::Purge(seen) if seen.covers(*dot)));
        let pushed_out = earlier.len() == 20 && earlier.iter().all(|h| h.dot > *dot);
        let kept =
            current.iter().any(|c| c.value == *value) || earlier.iter().any(|h| h.value == *value);
        assert!(
            purged || pushed_out || kept || *value == Value::Null,
            "seed {seed}: a password was lost"
        );
    }
}

fn check_encoding(seed: u64, e: &Entry) {
    let summary: Blob = e.summary.to_value().encode().into();
    let back = Summary::decode(&summary).unwrap();
    let secrets: Blob = e.secrets.to_value(&back.seen).encode().into();
    let secrets = Secrets::decode(&secrets, &back.seen).unwrap();
    assert!(
        Entry {
            summary: back,
            secrets
        } == *e,
        "seed {seed}: encoding changed the entry"
    );
}

#[cfg(test)]
mod tests {
    /// 20,000 runs here. `RUNS=1000000 cargo test --release -p vault-model`
    /// makes the million that M1 asks for, and `SEED` moves the start.
    #[test]
    fn devices_end_identical_and_lose_nothing() {
        let get = |k: &str, d| {
            std::env::var(k)
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(d)
        };
        let (runs, seed): (u64, u64) = (get("RUNS", 20_000), get("SEED", 0));
        let threads = std::thread::available_parallelism().map_or(4, |n| n.get() as u64);
        let (mut apart, mut gone, mut asked) = (0u64, 0u64, 0u64);
        std::thread::scope(|s| {
            let work: Vec<_> = (0..threads)
                .map(|t| {
                    s.spawn(move || {
                        let mut n = [0u64; 3];
                        for i in (t..runs).step_by(threads as usize) {
                            let o = super::run(seed + i);
                            n[0] += u64::from(o.heads.len() > 1);
                            match o.result {
                                super::Merged::Gone => n[1] += 1,
                                super::Merged::Here(e) => {
                                    n[2] += u64::from(
                                        !e.secrets.choices(super::field::PASSWORD).is_empty(),
                                    );
                                }
                            }
                        }
                        n
                    })
                })
                .collect();
            for w in work {
                let n = w.join().unwrap();
                apart += n[0];
                gone += n[1];
                asked += n[2];
            }
        });
        println!(
            "{runs} runs from seed {seed}: {apart} ended with versions apart, {asked} asked which password works, {gone} deleted forever"
        );
        assert!(
            apart > runs / 4 && gone > 0 && asked > runs / 50,
            "the simulation is too tame"
        );
    }
}
