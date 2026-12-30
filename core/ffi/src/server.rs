//! The part that talks to a server, from any thread.

use super::people::VaultSignIn;
use super::*;
use std::sync::{Arc, Mutex, mpsc};
use vault_model::DeviceId;
use vault_send::Code;
use vault_store::Error;
use vault_store::pairing::{Asking, Pairing};
use vault_store::session::relay::{Relay, Step};
use vault_store::session::send::Waiting;
use vault_store::session::sync::{Link, Reply, Synced, Wire};
use vault_sync::{Https, Invitation, Notices};
use vault_verify::{Device, DeviceType};

/// A second way to a session, for another thread. It doesn't keep the session
/// open: once that's freed, everything here answers `VAULT_LOCKED`.
#[derive(Debug)]
pub struct VaultServer {
    pub(crate) session: Arc<Shared>,
    /// Which server's file it's for.
    pub(crate) place: Place,
    /// Kept open, for the address and certificate that the vault had then.
    line: Mutex<Option<(Link, Https)>>,
    reason: Mutex<Option<VaultText>>,
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
pub struct VaultSynced {
    sent: usize,
    fetched: usize,
    missing: u64,
}

impl From<Synced> for VaultSynced {
    fn from(s: Synced) -> Self {
        Self {
            sent: s.sent,
            fetched: s.fetched,
            missing: 0,
        }
    }
}

/// A connection for whoever holds a session: it stops waiting for the server
/// once `enough` says so. A server that answers slowly, or never, can't keep a
/// vault from being locked.
pub(crate) struct Patient<F: Fn() -> bool, W = Https> {
    line: W,
    enough: F,
}

impl<F: Fn() -> bool, W: Wire + Clone + Send + 'static> Wire for Patient<F, W> {
    fn send(
        &mut self,
        method: &str,
        path: &str,
        token: Option<&[u8; 32]>,
        body: Option<&Value>,
    ) -> vault_store::Result<Reply> {
        let (tell, told) = mpsc::channel();
        let mut line = self.line.clone();
        let (method, path) = (method.to_owned(), path.to_owned());
        let (token, body) = (token.copied().map(Zeroizing::new), body.cloned());
        // What's left behind has the token and sealed data, and ends by itself.
        let _ = std::thread::Builder::new()
            .spawn(move || {
                let r = line.send(&method, &path, token.as_deref(), body.as_ref());
                let _ = tell.send(r);
            })
            .map_err(|e| Error::Offline(e.to_string()))?;
        loop {
            match told.recv_timeout(Duration::from_millis(50)) {
                Ok(r) => return r,
                Err(mpsc::RecvTimeoutError::Timeout) if !(self.enough)() => {}
                Err(_) => return Err(Error::Offline("the server took too long".into())),
            }
        }
    }
}

impl VaultServer {
    /// The connection to this vault's server.
    pub(crate) fn line(&self) -> Outcome<Https> {
        let link = self.with(|s| s.link())??.ok_or(VaultStatus::NoServer)?;
        if let Some((for_, l)) = &*held(&self.line)
            && (&for_.address, &for_.pin) == (&link.address, &link.pin)
        {
            return Ok(l.clone());
        }
        let line = Https::new(&link.address, &link.pin)?;
        *held(&self.line) = Some((link, line.clone()));
        Ok(line)
    }

    /// Do something to this server's vault, having the session meanwhile.
    pub(crate) fn with<T>(&self, f: impl FnOnce(&mut Session) -> T) -> Outcome<T> {
        Ok(f(self.session.open()?.at_mut(self.place)?))
    }

    /// Let this person's other computers know about a server that was joined.
    /// If that fails, nothing is lost that matters now.
    pub(crate) fn joined(&self) {
        if let Ok(mut s) = self.session.open() {
            let _ = s.tell(self.place);
        }
    }

