//! One entry: its fields, who last set each of them, and earlier values.

use crate::cbor::{Fields, Value};
use crate::{Blob, DeviceId, Error, Result, pad};
use std::collections::BTreeMap;

/// Field numbers. Below 20 a field lives in the summary, from 20 in the secrets.
pub mod field {
    /// Text. Every entry has one.
    pub const TITLE: u64 = 1;
    /// See [`super::Kind`].
    pub const KIND: u64 = 2;
    /// Text the user typed.
    pub const CATEGORY: u64 = 3;
    /// Text.
    pub const USERNAME: u64 = 4;
    /// An array of text.
    pub const SITES: u64 = 5;
    /// A Wi-Fi network's name.
    pub const NETWORK: u64 = 6;
    /// Set by every change except deleting. Its time is when the entry changed.
    pub const CHANGED: u64 = 7;
    /// What the deleting device had seen; see [`super::Summary::is_deleted`].
    pub const DELETED: u64 = 8;
    /// Set with [`PASSWORD`], so the time shows without opening the secrets.
    pub const PASSWORD_CHANGED: u64 = 9;
    /// Whether [`ONE_TIME_CODE`] holds one, so that shows without opening the
    /// secrets. Set with it.
    pub const HAS_CODE: u64 = 10;

    /// The first field number that belongs in the secrets.
    pub const FIRST_SECRET: u64 = 20;
    /// Text, for logins and Wi-Fi.
    pub const PASSWORD: u64 = 20;
    /// An `otpauth://` address.
    pub const ONE_TIME_CODE: u64 = 21;
    /// Text.
    pub const NOTES: u64 = 22;
    /// Text such as `WPA`.
    pub const WIFI_SECURITY: u64 = 23;
    /// Text.
    pub const CARD_NAME: u64 = 24;
    /// Text, digits only.
    pub const CARD_NUMBER: u64 = 25;
    /// Text, `YYYY-MM`.
    pub const CARD_EXPIRY: u64 = 26;
    /// Text.
    pub const CARD_CODE: u64 = 27;
    /// Reserved.
    pub const PASSKEYS: u64 = 28;
    /// A note's text.
    pub const TEXT: u64 = 29;
    /// How often a one-time code that counts was used, if the address in
    /// [`ONE_TIME_CODE`] says less. While devices disagree, the highest holds.
    pub const CODE_COUNT: u64 = 30;

    /// Whether the editor sets this field itself.
    #[must_use]
    pub fn own(field: u64) -> bool {
        matches!(field, CHANGED | DELETED | PASSWORD_CHANGED | HAS_CODE)
    }

    /// Two values of these set apart are both kept until the user picks one.
    #[must_use]
    pub fn asks(field: u64) -> bool {
        matches!(field, PASSWORD | ONE_TIME_CODE | CARD_NUMBER)
    }

    /// How many earlier values an entry keeps.
    #[must_use]
    pub fn history(field: u64) -> usize {
        match field {
            CODE_COUNT => 0,
            f if asks(f) => 20,
            _ => 5,
        }
    }
}

/// What sort of thing an entry is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[repr(u8)]
pub enum Kind {
    /// A login.
    Login = 1,
    /// A Wi-Fi network.
    Wifi = 2,
    /// A payment card.
    Card = 3,
    /// A note.
    Note = 4,
    /// A server this person uses, for their other computers. Lists of
    /// entries leave it out.
    Server = 5,
}

impl Kind {
    /// The kind with this number.
    #[must_use]
    pub fn from_number(n: u64) -> Option<Self> {
        [
            Self::Login,
            Self::Wifi,
            Self::Card,
            Self::Note,
            Self::Server,
        ]
        .into_iter()
        .find(|k| *k as u64 == n)
    }
}

/// Which change set a value: the device's change number, then the device.
/// The order is the one that settles ties.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Dot {
    /// One higher than any number the device had seen in this entry.
    pub number: u64,
    /// The device.
    pub device: DeviceId,
}

