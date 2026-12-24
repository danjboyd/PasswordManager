//! A server in memory that follows `format/SERVER.md`, and can be told to lie.
//! The real one is `server/`; both check changes with `vault_verify::append`.
#![allow(dead_code, clippy::type_complexity)]
pub mod lab;
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet};
use std::rc::Rc;
use vault_crypto::passphrase::{read_short_code, short_code};
use vault_crypto::rng;
use vault_model::cbor::Fields;
use vault_model::{Blob, DeviceId, EntryId, RevisionId, UserId, Value, VaultId};
use vault_store::session::sync::{Reply, Wire};
use vault_store::{Error, Result};
use vault_verify::session::{JOIN_LABEL, SESSION_LABEL, join_message, session_message};
use vault_verify::vault::People;
use vault_verify::{Fault, Hash, Header, Item, NO_HASH, Shelf, UserLog, VaultLog, append};

#[derive(Clone)]
pub struct Vault {
    pub log: VaultLog,
    pub items: Vec<(Hash, Item)>,
}

/// Everything the server stores, so that a test can put back an old copy.
#[derive(Clone, Default)]
pub struct State {
    pub statements: BTreeMap<UserId, Vec<(Vec<u8>, Vec<u8>)>>,
    pub people: People,
    pub vaults: BTreeMap<VaultId, Vault>,
    pub invitations: Vec<Vec<u8>>,
    pub pairings: BTreeMap<String, BTreeMap<u64, Vec<u8>>>,
}

type Lie = Box<dyn FnMut(&str, &str, &mut Fields)>;

pub struct Server {
    pub id: [u8; 16],
    pub state: State,
    pub challenges: Vec<[u8; 32]>,
    pub tokens: BTreeMap<[u8; 32], DeviceId>,
    /// Changes an answer on its way out: method, path, answer.
    pub lie: Option<Lie>,
    pub down: bool,
    /// Whom it says every device belongs to, if it lies about that.
    pub claims: Option<UserId>,
    pub requests: usize,
}

struct Shelved<'a>(&'a Vault);

impl Shelf for Shelved<'_> {
    fn hash_at(&self, n: u64) -> vault_verify::Result<Option<Hash>> {
        Ok(if n == 0 {
            Some(NO_HASH)
        } else {
            self.0.items.get(n as usize - 1).map(|i| i.0)
        })
    }
    fn entry_of(&self, r: RevisionId) -> vault_verify::Result<Option<EntryId>> {
        Ok(self.0.items.iter().find_map(|(_, i)| match i {
            Item::Revision { header, .. } => {
                let h = Header::decode(header).unwrap();
                (h.revision == r).then_some(h.entry)
            }
            Item::Statement { .. } => None,
        }))
    }
}

fn ok(m: impl IntoIterator<Item = (u64, Value)>) -> (u16, Value) {
    (200, Value::Map(m.into_iter().collect()))
}

fn no(status: u16, code: &str) -> (u16, Value) {
    (status, Value::Map(BTreeMap::from([(1, Value::text(code))])))
}

fn code(f: Fault) -> &'static str {
    match f {
        Fault::KeyNumber => "key-number",
        Fault::Chain => "chain",
        Fault::LogHash => "log-hash",
        Fault::NotAllowed => "not-allowed",
        Fault::Forged => "forged",
        _ => "malformed",
    }
}

fn unhex(s: &str) -> Vec<u8> {
    (0..s.len() / 2)
        .map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap())
        .collect()
}

fn signed(v: &Value) -> (Vec<u8>, Vec<u8>) {
    let a = v.as_array().unwrap();
    (
        a[0].as_bytes().unwrap().to_vec(),
        a[1].as_bytes().unwrap().to_vec(),
    )
}

impl Server {
    pub fn new() -> Rc<RefCell<Self>> {
        Rc::new(RefCell::new(Self {
            id: rng::array(),
            state: State::default(),
            challenges: Vec::new(),
            tokens: BTreeMap::new(),
            lie: None,
            down: false,
            claims: None,
            requests: 0,
        }))
    }

