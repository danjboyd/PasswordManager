//! The C interface. `include/vault.h` is the contract: who frees what, and
//! what may be NULL. Here every pointer is checked for NULL, every call is
//! wrapped so a panic can't cross into C, and nothing else happens.

mod company;
mod people;
mod place;
mod server;

use core::ffi::{CStr, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, TryLockError};
use std::time::{Duration, Instant};
use vault_advice::site::suits;
use vault_convert::{codes, csv, keepass, save};
use vault_crypto::passphrase::Cost;
use vault_model::entry::Editor;
use vault_model::{Blob, Entry, EntryId, Kind, Summary, Value, field};
use vault_store::seal::{locked_blob, secret_text};
use vault_store::session::read_recovery_code;
use vault_store::{Locked, Place, Session, Together, Undo, generate, onetime};
use zeroize::Zeroizing;

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[allow(missing_docs)]
pub enum VaultStatus {
    Ok = 0,
    WrongKey = 1,
    NotFound = 2,
    Exists = 3,
    ReadOnly = 4,
    InUse = 5,
    NotAVault = 6,
    Damaged = 7,
    TooLarge = 8,
    Storage = 9,
    Crypto = 10,
    BadArgument = 11,
    Unreadable = 12,
    NoClipboard = 13,
    Bug = 14,
    Offline = 15,
    BadServer = 16,
    Refused = 17,
    Restored = 18,
    Removed = 19,
    NoServer = 20,
    Diverged = 21,
    Locked = 22,
    NewDevices = 23,
    Unvouched = 24,
    SignIn = 25,
    PinOver = 26,
    TooShort = 27,
    NoChip = 28,
    NoHello = 29,
    SaidNo = 30,
}

impl From<vault_pin::hello::Trouble> for VaultStatus {
    fn from(t: vault_pin::hello::Trouble) -> Self {
        match t {
            vault_pin::hello::Trouble::No => Self::SaidNo,
            vault_pin::hello::Trouble::Gone => Self::NoHello,
        }
    }
}

type Outcome<T = ()> = Result<T, VaultStatus>;

impl From<vault_store::Error> for VaultStatus {
    fn from(e: vault_store::Error) -> Self {
        use vault_store::Error as E;
        match e {
            E::WrongKey => Self::WrongKey,
            E::PinOver => Self::PinOver,
            E::TooShort => Self::TooShort,
            E::NoChip => Self::NoChip,
            E::NotFound => Self::NotFound,
            E::Exists => Self::Exists,
            E::ReadOnly => Self::ReadOnly,
            E::InUse => Self::InUse,
            E::NotAVault => Self::NotAVault,
            E::Damaged(_) => Self::Damaged,
            E::TooLarge => Self::TooLarge,
            E::Storage(_) => Self::Storage,
            E::Crypto(_) => Self::Crypto,
            E::Offline(_) => Self::Offline,
            E::BadServer(_) => Self::BadServer,
            E::Refused(_) => Self::Refused,
            E::Restored(_) => Self::Restored,
            E::Removed => Self::Removed,
            E::Diverged => Self::Diverged,
            E::NoServer => Self::NoServer,
            E::NewDevices => Self::NewDevices,
            E::Unvouched => Self::Unvouched,
        }
    }
}

impl From<vault_crypto::Error> for VaultStatus {
    fn from(e: vault_crypto::Error) -> Self {
        vault_store::Error::from(e).into()
    }
}

impl From<vault_convert::Error> for VaultStatus {
    fn from(e: vault_convert::Error) -> Self {
        match e {
            vault_convert::Error::WrongKey => Self::WrongKey,
            vault_convert::Error::Unreadable(_) => Self::Unreadable,
            vault_convert::Error::Vault(e) => e.into(),
        }
    }
}

impl From<std::io::Error> for VaultStatus {
    fn from(e: std::io::Error) -> Self {
        match e.kind() {
            std::io::ErrorKind::NotFound => Self::NotFound,
            std::io::ErrorKind::AlreadyExists => Self::Exists,
            _ => Self::Storage,
        }
    }
}

fn held<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Run a call, turning a panic into a status.
fn call(f: impl FnOnce() -> Outcome) -> VaultStatus {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(())) => VaultStatus::Ok,
        Ok(Err(s)) => s,
        Err(_) => VaultStatus::Bug,
    }
}