/// The highest change number seen from every device.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Seen(pub BTreeMap<DeviceId, u64>);

/// Far more changes than any entry will see, and room to add to it.
pub const MAX_NUMBER: u64 = 1 << 53;

impl Seen {
    /// Whether the change was already known.
    #[must_use]
    pub fn covers(&self, dot: Dot) -> bool {
        self.0.get(&dot.device).is_some_and(|n| *n >= dot.number)
    }

    /// Add everything `other` has seen.
    pub fn absorb(&mut self, other: &Self) {
        for (d, n) in &other.0 {
            let e = self.0.entry(*d).or_default();
            *e = (*e).max(*n);
        }
    }

    /// The highest number from any device.
    #[must_use]
    pub fn highest(&self) -> u64 {
        self.0.values().copied().max().unwrap_or(0)
    }

    fn to_value(&self) -> Value {
        Value::Array(
            self.0
                .iter()
                .map(|(d, n)| Value::Array(vec![Value::bytes(&d.0), Value::Uint(*n)]))
                .collect(),
        )
    }

    fn from_value(v: &Value) -> Result<Self> {
        let mut out = BTreeMap::new();
        for pair in v.as_array().ok_or(Error::Structure)? {
            let [d, n] = pair.as_array().ok_or(Error::Structure)? else {
                return Err(Error::Structure);
            };
            let d = DeviceId::try_from(d.as_bytes().ok_or(Error::Structure)?)?;
            let n = n.as_uint().ok_or(Error::Structure)?;
            let rising = out.last_key_value().is_none_or(|(last, _)| *last < d);
            if !rising || !(1..=MAX_NUMBER).contains(&n) {
                return Err(Error::Structure);
            }
            out.insert(d, n);
        }
        Ok(Self(out))
    }

    fn index(&self, device: DeviceId) -> u64 {
        self.0.keys().take_while(|d| **d != device).count() as u64
    }

    fn device(&self, index: u64) -> Result<DeviceId> {
        usize::try_from(index)
            .ok()
            .and_then(|i| self.0.keys().nth(i).copied())
            .ok_or(Error::Structure)
    }
}

/// A value and the change that set it.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Set {
    /// Which change set it.
    pub dot: Dot,
    /// Seconds since 1970, for display only.
    pub time: u64,
    /// The value. Null means cleared.
    pub value: Value,
}

impl Set {
    /// Settles two sets that claim to be the same change, which only a broken
    /// or hostile device makes. The higher `[time, value]`, encoded, wins.
    pub(crate) fn rank(&self) -> Vec<u8> {
        Value::Array(vec![Value::Uint(self.time), self.value.clone()]).encode()
    }
}

/// A field's values, highest change first. More than one means devices set it
/// apart and nobody has changed it since.
pub type Register = Vec<Set>;

/// Fields by number, including ones this version doesn't know.
pub type Registers = BTreeMap<u64, Register>;

/// The part of an entry the app keeps open, to show and search the list.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Summary {
    /// What the author of this version had seen.
    pub seen: Seen,
    /// Its fields.
    pub fields: Registers,
    /// Set when the entry was deleted forever: the time.
    pub purged: Option<u64>,
    /// Parts this version doesn't know.
    pub extra: BTreeMap<u64, Value>,
}

/// An earlier value.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Past {
    /// Its field.
    pub field: u64,
    /// The value, and when it was set.
    pub set: Set,
}

/// The part of an entry opened only when a value is needed.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Secrets {
    /// Its fields.
    pub fields: Registers,
    /// Earlier values: by field, then newest first.
    pub history: Vec<Past>,
    /// Parts this version doesn't know.
    pub extra: BTreeMap<u64, Value>,
}

mod key {
    pub const SEEN: u64 = 1;
    pub const FIELDS: u64 = 2;
    pub const PURGED: u64 = 3;
    pub const HISTORY: u64 = 4;
}