    pub fn invite(&mut self) -> String {
        let c = short_code().to_string();
        let bytes = read_short_code(&c).unwrap().as_slice().to_vec();
        self.state.invitations.push(bytes);
        c
    }

    fn add(&mut self, id: VaultId, item: &Item) -> vault_verify::Result<(u64, Hash)> {
        let v = self.state.vaults.entry(id).or_insert_with(|| Vault {
            log: VaultLog::empty(id),
            items: Vec::new(),
        });
        // Sending again is safe.
        if let Some(at) = v.items.iter().position(|(_, i)| i.hash() == item.hash()) {
            return Ok((at as u64 + 1, v.items[at].0));
        }
        let mut log = v.log.clone();
        let place = append(&mut log, &self.state.people, item, &Shelved(v))?;
        v.log = log;
        v.items.push((place.1, item.clone()));
        Ok(place)
    }

    fn handle(
        &mut self,
        method: &str,
        path: &str,
        token: Option<&[u8; 32]>,
        body: Option<&Value>,
    ) -> (u16, Value) {
        let (path, query) = path.split_once('?').unwrap_or((path, ""));
        let q: BTreeMap<&str, u64> = query
            .split('&')
            .filter_map(|p| p.split_once('='))
            .map(|(k, v)| (k, v.parse().unwrap()))
            .collect();
        let after = q.get("after").copied().unwrap_or(0) as usize;
        let limit = q.get("limit").copied().unwrap_or(500) as usize;
        let mut b = body.map(|v| Fields::decode(&Blob::from(v.encode())).unwrap());
        let parts: Vec<&str> = path.split('/').skip(2).collect();
        match (method, parts.as_slice()) {
            ("GET", ["server"]) => {
                return ok([(1, Value::Uint(1)), (2, Value::bytes(&self.id))]);
            }
            ("POST", ["join"]) => {
                let b = b.as_mut().unwrap();
                let invitation = b.bytes(1).unwrap();
                let Some(at) = self.state.invitations.iter().position(|i| *i == invitation) else {
                    return no(403, "code");
                };
                let list: Vec<_> = b.list(2).unwrap().iter().map(signed).collect();
                let log = UserLog::replay(list.iter().map(|(a, b)| (&a[..], &b[..]))).unwrap();
                let device = DeviceId(b.array(3).unwrap());
                let message = join_message(&self.id, log.id, device, &invitation);
                self.verify(&log, device, JOIN_LABEL, &message, &b.bytes(4).unwrap());
                self.state.invitations.remove(at);
                self.state.statements.insert(log.id, list);
                self.state.people.insert(log.id, log);
                return ok([]);
            }
            ("POST", ["session", "challenge"]) => {
                let c = rng::array();
                self.challenges.push(c);
                return ok([(1, Value::bytes(&c))]);
            }
            ("POST", ["session"]) => {
                let b = b.as_mut().unwrap();
                let device = DeviceId(b.array(1).unwrap());
                let challenge: [u8; 32] = b.array(2).unwrap();
                let Some(at) = self.challenges.iter().position(|c| *c == challenge) else {
                    return no(401, "auth");
                };
                self.challenges.remove(at);
                let Some(log) = self
                    .state
                    .people
                    .values()
                    .find(|l| l.devices.contains_key(&device))
                else {
                    return no(401, "auth");
                };
                let message = session_message(&self.id, &challenge, device);
                self.verify(log, device, SESSION_LABEL, &message, &b.bytes(3).unwrap());
                let user = self.claims.unwrap_or(log.id);
                let token = rng::array();
                self.tokens.insert(token, device);
                return ok([
                    (1, Value::bytes(&token)),
                    (2, Value::Uint(900)),
                    (3, Value::bytes(&user.0)),
                ]);
            }
            ("POST", ["pairings", id]) => {
                let b = b.as_mut().unwrap();
                let m = BTreeMap::from([(1, b.bytes(1).unwrap()), (2, b.bytes(2).unwrap())]);
                self.state.pairings.insert((*id).into(), m);
                return ok([]);
            }
            ("GET", ["pairings", id]) => {
                return match self.state.pairings.get(*id) {
                    Some(m) => ok(m.iter().map(|(k, v)| (*k, Value::bytes(v)))),
                    None => no(404, "not-found"),
                };
            }
            _ => {}
        }
        let Some(me) = token
            .and_then(|t| self.tokens.get(t))
            .and_then(|d| {
                self.state
                    .people
                    .values()
                    .find(|l| l.devices.contains_key(d))
            })
            .map(|l| l.id)
        else {
            return no(401, "auth");
        };
        match (method, parts.as_slice()) {
            ("PUT", ["pairings", id]) => {
                let b = b.as_mut().unwrap();
                let Some(m) = self.state.pairings.get_mut(*id) else {
                    return no(404, "not-found");
                };
                m.insert(3, b.bytes(1).unwrap());
                m.insert(4, b.bytes(2).unwrap());
                ok([])
            }
            ("GET", ["users", id, "log"]) => {
                let id = UserId(unhex(id).try_into().unwrap());
                let with = |v: &&Vault| v.log.members.contains_key(&me) && v.log.ever.contains(&id);
                if id != me && self.state.vaults.values().find(with).is_none() {
                    return no(404, "not-found");
                }
                self.list_of(id, after, limit)
            }
            ("GET", ["people", code, "log"]) => {
                let code = unhex(code);
                let same = |u: &&UserId| u.0[..12] == code[..12] && u.0[12] & 0xf0 == code[12];
                match self.state.people.keys().find(same).copied() {
                    Some(id) => self.list_of(id, after, limit),
                    None => no(404, "not-found"),
                }
            }
            ("POST", ["users", _, "log"]) => {
                let before = self.state.clone();
                let b = b.as_mut().unwrap();
                for v in b.list(1).unwrap() {
                    let (s, sig) = signed(&v);
                    match self.state.people[&me].after(&s, &sig) {
                        Ok(l) => {
                            self.state.people.insert(me, l);
                            self.state.statements.get_mut(&me).unwrap().push((s, sig));
                        }
                        Err(f) => {
                            self.state = before;
                            return no(409, code(f));
                        }
                    }
                }
                for v in b.list(2).unwrap() {
                    let v = v.as_array().unwrap().to_vec();
                    let id = VaultId(v[0].as_bytes().unwrap().try_into().unwrap());
                    let item = Item::from_value(v[1].clone()).unwrap();
                    if let Err(f) = self.add(id, &item) {
                        self.state = before;
                        return no(409, code(f));
                    }
                }
                ok([])
            }
            ("GET", ["vaults"]) => {
                let ids = |f: &dyn Fn(&Vault) -> bool| {
                    let mine = self.state.vaults.iter().filter(|(_, v)| f(v));
                    Value::Array(mine.map(|(id, _)| Value::bytes(&id.0)).collect())
                };
                let within = |v: &Vault| v.log.members.contains_key(&me);
                let known: BTreeSet<UserId> = self
                    .state
                    .vaults
                    .values()
                    .filter(|v| within(v))
                    .flat_map(|v| v.log.ever.iter().copied())
                    .filter(|u| *u != me)
                    .collect();
                let known = known.iter().map(|u| {
                    let n = self.state.statements[u].len() as u64;
                    Value::Array(vec![Value::bytes(&u.0), Value::Uint(n)])
                });
                ok([
                    (1, ids(&within)),
                    (2, Value::Array(known.collect())),
                    (3, ids(&|v| v.log.ever.contains(&me) && !within(v))),
                ])
            }
            ("GET", ["vaults", id, "log"]) => {
                let id = VaultId(unhex(id).try_into().unwrap());
                let mine = |v: &&Vault| v.log.members.contains_key(&me);
                let Some(v) = self.state.vaults.get(&id).filter(mine) else {
                    return no(404, "not-found");
                };
                let items = v.items.iter().skip(after).take(limit);
                let blind = v.log.members.get(&me) == Some(&vault_verify::Role::Recovery);
                let show = |i: &Item| match i {
                    Item::Revision {
                        header, signature, ..
                    } if blind => Item::Revision {
                        header: header.clone(),
                        signature: signature.clone(),
                        parts: None,
                    },
                    i => i.clone(),
                };
                let mut m = vec![
                    (
                        1,
                        Value::Array(
                            items
                                .map(|(h, i)| {
                                    Value::Array(vec![Value::bytes(h), show(i).to_value()])
                                })
                                .collect(),
                        ),
                    ),
                    (2, Value::Uint(v.log.number)),
                ];
                if let Some(h) = Shelved(v).hash_at(after as u64).unwrap() {
                    m.push((3, Value::bytes(&h)));
                }
                ok(m)
            }
            ("POST", ["vaults", id, "log"]) => {
                let id = VaultId(unhex(id).try_into().unwrap());
                let theirs = |v: &Vault| !v.log.members.contains_key(&me);
                if self.state.vaults.get(&id).is_some_and(theirs) {
                    return no(404, "not-found");
                }
                let mut places = Vec::new();
                let mut stop = None;
                for i in b.as_mut().unwrap().list(1).unwrap() {
                    match self.add(id, &Item::from_value(i).unwrap()) {
                        Ok((n, h)) => {
                            places.push(Value::Array(vec![Value::Uint(n), Value::bytes(&h)]));
                        }
                        Err(f) => {
                            stop = Some(code(f));
                            break;
                        }
                    }
                }
                let mut m = vec![(1, Value::Array(places))];
                m.extend(stop.map(|c| (2, Value::text(c))));
                ok(m)
            }
            _ => no(404, "not-found"),
        }
    }

