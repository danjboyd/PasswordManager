//! The real server, with its own PostgreSQL, behind a proxy with a certificate.
//! It runs only where `VAULT_SERVER_TEST` names `server/test-server.sh`.

use super::Proxy;
use std::io::{BufRead, BufReader};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use vault_crypto::passphrase::Cost;
use vault_store::Session;
use vault_store::pairing::Pairing;
use vault_store::session::sync::Wire;
use vault_sync::Https;

pub const COST: Cost = Cost::MINIMUM;
pub const PASS: &[u8] = b"an invented passphrase";

pub static TAKEN: std::sync::Mutex<Vec<u16>> = std::sync::Mutex::new(Vec::new());

pub struct Server {
    pub process: Child,
    pub dir: PathBuf,
    pub proxy: Proxy,
    pub port: u16,
}

impl Drop for Server {
    fn drop(&mut self) {
        // Closing its input makes it stop.
        drop(self.process.stdin.take());
        let _ = self.process.wait();
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

impl Server {
    pub fn start() -> Option<Self> {
        Self::trusting(None)
    }
    /// With only this certificate trusted by the server itself.
    pub fn trusting(cert: Option<&Path>) -> Option<Self> {
        let Some(script) = std::env::var_os("VAULT_SERVER_TEST") else {
            eprintln!("SKIPPED: VAULT_SERVER_TEST isn't set");
            return None;
        };
        // Below the ports the system hands out: connecting to a free one of
        // those can connect to itself.
        let from = 20000 + (std::process::id() % 1000) as u16 * 10;
        let port = {
            let mut taken = TAKEN.lock().unwrap();
            let free = |p: &u16| TcpListener::bind(("127.0.0.1", *p)).is_ok();
            let port = (from..from + 1000).find(|p| !taken.contains(p) && free(p));
            taken.push(port.unwrap());
            port.unwrap()
        };
        let mut process = Command::new(script);
        if let Some(c) = cert {
            process.env("VAULTSERVER_TEST_CA", c);
        }
        let mut process = process
            .arg(port.to_string())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let mut dir = String::new();
        let mut out = BufReader::new(process.stdout.take().unwrap());
        out.read_line(&mut dir).unwrap();
        let s = Self {
            process,
            dir: dir.trim().into(),
            proxy: Proxy::to(port),
            port,
        };
        for _ in 0..2 {
            if s.line().send("GET", "/v1/server", None, None).is_ok() {
                let pin: String = s.proxy.pin.iter().map(|b| format!("{b:02x}")).collect();
                let at = &s.proxy.address;
                s.sql(&format!(
                    "UPDATE server SET address = '{at}', pin = '\\x{pin}'"
                ));
                return Some(s);
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        panic!("the server didn't start: {}", s.log());
    }
    pub fn log(&self) -> String {
        std::fs::read_to_string(self.dir.join("server.log")).unwrap_or_default()
    }
    pub fn line(&self) -> Https {
        Https::new(&self.proxy.address, &self.proxy.pin).unwrap()
    }
    pub fn database(&self) -> String {
        format!("host={} user=vault dbname=postgres", self.dir.display())
    }
    /// Run one of the administrator's commands: whether it worked, and what it said.
    pub fn admin(&self, args: &[&str]) -> (bool, String) {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../server");
        let o = Command::new(root.join("build/vaultserver"))
            .args(args)
            .env("ARLEN_DATABASE_URL", self.database())
            .env("ARLEN_APP_ROOT", root)
            .env("VAULTSERVER_BACKUPS", self.dir.join("backups"))
            .stdin(Stdio::null())
            .output()
            .unwrap();
        let mut said = String::from_utf8(o.stdout).unwrap();
        said.push_str(&String::from_utf8_lossy(&o.stderr));
        (o.status.success(), said)
    }
    pub fn must(&self, args: &[&str]) -> String {
        let (ok, said) = self.admin(args);
        assert!(ok, "{args:?}: {said}");
        said
    }
    pub fn backups(&self) -> Vec<PathBuf> {
        let mut all: Vec<_> = std::fs::read_dir(self.dir.join("backups"))
            .unwrap()
            .map(|f| f.unwrap().path())
            .collect();
        all.sort();
        all
    }
    pub fn invite(&self) -> String {
        let link = self.must(&["invite"]);
        let link = vault_sync::Invitation::read(&link).unwrap();
        assert_eq!(
            (&link.address, &link.pin),
            (&self.proxy.address, &self.proxy.pin)
        );
        link.code
    }
    pub fn sql(&self, sql: &str) -> String {
        let o = Command::new("psql")
            .args([
                "-XAtq",
                "-v",
                "ON_ERROR_STOP=1",
                "-d",
                &self.database(),
                "-c",
                sql,
            ])
            .output()
            .unwrap();
        assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
        String::from_utf8(o.stdout).unwrap()
    }
    pub fn first(&self, path: &Path) -> Session {
        let mut a = Session::create(path, PASS, "Computer A", COST).unwrap();
        let p = &self.proxy;
        a.join(&mut self.line(), &p.address, &p.pin, &self.invite())
            .unwrap();
        a
    }
    pub fn pair(&self, from: &mut Session, path: &Path) -> Session {
        let (mut w, pin) = Https::meet(&self.proxy.address).unwrap();
        let p = Pairing::start(&mut w, &self.proxy.address, &pin, "Computer B").unwrap();
        assert!(p.finish(&mut w, path, PASS, COST).unwrap().is_none());
        let asking = from.asking(&mut self.line(), p.code()).unwrap();
        from.accept(&mut self.line(), &asking).unwrap();
        p.finish(&mut w, path, PASS, COST).unwrap().unwrap()
    }
}

/// Follow a sign-in the way a browser does, and return what it shows last.
pub fn browser(url: &str, jar: &Path, follow: bool) -> String {
    let o = Command::new("curl")
        .args(["-sk", "-m", "20", "--noproxy", "*", "-b"])
        .arg(jar)
        .arg("-c")
        .arg(jar)
        .args(if follow {
            &["-L"][..]
        } else {
            &["-w", "%{redirect_url}"]
        })
        .arg(url)
        .output()
        .unwrap();
    String::from_utf8(o.stdout).unwrap()
}