fn set_to_value(seen: &Seen, field: Option<u64>, s: &Set) -> Value {
    let mut v: Vec<Value> = field.map(Value::Uint).into_iter().collect();
    v.extend([
        Value::Uint(seen.index(s.dot.device)),
        Value::Uint(s.dot.number),
        Value::Uint(s.time),
        s.value.clone(),
    ]);
    Value::Array(v)
}

fn set_from_values(seen: &Seen, v: &[Value]) -> Result<Set> {
    let [device, number, time, value] = v else {
        return Err(Error::Structure);
    };
    let dot = Dot {
        number: number
            .as_uint()
            .filter(|n| *n > 0)
            .ok_or(Error::Structure)?,
        device: seen.device(device.as_uint().ok_or(Error::Structure)?)?,
    };
    if !seen.covers(dot) {
        return Err(Error::Structure);
    }
    Ok(Set {
        dot,
        time: time.as_uint().ok_or(Error::Structure)?,
        value: value.clone(),
    })
}

fn registers_to_value(seen: &Seen, fields: &Registers) -> Value {
    Value::Map(
        fields
            .iter()
            .map(|(f, r)| {
                let sets = r.iter().map(|s| set_to_value(seen, None, s)).collect();
                (*f, Value::Array(sets))
            })
            .collect(),
    )
}

fn registers_from_value(seen: &Seen, v: Value) -> Result<Registers> {
    let mut out = Registers::new();
    for (f, sets) in Fields::from_value(v)?.0 {
        let sets = sets.as_array().ok_or(Error::Structure)?;
        // Nearly always one. A list that grows makes room for four at once.
        let mut reg = Register::with_capacity(sets.len());
        for s in sets {
            let s = set_from_values(seen, s.as_array().ok_or(Error::Structure)?)?;
            if reg.last().is_some_and(|last| last.dot <= s.dot) {
                return Err(Error::Structure);
            }
            reg.push(s);
        }
        if reg.is_empty() {
            return Err(Error::Structure);
        }
        out.insert(f, reg);
    }
    Ok(out)
}

fn first(fields: &Registers, f: u64) -> Option<&Value> {
    fields
        .get(&f)
        .and_then(|r| r.first())
        .map(|s| &s.value)
        .filter(|v| **v != Value::Null)
}

/// The different values in a register, highest change first.
fn distinct(fields: &Registers, f: u64) -> Vec<&Set> {
    let mut out: Vec<&Set> = Vec::new();
    for s in fields.get(&f).into_iter().flatten() {
        if out.iter().all(|o| o.value != s.value) {
            out.push(s);
        }
    }
    out
}

impl Summary {
    /// The value to show for a field.
    #[must_use]
    pub fn get(&self, f: u64) -> Option<&Value> {
        first(&self.fields, f)
    }

    /// The text to show for a field, or nothing.
    #[must_use]
    pub fn text(&self, f: u64) -> &str {
        self.get(f).and_then(Value::as_text).unwrap_or_default()
    }

    /// Its kind. An unknown kind from a newer version shows as a note.
    #[must_use]
    pub fn kind(&self) -> Kind {
        self.get(field::KIND)
            .and_then(Value::as_uint)
            .and_then(Kind::from_number)
            .unwrap_or(Kind::Note)
    }

    /// Its sites.
    #[must_use]
    pub fn sites(&self) -> Vec<&str> {
        self.get(field::SITES)
            .and_then(Value::as_array)
            .unwrap_or_default()
            .iter()
            .filter_map(Value::as_text)
            .collect()
    }

    /// Whether it has a one-time code. While devices disagree, one is enough.
    #[must_use]
    pub fn has_code(&self) -> bool {
        self.fields
            .get(&field::HAS_CODE)
            .is_some_and(|r| r.iter().any(|s| s.value == Value::Bool(true)))
    }

    /// When a field was last set, in seconds since 1970.
    #[must_use]
    pub fn time(&self, f: u64) -> Option<u64> {
        self.fields.get(&f)?.first().map(|s| s.time)
    }