    /// The same, for use while holding the session.
    pub(crate) fn patient<W>(&self, line: W) -> Patient<impl Fn() -> bool + '_, W> {
        Patient {
            line,
            enough: || self.session.is_wanted(),
        }
    }

    /// Remember why, since a status can't say.
    pub(crate) fn told<T>(&self, r: vault_store::Result<T>) -> Outcome<T> {
        *held(&self.reason) = match &r {
            Err(Error::Refused(why) | Error::Offline(why)) => {
                Some(VaultText(Blob::from(why.as_bytes())))
            }
            _ => None,
        };
        Ok(r?)
    }

    /// Sync, having the session only for moments at a time.
    fn sync(&self, confirmed: bool, out: &mut VaultSynced) -> Outcome {
        let mut line = self.line()?;
        let mut relay = Relay::default();
        let r = loop {
            let step = self.with(|s| s.sync_step(&mut relay, confirmed))?;
            match step {
                Ok(Step::Send(r)) => {
                    match line.send(&r.method, &r.path, r.token.as_ref(), r.body.as_ref()) {
                        Ok(reply) => relay.answer(r, reply),
                        Err(e) => break Err(e),
                    }
                }
                Ok(Step::Done(d)) => break Ok(d),
                Ok(Step::Large) if confirmed => {
                    let mut line = self.patient(line.clone());
                    break self.with(|s| s.sync_restored(&mut line))?;
                }
                Ok(Step::Large) => {
                    let mut line = self.patient(line.clone());
                    break self.with(|s| s.sync(&mut line))?;
                }
                Err(e) => break Err(e),
            }
        };
        if let Err(Error::Restored(n)) = r {
            out.missing = n;
        }
        *out = VaultSynced {
            missing: out.missing,
            ..self.told(r)?.into()
        };
        Ok(())
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_new(
    session: *const VaultSession,
    place: *const VaultId,
    out: *mut *mut VaultServer,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            Ok(VaultServer {
                session: object(session)?.0.clone(),
                place: which(place),
                line: Mutex::new(None),
                reason: Mutex::new(None),
            })
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_free(server: *mut VaultServer) {
    // SAFETY: vault.h's contract.
    unsafe { free(server) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_reason(
    server: *const VaultServer,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let r = held(&object(server)?.reason);
            r.as_ref()
                .map(|t| VaultText(t.0.clone()))
                .ok_or(VaultStatus::NotFound)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_sync(
    server: *const VaultServer,
    was_restored: bool,
    out: *mut VaultSynced,
) -> VaultStatus {
    let mut done = VaultSynced::default();
    // SAFETY: vault.h's contract.
    let s = call(|| unsafe { object(server) }?.sync(was_restored, &mut done));
    // SAFETY: vault.h's contract.
    unsafe { put(out, done) };
    s
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_join(
    server: *const VaultServer,
    invitation: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, text) = unsafe { (object(server)?, invitation.text()?) };
        let i = Invitation::read(text).map_err(|_| VaultStatus::BadArgument)?;
        let mut w = server.patient(Https::new(&i.address, &i.pin)?);
        let r = server.with(|s| s.join(&mut w, &i.address, &i.pin, &i.code))?;
        server.told(r)?;
        server.joined();
        Ok(())
    })
}

/// A certificate's fingerprint as people see it, or nothing.
fn hex(pin: &[u8]) -> String {
    pin.iter().map(|b| format!("{b:02X}")).collect()
}

pub(crate) fn unhex(text: &str) -> Outcome<Vec<u8>> {
    if !text.is_ascii() || ![0, 64].contains(&text.len()) {
        return Err(VaultStatus::BadArgument);
    }
    (0..text.len() / 2)
        .map(|i| {
            text.get(2 * i..2 * i + 2)
                .and_then(|t| u8::from_str_radix(t, 16).ok())
                .ok_or(VaultStatus::BadArgument)
        })
        .collect()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_meet(
    address: *const c_char,
    fingerprint: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(fingerprint, || {
            let at = vault_sync::address(string(address)?).map_err(|_| VaultStatus::BadArgument)?;
            let (_, pin) = Https::meet(&at)?;
            Ok(VaultText(Blob::from(hex(&pin).as_bytes())))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_moved(
    server: *const VaultServer,
    fingerprint: *const c_char,
    public_agreed: bool,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, pin) = unsafe { (object(server)?, unhex(string(fingerprint)?)?) };
        let old = server.with(|s| s.link())??.ok_or(VaultStatus::NoServer)?;
        let mut w = server.patient(Https::new(&old.address, &pin)?);
        let mut s = server.session.open()?;
        let r = s.server_moved(server.place, &mut w, &old.address, &pin, public_agreed);
        drop(s);
        server.told(r)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_reconnect(
    server: *const VaultServer,
    address: *const c_char,
    fingerprint: *const c_char,
    recovery_code: VaultBytes,
    was_restored: bool,
    out: *mut VaultSynced,
) -> VaultStatus {
    let mut done = VaultSynced::default();
    let s = call(|| {
        // SAFETY: vault.h's contract.
        let (server, at, pin, code) = unsafe {
            (
                object(server)?,
                string(address)?,
                unhex(string(fingerprint)?)?,
                read_recovery_code(recovery_code.text()?)?,
            )
        };
        let at = vault_sync::address(at).map_err(|_| VaultStatus::BadArgument)?;
        let mut w = server.patient(Https::new(&at, &pin)?);
        let r = server.with(|s| s.reconnect(&mut w, &at, &pin, code.as_slice(), was_restored))?;
        if let Err(Error::Restored(n)) = r {
            done.missing = n;
        }
        done = server.told(r)?.into();
        server.joined();
        Ok(())
    });
    // SAFETY: vault.h's contract.
    unsafe { put(out, done) };
    s
}

// ---- Notices ---------------------------------------------------------------

/// A connection that says when something changed.
#[derive(Debug)]
pub struct VaultListener(Notices);

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_listen(
    server: *const VaultServer,
    out: *mut *mut VaultListener,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let server = object(server)?;
            let line = server.line()?;
            let token = server.with(|s| s.token())?.ok_or(VaultStatus::Refused)?;
            Ok(VaultListener(server.told(line.notices(&token))?))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_listener_wait(
    listener: *mut VaultListener,
    changed: *mut bool,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        put(changed, false);
        put(changed, object_mut(listener)?.0.wait()?);
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_listener_free(listener: *mut VaultListener) {
    // SAFETY: vault.h's contract.
    unsafe { free(listener) }
}

// ---- Computers -------------------------------------------------------------

/// The computers and recovery codes that can open a vault.
#[derive(Debug)]
pub struct VaultDevices(Vec<Row>);

#[derive(Debug)]
struct Row {
    id: DeviceId,
    name: String,
    is_this: bool,
    is_code: bool,
    let_in: Vec<DeviceId>,
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultDevice {
    id: VaultId,
    is_this: bool,
    is_recovery_code: bool,
    name: VaultBytes,
}

/// The name, and if another has the same one, also the start of its ID as the
/// command shows it. Someone who lost one has to see which to shut out.
fn apart(id: DeviceId, name: &str, all: &[(&Device, String)]) -> String {
    if all.iter().any(|(d, n)| d.id != id && n == name) {
        let tag: String = id.0.iter().take(4).map(|b| format!("{b:02x}")).collect();
        format!("{name} +{tag}")
    } else {
        name.to_owned()
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_devices(
    session: *const VaultSession,
    place: *const VaultId,
    out: *mut *mut VaultDevices,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let all = object(session)?.0.open()?;
            let s = all.at(which(place))?;
            let own = s.device_id();
            let all = s.devices()?;
            let rows = all.iter().map(|(d, name)| Row {
                id: d.id,
                name: apart(d.id, name, &all),
                is_this: Some(d.id) == own,
                is_code: d.kind == DeviceType::Recovery,
                let_in: s.let_in_by(d.id),
            });
            Ok(VaultDevices(rows.collect()))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_devices_count(devices: *const VaultDevices) -> usize {
    // SAFETY: vault.h's contract.
    ask(0, || unsafe { object(devices) }.ok().map(|d| d.0.len()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_devices_row(
    devices: *const VaultDevices,
    index: usize,
    out: *mut VaultDevice,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let row = object(devices)?.0.get(index).ok_or(VaultStatus::NotFound)?;
        put(
            out,
            VaultDevice {
                id: VaultId { bytes: row.id.0 },
                is_this: row.is_this,
                is_recovery_code: row.is_code,
                name: VaultBytes::of(row.name.as_bytes()),
            },
        );
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_devices_let_in(
    devices: *const VaultDevices,
    by: usize,
    index: usize,
) -> bool {
    // SAFETY: vault.h's contract.
    ask(false, || unsafe {
        let all = &object(devices).ok()?.0;
        Some(all.get(by)?.let_in.contains(&all.get(index)?.id))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_devices_free(devices: *mut VaultDevices) {
    // SAFETY: vault.h's contract.
    unsafe { free(devices) }
}

/// Run something that changes the list of computers, with the server if
/// there is one.
fn with_line<T>(
    server: &VaultServer,
    f: impl FnOnce(&mut Session, Option<&mut dyn Wire>) -> vault_store::Result<T>,
) -> Outcome<T> {
    let mut line = match server.line() {
        Ok(l) => Some(server.patient(l)),
        Err(VaultStatus::NoServer) => None,
        Err(e) => return Err(e),
    };
    let r = server.with(|s| f(s, line.as_mut().map(|l| l as &mut dyn Wire)))?;
    server.told(r)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_remove_device(
    server: *const VaultServer,
    id: *const VaultId,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, id) = unsafe { (object(server)?, DeviceId(object(id)?.bytes)) };
        with_line(server, |s, w| s.remove_devices(&[id], w))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_add_recovery_code(
    server: *const VaultServer,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let code = with_line(object(server)?, |s, w| s.add_recovery_code(w))?;
            text_of(secret_text(&code)?)
        })
    })
}

/// A new computer that shows a code, found with it.
#[derive(Debug)]
pub struct VaultAsking(Asking);

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_asking(
    server: *const VaultServer,
    code: VaultBytes,
    out: *mut *mut VaultAsking,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let (server, code) = (object(server)?, code.text()?);
            let mut line = server.patient(server.line()?);
            let r = server.with(|s| s.asking(&mut line, code))?;
            Ok(VaultAsking(server.told(r)?))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_asking_name(asking: *const VaultAsking) -> VaultBytes {
    ask(VaultBytes::NONE, || {
        // SAFETY: vault.h's contract.
        unsafe { object(asking) }
            .ok()
            .map(|a| VaultBytes::of(a.0.name.as_bytes()))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_accept(
    server: *const VaultServer,
    asking: *const VaultAsking,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, asking) = unsafe { (object(server)?, object(asking)?) };
        let mut line = server.patient(server.line()?);
        let r = server.with(|s| s.accept(&mut line, &asking.0))?;
        server.told(r).map(drop)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_asking_free(asking: *mut VaultAsking) {
    // SAFETY: vault.h's contract.
    unsafe { free(asking) }
}

// ---- Send to computer --------------------------------------------------------

/// The same, for what a server alone can do.
fn with_server<T>(
    server: &VaultServer,
    f: impl FnOnce(&mut Session, &mut dyn Wire) -> vault_store::Result<T>,
) -> Outcome<T> {
    with_line(server, |s, w| w.map_or(Err(Error::NoServer), |w| f(s, w)))
}

/// A page that waits for a password, found with the code it shows.
#[derive(Debug)]
pub struct VaultSend {
    to: Waiting,
    words: String,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_send_page(
    server: *const VaultServer,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let page = with_server(object(server)?, |s, w| s.send_page(w))?;
            Ok(VaultText(Blob::from(page.as_bytes())))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_send_look(
    server: *const VaultServer,
    code: VaultBytes,
    out: *mut *mut VaultSend,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let server = object(server)?;
            let code = Code::read(code.text()?).map_err(|_| VaultStatus::BadArgument)?;
            let to = with_server(server, |s, w| s.look_at_send(w, &code))?;
            let words = to.words();
            Ok(VaultSend { to, words })
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_send_words(send: *const VaultSend) -> VaultBytes {
    ask(VaultBytes::NONE, || {
        // SAFETY: vault.h's contract.
        unsafe { object(send) }
            .ok()
            .map(|s| VaultBytes::of(s.words.as_bytes()))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_send_address(send: *const VaultSend) -> VaultBytes {
    ask(VaultBytes::NONE, || {
        // SAFETY: vault.h's contract.
        unsafe { object(send) }
            .ok()
            .map(|s| VaultBytes::of(s.to.address().as_bytes()))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_send(
    server: *const VaultServer,
    send: *const VaultSend,
    entry: *const VaultId,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, send, id) = unsafe {
            (
                object(server)?,
                object(send)?,
                EntryId(object(entry)?.bytes),
            )
        };
        with_server(server, |s, w| s.send_to(w, &send.to, id))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_send_free(send: *mut VaultSend) {
    // SAFETY: vault.h's contract.
    unsafe { free(send) }
}

/// How long a new computer fetches before it shows what it has.
const FIRST_SYNC: Duration = Duration::from_secs(30);

/// This computer, waiting for one that has the vault.
#[derive(Debug)]
pub struct VaultPairing {
    pairing: Pairing,
    line: Mutex<Https>,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_pairing_start(
    address: *const c_char,
    device_name: *const c_char,
    out: *mut *mut VaultPairing,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let at = vault_sync::address(string(address)?).map_err(|_| VaultStatus::BadArgument)?;
            let device = name(string(device_name)?);
            let (mut line, pin) = Https::meet(&at)?;
            Ok(VaultPairing {
                pairing: Pairing::start(&mut line, &at, &pin, device)?,
                line: Mutex::new(line),
            })
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_pairing_code(pairing: *const VaultPairing) -> VaultBytes {
    ask(VaultBytes::NONE, || {
        // SAFETY: vault.h's contract.
        unsafe { object(pairing) }
            .ok()
            .map(|p| VaultBytes::of(p.pairing.code().as_bytes()))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_pairing_finish(
    pairing: *const VaultPairing,
    path: *const c_char,
    passphrase: VaultBytes,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    let mut waiting = false;
    // SAFETY: vault.h's contract.
    let s = call(|| unsafe {
        give(out, || {
            let (p, path, pass) = (object(pairing)?, string(path)?, passphrase.get()?);
            if pass.is_empty() {
                return Err(VaultStatus::BadArgument);
            }
            let Some(s) = p.finish(Path::new(path), pass, calibrated)? else {
                waiting = true;
                return Err(VaultStatus::NotFound);
            };
            VaultSession::new(Path::new(path), s)
        })
    });
    if waiting { VaultStatus::Ok } else { s }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_pairing_free(pairing: *mut VaultPairing) {
    // SAFETY: vault.h's contract.
    unsafe { free(pairing) }
}

fn calibrated() -> vault_store::Result<Cost> {
    Cost::calibrate().map_err(Into::into)
}

impl VaultPairing {
    /// Make the file, once the code was typed on another computer.
    pub(crate) fn finish(
        &self,
        path: &Path,
        pass: &[u8],
        cost: impl FnOnce() -> vault_store::Result<Cost>,
    ) -> Outcome<Option<Session>> {
        let mut line = held(&self.line);
        // Asking first keeps a wait from costing a second of work each time.
        let made = self.pairing.finish_with(&mut *line, path, pass, cost)?;
        Ok(made.map(|mut s| {
            first_sync(&mut s, line.clone());
            s
        }))
    }
}

/// Fetch for a while at most. What isn't there yet comes later.
fn first_sync(s: &mut Session, line: Https) {
    let end = Instant::now().checked_add(FIRST_SYNC);
    let _ = s.sync(&mut Patient {
        line,
        enough: || end.is_none_or(|e| Instant::now() > e),
    });
}

/// What a recovery needs from the caller, but for where the file goes.
pub(crate) struct Recovery<'a> {
    at: String,
    pin: Vec<u8>,
    code: vault_crypto::LockedBuf,
    work: Option<&'a VaultSignIn>,
    device: &'a str,
}

impl<'a> Recovery<'a> {
    /// # Safety
    /// The pointers follow `vault.h`.
    pub(crate) unsafe fn read(
        address: *const c_char,
        fingerprint: *const c_char,
        recovery_code: VaultBytes,
        work: *const VaultSignIn,
        device_name: *const c_char,
    ) -> Outcome<Self> {
        // SAFETY: the caller's contract.
        unsafe {
            Ok(Self {
                at: vault_sync::address(string(address)?).map_err(|_| VaultStatus::BadArgument)?,
                pin: unhex(string(fingerprint)?)?,
                code: read_recovery_code(recovery_code.text()?)?,
                work: work.as_ref(),
                device: name(string(device_name)?),
            })
        }
    }

    pub(crate) fn run(
        &self,
        path: &Path,
        pass: &[u8],
        cost: impl FnOnce() -> vault_store::Result<Cost>,
    ) -> Outcome<Session> {
        let work = self.work.map(VaultSignIn::alone).transpose()?;
        let mut line = Https::new(&self.at, &self.pin)?;
        let mut s = Session::from_server(
            path,
            &mut line,
            &self.at,
            &self.pin,
            self.code.as_slice(),
            work.as_ref().map(|w| (w.code.as_str(), w.secret.as_str())),
            self.device,
            pass,
            cost,
        )
        .map_err(|e| match e {
            Error::Refused(c) if c == "auth" => VaultStatus::WrongKey,
            Error::Refused(c) if c == "sign-in" => VaultStatus::SignIn,
            e => e.into(),
        })?;
        first_sync(&mut s, line);
        Ok(s)
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_recover_from_server(
    address: *const c_char,
    fingerprint: *const c_char,
    recovery_code: VaultBytes,
    work: *const VaultSignIn,
    device_name: *const c_char,
    path: *const c_char,
    passphrase: VaultBytes,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let r = Recovery::read(address, fingerprint, recovery_code, work, device_name)?;
            let (path, pass) = (Path::new(string(path)?), passphrase.get()?);
            if pass.is_empty() {
                return Err(VaultStatus::BadArgument);
            }
            VaultSession::new(path, r.run(path, pass, calibrated)?)
        })
    })
}

// ---- What to show ----------------------------------------------------------

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_address(
    session: *const VaultSession,
    place: *const VaultId,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let link = object(session)?.0.open()?.at(which(place))?.link()?;
            let link = link.ok_or(VaultStatus::NotFound)?;
            Ok(VaultText(Blob::from(link.address.as_bytes())))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unsent(
    session: *const VaultSession,
    place: *const VaultId,
    out: *mut usize,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        put(out, 0);
        put(out, object(session)?.0.open()?.at(which(place))?.unsent()?);
        Ok(())
    })
}

// ---- Advice ----------------------------------------------------------------

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_strength(password: VaultBytes) -> u32 {
    ask(0, || {
        // SAFETY: vault.h's contract.
        let p = unsafe { password.text() }.ok()?;
        Some(vault_advice::strength(p, &[]).into())
    })
}

/// Entries whose passwords could be better.
#[derive(Debug)]
pub struct VaultHealth(Vec<(vault_advice::Risk, bool)>);

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultRisk {
    id: VaultId,
    reused: bool,
    weak: bool,
    old: bool,
    seen: bool,
    same: u32,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_health(
    server: *const VaultServer,
    now: u64,
    out: *mut *mut VaultHealth,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let session = &object(server)?.session;
            let ids: Vec<EntryId> = session.open()?.list().iter().map(|l| l.id).collect();
            let mut health = vault_advice::Health::new(now);
            for id in ids {
                // One at a time, so that the app can use the session between.
                let entry = session.open()?.entry(id);
                match entry {
                    Ok(e) => health.look(id, &e),
                    // Gone meanwhile, or noise that someone sent. `check` names it.
                    Err(Error::NotFound | Error::Damaged(_) | Error::Crypto(_)) => {}
                    Err(e) => return Err(e.into()),
                }
            }
            let seen = seen(&*session.open()?)?;
            let mut all: Vec<_> = health
                .done()
                .into_iter()
                .map(|r| (r, seen.contains(&r.id)))
                .collect();
            for id in seen {
                if !all.iter().any(|(r, _)| r.id == id) {
                    all.push((only_seen(id), true));
                }
            }
            Ok(VaultHealth(all))
        })
    })
}

/// What people who were removed could know, on every server.
fn seen(all: &Together) -> vault_store::Result<Vec<EntryId>> {
    let mut ids = Vec::new();
    for (place, s) in all.all() {
        let here = |id: &EntryId| all.place_of(*id).is_ok_and(|p| p == place);
        ids.extend(s.seen()?.into_iter().filter(here));
    }
    Ok(ids)
}

const fn only_seen(id: EntryId) -> vault_advice::Risk {
    vault_advice::Risk {
        id,
        reused: false,
        same: 0,
        weak: false,
        old: false,
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_seen(
    server: *const VaultServer,
    out: *mut *mut VaultHealth,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let seen = seen(&*object(server)?.session.open()?)?;
            let all = seen.into_iter().map(|id| (only_seen(id), true));
            Ok(VaultHealth(all.collect()))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_health_count(health: *const VaultHealth) -> usize {
    // SAFETY: vault.h's contract.
    ask(0, || unsafe { object(health) }.ok().map(|h| h.0.len()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_health_row(
    health: *const VaultHealth,
    index: usize,
    out: *mut VaultRisk,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let (r, seen) = object(health)?.0.get(index).ok_or(VaultStatus::NotFound)?;
        put(
            out,
            VaultRisk {
                id: VaultId { bytes: r.id.0 },
                reused: r.reused,
                weak: r.weak,
                old: r.old,
                seen: *seen,
                same: r.same,
            },
        );
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_health_free(health: *mut VaultHealth) {
    // SAFETY: vault.h's contract.
    unsafe { free(health) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_change_passphrase(
    server: *const VaultServer,
    current: VaultBytes,
    new: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, current, new) = unsafe { (object(server)?, current.get()?, new.get()?) };
        if new.is_empty() {
            return Err(VaultStatus::BadArgument);
        }
        let cost = Cost::calibrate()?;
        let mut s = server.session.open()?;
        if !s.main().is_passphrase(current)? {
            return Err(VaultStatus::WrongKey);
        }
        Ok(s.set_passphrase(new, cost)?)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_set_pin(
    server: *const VaultServer,
    passphrase: VaultBytes,
    pin: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, pass, pin) = unsafe { (object(server)?, passphrase.get()?, pin.get()?) };
        let mut chip = vault_pin::Tpm::find().ok_or(VaultStatus::NoChip)?;
        let mut s = server.session.open()?;
        if !s.main().is_passphrase(pass)? {
            return Err(VaultStatus::WrongKey);
        }
        Ok(s.main_mut().set_pin(pin, &mut chip)?)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_hold(
    server: *const VaultServer,
    passphrase: VaultBytes,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let mut s = object(server)?.session.open()?;
            if !s.main().is_passphrase(passphrase.get()?)? {
                return Err(VaultStatus::WrongKey);
            }
            Ok(VaultText(locked_blob(s.hold()?)))
        })
    })
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::expect_used)]
mod tests {
    use super::*;

    /// A server that takes a request and never answers.
    #[derive(Clone)]
    struct Silent(mpsc::Sender<()>);

    impl Wire for Silent {
        fn send(
            &mut self,
            _: &str,
            _: &str,
            _: Option<&[u8; 32]>,
            _: Option<&Value>,
        ) -> vault_store::Result<Reply> {
            self.0.send(()).unwrap();
            std::thread::sleep(Duration::from_secs(60));
            Err(Error::Offline("at last".into()))
        }
    }

    /// Something that has the session while it waits for that server. It says
    /// when it gave up, if it did.
    fn stuck(path: &Path) -> (VaultSession, std::thread::JoinHandle<Option<Instant>>) {
        let s = Session::create(path, b"invented", "Test", Cost::MINIMUM).unwrap();
        let s = VaultSession::new(path, s).map_err(|_| ()).unwrap();
        let server = VaultServer {
            session: s.0.clone(),
            place: Place::MAIN,
            line: Mutex::new(None),
            reason: Mutex::new(None),
        };
        let (tell, asked) = mpsc::channel();
        let t = std::thread::spawn(move || {
            let mut line = server.patient(Silent(tell));
            let _s = server.session.open().unwrap();
            let r = line.send("GET", "/v1/vaults", None, None);
            matches!(r, Err(Error::Offline(_))).then(Instant::now)
        });
        asked.recv_timeout(Duration::from_secs(5)).unwrap();
        (s, t)
    }

    #[test]
    fn computers_of_one_name_are_told_apart() {
        let device = |n: u8| Device {
            id: DeviceId([n; 16]),
            signing: Vec::new(),
            opening: Vec::new(),
            kind: DeviceType::App,
            name: Vec::new(),
            vouched: None,
        };
        let (a, b, c) = (device(1), device(2), device(3));
        let all = [
            (&a, "laptop".into()),
            (&b, "laptop".into()),
            (&c, "desk".into()),
        ];
        assert_eq!(apart(a.id, "laptop", &all), "laptop +01010101");
        assert_eq!(apart(b.id, "laptop", &all), "laptop +02020202");
        assert_eq!(apart(c.id, "desk", &all), "desk");
    }

    #[test]
    fn locking_waits_for_nobody() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("v");
        let (s, busy) = stuck(&path);
        let shared = s.0.clone();
        let start = Instant::now();
        let draft = VaultBytes::of(b"half an entry");
        // SAFETY: this is the only pointer to it, and both texts outlive the call.
        unsafe {
            vault_session_free_keeping(Box::into_raw(Box::new(s)), c"draft".as_ptr(), draft);
        }
        assert!(start.elapsed() < Duration::from_millis(40));
        // Not when the draft was written: a disk can take a second for that.
        let gave_up = busy.join().unwrap().unwrap();
        assert!(gave_up - start < Duration::from_millis(500));
        // Nothing is left of it, and the draft is in the file.
        assert!(held(&shared.session).is_none());
        let s = Locked::open(&path).unwrap().unlock(b"invented");
        let kept = s.map_err(|(_, e)| e).unwrap().setting("draft").unwrap();
        assert_eq!(kept.unwrap().as_slice(), b"half an entry");
    }

    #[test]
    fn a_silent_server_doesnt_keep_the_vault_from_its_owner() {
        let dir = tempfile::tempdir().unwrap();
        let (s, busy) = stuck(&dir.path().join("v"));
        let start = Instant::now();
        assert!(s.0.open().unwrap().list().is_empty());
        assert!(start.elapsed() < Duration::from_secs(4));
        assert!(busy.join().unwrap().is_some());
    }
}
