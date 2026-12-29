//! A copied picture, such as a screenshot of a QR code, as the program that
//! has it gives it. arboard would bring 18 more libraries to decode it.
use zeroize::Zeroizing;

/// No larger picture is fetched.
#[cfg(target_os = "linux")]
const MOST: usize = 64 << 20;

/// The picture on the clipboard: a PNG file on Linux, a BMP file on Windows.
/// None without one.
#[must_use]
#[cfg(target_os = "linux")]
pub fn picture() -> Option<Zeroizing<Vec<u8>>> {
    // Some programs answer with their text, whatever is asked for.
    fetched().filter(|p| p.starts_with(b"\x89PNG\r\n\x1a\n"))
}

#[cfg(target_os = "linux")]
fn fetched() -> Option<Zeroizing<Vec<u8>>> {
    use std::io::Read;
    use wl_clipboard_rs::paste::{ClipboardType, Error, MimeType, Seat, get_contents};
    if std::env::var_os("WAYLAND_DISPLAY").is_some() {
        let kind = MimeType::Specific("image/png");
        match get_contents(ClipboardType::Regular, Seat::Unspecified, kind) {
            Ok((pipe, _)) => {
                let mut all = Zeroizing::new(Vec::new());
                pipe.take(MOST as u64).read_to_end(&mut all).ok()?;
                return Some(all);
            }
            Err(Error::ClipboardEmpty | Error::NoMimeType | Error::NoSeats) => return None,
            // GNOME has no such protocol, but its X11 side has the clipboard.
            Err(_) => {}
        }
    }
    x11().ok().flatten()
}

#[cfg(target_os = "linux")]
fn x11() -> Result<Option<Zeroizing<Vec<u8>>>, Box<dyn std::error::Error>> {
    use std::time::{Duration, Instant};
    use x11rb::connection::Connection;
    use x11rb::protocol::Event;
    use x11rb::protocol::xproto::{
        AtomEnum, ConnectionExt, CreateWindowAux, EventMask, Property, WindowClass,
    };
    let (c, screen) = x11rb::connect(None)?;
    let root = c.setup().roots.get(screen).ok_or("no screen")?.root;
    let window = c.generate_id()?;
    let look = CreateWindowAux::new().event_mask(EventMask::PROPERTY_CHANGE);
    let kind = WindowClass::INPUT_OUTPUT;
    c.create_window(0, window, root, 0, 0, 1, 1, 0, kind, 0, &look)?;
    let atom = |name: &[u8]| -> Result<u32, Box<dyn std::error::Error>> {
        Ok(c.intern_atom(false, name)?.reply()?.atom)
    };
    let (clipboard, png) = (atom(b"CLIPBOARD")?, atom(b"image/png")?);
    let (here, parts) = (atom(b"VAULT_PICTURE")?, atom(b"INCR")?);
    c.convert_selection(window, clipboard, png, here, x11rb::CURRENT_TIME)?;
    c.flush()?;

    let mut all = Zeroizing::new(Vec::new());
    let mut in_parts = false;
    let mut until = Instant::now() + Duration::from_secs(2);
    loop {
        let Some(event) = c.poll_for_event()? else {
            if Instant::now() > until {
                return Ok(None);
            }
            std::thread::sleep(Duration::from_millis(2));
            continue;
        };
        let ready = match event {
            Event::SelectionNotify(e) if e.requestor == window => {
                if e.property == x11rb::NONE {
                    return Ok(None);
                }
                !in_parts
            }
            Event::PropertyNotify(e) => {
                in_parts && e.atom == here && e.state == Property::NEW_VALUE
            }
            _ => false,
        };
        if !ready {
            continue;
        }
        // Deleting it asks for the next part.
        let most = u32::try_from(MOST / 4)?;
        let part = c
            .get_property(true, window, here, AtomEnum::ANY, 0, most)?
            .reply()?;
        c.flush()?;
        until = Instant::now() + Duration::from_secs(2);
        if part.type_ == parts {
            in_parts = true;
            continue;
        }
        let end = part.value.is_empty() || !in_parts;
        all.extend_from_slice(&Zeroizing::new(part.value));
        if end {
            return Ok((!all.is_empty()).then_some(all));
        }
        if all.len() > MOST {
            return Ok(None);
        }
    }
}

/// The picture on the clipboard: a PNG file on Linux, a BMP file on Windows.
/// None without one.
#[must_use]
#[cfg(windows)]
pub fn picture() -> Option<Zeroizing<Vec<u8>>> {
    let all: Vec<u8> = clipboard_win::get_clipboard(clipboard_win::formats::Bitmap).ok()?;
    (!all.is_empty()).then(|| Zeroizing::new(all))
}

/// The Mac app asks the system itself.
#[must_use]
#[cfg(not(any(windows, target_os = "linux")))]
pub const fn picture() -> Option<Zeroizing<Vec<u8>>> {
    None
}
