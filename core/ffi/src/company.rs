//! Company recovery, for its administrators.

use super::people::VaultVaults;
use super::server::VaultServer;
use super::*;
use vault_crypto::LockedBuf;
use vault_store::company;
use vault_sync::{Https, Invitation};

/// The person whose key is in pieces, whole for as long as this lives. They're
/// in memory only.
pub struct VaultCompany {
    session: Mutex<Session>,
    /// What each piece says, right after they were made.
    pieces: Vec<Zeroizing<String>>,
}

impl core::fmt::Debug for VaultCompany {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("VaultCompany")
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_company_start(
    server: *const VaultServer,
    invitation: VaultBytes,
    pieces: u32,
    out: *mut *mut VaultCompany,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let server = object(server)?;
            let i = Invitation::read(invitation.text()?).map_err(|_| VaultStatus::BadArgument)?;
            let pieces = u8::try_from(pieces).map_err(|_| VaultStatus::BadArgument)?;
            let link = server.with(|s| s.link())??.ok_or(VaultStatus::NoServer)?;
            if i.address != link.address {
                return server.told(Err(vault_store::Error::Refused("other-server".into())));
            }
            let mut line = server.patient(Https::new(&i.address, &i.pin)?);
            let made = company::start(&mut line, &i.address, &i.pin, &i.code, pieces);
            let (session, pieces) = server.told(made)?;
            Ok(VaultCompany {
                session: Mutex::new(session),
                pieces,
            })
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_company_is_piece(text: VaultBytes) -> bool {
    // SAFETY: vault.h's contract.
    ask(false, || unsafe {
        Some(company::read_piece(text.text().ok()?).is_ok())
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_company_open(
    server: *const VaultServer,
    code: VaultBytes,
    first: VaultBytes,
    second: VaultBytes,
    out: *mut *mut VaultCompany,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let server = object(server)?;
            let mut pieces = Vec::with_capacity(2);
            for p in [first, second] {
                pieces.push(company::read_piece(p.text()?).map_err(|_| VaultStatus::BadArgument)?);
            }
            let link = server.with(|s| s.link())??.ok_or(VaultStatus::NoServer)?;
            let mut line = server.patient(server.line()?);
            let s = company::open(&mut line, &link.address, &link.pin, code.text()?, &pieces);
            Ok(VaultCompany {
                session: Mutex::new(server.told(s)?),
                pieces: Vec::new(),
            })
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_company_code(
    company: *const VaultCompany,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let code = held(&object(company)?.session).person_code();
            Ok(VaultText(Blob::from(code.as_bytes())))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_company_piece(
    company: *const VaultCompany,
    index: usize,
    out: *mut *mut VaultText,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let p = object(company)?.pieces.get(index);
            let p = p.ok_or(VaultStatus::NotFound)?;
            Ok(VaultText(locked_blob(
                LockedBuf::from_slice(p.as_bytes()).map_err(|_| VaultStatus::Crypto)?,
            )))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_company_vaults(
    company: *const VaultCompany,
    out: *mut *mut VaultVaults,
) -> VaultStatus {
    // SAFETY: vault.h's contract.
    call(|| unsafe {
        give(out, || {
            let s = held(&object(company)?.session);
            Ok(VaultVaults::of(s.vaults()))
        })
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_company_let_in(
    server: *const VaultServer,
    company: *const VaultCompany,
    vault: *const VaultId,
    code: VaultBytes,
) -> VaultStatus {
    call(|| {
        // SAFETY: vault.h's contract.
        let (server, company, vault, code) = unsafe {
            (
                object(server)?,
                object(company)?,
                object(vault)?,
                code.text()?,
            )
        };
        let mut line = server.patient(server.line()?);
        let vault = vault_model::VaultId(vault.bytes);
        let r = held(&company.session).rescue(&mut line, vault, code);
        server.told(r).map(drop)
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_company_free(company: *mut VaultCompany) {
    // SAFETY: vault.h's contract.
    unsafe { free(company) }
}
