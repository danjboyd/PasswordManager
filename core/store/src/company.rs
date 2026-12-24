//! Company recovery: a person who is nobody, whose only key exists in pieces.
//! Their role in a vault lets them do one thing, which is to let someone else
//! in, and everyone in the vault can see that it was done.
//!
//! The key is put together from two pieces for as long as that takes, and
//! never written to a file.

use crate::db::Db;
use crate::session::shared::find_person;
use crate::session::sync::{Wire, token};
use crate::{Error, Result, Session, keyring};
use vault_crypto::keys::{DeviceKeys, KemSecret};
use vault_crypto::passphrase::{from_code, to_code};
use vault_crypto::{Key32, LockedBuf, rng, shamir};
use vault_verify::{DeviceType, UserLog};
use zeroize::Zeroizing;

/// Pieces that must come together.
pub const NEEDED: u8 = 2;
/// Most pieces there can be.
pub const MOST: u8 = 16;
const NAME: &str = "Company recovery";

fn keys(secret: &Key32) -> Result<DeviceKeys> {
    Ok(DeviceKeys::from_company_secret(secret.expose())?)
}

/// Make the person, connect them to a server, and return them with the pieces
/// of their key, each as text to print.
///
/// # Errors
/// [`Error::Refused`] with `pieces` for a number of pieces that makes no sense.
/// Otherwise as [`Session::join`].
pub fn start(
    wire: &mut dyn Wire,
    address: &str,
    pin: &[u8],
    invitation: &str,
    pieces: u8,
) -> Result<(Session, Vec<Zeroizing<String>>)> {
    if !(NEEDED..=MOST).contains(&pieces) {
        return Err(Error::Refused("pieces".into()));
    }
    let secret = Key32::generate()?;
    let split = shamir::split(&secret, NEEDED, pieces)?;
    let device = keys(&secret)?;
    let (signed, log, _) = keyring::create_user(&device, DeviceType::Recovery, NAME)?;
    let mut s = Session::in_memory(&log, &[signed], device)?;
    s.join(wire, address, pin, invitation)?;
    let text = |p: &LockedBuf| Zeroizing::new(to_code(p.as_slice()));
    Ok((s, split.iter().map(text).collect()))
}

/// Read one piece as typed, so that a mistake shows at once.
///
/// # Errors
/// [`Error::WrongKey`] if it isn't a whole piece.
pub fn read_piece(text: &str) -> Result<LockedBuf> {
    let p = from_code(text, shamir::SHARE_LEN).map_err(|_| Error::WrongKey)?;
    shamir::check_share(p.as_slice()).map_err(|_| Error::WrongKey)?;
    Ok(p)
}

/// Put the person together again. `code` says who they are, as printed with
/// each piece.
///
/// # Errors
/// [`Error::WrongKey`] if the pieces don't belong together, or belong to
/// someone else. Otherwise as [`Session::sync`].
pub fn open(
    wire: &mut dyn Wire,
    address: &str,
    pin: &[u8],
    code: &str,
    pieces: &[LockedBuf],
) -> Result<Session> {
    let pieces: Vec<&[u8]> = pieces.iter().map(LockedBuf::as_slice).collect();
    let secret = shamir::combine(&pieces).map_err(|_| Error::WrongKey)?;
    let device = keys(&secret)?;
    let own = keyring::device_id(&device)?;
    let link = crate::session::sync::meet(wire, address, pin)?;
    let pass = token(wire, &link.id, own, &device).map_err(|e| match e {
        Error::Refused(c) if c == "auth" => Error::WrongKey,
        e => e,
    })?;
    let (log, list) = find_person(wire, &pass, code)?;
    if !log.devices.contains_key(&own) {
        return Err(Error::WrongKey);
    }
    let mut s = Session::in_memory(&log, &list, device)?;
    s.set_link(Some(&link))?;
    s.sync(wire)?;
    Ok(s)
}

impl Session {
    /// A person who is only in memory, and has no passphrase.
    fn in_memory(log: &UserLog, list: &[(Vec<u8>, Vec<u8>)], device: DeviceKeys) -> Result<Self> {
        let _: KemSecret = keyring::open_user_key(log, &device)?;
        let db = Db::in_memory(|tx| {
            tx.set_meta("user", &log.id.0)?;
            for (n, (s, sig)) in (1u64..).zip(list) {
                tx.add_user_item(&log.id.0, n, s, sig)?;
            }
            Ok(())
        })?;
        let local = Key32::from_slice(&Zeroizing::new(rng::array::<32>())[..])?;
        Self::load(db, log.id, Some(local), device).map_err(|(_, e)| e)
    }
}
