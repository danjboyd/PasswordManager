//! The part that talks to a server, from any thread.

use super::*;
use std::sync::{Arc, Mutex, PoisonError};
use vault_model::DeviceId;
use vault_store::Error;
use vault_store::pairing::{Asking, Pairing};
use vault_store::session::relay::{Relay, Step};
use vault_store::session::sync::{Synced, Wire};
use vault_sync::{Https, Invitation, Notices};
use vault_verify::DeviceType;

/// A second way to a session, for another thread. It doesn't keep the session
/// open: once that's freed, everything here answers `VAULT_LOCKED`.
#[derive(Debug)]
pub struct VaultServer {
    session: Arc<Shared>,
    line: Mutex<Option<Https>>,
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

fn held<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

impl VaultServer {
    /// The connection to this vault's server.
    fn line(&self) -> Outcome<Https> {
        if let Some(l) = &*held(&self.line) {
            return Ok(l.clone());
        }
        let link = self.session.open()?.link()?.ok_or(VaultStatus::NoServer)?;
        let line = Https::new(&link.address, &link.pin)?;
        *held(&self.line) = Some(line.clone());
        Ok(line)
    }

    /// Remember why, since a status can't say.
    fn told<T>(&self, r: vault_store::Result<T>) -> Outcome<T> {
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
            let step = self.session.open()?.sync_step(&mut relay, confirmed);
            match step {
                Ok(Step::Send(r)) => {
                    match line.send(&r.method, &r.path, r.token.as_ref(), r.body.as_ref()) {
                        Ok(reply) => relay.answer(r, reply),
                        Err(e) => break Err(e),
                    }
                }
                Ok(Step::Done(d)) => break Ok(d),
                Ok(Step::Large) if confirmed => {
                    break self.session.open()?.sync_restored(&mut line);
                }
                Ok(Step::Large) => break self.session.open()?.sync(&mut line),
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
    out: *mut *mut VaultServer,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            Ok(VaultServer {
                session: object(session)?.0.clone(),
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
        let mut w = Https::new(&i.address, &i.pin)?;
        let mut s = server.session.open()?;
        server.told(s.join(&mut w, &i.address, &i.pin, &i.code))
    })
}

/// A certificate's fingerprint as people see it, or nothing.
fn hex(pin: &[u8]) -> String {
    pin.iter().map(|b| format!("{b:02X}")).collect()
}

fn unhex(text: &str) -> Outcome<Vec<u8>> {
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
        let mut w = Https::new(&at, &pin)?;
        let mut s = server.session.open()?;
        let r = s.reconnect(&mut w, &at, &pin, code.as_slice(), was_restored);
        if let Err(Error::Restored(n)) = r {
            done.missing = n;
        }
        done = server.told(r)?.into();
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
            let token = server.session.open()?.token().ok_or(VaultStatus::Refused)?;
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
pub struct VaultDevices(Vec<(DeviceId, String, bool, bool)>);

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultDevice {
    id: VaultId,
    is_this: bool,
    is_recovery_code: bool,
    name: VaultBytes,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_devices(
    session: *const VaultSession,
    out: *mut *mut VaultDevices,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let s = object(session)?.0.open()?;
            let own = s.device_id();
            let all = s.devices()?.into_iter().map(|(d, name)| {
                let code = d.kind == DeviceType::Recovery;
                (d.id, name, Some(d.id) == own, code)
            });
            Ok(VaultDevices(all.collect()))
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
        let (id, name, is_this, is_recovery_code) = row;
        put(
            out,
            VaultDevice {
                id: VaultId { bytes: id.0 },
                is_this: *is_this,
                is_recovery_code: *is_recovery_code,
                name: VaultBytes::of(name.as_bytes()),
            },
        );
        Ok(())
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
        Ok(l) => Some(l),
        Err(VaultStatus::NoServer) => None,
        Err(e) => return Err(e),
    };
    let mut s = server.session.open()?;
    let r = f(&mut s, line.as_mut().map(|l| l as &mut dyn Wire));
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
            let mut line = server.line()?;
            let r = server.session.open()?.asking(&mut line, code);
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
        let mut line = server.line()?;
        let r = server.session.open()?.accept(&mut line, &asking.0);
        server.told(r).map(drop)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_asking_free(asking: *mut VaultAsking) {
    // SAFETY: vault.h's contract.
    unsafe { free(asking) }
}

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
            let mut line = held(&p.line);
            // Asking first keeps a wait from costing a second of work each time.
            let made = p
                .pairing
                .finish_with(&mut *line, Path::new(path), pass, || {
                    Cost::calibrate().map_err(Into::into)
                })?;
            let Some(mut s) = made else {
                waiting = true;
                return Err(VaultStatus::NotFound);
            };
            // The vault is here now. What it couldn't fetch comes later.
            let _ = s.sync(&mut *line);
            Ok(VaultSession::new(s))
        })
    });
    if waiting { VaultStatus::Ok } else { s }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_pairing_free(pairing: *mut VaultPairing) {
    // SAFETY: vault.h's contract.
    unsafe { free(pairing) }
}

// ---- What to show ----------------------------------------------------------

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_address(
    session: *const VaultSession,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let link = object(session)?.0.open()?.link()?;
            let link = link.ok_or(VaultStatus::NotFound)?;
            Ok(VaultText(Blob::from(link.address.as_bytes())))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unsent(
    session: *const VaultSession,
    out: *mut usize,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        put(out, 0);
        put(out, object(session)?.0.open()?.unsent()?);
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
pub struct VaultHealth(Vec<vault_advice::Risk>);

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultRisk {
    id: VaultId,
    reused: bool,
    weak: bool,
    old: bool,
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
                    Err(Error::NotFound) => {}
                    Err(e) => return Err(e.into()),
                }
            }
            Ok(VaultHealth(health.done()))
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
        let r = object(health)?.0.get(index).ok_or(VaultStatus::NotFound)?;
        put(
            out,
            VaultRisk {
                id: VaultId { bytes: r.id.0 },
                reused: r.reused,
                weak: r.weak,
                old: r.old,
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
        if !s.is_passphrase(current)? {
            return Err(VaultStatus::WrongKey);
        }
        Ok(s.set_passphrase(new, cost)?)
    })
}
