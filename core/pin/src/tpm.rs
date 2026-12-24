//! A TPM 2.0 through the kernel's own resource manager.
//!
//! The key is sealed under a primary key of the *null hierarchy*, whose seed
//! changes at a full restart. That isn't enough: a TPM that was told to prepare
//! for sleep keeps the seed when the power is cut instead. So the sealed object
//! is `stClear`, and all we keep of it is a saved context, which the TPM refuses
//! after every start that isn't waking from sleep. It counts wrong tries
//! (`noDA` is clear), and the TPM's own lockout then stops guessing.
//!
//! Every command that carries a secret runs in a session salted to that
//! primary key, with its parameters encrypted, so listening on the wires
//! between the TPM and the processor shows neither the PIN's key nor ours.

use std::str::FromStr as _;
use tss_esapi::attributes::{ObjectAttributesBuilder, SessionAttributesBuilder};
use tss_esapi::constants::response_code::Tss2ResponseCodeKind as Code;
use tss_esapi::constants::{PropertyTag, SessionType};
use tss_esapi::handles::{KeyHandle, ObjectHandle, SessionHandle};
use tss_esapi::interface_types::algorithm::{HashingAlgorithm, PublicAlgorithm};
use tss_esapi::interface_types::ecc::EccCurve;
use tss_esapi::interface_types::resource_handles::Hierarchy;
use tss_esapi::interface_types::session_handles::AuthSession;
use tss_esapi::structures::{
    Auth, Digest, EccPoint, KeyedHashScheme, Public, PublicBuilder, PublicEccParametersBuilder,
    PublicKeyedHashParameters, SensitiveData, SymmetricDefinition, SymmetricDefinitionObject,
};
use tss_esapi::tcti_ldr::TctiNameConf;
use tss_esapi::tss2_esys::TPMS_CONTEXT;
use tss_esapi::utils::TpmsContext;
use tss_esapi::{Context, Error};
use vault_crypto::LockedBuf;
use vault_store::session::pin::{Chip, ChipError};

/// At the lockout's pace, a million PINs must take a year or more.
const SLOWEST: u32 = 32;

/// The computer's TPM.
pub struct Tpm {
    ctx: Context,
    boot: Vec<u8>,
}

impl core::fmt::Debug for Tpm {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_struct("Tpm").finish_non_exhaustive()
    }
}

fn why(e: Error) -> ChipError {
    let Error::Tss2Error(code) = e else {
        return ChipError::Gone;
    };
    match code.kind() {
        Some(Code::AuthFail | Code::BadAuth) => ChipError::Wrong,
        Some(Code::Lockout) => ChipError::Tired,
        _ => ChipError::Gone,
    }
}

/// A primary key that only wraps others: ECC P-256, AES-128-CFB.
fn primary() -> tss_esapi::Result<Public> {
    let attributes = ObjectAttributesBuilder::new()
        .with_fixed_tpm(true)
        .with_fixed_parent(true)
        .with_sensitive_data_origin(true)
        .with_user_with_auth(true)
        .with_no_da(true)
        .with_restricted(true)
        .with_decrypt(true)
        .build()?;
    PublicBuilder::new()
        .with_public_algorithm(PublicAlgorithm::Ecc)
        .with_name_hashing_algorithm(HashingAlgorithm::Sha256)
        .with_object_attributes(attributes)
        .with_ecc_parameters(
            PublicEccParametersBuilder::new_restricted_decryption_key(
                SymmetricDefinitionObject::AES_128_CFB,
                EccCurve::NistP256,
            )
            .build()?,
        )
        .with_ecc_unique_identifier(EccPoint::default())
        .build()
}

/// Sealed data. Without `noDA`, wrong tries count towards the lockout.
fn sealed() -> tss_esapi::Result<Public> {
    let attributes = ObjectAttributesBuilder::new()
        .with_fixed_tpm(true)
        .with_st_clear(true)
        .with_fixed_parent(true)
        .with_user_with_auth(true)
        .build()?;
    PublicBuilder::new()
        .with_public_algorithm(PublicAlgorithm::KeyedHash)
        .with_name_hashing_algorithm(HashingAlgorithm::Sha256)
        .with_object_attributes(attributes)
        .with_keyed_hash_parameters(PublicKeyedHashParameters::new(KeyedHashScheme::Null))
        .with_keyed_hash_unique_identifier(Digest::default())
        .build()
}

/// Read what [`Chip::keep`] gave.
fn saved(kept: &[u8]) -> Option<TPMS_CONTEXT> {
    let (sequence, rest) = kept.split_first_chunk()?;
    let (handle, rest) = rest.split_first_chunk()?;
    let (hierarchy, blob) = rest.split_first_chunk()?;
    let mut c = TPMS_CONTEXT {
        sequence: u64::from_be_bytes(*sequence),
        savedHandle: u32::from_be_bytes(*handle),
        hierarchy: u32::from_be_bytes(*hierarchy),
        ..Default::default()
    };
    c.contextBlob.size = blob.len().try_into().ok()?;
    let room = c.contextBlob.buffer.get_mut(..blob.len())?;
    room.copy_from_slice(blob);
    Some(c)
}