    /// Whether the entry is deleted: a device deleted it, and it had seen every
    /// change that still stands. An edit made apart brings the entry back.
    #[must_use]
    pub fn is_deleted(&self) -> bool {
        let covers: Vec<Seen> = self
            .fields
            .get(&field::DELETED)
            .into_iter()
            .flatten()
            .filter_map(|s| Seen::from_value(&s.value).ok())
            .collect();
        !covers.is_empty()
            && self
                .fields
                .get(&field::CHANGED)
                .into_iter()
                .flatten()
                .all(|c| covers.iter().any(|seen| seen.covers(c.dot)))
    }

    /// Whether a delete lost to an edit, so the app can say so.
    #[must_use]
    pub fn came_back(&self) -> bool {
        self.get(field::DELETED).is_some() && !self.is_deleted()
    }

    /// The encoded summary.
    #[must_use]
    pub fn to_value(&self) -> Value {
        let mut m = self.extra.clone();
        m.insert(key::SEEN, self.seen.to_value());
        if let Some(t) = self.purged {
            m.insert(key::PURGED, Value::Uint(t));
        } else {
            m.insert(key::FIELDS, registers_to_value(&self.seen, &self.fields));
        }
        Value::Map(m)
    }

    /// Read an encoded summary.
    ///
    /// # Errors
    /// If it breaks a rule of the format.
    pub fn decode(src: &Blob) -> Result<Self> {
        let mut m = Fields::decode(src)?;
        let seen = Seen::from_value(&m.take(key::SEEN)?)?;
        let purged = match m.0.remove(&key::PURGED) {
            Some(v) => Some(v.as_uint().ok_or(Error::Structure)?),
            None => None,
        };
        let fields = if purged.is_some() {
            Registers::new()
        } else {
            registers_from_value(&seen, m.take(key::FIELDS)?)?
        };
        if m.0.contains_key(&key::FIELDS) || fields.keys().any(|f| *f >= field::FIRST_SECRET) {
            return Err(Error::Structure);
        }
        if purged.is_none() && !fields.contains_key(&field::CHANGED) {
            return Err(Error::Structure);
        }
        Ok(Self {
            seen,
            fields,
            purged,
            extra: m.0,
        })
    }
}

impl Secrets {
    /// The value to use for a field.
    #[must_use]
    pub fn get(&self, f: u64) -> Option<&Value> {
        first(&self.fields, f)
    }

    /// Values set apart that the user must choose between. Empty when there is
    /// nothing to ask.
    #[must_use]
    pub fn choices(&self, f: u64) -> Vec<&Set> {
        let d = distinct(&self.fields, f);
        if field::asks(f) && d.len() > 1 {
            d
        } else {
            Vec::new()
        }
    }

    /// How often a one-time code that counts was used, as far as anyone knows.
    #[must_use]
    pub fn code_count(&self) -> u64 {
        self.fields
            .get(&field::CODE_COUNT)
            .into_iter()
            .flatten()
            .filter_map(|s| s.value.as_uint())
            .max()
            .unwrap_or(0)
    }

    /// Earlier values of a field, newest first.
    pub fn earlier(&self, f: u64) -> impl Iterator<Item = &Set> {
        self.history
            .iter()
            .filter(move |p| p.field == f)
            .map(|p| &p.set)
    }

    /// The encoded secrets. `seen` comes from the same revision's summary.
    #[must_use]
    pub fn to_value(&self, seen: &Seen) -> Value {
        let mut m = self.extra.clone();
        m.insert(key::FIELDS, registers_to_value(seen, &self.fields));
        if !self.history.is_empty() {
            let h = self
                .history
                .iter()
                .map(|p| set_to_value(seen, Some(p.field), &p.set))
                .collect();
            m.insert(key::HISTORY, Value::Array(h));
        }
        Value::Map(m)
    }

