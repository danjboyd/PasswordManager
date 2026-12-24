//! What a device signs to join a server and to open a session with it.
//! See `format/SERVER.md`, section 2.

use vault_crypto::sha512_256;
use vault_model::{DeviceId, UserId};

/// Signs a session challenge.
pub const SESSION_LABEL: &str = "vault/session/v1";
/// Signs the use of an invitation.
pub const JOIN_LABEL: &str = "vault/join/v1";

/// What is signed to use an invitation.
#[must_use]
pub fn join_message(server: &[u8; 16], user: UserId, device: DeviceId, code: &[u8]) -> Vec<u8> {
    let code = sha512_256(&[b"vault/invitation/v1", code]);
    [&server[..], &user.0, &device.0, &code].concat()
}

/// What is signed to open a session. It names the server, so another server
/// can't pass its own challenge on.
#[must_use]
pub fn session_message(server: &[u8; 16], challenge: &[u8; 32], device: DeviceId) -> Vec<u8> {
    [&server[..], challenge, &device.0].concat()
}

/// Check a device's signature under one of the two labels above.
///
/// # Errors
/// [`crate::Fault::Forged`].
pub fn check(
    label: &str,
    message: &[u8],
    signature: &[u8],
    signing_key: &[u8],
) -> crate::Result<()> {
    crate::check_signature(signing_key, label, message, signature)
}
