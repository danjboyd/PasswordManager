//! Vaults with several people in them, and work accounts.

use super::server::VaultServer;
use super::*;
use qrcodegen::{QrCode, QrCodeEcc};
use std::time::Duration;
use vault_store::Error;
use vault_store::session::shared::{VaultInfo as Info, person_code};
use vault_sync::Https;
use vault_sync::signin::{SignIn, SignedIn};
use vault_verify::Role;

/// How long someone has to sign in in their browser.
const BROWSER: Duration = Duration::from_secs(5 * 60);

/// Every vault this person is in.
#[derive(Debug)]
pub struct VaultVaults(Vec<Row>);

impl VaultVaults {
    /// Those of someone who has no entries.
    pub(crate) fn of(all: Vec<Info>) -> Self {
        let row = |info: Info| Row {
            place: Place::MAIN,
            entries: 0,
            codes: info.members.iter().map(|m| person_code(m.id)).collect(),
            info,
        };
        Self(all.into_iter().map(row).collect())
    }
}

#[derive(Debug)]
struct Row {
    place: Place,
    info: Info,
    entries: usize,
    /// The code of each member.
    codes: Vec<String>,
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultInfo {
    id: VaultId,
    place: VaultId,
    is_private: bool,
    is_owner: bool,
    has_left: bool,
    members: usize,
    entries: usize,
    name: VaultBytes,
    stopped: VaultBytes,
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultMember {
    role: i32,
    is_this: bool,
    was_recovered: bool,
    code: VaultBytes,
    name: VaultBytes,
}

const MEMBER: i32 = 1;
const OWNER: i32 = 2;
const RECOVERY: i32 = 3;

fn optional(t: Option<&String>) -> VaultBytes {
    t.map_or(VaultBytes::NONE, |t| VaultBytes::of(t.as_bytes()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_qr(text: VaultBytes, out: *mut *mut VaultText) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let code = QrCode::encode_text(text.text()?, QrCodeEcc::Medium)
                .map_err(|_| VaultStatus::TooLarge)?;
            let all = 0..code.size();
            let one = |y| all.clone().map(move |x| (x, y));
            let square = |(x, y)| if code.get_module(x, y) { b'1' } else { b'0' };
            let squares: Vec<u8> = all.clone().flat_map(one).map(square).collect();
            Ok(VaultText(Blob::from(squares.as_slice())))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_vaults(
    session: *const VaultSession,
    out: *mut *mut VaultVaults,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let s = object(session)?.0.open()?;
            let list = s.list();
            let all = s
                .all()
                .flat_map(|(p, s)| s.vaults().into_iter().map(move |v| (p, v)));
            let all = all.map(|(place, info)| Row {
                place,
                entries: list.iter().filter(|l| l.vault == info.id).count(),
                codes: info.members.iter().map(|m| person_code(m.id)).collect(),
                info,
            });
            Ok(VaultVaults(all.collect()))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_vaults_count(vaults: *const VaultVaults) -> usize {
    // SAFETY: vault.h's contract.
    ask(0, || unsafe { object(vaults) }.ok().map(|v| v.0.len()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_vaults_row(
    vaults: *const VaultVaults,
    index: usize,
    out: *mut VaultInfo,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let row = object(vaults)?.0.get(index).ok_or(VaultStatus::NotFound)?;
        let v = &row.info;
        put(
            out,
            VaultInfo {
                id: VaultId { bytes: v.id.0 },
                place: VaultId { bytes: row.place.0 },
                is_private: v.private,
                is_owner: v.members.iter().any(|m| m.me && m.role == Role::Owner),
                has_left: v.left,
                members: v.members.len(),
                entries: row.entries,
                name: optional(v.name.as_ref()),
                stopped: optional(v.stopped.as_ref()),
            },
        );
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_vaults_member(
    vaults: *const VaultVaults,
    index: usize,
    member: usize,
    out: *mut VaultMember,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        let row = object(vaults)?.0.get(index).ok_or(VaultStatus::NotFound)?;
        let m = row.info.members.get(member).ok_or(VaultStatus::NotFound)?;
        put(
            out,
            VaultMember {
                role: match m.role {
                    Role::Member => MEMBER,
                    Role::Owner => OWNER,
                    Role::Recovery => RECOVERY,
                },
                is_this: m.me,
                was_recovered: m.recovered,
                code: optional(row.codes.get(member)),
                name: optional(m.name.as_ref()),
            },
        );
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_vaults_free(vaults: *mut VaultVaults) {
    // SAFETY: vault.h's contract.
    unsafe { free(vaults) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_person_code(
    session: *const VaultSession,
    place: *const VaultId,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let code = object(session)?.0.open()?.at(which(place))?.person_code();
            Ok(VaultText(Blob::from(code.as_bytes())))
        })
    })
}

/// A name that no other vault here has. Two alike could send a password to
/// the wrong people.
fn fresh<'a>(s: &Session, name: &'a str, but: Option<VaultId>) -> Outcome<&'a str> {
    let name = name.trim();
    if name.is_empty() || name.chars().count() > 80 || name.chars().any(char::is_control) {
        return Err(VaultStatus::BadArgument);
    }
    let same = |v: &Info| {
        but.is_none_or(|b| b.bytes != v.id.0)
            && v.name
                .as_ref()
                .is_some_and(|n| n.trim().to_lowercase() == name.to_lowercase())
    };
    if s.vaults().iter().any(same) {
        return Err(VaultStatus::Exists);
    }
    Ok(name)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_new_vault(
    session: *mut VaultSession,
    place: *const VaultId,
    name: VaultBytes,
    out: *mut VaultId,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, at, name) = unsafe { (object(session)?, which(place), name.text()?) };
        let mut s = s.0.open()?;
        let s = s.at_mut(at)?;
        let name = fresh(s, name, None)?;
        let id = s.new_vault(name)?;
        // SAFETY: vault.h's contract.
        unsafe { put(out, VaultId { bytes: id.0 }) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_add_to(
    session: *mut VaultSession,
    vault: *const VaultId,
    edit: *const VaultEdit,
    out: *mut VaultUndo,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, vault, edit) = unsafe { (object(session)?, object(vault)?, object(edit)?) };
        let to = vault_model::VaultId(vault.bytes);
        let undo = s.0.open()?.with_vault(to)?.add(to, |e| edit.apply(e))?;
        // SAFETY: vault.h's contract.
        unsafe { put(out, undo.into()) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_move(
    session: *mut VaultSession,
    id: *const VaultId,
    vault: *const VaultId,
    out: *mut VaultMoved,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, id, vault) = unsafe { (object(session)?, object(id)?, object(vault)?) };
        let to = vault_model::VaultId(vault.bytes);
        let new = s.0.open()?.move_entry(EntryId(id.bytes), to)?;
        // SAFETY: vault.h's contract.
        unsafe {
            put(
                out,
                VaultMoved {
                    added: new.added.into(),
                    deleted: new.deleted.into(),
                },
            );
        }
        Ok(())
    })
}

/// As in `vault.h`.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct VaultMoved {
    added: VaultUndo,
    deleted: VaultUndo,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_move_back(
    session: *mut VaultSession,
    moved: *const VaultMoved,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, m) = unsafe { (object(session)?, object(moved)?) };
        let moved = vault_store::session::together::Moved {
            added: m.added.undo(),
            deleted: m.deleted.undo(),
        };
        Ok(s.0.open()?.move_back(&moved)?)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_name_person(
    session: *mut VaultSession,
    code: VaultBytes,
    name: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, code, name) = unsafe { (object(session)?, code.text()?, name.text()?) };
        let mut s = s.0.open()?;
        let mut all = s.all_mut();
        let found = all.find_map(|(_, s)| Some((member(s, None, code).ok()?, s)));
        let (who, s) = found.ok_or(VaultStatus::NotFound)?;
        Ok(s.set_name(who, name)?)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_forget_seen(
    session: *mut VaultSession,
    id: *const VaultId,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (s, id) = unsafe { (object(session)?, object(id)?) };
        let id = EntryId(id.bytes);
        Ok(s.0.open()?.with_mut(id)?.forget_seen(id)?)
    })
}

/// Whoever has this code, among those in one vault or in any.
fn member(s: &Session, vault: Option<VaultId>, code: &str) -> Outcome<vault_model::UserId> {
    let all = s.vaults();
    let mut all = all
        .iter()
        .filter(|v| vault.is_none_or(|w| w.bytes == v.id.0))
        .flat_map(|v| &v.members);
    all.find(|m| person_code(m.id) == code)
        .map(|m| m.id)
        .ok_or(VaultStatus::NotFound)
}

// ---- With the server -------------------------------------------------------

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_share(
    server: *const VaultServer,
    vault: *const VaultId,
    code: VaultBytes,
    role: i32,
    name: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, vault) = unsafe { (object(server)?, object(vault)?) };
        // SAFETY: as before.
        let (code, name) = unsafe { (code.text()?, name.text()?) };
        let role = match role {
            MEMBER => Role::Member,
            OWNER => Role::Owner,
            RECOVERY => Role::Recovery,
            _ => return Err(VaultStatus::BadArgument),
        };
        let vault = vault_model::VaultId(vault.bytes);
        let mut line = server.patient(server.line()?);
        let r = server.with(|s| s.share(&mut line, vault, code, role, name))?;
        server.told(r).map(drop)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_unshare(
    server: *const VaultServer,
    vault: *const VaultId,
    code: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, vault, code) = unsafe { (object(server)?, *object(vault)?, code.text()?) };
        let mut line = server.patient(server.line()?);
        let r = server.with(|s| {
            let who = member(s, Some(vault), code)?;
            Outcome::Ok(s.unshare(&mut line, vault_model::VaultId(vault.bytes), who))
        })??;
        server.told(r).map(drop)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_server_rename_vault(
    server: *const VaultServer,
    vault: *const VaultId,
    name: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, vault, name) = unsafe { (object(server)?, *object(vault)?, name.text()?) };
        let mut line = server.patient(server.line()?);
        let r = server.with(|s| {
            let name = fresh(s, name, Some(vault))?;
            Outcome::Ok(s.rename_vault(&mut line, vault_model::VaultId(vault.bytes), name))
        })??;
        server.told(r)
    })
}

// ---- Work accounts ---------------------------------------------------------

/// A sign-in under way in a browser.
#[derive(Debug)]
pub struct VaultSignIn {
    flow: Mutex<Option<SignIn>>,
    url: String,
    at: String,
    pin: Vec<u8>,
    /// Whether this vault has the server already.
    again: bool,
    stop: AtomicBool,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_sign_in_start(
    server: *const VaultServer,
    address: *const c_char,
    fingerprint: *const c_char,
    out: *mut *mut VaultSignIn,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let had = match server.as_ref() {
                Some(s) => s.with(|s| s.link())??,
                None => None,
            };
            let (at, pin, again) = match (had, address.is_null()) {
                (Some(l), true) => (l.address, l.pin, true),
                (None, false) => {
                    let at = vault_sync::address(string(address)?);
                    let at = at.map_err(|_| VaultStatus::BadArgument)?;
                    (at, server::unhex(string(fingerprint)?)?, false)
                }
                (Some(_), false) => return Err(VaultStatus::Exists),
                (None, true) => return Err(VaultStatus::NoServer),
            };
            let flow = SignIn::start(&at)?;
            Ok(VaultSignIn {
                url: flow.url().to_owned(),
                flow: Mutex::new(Some(flow)),
                at,
                pin,
                again,
                stop: AtomicBool::new(false),
            })
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_sign_in_url(sign_in: *const VaultSignIn) -> VaultBytes {
    ask(VaultBytes::NONE, || {
        // SAFETY: vault.h's contract.
        let s = unsafe { object(sign_in) }.ok()?;
        Some(VaultBytes::of(s.url.as_bytes()))
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_sign_in_stop(sign_in: *const VaultSignIn) {
    // SAFETY: vault.h's contract.
    if let Ok(s) = unsafe { object(sign_in) } {
        s.stop.store(true, Ordering::SeqCst);
    }
}

impl VaultSignIn {
    /// Wait for the browser, until it's stopped, too late, or `closed`.
    fn wait(&self, closed: impl Fn() -> bool) -> Result<SignedIn, Error> {
        let flow = held(&self.flow).take();
        let flow = flow.ok_or_else(|| Error::Refused("sign-in-stopped".into()))?;
        let start = Instant::now();
        let got = flow.wait(&mut || !self.stopped() && !closed() && start.elapsed() < BROWSER)?;
        // Whoever stopped it a moment ago was told that nothing happens.
        if self.stopped() {
            return Err(Error::Refused("sign-in-stopped".into()));
        }
        Ok(got)
    }

    fn stopped(&self) -> bool {
        self.stop.load(Ordering::SeqCst)
    }

    /// The same, for a computer that has no vault yet.
    pub(crate) fn alone(&self) -> Result<SignedIn, VaultStatus> {
        self.wait(|| false).map_err(|e| match e {
            Error::Refused(c) if c == "sign-in-stopped" => VaultStatus::NotFound,
            e => e.into(),
        })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_sign_in_finish(
    server: *const VaultServer,
    sign_in: *const VaultSignIn,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, s) = unsafe { (object(server)?, object(sign_in)?) };
        if held(&s.flow).is_none() {
            return Err(VaultStatus::BadArgument);
        }
        // Nobody holds the session meanwhile, but locking it ends the wait.
        let got = server.told(s.wait(|| server.session.closing.load(Ordering::SeqCst)))?;
        let mut line = server.patient(Https::new(&s.at, &s.pin)?);
        let r = server.with(|session| {
            // Whoever stopped it a moment ago was told that nothing happens.
            if s.stopped() {
                Err(Error::Refused("sign-in-stopped".into()))
            } else if s.again {
                session.signed_in_again(&mut line, &got.code, &got.secret)
            } else {
                session.join_signed_in(&mut line, &s.at, &s.pin, &got.code, &got.secret)
            }
        })?;
        server.told(r)?;
        server.joined();
        Ok(())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_sign_in_free(sign_in: *mut VaultSignIn) {
    // SAFETY: vault.h's contract.
    unsafe { free(sign_in) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_changed_by(
    session: *const VaultSession,
    id: *const VaultId,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let id = EntryId(object(id)?.bytes);
            let name = object(session)?.0.open()?.with(id)?.changed_by(id);
            Ok(VaultText(Blob::from(
                name.ok_or(VaultStatus::NotFound)?.as_bytes(),
            )))
        })
    })
}