    /// Read encoded secrets, with `seen` from the same revision's summary.
    ///
    /// # Errors
    /// If they break a rule of the format.
    pub fn decode(src: &Blob, seen: &Seen) -> Result<Self> {
        let mut m = Fields::decode(src)?;
        let fields = registers_from_value(seen, m.take(key::FIELDS)?)?;
        if fields.keys().any(|f| *f < field::FIRST_SECRET) {
            return Err(Error::Structure);
        }
        let mut history: Vec<Past> = Vec::new();
        if let Some(h) = m.0.remove(&key::HISTORY) {
            for p in h
                .as_array()
                .filter(|h| !h.is_empty())
                .ok_or(Error::Structure)?
            {
                let (f, rest) = p
                    .as_array()
                    .and_then(<[Value]>::split_first)
                    .ok_or(Error::Structure)?;
                let past = Past {
                    field: f.as_uint().ok_or(Error::Structure)?,
                    set: set_from_values(seen, rest)?,
                };
                if history.last().is_some_and(|l| order(l) >= order(&past)) {
                    return Err(Error::Structure);
                }
                history.push(past);
            }
        }
        Ok(Self {
            fields,
            history,
            extra: m.0,
        })
    }

    pub(crate) fn remember(&mut self, field: u64, set: Set) {
        if set.value != Value::Null {
            self.history.push(Past { field, set });
        }
    }

    pub(crate) fn tidy(&mut self) {
        self.history.sort_by(|a, b| {
            order(a)
                .cmp(&order(b))
                .then_with(|| b.set.rank().cmp(&a.set.rank()))
        });
        self.history.dedup_by(|b, a| order(a) == order(b));
        let (mut f, mut n) = (0, 0usize);
        self.history.retain(|p| {
            n = if p.field == f { n.saturating_add(1) } else { 1 };
            f = p.field;
            n <= field::history(f)
        });
    }
}

fn order(p: &Past) -> (u64, core::cmp::Reverse<Dot>) {
    (p.field, core::cmp::Reverse(p.set.dot))
}

/// A whole entry, open.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Entry {
    /// The part shown in the list.
    pub summary: Summary,
    /// The rest.
    pub secrets: Secrets,
}

/// Who is making a change, and when. One revision is one change.
#[derive(Debug, Clone, Copy)]
pub struct Change {
    /// The device.
    pub device: DeviceId,
    /// Seconds since 1970, for display only.
    pub time: u64,
}

impl Entry {
    /// Start a revision that replaces `heads`, whose merged result is `self`.
    /// For a new entry there are none.
    ///
    /// # Errors
    /// [`Error::Structure`] if change numbers have run out.
    pub fn change(mut self, by: Change, heads: &[&Summary]) -> Result<Editor> {
        let purges = || heads.iter().filter(|h| h.purged.is_some());
        purges().for_each(|h| self.summary.seen.absorb(&h.seen));
        let number = self
            .summary
            .seen
            .highest()
            .checked_add(1)
            .filter(|n| *n <= MAX_NUMBER)
            .ok_or(Error::Structure)?;
        let dot = Dot {
            number,
            device: by.device,
        };
        // Earlier values keep the change that first set them.
        let before = self
            .secrets
            .fields
            .iter()
            .filter(|(f, _)| field::asks(**f))
            .map(|(f, r)| (*f, r.clone()))
            .collect();
        // This brings back an entry that someone deleted forever. Having seen
        // that, we now claim to have seen changes that we don't hold, so every
        // field is set again by this change. A choice not yet made is settled
        // for the higher change, and the other goes to history below.
        if purges().next().is_some() {
            let Self { summary, secrets } = &mut self;
            for (f, r) in summary.fields.iter_mut().chain(&mut secrets.fields) {
                let shown = r.first().map(|s| s.value.clone());
                for lost in r.drain(1.min(r.len())..) {
                    if !field::own(*f) && Some(&lost.value) != shown.as_ref() {
                        secrets.history.push(Past {
                            field: *f,
                            set: lost,
                        });
                    }
                }
                r.iter_mut().for_each(|s| s.dot = dot);
            }
        }
        self.summary.seen.0.insert(by.device, number);
        // The edit that brought an entry back settles the delete.
        if self.summary.came_back()
            && let Some(r) = self.summary.fields.get_mut(&field::DELETED)
        {
            *r = vec![Set {
                dot,
                time: by.time,
                value: Value::Null,
            }];
        }
        // Fields that don't ask keep the higher change; the other goes to history.
        let Self { summary, secrets } = &mut self;
        for (f, r) in summary.fields.iter_mut().chain(secrets.fields.iter_mut()) {
            let keeps = field::asks(*f) || field::own(*f) || *f == field::CODE_COUNT;
            if !keeps && r.len() > 1 {
                let winner = r.first().map(|s| s.value.clone());
                for lost in r.split_off(1) {
                    if Some(&lost.value) != winner.as_ref() {
                        secrets.history.push(Past {
                            field: *f,
                            set: lost,
                        });
                    }
                }
            }
        }
        Ok(Editor {
            before,
            entry: self,
            dot,
            time: by.time,
            changed: false,
        })
    }