    fn list_of(&self, id: UserId, after: usize, limit: usize) -> (u16, Value) {
        let list = &self.state.statements[&id];
        let rest = list.iter().skip(after).take(limit.min(2));
        let mut m = vec![
            (
                1,
                Value::Array(
                    rest.map(|(a, b)| Value::Array(vec![Value::bytes(a), Value::bytes(b)]))
                        .collect(),
                ),
            ),
            (2, Value::Uint(list.len() as u64)),
        ];
        if after <= list.len() {
            let h = after
                .checked_sub(1)
                .map_or(NO_HASH, |i| vault_verify::UserStatement::hash(&list[i].0));
            m.push((3, Value::bytes(&h)));
        }
        ok(m)
    }

    fn verify(&self, log: &UserLog, d: DeviceId, label: &str, message: &[u8], sig: &[u8]) {
        let key = vault_crypto::DualPublicKey::decode(&log.devices[&d].signing).unwrap();
        let sig = vault_crypto::DualSignature::decode(sig).unwrap();
        vault_crypto::verify(&key, label, message, &sig).unwrap();
    }
}

/// One device's connection to the server.
pub struct Line(pub Rc<RefCell<Server>>);

impl Wire for Line {
    fn send(
        &mut self,
        method: &str,
        path: &str,
        token: Option<&[u8; 32]>,
        body: Option<&Value>,
    ) -> Result<Reply> {
        let mut s = self.0.borrow_mut();
        s.requests += 1;
        if s.down {
            return Err(Error::Offline("the test says so".into()));
        }
        let (status, v) = s.handle(method, path, token, body);
        let mut f = Fields::from_value(v).unwrap();
        if status == 200
            && let Some(mut lie) = s.lie.take()
        {
            lie(method, path, &mut f);
            s.lie = Some(lie);
        }
        Ok(Reply {
            status,
            body: Value::Map(f.0).encode(),
        })
    }
}
