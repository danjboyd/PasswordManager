//! The one door between Vault and cryptography.
//!
//! Everything comes from OpenVault's `crypto` crate, except Argon2id and
//! HMAC-SHA-512. Those two are thin wrappers over established libraries that
//! wait here until OpenVault's crate has them (see `DECISIONS.md`).

pub mod keys;
#[cfg(feature = "device")]
pub mod mac;
#[cfg(feature = "device")]
pub mod passphrase;

pub use crypto::aead::{NONCE_LEN, TAG_LEN};
pub use crypto::hash::{Hash, sha512_256};
pub use crypto::keys::Key32;
pub use crypto::shamir;
#[cfg(feature = "device")]
pub use crypto::sign::{
    DUAL_PUBLIC_LEN, DUAL_SIG_LEN, DualPublicKey, DualSignature, DualSigningKey, verify,
};
pub use crypto::{Error, Result, ct_eq, rng};
pub use memlock::LockedBuf;

/// XChaCha20-Poly1305 with a random nonce: `nonce(24) || ciphertext || tag(16)`.
///
/// # Errors
/// If the key is not 32 bytes.
pub fn seal(key: &[u8], aad: &[u8], plaintext: &[u8]) -> Result<Vec<u8>> {
    seal_with_nonce(key, &rng::array(), aad, plaintext)
}

/// [`seal`] with a chosen nonce. Only for making test vectors.
///
/// # Errors
/// As [`seal`].
pub fn seal_with_nonce(
    key: &[u8],
    nonce: &[u8; NONCE_LEN],
    aad: &[u8],
    plaintext: &[u8],
) -> Result<Vec<u8>> {
    let sealed = crypto::aead::seal(key, nonce, aad, plaintext)?;
    let mut out = Vec::with_capacity(NONCE_LEN.saturating_add(sealed.len()));
    out.extend_from_slice(nonce);
    out.extend_from_slice(&sealed);
    Ok(out)
}

/// What [`seal`] adds to a plaintext's length.
pub const SEAL_OVERHEAD: usize = NONCE_LEN + TAG_LEN;

/// Open a [`seal`]ed message into locked memory.
///
/// # Errors
/// [`Error::Decrypt`] if anything was changed.
pub fn open(key: &[u8], aad: &[u8], sealed: &[u8]) -> Result<LockedBuf> {
    let (nonce, body) = sealed.split_at_checked(NONCE_LEN).ok_or(Error::Decrypt)?;
    let nonce = nonce.try_into().map_err(|_| Error::Decrypt)?;
    crypto::aead::open_locked(key, nonce, aad, body)
}

/// Open a [`seal`]ed message into ordinary memory that is wiped on drop.
/// For entry summaries, which the list keeps open; never for secrets.
///
/// # Errors
/// [`Error::Decrypt`] if anything was changed.
pub fn open_unlocked(key: &[u8], aad: &[u8], sealed: &[u8]) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    let (nonce, body) = sealed.split_at_checked(NONCE_LEN).ok_or(Error::Decrypt)?;
    let nonce = nonce.try_into().map_err(|_| Error::Decrypt)?;
    crypto::aead::open_vec(key, nonce, aad, body)
}

/// HKDF-SHA-512 with an empty salt and a purpose label, into locked memory.
///
/// # Errors
/// If `len` is 0 or more than HKDF allows, or locked memory runs out.
pub fn derive(ikm: &[u8], label: &str, context: &[&[u8]], len: usize) -> Result<LockedBuf> {
    let mut info: Vec<&[u8]> = Vec::with_capacity(context.len().saturating_add(1));
    info.push(label.as_bytes());
    info.extend_from_slice(context);
    crypto::kdf::hkdf_sha512(b"", ikm, &info, len)
}

/// A short public value that shows two people hold the same key.
///
/// # Errors
/// If HKDF fails.
pub fn key_check(key: &[u8], label: &str) -> Result<[u8; 32]> {
    crypto::kcv::compute(key, label.as_bytes())
}

/// Zeroed locked memory.
///
/// # Errors
/// [`Error::Memory`] if it runs out, or `len` is 0.
pub fn locked(len: usize) -> Result<LockedBuf> {
    Ok(LockedBuf::new(len)?)
}

/// A copy of `bytes` in locked memory. The caller wipes its own.
///
/// # Errors
/// [`Error::Memory`] if it runs out, or `bytes` is empty.
pub fn locked_copy(bytes: &[u8]) -> Result<LockedBuf> {
    Ok(LockedBuf::from_slice(bytes)?)
}
