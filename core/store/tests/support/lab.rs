//! Several devices and a server, for tests.
use super::{Line, Server};
use std::cell::RefCell;
use std::path::PathBuf;
use std::rc::Rc;
use vault_crypto::passphrase::Cost;
use vault_model::cbor::Fields;
use vault_model::entry::Editor;
use vault_model::{EntryId, Kind, Value, field};
use vault_store::Session;
use vault_store::pairing::Pairing;
use vault_store::seal::secret_text;
use vault_store::session::relay::Request;
use vault_store::session::sync::{Reply, Wire};

pub const COST: Cost = Cost::MINIMUM;
pub const PASS: &[u8] = b"an invented passphrase";
pub type Shared = Rc<RefCell<Server>>;

pub struct Lab {
    pub dir: tempfile::TempDir,
    pub server: Shared,
}

impl Lab {
    pub fn new() -> Self {
        Self {
            dir: tempfile::tempdir().unwrap(),
            server: Server::new(),
        }
    }
    pub fn line(&self) -> Line {
        Line(self.server.clone())
    }
    pub fn path(&self, name: &str) -> PathBuf {
        self.dir.path().join(name)
    }
    pub fn first(&self) -> Session {
        self.person("a", "Computer A")
    }
    /// Someone new, with their own private vault.
    pub fn person(&self, file: &str, name: &str) -> Session {
        let mut a = Session::create(&self.path(file), PASS, name, COST).unwrap();
        let code = self.server.borrow_mut().invite();
        a.join(&mut self.line(), "https://test", &[], &code)
            .unwrap();
        a.sync(&mut self.line()).unwrap();
        a
    }
    pub fn pair(&self, from: &mut Session, name: &str) -> Session {
        let mut line = self.line();
        let p = Pairing::start(&mut line, "https://test", &[], name).unwrap();
        assert!(
            p.finish(&mut line, &self.path(name), PASS, COST)
                .unwrap()
                .is_none()
        );
        let asking = from.asking(&mut line, p.code()).unwrap();
        assert_eq!(asking.name, name);
        from.accept(&mut line, &asking).unwrap();
        let mut s = p
            .finish(&mut line, &self.path(name), PASS, COST)
            .unwrap()
            .unwrap();
        s.sync(&mut line).unwrap();
        s
    }
    pub fn sync(&self, s: &mut Session) {
        s.sync(&mut self.line()).unwrap();
        assert_eq!(s.unsent().unwrap(), 0);
        assert_eq!(s.check().unwrap().problems, Vec::<String>::new());
    }
    pub fn answer(&self, r: &Request) -> Reply {
        self.line()
            .send(&r.method, &r.path, r.token.as_ref(), r.body.as_ref())
            .unwrap()
    }
    pub fn lie(&self, f: impl FnMut(&str, &str, &mut Fields) + 'static) {
        self.server.borrow_mut().lie = Some(Box::new(f));
    }
}

pub fn add(s: &mut Session, title: &str, password: &str) -> EntryId {
    let v = s.default_vault().unwrap();
    s.add(v, |e: &mut Editor| {
        e.set_kind(Kind::Login);
        e.set_text(field::TITLE, title);
        e.set(field::PASSWORD, secret_text(password).unwrap());
    })
    .unwrap()
    .entry
}

pub fn set(s: &mut Session, id: EntryId, password: &str) {
    s.edit(id, |e| {
        e.set(field::PASSWORD, secret_text(password).unwrap())
    })
    .unwrap()
    .unwrap();
}

pub fn password(s: &Session, id: EntryId) -> String {
    let e = s.entry(id).unwrap();
    let v = e.secrets.get(field::PASSWORD).and_then(Value::as_text);
    v.unwrap_or("").to_owned()
}