    /// The size this entry takes when padded, both parts together.
    #[must_use]
    pub fn padded_len(&self) -> usize {
        let a = self.summary.to_value().encoded_len();
        let b = self.secrets.to_value(&self.summary.seen).encoded_len();
        pad::padded_len(a).saturating_add(pad::padded_len(b))
    }
}

/// Start a new entry that already has earlier passwords, for importing. They
/// are `(time, password)`, oldest first.
///
/// # Errors
/// [`Error::Structure`] if there are absurdly many.
pub fn imported(by: Change, earlier: Vec<(u64, Value)>) -> Result<Editor> {
    // Each earlier value needs a change number of its own.
    let mut entry = Entry::default();
    let mut number = 0u64;
    for (time, value) in earlier {
        number = number.saturating_add(1);
        let dot = Dot {
            number,
            device: by.device,
        };
        entry
            .secrets
            .remember(field::PASSWORD, Set { dot, time, value });
    }
    if number > 0 {
        entry.summary.seen.0.insert(by.device, number);
    }
    entry.change(by, &[])
}

/// One change being made to an entry.
#[derive(Debug)]
pub struct Editor {
    entry: Entry,
    /// The fields that keep every earlier value, as they were at the start.
    before: Registers,
    dot: Dot,
    time: u64,
    changed: bool,
}

impl Editor {
    /// The entry as it stands.
    #[must_use]
    pub fn entry(&self) -> &Entry {
        &self.entry
    }

    /// Record what follows as made at another time, for undoing.
    pub fn at(&mut self, time: u64) {
        self.time = time;
    }

    /// Set a field, or clear it with [`Value::Null`]. Setting a field to what
    /// it already holds changes nothing, unless that settles a choice.
    pub fn set(&mut self, f: u64, value: Value) {
        let secret = f >= field::FIRST_SECRET;
        let fields = if secret {
            &mut self.entry.secrets.fields
        } else {
            &mut self.entry.summary.fields
        };
        let old = fields.get(&f).cloned().unwrap_or_default();
        let same = match old.as_slice() {
            [] => value == Value::Null,
            [one] => one.value == value,
            _ => false,
        };
        if same {
            return;
        }
        let set = Set {
            dot: self.dot,
            time: self.time,
            value,
        };
        if f == field::PASSWORD {
            let mark = Set {
                value: Value::Bool(true),
                ..set.clone()
            };
            self.entry
                .summary
                .fields
                .insert(field::PASSWORD_CHANGED, vec![mark]);
        }
        if f == field::ONE_TIME_CODE {
            self.mark_code(set.value != Value::Null);
            // Another code counts from its own start.
            let count = &mut self.entry.secrets.fields;
            if let Some(c) = count.get_mut(&field::CODE_COUNT) {
                *c = vec![Set {
                    value: Value::Null,
                    ..set.clone()
                }];
            }
        }
        let fields = if secret {
            &mut self.entry.secrets.fields
        } else {
            &mut self.entry.summary.fields
        };
        fields.insert(f, vec![set]);
        self.changed = true;
    }

