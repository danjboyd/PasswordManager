//! The servers a vault uses, each with a file of its own.

use super::people::VaultSignIn;
use super::server::{Recovery, VaultPairing, VaultServer};
use super::*;

/// Every server, here and on this person's other computers.
#[derive(Debug)]
pub struct VaultPlaces(Vec<Row>);

#[derive(Debug)]
struct Row {
    id: [u8; 16],
    elsewhere: bool,
    name: String,
    address: String,
    problem: String,
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultPlace {
    id: VaultId,
    is_main: bool,
    is_elsewhere: bool,
    name: VaultBytes,
    address: VaultBytes,
    problem: VaultBytes,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_places(
    session: *const VaultSession,
    out: *mut *mut VaultPlaces,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let s = object(session)?.0.open()?;
            let here = s.servers().into_iter().map(|s| Row {
                id: s.place.0,
                elsewhere: false,
                name: s.name,
                address: s.address.unwrap_or_default(),
                problem: s.problem.unwrap_or_default(),
            });
            let away = s.elsewhere().into_iter().map(|s| Row {
                id: s.id.0,
                elsewhere: true,
                name: s.name,
                address: s.address,
                problem: String::new(),
            });
            Ok(VaultPlaces(here.chain(away).collect()))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_places_count(places: *const VaultPlaces) -> usize {
    // SAFETY: vault.h's contract.
    ask(0, || unsafe { object(places) }.ok().map(|p| p.0.len()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_places_row(
    places: *const VaultPlaces,
    index: usize,
    out: *mut VaultPlace,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let r = object(places)?.0.get(index).ok_or(VaultStatus::NotFound)?;
        put(
            out,
            VaultPlace {
                id: VaultId { bytes: r.id },
                is_main: !r.elsewhere && Place(r.id) == Place::MAIN,
                is_elsewhere: r.elsewhere,
                name: VaultBytes::of(r.name.as_bytes()),
                address: VaultBytes::of(r.address.as_bytes()),
                problem: VaultBytes::of(r.problem.as_bytes()),
            },
        );
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_places_free(places: *mut VaultPlaces) {
    // SAFETY: vault.h's contract.
    unsafe { free(places) }
}

/// # Safety
/// The pointers follow `vault.h`.
unsafe fn make(
    session: *mut VaultSession,
    name: VaultBytes,
    out: *mut VaultId,
    f: impl FnOnce(&mut Together, &str) -> Outcome<Place>,
) -> VaultStatus {
    call(|| {
        // SAFETY: the caller's contract.
        let (s, name) = unsafe { (object(session)?, name.text()?) };
        let place = f(&mut *s.0.open()?, name).map_err(|e| match e {
            // The only thing that's refused is a name that isn't one.
            VaultStatus::Refused => VaultStatus::BadArgument,
            e => e,
        })?;
        // SAFETY: as before.
        unsafe { put(out, VaultId { bytes: place.0 }) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_place_start(
    session: *mut VaultSession,
    name: VaultBytes,
    device_name: *const c_char,
    out: *mut VaultId,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    unsafe {
        make(session, name, out, |s, n| {
            Ok(s.start(n, super::name(string(device_name)?))?)
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_place_reserve(
    session: *mut VaultSession,
    name: VaultBytes,
    out: *mut VaultId,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    unsafe { make(session, name, out, |s, n| Ok(s.reserve(n)?.place)) }
}

/// Make a file for a reserved place, without holding the session meanwhile.
fn fill(
    session: &Shared,
    at: Place,
    make: impl FnOnce(&Path, &[u8]) -> Outcome<Option<Session>>,
) -> Outcome<bool> {
    let slot = session.open()?.slot(at)?;
    let Some(s) = make(&slot.path, slot.key.expose())? else {
        return Ok(false);
    };
    let done = session.open()?.fill(at, s);
    if matches!(done, Err(vault_store::Error::NotFound)) {
        // Locked meanwhile, so its key is gone, and nobody can open it.
        let _ = std::fs::remove_file(&slot.path);
    }
    done?;
    Ok(true)
}

fn cheap() -> vault_store::Result<Cost> {
    // The passphrase is 32 random bytes.
    Ok(Cost::MINIMUM)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_pairing_fill(
    pairing: *const VaultPairing,
    server: *const VaultServer,
    done: *mut bool,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (p, s) = unsafe {
            put(done, false);
            (object(pairing)?, object(server)?)
        };
        let made = fill(&s.session, s.place, |path, key| p.finish(path, key, cheap))?;
        // SAFETY: as before.
        unsafe { put(done, made) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_recover_fill(
    address: *const c_char,
    fingerprint: *const c_char,
    recovery_code: VaultBytes,
    work: *const VaultSignIn,
    device_name: *const c_char,
    server: *const VaultServer,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (r, s) = unsafe {
            let r = Recovery::read(address, fingerprint, recovery_code, work, device_name)?;
            (r, object(server)?)
        };
        fill(&s.session, s.place, |path, key| {
            r.run(path, key, cheap).map(Some)
        })
        .map(drop)
    })
}

/// As in `vault.h`.
const NO_LOSS: i32 = 0;
const UNSENT: i32 = 1;
const ALONE: i32 = 2;
const CLOSED: i32 = 3;

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_place_loss(
    session: *const VaultSession,
    place: *const VaultId,
    out: *mut i32,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let loss = object(session)?.0.open()?.loss(which(place))?;
        put(
            out,
            match loss {
                None => NO_LOSS,
                Some("unsent") => UNSENT,
                Some("alone") => ALONE,
                Some(_) => CLOSED,
            },
        );
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_place_forget(
    session: *mut VaultSession,
    place: *const VaultId,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, id) = unsafe { (object(session)?, object(place)?) };
        let mut s = s.0.open()?;
        match s.forget(Place(id.bytes)) {
            // One that's only on other computers has an entry's ID.
            Err(vault_store::Error::NotFound) => Ok(s.drop_elsewhere(EntryId(id.bytes))?),
            r => Ok(r?),
        }
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_place_rename(
    session: *mut VaultSession,
    place: *const VaultId,
    name: VaultBytes,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    unsafe {
        let at = which(place);
        make(session, name, core::ptr::null_mut(), |s, n| {
            s.rename(at, n)?;
            Ok(at)
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_brings_places(session: *const VaultSession) -> bool {
    ask(false, || {
        // SAFETY: vault.h's contract.
        let s = unsafe { object(session) }.ok()?;
        Some(s.0.open().ok()?.brings_servers())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_bring_places(
    session: *mut VaultSession,
    bring: bool,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let s = unsafe { object(session) }?;
        Ok(s.0.open()?.bring_servers(bring)?)
    })
}
