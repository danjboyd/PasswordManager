use super::{Signer, Trouble, Zeroizing};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use windows::Security::Credentials::{
    KeyCredential, KeyCredentialCreationOption, KeyCredentialManager, KeyCredentialStatus as Status,
};
use windows::Security::Cryptography::CryptographicBuffer;
use windows::Win32::UI::WindowsAndMessaging::{FindWindowW, SetForegroundWindow};
use windows::core::{Array, HSTRING, w};

const NAME: &str = "io.github.danjboyd.Vault";

/// This computer's Windows Hello.
#[derive(Clone, Copy, Debug)]
pub struct Hello(());

fn why(s: Status) -> Trouble {
    match s {
        Status::UserCanceled | Status::UserPrefersPassword | Status::SecurityDeviceLocked => {
            Trouble::No
        }
        _ => Trouble::Gone,
    }
}

fn gone(_: windows::core::Error) -> Trouble {
    Trouble::Gone
}

/// Windows shows its question behind the window of an app like ours. While this
/// lives, the question is brought to the front once it's there.
struct InFront(Arc<AtomicBool>);

impl InFront {
    fn new() -> Self {
        let over = Arc::new(AtomicBool::new(false));
        let its = Arc::clone(&over);
        std::thread::spawn(move || {
            for _ in 0..100 {
                std::thread::sleep(Duration::from_millis(100));
                if its.load(Ordering::Relaxed) {
                    return;
                }
                // SAFETY: both take a window, or none, and touch no memory of ours.
                #[allow(unsafe_code)]
                let shown = unsafe {
                    FindWindowW(w!("Credential Dialog Xaml Host"), None)
                        .is_ok_and(|q| SetForegroundWindow(q).as_bool())
                };
                if shown {
                    return;
                }
            }
        });
        Self(over)
    }
}

impl Drop for InFront {
    fn drop(&mut self) {
        self.0.store(true, Ordering::Relaxed);
    }
}

impl Hello {
    /// Windows Hello, if it's set up for this person. Not for the main thread:
    /// Windows may take a moment.
    #[must_use]
    pub fn find() -> Option<Self> {
        KeyCredentialManager::IsSupportedAsync()
            .and_then(|q| q.join())
            .is_ok_and(|yes| yes)
            .then_some(Self(()))
    }

    /// Forget the key.
    pub fn forget(self) {
        // It opens nothing by itself, so it may also stay.
        let _ = KeyCredentialManager::DeleteAsync(&HSTRING::from(NAME)).and_then(|q| q.join());
    }

    fn key(new: bool) -> Result<KeyCredential, Trouble> {
        let name = HSTRING::from(NAME);
        let open = || {
            let r = KeyCredentialManager::OpenAsync(&name).and_then(|q| q.join());
            let r = r.map_err(gone)?;
            Ok::<_, Trouble>((r.Status().map_err(gone)?, r))
        };
        let (mut status, mut found) = open()?;
        if status == Status::NotFound && new {
            let only = KeyCredentialCreationOption::FailIfExists;
            found = KeyCredentialManager::RequestCreateAsync(&name, only)
                .and_then(|q| q.join())
                .map_err(gone)?;
            status = found.Status().map_err(gone)?;
        }
        if status != Status::Success {
            return Err(why(status));
        }
        found.Credential().map_err(gone)
    }
}

impl Signer for Hello {
    fn sign(&self, bytes: &[u8], new: bool) -> Result<Zeroizing<Vec<u8>>, Trouble> {
        let _front = InFront::new();
        let what = CryptographicBuffer::CreateFromByteArray(bytes).map_err(gone)?;
        let r = Self::key(new)?
            .RequestSignAsync(&what)
            .and_then(|q| q.join())
            .map_err(gone)?;
        let status = r.Status().map_err(gone)?;
        if status != Status::Success {
            return Err(why(status));
        }
        let mut out = Array::<u8>::new();
        let signed = r.Result().map_err(gone)?;
        CryptographicBuffer::CopyToByteArray(&signed, &mut out).map_err(gone)?;
        let copy = Zeroizing::new(out.to_vec());
        zeroize::Zeroize::zeroize(&mut *out);
        // Too short to be one.
        if copy.len() < 64 {
            Err(Trouble::Gone)
        } else {
            Ok(copy)
        }
    }
}