    fn mark_code(&mut self, has: bool) {
        let mark = Set {
            dot: self.dot,
            time: self.time,
            value: Value::Bool(has),
        };
        self.entry
            .summary
            .fields
            .insert(field::HAS_CODE, vec![mark]);
    }

    /// Set a text field. Empty text clears it.
    pub fn set_text(&mut self, f: u64, text: &str) {
        self.set(
            f,
            if text.is_empty() {
                Value::Null
            } else {
                Value::text(text)
            },
        );
    }

    /// Set the kind. Fields the new kind doesn't show stay in the entry.
    pub fn set_kind(&mut self, kind: Kind) {
        self.set(field::KIND, Value::Uint(kind as u64));
    }

    /// Set the sites.
    pub fn set_sites<S: AsRef<str>>(&mut self, sites: &[S]) {
        let v: Vec<Value> = sites.iter().map(|s| Value::text(s.as_ref())).collect();
        self.set(
            field::SITES,
            if v.is_empty() {
                Value::Null
            } else {
                Value::Array(v)
            },
        );
    }

    /// Delete the entry. It stays in Recently deleted.
    pub fn delete(mut self) -> Result<Entry> {
        let set = Set {
            dot: self.dot,
            time: self.time,
            value: self.entry.summary.seen.to_value(),
        };
        self.entry.summary.fields.insert(field::DELETED, vec![set]);
        self.finish(false)
    }

    /// Bring a deleted entry back.
    pub fn restore(mut self) -> Result<Entry> {
        self.set(field::DELETED, Value::Null);
        self.finish(true)
    }

    /// Delete the entry forever: what's left holds no contents.
    #[must_use]
    pub fn purge(self) -> Entry {
        Entry {
            summary: Summary {
                seen: self.entry.summary.seen,
                purged: Some(self.time),
                ..Summary::default()
            },
            secrets: Secrets::default(),
        }
    }

    /// Finish an edit. Nothing comes back if nothing changed.
    ///
    /// # Errors
    /// [`Error::TooLarge`] if the entry can't be stored.
    pub fn save(self) -> Result<Option<Entry>> {
        if self.changed {
            self.finish(true).map(Some)
        } else {
            Ok(None)
        }
    }

    fn finish(mut self, edited: bool) -> Result<Entry> {
        // Compare with the start, not step by step, so a value typed over or
        // picked and then replaced within this change is handled right. Other
        // fields' losers went to history in `change`.
        for (f, sets) in std::mem::take(&mut self.before) {
            let now = self
                .entry
                .secrets
                .fields
                .get(&f)
                .cloned()
                .unwrap_or_default();
            for old in sets {
                if now.iter().all(|s| s.value != old.value) {
                    self.entry.secrets.remember(f, old);
                }
            }
        }
        if edited {
            // An entry from before the mark was thought of.
            let code = self.entry.secrets.fields.get(&field::ONE_TIME_CODE);
            if !self.entry.summary.fields.contains_key(&field::HAS_CODE)
                && code.is_some_and(|r| r.iter().any(|s| s.value != Value::Null))
            {
                self.mark_code(true);
            }
            // Editing an entry in Recently deleted brings it back.
            if self.entry.summary.is_deleted() {
                self.set(field::DELETED, Value::Null);
            }
            let set = Set {
                dot: self.dot,
                time: self.time,
                value: Value::Bool(true),
            };
            self.entry.summary.fields.insert(field::CHANGED, vec![set]);
        }
        self.entry.secrets.tidy();
        // An entry that has outgrown its limit gives up its oldest history
        // first, and passwords last of all.
        while self.entry.padded_len() > pad::MAX_ENTRY {
            let h = &mut self.entry.secrets.history;
            let oldest = h
                .iter()
                .enumerate()
                .min_by_key(|(_, p)| (field::asks(p.field), p.set.dot))
                .map(|(i, _)| i)
                .ok_or(Error::TooLarge)?;
            h.remove(oldest);
        }
        Ok(self.entry)
    }
}