impl Tpm {
    /// The one in this computer, if this user may use it and its lockout is
    /// strict enough for a short PIN.
    #[must_use]
    pub fn find() -> Option<Self> {
        // For the tests' software TPM. Not in what people install.
        #[cfg(debug_assertions)]
        if let Some(t) = std::env::var("VAULT_TPM").ok().filter(|t| !t.is_empty()) {
            let boot = std::env::var("VAULT_TPM_BOOT").unwrap_or_default();
            return Self::open(&t, boot.into_bytes());
        }
        let device = "/dev/tpmrm0";
        // The library prints complaints of its own if this fails, so look first.
        std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(device)
            .ok()?;
        let boot = std::fs::read("/proc/sys/kernel/random/boot_id").ok()?;
        Self::open(&format!("device:{device}"), boot)
    }

    /// One at `address`, as the tss2 libraries write it.
    #[must_use]
    pub fn open(address: &str, boot: Vec<u8>) -> Option<Self> {
        let mut ctx = Context::new(TctiNameConf::from_str(address).ok()?).ok()?;
        let mut limit = |p| ctx.get_tpm_property(p).ok().flatten();
        let (most, wait) = (
            limit(PropertyTag::MaxAuthFail)?,
            limit(PropertyTag::LockoutInterval)?,
        );
        // No waiting at all is how a TPM says that its lockout is off.
        (most > 0 && wait >= SLOWEST).then_some(Self { ctx, boot })
    }

    /// Run `f` with the primary key and a session salted to it, and leave
    /// nothing behind in the TPM.
    fn with<T>(
        &mut self,
        f: impl FnOnce(&mut Context, KeyHandle) -> tss_esapi::Result<T>,
    ) -> Result<T, ChipError> {
        let ctx = &mut self.ctx;
        let template = primary().map_err(why)?;
        let key = ctx
            .execute_with_nullauth_session(|c| {
                c.create_primary(Hierarchy::Null, template, None, None, None, None)
            })
            .map_err(why)?
            .key_handle;
        let session = Self::session(ctx, key);
        let done = match session {
            Ok(s) => {
                let done = ctx.execute_with_session(Some(s), |c| f(c, key));
                let _ = ctx.flush_context(SessionHandle::from(s).into());
                done
            }
            Err(e) => Err(e),
        };
        let _ = ctx.flush_context(ObjectHandle::from(key));
        done.map_err(why)
    }

    fn session(ctx: &mut Context, key: KeyHandle) -> tss_esapi::Result<AuthSession> {
        let s = ctx
            .start_auth_session(
                Some(key),
                None,
                None,
                SessionType::Hmac,
                SymmetricDefinition::AES_128_CFB,
                HashingAlgorithm::Sha256,
            )?
            .ok_or(Error::WrapperError(
                tss_esapi::WrapperErrorKind::WrongValueFromTpm,
            ))?;
        let (attributes, mask) = SessionAttributesBuilder::new()
            .with_decrypt(true)
            .with_encrypt(true)
            .build();
        if let Err(e) = ctx.tr_sess_set_attributes(s, attributes, mask) {
            let _ = ctx.flush_context(SessionHandle::from(s).into());
            return Err(e);
        }
        Ok(s)
    }
}

impl Chip for Tpm {
    fn boot(&self) -> Vec<u8> {
        self.boot.clone()
    }

    fn keep(&mut self, auth: &[u8], secret: &[u8]) -> Result<Vec<u8>, ChipError> {
        let auth = Auth::try_from(auth.to_vec()).map_err(why)?;
        let data = SensitiveData::try_from(secret.to_vec()).map_err(why)?;
        let template = sealed().map_err(why)?;
        // Only the context leaves here. With the wrapped object itself, someone
        // could load it again after a start.
        let saved = self.with(|c, key| {
            let made = c.create(key, template, Some(auth), Some(data), None, None)?;
            let object = ObjectHandle::from(c.load(key, made.out_private, made.out_public)?);
            let saved = c.execute_without_session(|c| c.context_save(object));
            let _ = c.flush_context(object);
            saved
        })?;
        let c = TPMS_CONTEXT::try_from(saved).map_err(why)?;
        let blob = c.contextBlob.buffer.get(..c.contextBlob.size.into());
        Ok([
            &c.sequence.to_be_bytes()[..],
            &c.savedHandle.to_be_bytes()[..],
            &c.hierarchy.to_be_bytes()[..],
            blob.ok_or(ChipError::Gone)?,
        ]
        .concat())
    }

    fn give(&mut self, auth: &[u8], kept: &[u8]) -> Result<LockedBuf, ChipError> {
        let saved = saved(kept).ok_or(ChipError::Gone)?;
        let saved = TpmsContext::try_from(saved).map_err(why)?;
        let auth = Auth::try_from(auth.to_vec()).map_err(why)?;
        let data = self.with(|c, _| {
            let object = c.execute_without_session(|c| c.context_load(saved))?;
            let got = c.tr_set_auth(object, auth).and_then(|()| c.unseal(object));
            let _ = c.flush_context(object);
            got
        })?;
        LockedBuf::from_slice(data.value()).map_err(|_| ChipError::Gone)
    }
}