/// Run a call that can't fail, with a value for a panic or a NULL.
fn ask<T>(otherwise: T, f: impl FnOnce() -> Option<T>) -> T {
    catch_unwind(AssertUnwindSafe(f))
        .ok()
        .flatten()
        .unwrap_or(otherwise)
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultBytes {
    data: *const u8,
    length: usize,
}

impl VaultBytes {
    const NONE: Self = Self {
        data: core::ptr::null(),
        length: 0,
    };

    fn of(b: &[u8]) -> Self {
        Self {
            data: b.as_ptr(),
            length: b.len(),
        }
    }

    fn of_value(v: Option<&Value>) -> Self {
        v.and_then(Value::as_text)
            .map_or(Self::NONE, |t| Self::of(t.as_bytes()))
    }

    /// # Safety
    /// `data` is NULL or points to `length` bytes that live for `'a`.
    unsafe fn get<'a>(self) -> Outcome<&'a [u8]> {
        if self.data.is_null() {
            return if self.length == 0 {
                Ok(&[])
            } else {
                Err(VaultStatus::BadArgument)
            };
        }
        if isize::try_from(self.length).is_err() {
            return Err(VaultStatus::BadArgument);
        }
        // SAFETY: not NULL, not too long, and the caller vouches for the rest.
        Ok(unsafe { core::slice::from_raw_parts(self.data, self.length) })
    }

    /// # Safety
    /// As [`VaultBytes::get`].
    unsafe fn text<'a>(self) -> Outcome<&'a str> {
        // SAFETY: the caller's contract is the same.
        let b = unsafe { self.get() }?;
        core::str::from_utf8(b).map_err(|_| VaultStatus::BadArgument)
    }
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultId {
    bytes: [u8; 16],
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultUndo {
    entry: VaultId,
    revision: VaultId,
}

impl From<Undo> for VaultUndo {
    fn from(u: Undo) -> Self {
        Self {
            entry: VaultId { bytes: u.entry.0 },
            revision: VaultId {
                bytes: u.revision.0,
            },
        }
    }
}

impl VaultUndo {
    const fn undo(&self) -> Undo {
        Undo {
            entry: EntryId(self.entry.bytes),
            revision: vault_model::RevisionId(self.revision.bytes),
        }
    }
}

/// # Safety
/// `p` is NULL or points to a live `T` that nothing else is changing.
unsafe fn object<'a, T>(p: *const T) -> Outcome<&'a T> {
    // SAFETY: `as_ref` checks for NULL; the caller vouches for the rest.
    unsafe { p.as_ref() }.ok_or(VaultStatus::BadArgument)
}

/// Which server's file: NULL means the main one.
///
/// # Safety
/// `p` is NULL or points to a live [`VaultId`].
unsafe fn which(p: *const VaultId) -> Place {
    // SAFETY: the caller's contract.
    unsafe { p.as_ref() }.map_or(Place::MAIN, |id| Place(id.bytes))
}

/// # Safety
/// `p` is NULL or points to a live `T` that nothing else is using.
unsafe fn object_mut<'a, T>(p: *mut T) -> Outcome<&'a mut T> {
    // SAFETY: `as_mut` checks for NULL; the caller vouches for the rest.
    unsafe { p.as_mut() }.ok_or(VaultStatus::BadArgument)
}

/// # Safety
/// `p` is NULL or a C string that lives for `'a`.
unsafe fn string<'a>(p: *const c_char) -> Outcome<&'a str> {
    if p.is_null() {
        return Err(VaultStatus::BadArgument);
    }
    // SAFETY: not NULL, and the caller vouches for the closing zero.
    let s = unsafe { CStr::from_ptr(p) };
    s.to_str().map_err(|_| VaultStatus::BadArgument)
}

/// Hand an object to the caller. The slot is cleared first, so it's NULL if
/// `make` fails.
///
/// # Safety
/// `out` is NULL or a place for a pointer.
unsafe fn give<T>(out: *mut *mut T, make: impl FnOnce() -> Outcome<T>) -> Outcome {
    if out.is_null() {
        return Err(VaultStatus::BadArgument);
    }
    // SAFETY: checked above.
    unsafe { out.write(core::ptr::null_mut()) };
    let made = Box::into_raw(Box::new(make()?));
    // SAFETY: as before.
    unsafe { out.write(made) };
    Ok(())
}

/// Put a plain value where the caller asked.
///
/// # Safety
/// `out` is NULL or a place for a `T`.
unsafe fn put<T>(out: *mut T, value: T) {
    if !out.is_null() {
        // SAFETY: checked above.
        unsafe { out.write(value) };
    }
}

/// # Safety
/// `p` is NULL or came from [`give`] and hasn't been freed.
unsafe fn free<T>(p: *mut T) {
    if !p.is_null() {
        // SAFETY: `give` made it with `Box::into_raw`.
        let owned = unsafe { Box::from_raw(p) };
        let _ = catch_unwind(AssertUnwindSafe(|| drop(owned)));
    }
}

// ---- Text ------------------------------------------------------------------

/// Text the core made.
#[derive(Debug)]
pub struct VaultText(Blob);

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_text_bytes(text: *const VaultText) -> VaultBytes {
    ask(VaultBytes::NONE, || {
        // SAFETY: vault.h's contract.
        unsafe { object(text) }
            .ok()
            .map(|t| VaultBytes::of(t.0.as_slice()))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_text_free(text: *mut VaultText) {
    // SAFETY: vault.h's contract.
    unsafe { free(text) }
}

fn text_of(v: Value) -> Outcome<VaultText> {
    match v {
        Value::Text(b) => Ok(VaultText(b)),
        Value::Null => Ok(VaultText(Blob::from(Vec::new()))),
        _ => Err(VaultStatus::Bug),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_generate(out: *mut *mut VaultText) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe { give(out, || text_of(generate::words()?)) })
}

// ---- Sessions --------------------------------------------------------------

/// An unlocked vault, which several threads may use, one at a time.
#[derive(Debug)]
struct Shared {
    session: Mutex<Option<Together>>,
    closing: AtomicBool,
    /// A setting to keep just before it's wiped.
    last: Mutex<Option<(String, Zeroizing<Vec<u8>>)>>,
    /// Who's waiting for it, and since when.
    waiting: Mutex<(usize, Option<Instant>)>,
}

struct Open<'a> {
    shared: &'a Shared,
    session: Option<MutexGuard<'a, Option<Together>>>,
}

impl Drop for Open<'_> {
    fn drop(&mut self) {
        // Give it back first: whoever locks it meanwhile either gets it, or
        // has said so by the time we look.
        self.session = None;
        if self.shared.closing.load(Ordering::SeqCst) {
            self.shared.wipe();
        }
    }
}

/// How long someone may wait for a session that itself waits for a server.
const PATIENCE: Duration = Duration::from_secs(3);

impl Shared {
    /// Wait for whoever has it, unless it's being locked.
    fn open(&self) -> Outcome<Open<'_>> {
        {
            let mut w = held(&self.waiting);
            w.0 = w.0.saturating_add(1);
            w.1.get_or_insert_with(Instant::now);
        }
        let s = self.session.lock();
        {
            let mut w = held(&self.waiting);
            w.0 = w.0.saturating_sub(1);
            w.1 = (w.0 > 0).then(Instant::now);
        }
        // A panic while it was held may have left it half changed.
        let s = Open {
            shared: self,
            session: Some(s.map_err(|_| VaultStatus::Bug)?),
        };
        if self.closing.load(Ordering::SeqCst) || s.session.as_ref().is_none_or(|s| s.is_none()) {
            return Err(VaultStatus::Locked);
        }
        Ok(s)
    }

    /// Whether whoever has the session should stop waiting for a server.
    fn is_wanted(&self) -> bool {
        self.closing.load(Ordering::SeqCst)
            || held(&self.waiting)
                .1
                .is_some_and(|t| t.elapsed() > PATIENCE)
    }

    /// Wipe it now, or as soon as whoever has it is done.
    fn close(&self) {
        self.closing.store(true, Ordering::SeqCst);
        self.wipe();
    }

    fn wipe(&self) {
        let mut s = match self.session.try_lock() {
            Ok(s) => s,
            Err(TryLockError::Poisoned(s)) => {
                *s.into_inner() = None;
                return;
            }
            Err(TryLockError::WouldBlock) => return,
        };
        if let (Some(s), Some((name, value))) = (s.as_mut(), held(&self.last).take()) {
            // Nobody is left to tell.
            let _ = s.main_mut().set_setting(&name, &value);
        }
        *s = None;
    }
}

// `Shared::open` checked that it's there, and only `Shared` takes it away.
#[allow(clippy::unreachable)]
impl core::ops::Deref for Open<'_> {
    type Target = Together;
    fn deref(&self) -> &Together {
        match self.session.as_deref() {
            Some(Some(s)) => s,
            _ => unreachable!(),
        }
    }
}
#[allow(clippy::unreachable)]
impl core::ops::DerefMut for Open<'_> {
    fn deref_mut(&mut self) -> &mut Together {
        match self.session.as_deref_mut() {
            Some(Some(s)) => s,
            _ => unreachable!(),
        }
    }
}

/// An unlocked vault.
#[derive(Debug)]
pub struct VaultSession(Arc<Shared>);

impl VaultSession {
    fn new(path: &Path, s: Session) -> Outcome<Self> {
        Ok(Self::of(Together::new(path, s)?))
    }

    fn of(s: Together) -> Self {
        Self(Arc::new(Shared {
            session: Mutex::new(Some(s)),
            closing: AtomicBool::new(false),
            last: Mutex::new(None),
            waiting: Mutex::new((0, None)),
        }))
    }
}

impl Drop for VaultSession {
    fn drop(&mut self) {
        self.0.close();
    }
}

fn name(device: &str) -> &str {
    if device.is_empty() {
        "This computer"
    } else {
        device
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_create(
    path: *const c_char,
    passphrase: VaultBytes,
    device_name: *const c_char,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract, for every pointer here.
    call(|| unsafe {
        give(out, || {
            let (path, pass) = (string(path)?, passphrase.get()?);
            let device = name(string(device_name)?);
            if pass.is_empty() {
                return Err(VaultStatus::BadArgument);
            }
            let s = Session::create(Path::new(path), pass, device, Cost::calibrate()?)?;
            VaultSession::new(Path::new(path), s)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unlock(
    path: *const c_char,
    passphrase: VaultBytes,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let path = Path::new(string(path)?);
            let locked = Locked::open(path)?;
            let mut s = locked.unlock(passphrase.get()?).map_err(|(_, e)| e)?;
            // The chip forgets the PIN's key at every restart. If it can't take
            // a new one, the passphrase goes on working.
            if s.has_pin()?
                && let Some(mut chip) = vault_pin::Tpm::find()
            {
                let _ = s.renew_pin(&mut chip);
            }
            together(path, s)
        })
    })
}

fn together(path: &Path, s: Session) -> Outcome<VaultSession> {
    let mut s = Together::new(path, s)?;
    for (_, one) in s.all_mut() {
        // It's done again next time. Nothing in here may keep the vault closed.
        let _ = one.tidy();
    }
    Ok(VaultSession::of(s))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_takes_pin(path: *const c_char) -> bool {
    let mut takes = false;
    let _ = call(|| {
        // SAFETY: vault.h's contract.
        let locked = Locked::open(Path::new(unsafe { string(path)? }))?;
        takes = locked.has_slot()?
            && vault_pin::Tpm::find().is_some_and(|c| locked.takes_pin(&c).unwrap_or(false));
        Ok(())
    });
    takes
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unlock_pin(
    path: *const c_char,
    pin: VaultBytes,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let path = Path::new(string(path)?);
            let mut chip = vault_pin::Tpm::find().ok_or(VaultStatus::PinOver)?;
            let s = Locked::open(path)?
                .unlock_with_pin(pin.get()?, &mut chip)
                .map_err(|(_, e)| e)?;
            together(path, s)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_takes_held(path: *const c_char) -> bool {
    let mut takes = false;
    let _ = call(|| {
        // SAFETY: vault.h's contract.
        let path = Path::new(unsafe { string(path)? });
        takes = Locked::open_to_read(path)?.takes_held()?;
        Ok(())
    });
    takes
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unlock_held(
    path: *const c_char,
    key: VaultBytes,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let path = Path::new(string(path)?);
            let s = Locked::open(path)?
                .unlock_with_held(key.get()?)
                .map_err(|(_, e)| e)?;
            together(path, s)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_open_to_fill(
    path: *const c_char,
    key: VaultBytes,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let s = Together::open_to_read(Path::new(string(path)?), key.get()?)?;
            Ok(VaultSession::of(s))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_is_held(session: *const VaultSession) -> bool {
    let mut held = false;
    let _ = call(|| {
        // SAFETY: vault.h's contract.
        held = unsafe { object(session)? }.0.open()?.main().is_held()?;
        Ok(())
    });
    held
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_let_go(session: *mut VaultSession) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        Ok(unsafe { object(session)? }.0.open()?.let_go()?)
    })
}

/// The held key, encrypted until Windows Hello signs.
#[derive(Debug)]
pub struct VaultHello(vault_pin::hello::Waiting);

fn hello() -> Outcome<vault_pin::hello::Hello> {
    vault_pin::hello::Hello::find().ok_or(VaultStatus::NoHello)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_has_hello() -> bool {
    let mut has = false;
    let _ = call(|| {
        has = hello().is_ok();
        Ok(())
    });
    has
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_hello_keep(
    key: VaultBytes,
    out: *mut *mut VaultHello,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let w = vault_pin::hello::Waiting::new(key.get()?, &hello()?)?;
            Ok(VaultHello(w))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unlock_hello(
    path: *const c_char,
    waiting: *const VaultHello,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let path = Path::new(string(path)?);
            let key = object(waiting)?.0.key(&hello()?)?;
            let s = Locked::open(path)?
                .unlock_with_held(key.as_slice())
                .map_err(|(_, e)| e)?;
            together(path, s)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_hello_free(waiting: *mut VaultHello) {
    // SAFETY: vault.h's contract.
    unsafe { free(waiting) }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_hello_forget() {
    let _ = call(|| {
        if let Ok(h) = hello() {
            h.forget();
        }
        Ok(())
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_has_chip() -> bool {
    let mut has = false;
    let _ = call(|| {
        has = vault_pin::Tpm::find().is_some();
        Ok(())
    });
    has
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_has_pin(session: *const VaultSession) -> bool {
    let mut has = false;
    let _ = call(|| {
        // SAFETY: vault.h's contract.
        has = unsafe { object(session)? }.0.open()?.main().has_pin()?;
        Ok(())
    });
    has
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_drop_pin(session: *mut VaultSession) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let s = unsafe { object(session)? };
        Ok(s.0.open()?.main_mut().drop_pin()?)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_recover_here(
    path: *const c_char,
    recovery_code: VaultBytes,
    passphrase: VaultBytes,
    device_name: *const c_char,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let code = read_recovery_code(recovery_code.text()?)?;
            let pass = passphrase.get()?;
            if pass.is_empty() {
                return Err(VaultStatus::BadArgument);
            }
            let path = Path::new(string(path)?);
            let device = name(string(device_name)?);
            let s = Locked::open(path)?
                .recover(code.as_slice(), pass, device, Cost::calibrate()?)
                .map_err(|(_, e)| e)?;
            together(path, s)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_restore_copy(
    path: *const c_char,
    copy: *const c_char,
    recovery_code: VaultBytes,
    passphrase: VaultBytes,
    device_name: *const c_char,
    out: *mut *mut VaultSession,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let file = std::fs::read(string(copy)?)?;
            let code = read_recovery_code(recovery_code.text()?)?;
            let pass = passphrase.get()?;
            if pass.is_empty() {
                return Err(VaultStatus::BadArgument);
            }
            let path = Path::new(string(path)?);
            let s = Session::restore_copy(
                path,
                &file,
                code.as_slice(),
                pass,
                name(string(device_name)?),
                Cost::calibrate()?,
            )?;
            VaultSession::new(path, s)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_session_free(session: *mut VaultSession) {
    // SAFETY: vault.h's contract.
    unsafe { free(session) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_session_free_keeping(
    session: *mut VaultSession,
    name: *const c_char,
    value: VaultBytes,
) {
    let _ = call(|| {
        // SAFETY: vault.h's contract.
        let (s, name, value) = unsafe { (object(session)?, string(name)?, value.get()?) };
        *held(&s.0.last) = Some((name.to_owned(), Zeroizing::new(value.to_vec())));
        Ok(())
    });
    // SAFETY: vault.h's contract.
    unsafe { free(session) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_set_passphrase(
    session: *mut VaultSession,
    passphrase: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, pass) = unsafe { (object(session)?, passphrase.get()?) };
        if pass.is_empty() {
            return Err(VaultStatus::BadArgument);
        }
        let cost = Cost::calibrate()?;
        Ok(s.0.open()?.set_passphrase(pass, cost)?)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_is_passphrase(
    session: *const VaultSession,
    passphrase: VaultBytes,
    out: *mut bool,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        put(out, false);
        put(
            out,
            object(session)?
                .0
                .open()?
                .main()
                .is_passphrase(passphrase.get()?)?,
        );
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_has_recovery_code(
    session: *const VaultSession,
    place: *const VaultId,
) -> bool {
    ask(false, || {
        // SAFETY: vault.h's contract.
        let (s, at) = unsafe { (object(session).ok()?, which(place)) };
        Some(s.0.open().ok()?.at(at).ok()?.has_recovery_code())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_setting(
    session: *const VaultSession,
    name: *const c_char,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let v = object(session)?.0.open()?.main().setting(string(name)?)?;
            v.filter(|v| !v.is_empty())
                .map(|v| VaultText(locked_blob(v)))
                .ok_or(VaultStatus::NotFound)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_set_setting(
    session: *mut VaultSession,
    name: *const c_char,
    value: VaultBytes,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        Ok(object(session)?
            .0
            .open()?
            .main_mut()
            .set_setting(string(name)?, value.get()?)?)
    })
}

// ---- The list --------------------------------------------------------------

/// The list as it was when asked for.
#[derive(Debug)]
pub struct VaultList(Vec<(EntryId, vault_model::VaultId, Summary, bool)>);

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug)]
pub struct VaultRow {
    id: VaultId,
    vault: VaultId,
    kind: i32,
    needs_choice: bool,
    changed: u64,
    title: VaultBytes,
    username: VaultBytes,
    category: VaultBytes,
    network: VaultBytes,
    site: VaultBytes,
    has_code: bool,
    has_password: bool,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_list(
    session: *const VaultSession,
    deleted: bool,
    out: *mut *mut VaultList,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let s = object(session)?.0.open()?;
            let rows = if deleted { s.deleted() } else { s.list() };
            rows.into_iter()
                .map(|l| {
                    Ok((
                        l.id,
                        l.vault,
                        l.summary.clone(),
                        s.with(l.id)?.needs_choice(l.id)?,
                    ))
                })
                .collect::<Outcome<_>>()
                .map(VaultList)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_list_for_page(
    session: *const VaultSession,
    page: VaultBytes,
    out: *mut *mut VaultList,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let s = object(session)?.0.open()?;
            let page = str::from_utf8(page.get()?).map_err(|_| VaultStatus::BadArgument)?;
            let mut rows: Vec<_> = s
                .list()
                .into_iter()
                .filter(|l| l.summary.kind() == Kind::Login)
                .filter_map(|l| {
                    let best = l
                        .summary
                        .sites()
                        .into_iter()
                        .filter_map(|site| suits(site, page));
                    Some((best.min()?, l))
                })
                .collect();
            // By title within each: the sort keeps the list's order.
            rows.sort_by_key(|(how, _)| *how);
            let rows = rows
                .into_iter()
                .map(|(_, l)| (l.id, l.vault, l.summary.clone(), false));
            Ok(VaultList(rows.collect()))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_list_count(list: *const VaultList) -> usize {
    // SAFETY: vault.h's contract.
    ask(0, || unsafe { object(list) }.ok().map(|l| l.0.len()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_list_row(
    list: *const VaultList,
    index: usize,
    out: *mut VaultRow,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let list = unsafe { object(list)? };
        let (id, vault, s, needs_choice) = list.0.get(index).ok_or(VaultStatus::NotFound)?;
        let text = |f| VaultBytes::of_value(s.get(f));
        let row = VaultRow {
            id: VaultId { bytes: id.0 },
            vault: VaultId { bytes: vault.0 },
            kind: s.kind() as i32,
            needs_choice: *needs_choice,
            changed: s.time(field::CHANGED).unwrap_or(0),
            title: text(field::TITLE),
            username: text(field::USERNAME),
            category: text(field::CATEGORY),
            network: text(field::NETWORK),
            site: s
                .sites()
                .first()
                .map_or(VaultBytes::NONE, |t| VaultBytes::of(t.as_bytes())),
            has_code: s.has_code(),
            has_password: s.time(field::PASSWORD_CHANGED).is_some(),
        };
        // SAFETY: vault.h's contract.
        unsafe { put(out, row) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_list_free(list: *mut VaultList) {
    // SAFETY: vault.h's contract.
    unsafe { free(list) }
}

// ---- One entry -------------------------------------------------------------

/// An opened entry.
#[derive(Debug)]
pub struct VaultEntry(Entry);

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry(
    session: *const VaultSession,
    id: *const VaultId,
    out: *mut *mut VaultEntry,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let id = EntryId(object(id)?.bytes);
            Ok(VaultEntry(object(session)?.0.open()?.entry(id)?))
        })
    })
}

/// Read something from an entry.
///
/// # Safety
/// `entry` is NULL or a live entry.
unsafe fn read<T>(
    entry: *const VaultEntry,
    otherwise: T,
    f: impl FnOnce(&'static Entry) -> Option<T>,
) -> T {
    ask(otherwise, || {
        // SAFETY: the caller's contract. `'static` stands for "until freed":
        // what `f` borrows leaves only in a `VaultBytes`, with the same rule.
        unsafe { object(entry) }.ok().and_then(|e| f(&e.0))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_kind(entry: *const VaultEntry) -> i32 {
    // SAFETY: vault.h's contract.
    unsafe { read(entry, 1, |e| Some(e.summary.kind() as i32)) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_changed(entry: *const VaultEntry) -> u64 {
    // SAFETY: vault.h's contract.
    unsafe { read(entry, 0, |e| e.summary.time(field::CHANGED)) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_password_changed(entry: *const VaultEntry) -> u64 {
    // SAFETY: vault.h's contract.
    unsafe { read(entry, 0, |e| e.summary.time(field::PASSWORD_CHANGED)) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_text(entry: *const VaultEntry, f: u64) -> VaultBytes {
    // SAFETY: vault.h's contract.
    unsafe {
        read(entry, VaultBytes::NONE, |e| {
            Some(VaultBytes::of_value(if f < field::FIRST_SECRET {
                e.summary.get(f)
            } else {
                e.secrets.get(f)
            }))
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_makes_codes(text: VaultBytes) -> bool {
    let mut makes = false;
    let _ = call(|| {
        // SAFETY: vault.h's contract.
        makes = onetime::Recipe::read(unsafe { text.text()? }).is_some();
        Ok(())
    });
    makes
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_code(
    entry: *const VaultEntry,
    now: u64,
    out: *mut *mut VaultText,
    left: *mut u32,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let mut seconds = 0;
        give(out, || {
            let (digits, s, _) = code_now(&object(entry)?.0, now)?;
            seconds = s;
            text_of(secret_text(&digits)?)
        })?;
        put(left, seconds);
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_code_kind(entry: *const VaultEntry) -> i32 {
    // SAFETY: vault.h's contract.
    unsafe {
        read(entry, 0, |e| {
            let has = e.secrets.get(field::ONE_TIME_CODE).is_some();
            Some(match onetime::recipe(&e.secrets).map(|r| r.moves) {
                Some(onetime::Moves::Time(_)) => 1,
                Some(onetime::Moves::Count(_)) => 2,
                None if has => 3,
                None => 0,
            })
        })
    }
}

/// An entry's code at a moment. No digits for one that counts.
fn code_now(e: &Entry, now: u64) -> Outcome<(Zeroizing<String>, u32, u32)> {
    e.secrets
        .get(field::ONE_TIME_CODE)
        .and_then(Value::as_text)
        .ok_or(VaultStatus::NotFound)?;
    let r = onetime::recipe(&e.secrets).ok_or(VaultStatus::Unreadable)?;
    Ok(r.code(now)
        .map_or_else(Default::default, |c| (c.digits, c.left, c.lasts)))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_code_now(
    session: *const VaultSession,
    id: *const VaultId,
    now: u64,
    out: *mut *mut VaultText,
    left: *mut u32,
    lasts: *mut u32,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let (mut seconds, mut all) = (0, 0);
        give(out, || {
            let e = object(session)?
                .0
                .open()?
                .entry(EntryId(object(id)?.bytes))?;
            let (digits, s, l) = code_now(&e, now)?;
            (seconds, all) = (s, l);
            text_of(secret_text(&digits)?)
        })?;
        put(left, seconds);
        put(lasts, all);
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_next_code(
    session: *mut VaultSession,
    id: *const VaultId,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let mut s = object(session)?.0.open()?;
            let id = EntryId(object(id)?.bytes);
            let code = s.with_mut(id)?.next_code(id)?;
            text_of(secret_text(&code)?)
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_import_codes(
    session: *mut VaultSession,
    text: VaultBytes,
    out: *mut *mut VaultReport,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let read = codes::read(text.text()?)?;
            let done = read.import(object(session)?.0.open()?.main_mut())?;
            Ok(VaultReport {
                added: done.added,
                already: done.already,
                lines: done.notes,
            })
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_read_squares(
    grey: *const u8,
    width: usize,
    height: usize,
    out: *mut *mut VaultText,
) -> VaultStatus {
    call(|| {
        let size = width
            .checked_mul(height)
            .filter(|n| *n <= codes::PICTURE && !grey.is_null())
            .ok_or(VaultStatus::BadArgument)?;
        // SAFETY: vault.h's contract: that many bytes, checked for NULL.
        let grey = unsafe { core::slice::from_raw_parts(grey, size) };
        let all = codes::squares(grey, width).ok_or(VaultStatus::NotFound)?;
        // SAFETY: vault.h's contract.
        unsafe { give(out, || text_of(secret_text(&all)?)) }
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_site_count(entry: *const VaultEntry) -> usize {
    // SAFETY: vault.h's contract.
    unsafe { read(entry, 0, |e| Some(e.summary.sites().len())) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_site(entry: *const VaultEntry, index: usize) -> VaultBytes {
    // SAFETY: vault.h's contract.
    unsafe {
        read(entry, VaultBytes::NONE, |e| {
            e.summary
                .sites()
                .get(index)
                .map(|s| VaultBytes::of(s.as_bytes()))
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_choice_count(entry: *const VaultEntry, f: u64) -> usize {
    // SAFETY: vault.h's contract.
    unsafe { read(entry, 0, |e| Some(e.secrets.choices(f).len())) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_choice(
    entry: *const VaultEntry,
    f: u64,
    index: usize,
    time: *mut u64,
) -> VaultBytes {
    // SAFETY: vault.h's contract.
    unsafe {
        put(time, 0);
        read(entry, VaultBytes::NONE, |e| {
            let set = *e.secrets.choices(f).get(index)?;
            put(time, set.time);
            Some(VaultBytes::of_value(Some(&set.value)))
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_earlier_count(entry: *const VaultEntry, f: u64) -> usize {
    // SAFETY: vault.h's contract.
    unsafe { read(entry, 0, |e| Some(e.secrets.earlier(f).count())) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_earlier(
    entry: *const VaultEntry,
    f: u64,
    index: usize,
    time: *mut u64,
) -> VaultBytes {
    // SAFETY: vault.h's contract.
    unsafe {
        put(time, 0);
        read(entry, VaultBytes::NONE, |e| {
            let set = e.secrets.earlier(f).nth(index)?;
            put(time, set.time);
            Some(VaultBytes::of_value(Some(&set.value)))
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_entry_free(entry: *mut VaultEntry) {
    // SAFETY: vault.h's contract.
    unsafe { free(entry) }
}

// ---- Changes ---------------------------------------------------------------

/// Values waiting to be set.
#[derive(Debug, Default)]
pub struct VaultEdit {
    kind: Option<Kind>,
    sites: Option<Vec<String>>,
    fields: Vec<(u64, Value)>,
}

impl VaultEdit {
    fn apply(&self, e: &mut Editor) {
        if let Some(k) = self.kind {
            e.set_kind(k);
        }
        if let Some(s) = &self.sites {
            e.set_sites(s);
        }
        for (f, v) in &self.fields {
            e.set(*f, v.clone());
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_edit_new() -> *mut VaultEdit {
    Box::into_raw(Box::default())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_edit_kind(edit: *mut VaultEdit, kind: i32) -> VaultStatus {
    call(|| {
        let kind = u64::try_from(kind).ok().and_then(Kind::from_number);
        // SAFETY: vault.h's contract.
        unsafe { object_mut(edit)? }.kind = Some(kind.ok_or(VaultStatus::BadArgument)?);
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_edit_text(
    edit: *mut VaultEdit,
    f: u64,
    value: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (edit, text) = unsafe { (object_mut(edit)?, value.text()?) };
        let v = match f {
            field::TITLE | field::CATEGORY | field::USERNAME | field::NETWORK => Value::text(text),
            field::PASSWORD..=field::CARD_CODE | field::TEXT => secret_text(text)?,
            _ => return Err(VaultStatus::BadArgument),
        };
        edit.fields.retain(|(have, _)| *have != f);
        edit.fields.push((f, v));
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_edit_sites(
    edit: *mut VaultEdit,
    sites: *const VaultBytes,
    count: usize,
) -> VaultStatus {
    call(|| {
        let mut all = Vec::new();
        if count > 0 {
            if sites.is_null() || count > 1000 {
                return Err(VaultStatus::BadArgument);
            }
            // SAFETY: vault.h's contract: `count` of them, checked for NULL.
            for s in unsafe { core::slice::from_raw_parts(sites, count) } {
                // SAFETY: vault.h's contract.
                all.push(unsafe { s.text()? }.to_owned());
            }
        }
        // SAFETY: vault.h's contract.
        unsafe { object_mut(edit)? }.sites = Some(all);
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_edit_free(edit: *mut VaultEdit) {
    // SAFETY: vault.h's contract.
    unsafe { free(edit) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_add(
    session: *mut VaultSession,
    edit: *const VaultEdit,
    out: *mut VaultUndo,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, edit) = unsafe { (object(session)?, object(edit)?) };
        let mut s = s.0.open()?;
        let s = s.main_mut();
        let vault = s.default_vault()?;
        let undo = s.add(vault, |e| edit.apply(e))?;
        // SAFETY: vault.h's contract.
        unsafe { put(out, undo.into()) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_change(
    session: *mut VaultSession,
    id: *const VaultId,
    edit: *const VaultEdit,
    changed: *mut bool,
    out: *mut VaultUndo,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, id, edit) = unsafe { (object(session)?, object(id)?, object(edit)?) };
        let id = EntryId(id.bytes);
        let done = s.0.open()?.with_mut(id)?.edit(id, |e| edit.apply(e))?;
        // SAFETY: vault.h's contract.
        unsafe {
            put(changed, done.is_some());
            if let Some(u) = done {
                put(out, u.into());
            }
        }
        Ok(())
    })
}

/// A change to one entry that can be undone.
///
/// # Safety
/// The pointers follow `vault.h`.
unsafe fn act(
    session: *mut VaultSession,
    id: *const VaultId,
    out: *mut VaultUndo,
    f: impl FnOnce(&mut Session, EntryId) -> vault_store::Result<Undo>,
) -> VaultStatus {
    call(|| {
        // SAFETY: the caller's contract.
        let (s, id) = unsafe { (object(session)?, object(id)?) };
        let id = EntryId(id.bytes);
        let undo = f(s.0.open()?.with_mut(id)?, id)?;
        // SAFETY: the caller's contract.
        unsafe { put(out, undo.into()) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_delete(
    session: *mut VaultSession,
    id: *const VaultId,
    out: *mut VaultUndo,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    unsafe { act(session, id, out, Session::delete) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_restore(
    session: *mut VaultSession,
    id: *const VaultId,
    out: *mut VaultUndo,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    unsafe { act(session, id, out, Session::restore) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_purge(
    session: *mut VaultSession,
    id: *const VaultId,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let id = EntryId(object(id)?.bytes);
        Ok(object(session)?.0.open()?.with_mut(id)?.purge(id)?)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_undo(
    session: *mut VaultSession,
    undo: *const VaultUndo,
    out: *mut VaultUndo,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, u) = unsafe { (object(session)?, *object(undo)?) };
        let again = s.0.open()?.undo(&u.undo())?;
        // SAFETY: vault.h's contract.
        unsafe { put(out, again.into()) };
        Ok(())
    })
}

// ---- Files -----------------------------------------------------------------

/// What an import or a check found.
#[derive(Debug)]
pub struct VaultReport {
    added: usize,
    already: usize,
    lines: Vec<String>,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_report_added(report: *const VaultReport) -> usize {
    // SAFETY: vault.h's contract.
    ask(0, || unsafe { object(report) }.ok().map(|r| r.added))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_report_already(report: *const VaultReport) -> usize {
    // SAFETY: vault.h's contract.
    ask(0, || unsafe { object(report) }.ok().map(|r| r.already))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_report_line_count(report: *const VaultReport) -> usize {
    // SAFETY: vault.h's contract.
    ask(0, || unsafe { object(report) }.ok().map(|r| r.lines.len()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_report_line(report: *const VaultReport, index: usize) -> VaultBytes {
    ask(VaultBytes::NONE, || {
        // SAFETY: vault.h's contract.
        let r = unsafe { object(report) }.ok()?;
        r.lines.get(index).map(|l| VaultBytes::of(l.as_bytes()))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_report_free(report: *mut VaultReport) {
    // SAFETY: vault.h's contract.
    unsafe { free(report) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_is_keepass(path: *const c_char) -> bool {
    ask(false, || {
        use std::io::Read;
        // SAFETY: vault.h's contract.
        let path = unsafe { string(path) }.ok()?;
        let mut start = [0u8; 4];
        std::fs::File::open(path)
            .ok()?
            .read_exact(&mut start)
            .ok()?;
        Some(keepass::is(&start))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_import(
    session: *mut VaultSession,
    path: *const c_char,
    password: VaultBytes,
    key_file: *const c_char,
    out: *mut *mut VaultReport,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            // Reading a file can take minutes, so nothing else waits for that.
            let shared = &object(session)?.0;
            let vault = shared.open()?.main().default_vault()?;
            let file = Zeroizing::new(std::fs::read(string(path)?)?);
            let read = if keepass::is(&file) {
                let key = if key_file.is_null() {
                    None
                } else {
                    Some(Zeroizing::new(std::fs::read(string(key_file)?)?))
                };
                keepass::read(&file, password.text()?, key.as_ref().map(|k| &k[..]), vault)?
            } else if codes::is(&file) {
                let text = str::from_utf8(&file).map_err(|_| VaultStatus::Unreadable)?;
                codes::read(text)?
            } else {
                csv::read(&file, vault)?
            };
            let done = read.import(shared.open()?.main_mut())?;
            Ok(VaultReport {
                added: done.added,
                already: done.already,
                lines: done.notes,
            })
        })
    })
}

/// Write a new file from a session.
///
/// # Safety
/// The pointers follow `vault.h`.
unsafe fn write<B: AsRef<[u8]>>(
    session: *const VaultSession,
    path: *const c_char,
    make: impl FnOnce(&Together) -> Outcome<B>,
) -> VaultStatus {
    call(|| {
        // SAFETY: the caller's contract.
        let (s, path) = unsafe { (object(session)?, PathBuf::from(string(path)?)) };
        if path.exists() {
            return Err(VaultStatus::Exists);
        }
        Ok(save(&path, make(&*s.0.open()?)?.as_ref())?)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_write_copy(
    session: *const VaultSession,
    place: *const VaultId,
    path: *const c_char,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    unsafe {
        let at = which(place);
        write(session, path, |s| Ok(s.at(at)?.saved_copy()?))
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_export_keepass(
    session: *const VaultSession,
    path: *const c_char,
    password: VaultBytes,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    unsafe {
        write(session, path, |s| {
            let password = password.text()?;
            if password.is_empty() {
                return Err(VaultStatus::BadArgument);
            }
            Ok(keepass::write(s, password)?)
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_export_csv(
    session: *const VaultSession,
    path: *const c_char,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    unsafe { write(session, path, |s| Ok(csv::write(s)?)) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_check(
    session: *const VaultSession,
    out: *mut *mut VaultReport,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let mut all = VaultReport {
                added: 0,
                already: 0,
                lines: Vec::new(),
            };
            for (_, s) in object(session)?.0.open()?.all() {
                let r = s.check()?;
                all.added += r.entries;
                all.lines.extend(r.problems);
            }
            Ok(all)
        })
    })
}

// ---- This computer ---------------------------------------------------------

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_copy(vault: *const c_char, secret: VaultBytes) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (vault, secret) = unsafe { (string(vault)?, secret.get()?) };
        copy(Path::new(vault), secret)
    })
}

/// A copy on its way to OpenVault.
#[cfg(not(target_os = "ios"))]
#[derive(Debug)]
pub struct VaultSending(vault_clip::openvault::Sending);
#[cfg(target_os = "ios")]
#[derive(Debug)]
pub struct VaultSending(core::convert::Infallible);

#[unsafe(no_mangle)]
pub extern "C" fn vault_openvault_ready() -> bool {
    #[cfg(not(target_os = "ios"))]
    return ask(false, || Some(vault_clip::openvault::tool().is_some()));
    #[cfg(target_os = "ios")]
    false
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_openvault_start(
    name: *const c_char,
    secret: VaultBytes,
    out: *mut *mut VaultSending,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            #[cfg(not(target_os = "ios"))]
            {
                vault_clip::openvault::start(string(name)?, secret.get()?)
                    .map(VaultSending)
                    .map_err(|e| match e.kind() {
                        std::io::ErrorKind::InvalidInput => VaultStatus::BadArgument,
                        std::io::ErrorKind::FileTooLarge => VaultStatus::TooLarge,
                        _ => VaultStatus::NotFound,
                    })
            }
            #[cfg(target_os = "ios")]
            {
                let _ = (string(name)?, secret.get()?);
                Err(VaultStatus::NotFound)
            }
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_openvault_finish(
    sending: *mut VaultSending,
    why: *mut *mut VaultText,
) -> VaultStatus {
    call(|| {
        if sending.is_null() || why.is_null() {
            return Err(VaultStatus::BadArgument);
        }
        // SAFETY: vault.h's contract: both are live, and `sending` is ours now.
        let sending = unsafe {
            why.write(core::ptr::null_mut());
            Box::from_raw(sending)
        };
        #[cfg(not(target_os = "ios"))]
        if let Err(e) = sending.0.finish() {
            let said = VaultText(Blob::from(e.to_string().into_bytes()));
            // SAFETY: as before.
            unsafe { why.write(Box::into_raw(Box::new(said))) };
            return Err(VaultStatus::Refused);
        }
        #[cfg(target_os = "ios")]
        drop(sending);
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_protect_process() -> VaultStatus {
    call(protect)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_pasted(selected: bool, out: *mut *mut VaultText) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe { give(out, || pasted(selected)) })
}

#[cfg(not(target_os = "ios"))]
fn pasted(selected: bool) -> Result<VaultText, VaultStatus> {
    let text = vault_clip::text(selected).map_err(|_| VaultStatus::NoClipboard)?;
    Ok(VaultText(Blob::from(text.as_bytes().to_vec())))
}

#[cfg(target_os = "ios")]
fn pasted(_: bool) -> Result<VaultText, VaultStatus> {
    Err(VaultStatus::NoClipboard)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_paste_through(vault: *const c_char) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let vault = unsafe { string(vault)? };
        #[cfg(not(target_os = "ios"))]
        vault_clip::read_through(Path::new(vault));
        #[cfg(target_os = "ios")]
        let _ = vault;
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_pasted_picture(out: *mut *mut VaultText) -> VaultStatus {
    call(|| {
        #[cfg(not(target_os = "ios"))]
        let picture = vault_clip::picture();
        #[cfg(target_os = "ios")]
        let picture: Option<Zeroizing<Vec<u8>>> = None;
        let picture = picture.ok_or(VaultStatus::NotFound)?;
        // SAFETY: vault.h's contract.
        unsafe { give(out, || Ok(VaultText(Blob::from(picture.to_vec())))) }
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_read_bitmap(
    file: VaultBytes,
    out: *mut *mut VaultText,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (grey, width) = codes::bitmap(unsafe { file.get()? }).ok_or(VaultStatus::Unreadable)?;
        let all = codes::squares(&grey, width).ok_or(VaultStatus::NotFound)?;
        // SAFETY: vault.h's contract.
        unsafe { give(out, || text_of(secret_text(&all)?)) }
    })
}

#[cfg(not(target_os = "ios"))]
fn copy(vault: &Path, secret: &[u8]) -> Result<(), VaultStatus> {
    vault_clip::copy(vault, secret).map_err(|_| VaultStatus::NoClipboard)
}

#[cfg(not(target_os = "ios"))]
fn protect() -> Result<(), VaultStatus> {
    vault_clip::protect_process().map_err(|_| VaultStatus::Storage)
}

/// An iPhone app copies through the system, which clears it in time.
#[cfg(target_os = "ios")]
fn copy(_: &Path, _: &[u8]) -> Result<(), VaultStatus> {
    Err(VaultStatus::NoClipboard)
}

#[cfg(target_os = "ios")]
fn protect() -> Result<(), VaultStatus> {
    Ok(())
}
