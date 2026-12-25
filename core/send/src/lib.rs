//! Send to computer: shows one password on a computer that isn't yours.
//! `format/SERVER.md`, section 6, has the whole exchange. Nothing here touches a
//! network, a file or a clock, so that the page can use the same code.

use vault_crypto::keys::{KEM_PUBLIC_LEN, KemSecret, WRAP_OVERHEAD, check_public, seal_to};
use vault_crypto::{LockedBuf, locked, sha512_256};
use vault_model::pad;

/// The longest name and password together, in bytes.
pub const MOST: usize = 2048;
const HASH: &[u8] = b"vault/send-key/v1";
const LABEL: &[u8] = b"vault/send/v1";
/// The same words that passwords are made of.
const WORDS: &str = include_str!("../../store/src/words.txt");

/// What can go wrong.
#[derive(Debug)]
pub enum Error {
    /// That isn't a code from the page.
    NotACode,
    /// The server gave another key than the one the code names.
    WrongKey,
    /// The name and password are longer than [`MOST`].
    TooLarge,
    /// What arrived breaks the format.
    Malformed,
    /// Cryptography failed, or what arrived was changed.
    Crypto(vault_crypto::Error),
}

impl core::fmt::Display for Error {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        match self {
            Self::NotACode => f.write_str("that isn't a code from a server's /get page"),
            Self::WrongKey => f.write_str(
                "the server answered for another computer than the one with this code, so \
                 nothing was sent",
            ),
            Self::TooLarge => f.write_str("that password is too long to send"),
            Self::Malformed => f.write_str("what arrived can't be read"),
            Self::Crypto(e) => write!(f, "{e}"),
        }
    }
}

impl std::error::Error for Error {}

impl From<vault_crypto::Error> for Error {
    fn from(e: vault_crypto::Error) -> Self {
        Self::Crypto(e)
    }
}

/// Result alias for this crate.
pub type Result<T> = core::result::Result<T, Error>;

/// What the page shows: which server, which send, and which key. None of it is secret.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Code {
    /// The server's address, such as `https://passwords.example`.
    pub address: String,
    /// The server's ID for this send.
    pub id: [u8; 16],
    /// The hash of the page's one-time key.
    pub hash: [u8; 32],
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn unhex<const N: usize>(text: &str) -> Option<[u8; N]> {
    let digits = text.as_bytes();
    if digits.len() != N.checked_mul(2)? || !digits.iter().all(u8::is_ascii_hexdigit) {
        return None;
    }
    let mut out = [0; N];
    for (o, two) in out.iter_mut().zip(digits.chunks(2)) {
        *o = u8::from_str_radix(core::str::from_utf8(two).ok()?, 16).ok()?;
    }
    Some(out)
}

impl Code {
    /// The part of the link after `#`: `address/ID.HASH`, without `https://`.
    #[must_use]
    pub fn text(&self) -> String {
        let at = self.address.strip_prefix("https://");
        format!(
            "{}/{}.{}",
            at.unwrap_or(&self.address),
            hex(&self.id),
            hex(&self.hash)
        )
    }

    /// Read a link, or only the part after its `#`.
    ///
    /// # Errors
    /// [`Error::NotACode`].
    pub fn read(text: &str) -> Result<Self> {
        let text = text.trim();
        let text = text.split_once('#').map_or(text, |(_, after)| after);
        let read = || {
            let (at, rest) = text.rsplit_once('/')?;
            let (id, hash) = rest.split_once('.')?;
            let plain = |c: char| c.is_ascii_alphanumeric() || ".-:[]/".contains(c);
            let (scheme, at) = match at.strip_prefix("http://") {
                Some(at) => ("http", at),
                None => ("https", at.strip_prefix("https://").unwrap_or(at)),
            };
            if at.is_empty() || at.starts_with('/') || at.contains("://") || !at.chars().all(plain)
            {
                return None;
            }
            Some(Self {
                address: format!("{scheme}://{at}"),
                id: unhex(id)?,
                hash: unhex(hash)?,
            })
        };
        read().ok_or(Error::NotACode)
    }

    /// Two words that both screens show, such as *Maple 47*. They catch a
    /// mistake, such as scanning the wrong screen; the hash catches a lie.
    #[must_use]
    pub fn words(&self) -> String {
        let [a, b, c, d, ..] = self.hash;
        let word = usize::from(u16::from_be_bytes([a, b]) % 2048);
        let word = WORDS.lines().nth(word).unwrap_or_default();
        let number = u16::from_be_bytes([c, d]) % 90 + 10;
        let (first, rest) = word.split_at_checked(1).unwrap_or_default();
        format!("{}{rest} {number}", first.to_ascii_uppercase())
    }

    /// Check the key that the server gave against the code, then seal one name
    /// and password to it.
    ///
    /// # Errors
    /// [`Error::WrongKey`] or [`Error::TooLarge`].
    pub fn seal(&self, key: &[u8], username: &[u8], password: &[u8]) -> Result<Vec<u8>> {
        self.check(key)?;
        let len = username.len().saturating_add(password.len());
        if len > MOST {
            return Err(Error::TooLarge);
        }
        // How long the name is, the name, the password, and padding.
        let count = u16::try_from(username.len()).map_err(|_| Error::TooLarge)?;
        let mut plain = locked(pad::padded_len(len.saturating_add(2)))?;
        let all = [&count.to_be_bytes()[..], username, password, &[0x80]];
        for (slot, b) in plain
            .as_mut_slice()
            .iter_mut()
            .zip(all.into_iter().flatten())
        {
            *slot = *b;
        }
        Ok(seal_to(key, &self.context(), plain.as_slice())?)
    }

    /// Whether this is the key that the code names.
    ///
    /// # Errors
    /// [`Error::WrongKey`].
    pub fn check(&self, key: &[u8]) -> Result<()> {
        if key.len() != KEM_PUBLIC_LEN || hash(key) != self.hash {
            return Err(Error::WrongKey);
        }
        check_public(key).map_err(|_| Error::WrongKey)
    }

    fn context(&self) -> Vec<u8> {
        [LABEL, &self.id, &self.hash].concat()
    }
}

fn hash(key: &[u8]) -> [u8; 32] {
    sha512_256(&[HASH, key])
}

/// The page's side: a key that's used once and never stored.
#[derive(Debug)]
pub struct Page {
    secret: KemSecret,
    public: Vec<u8>,
}

impl Page {
    /// Make the key.
    ///
    /// # Errors
    /// If memory or random numbers run out.
    pub fn new() -> Result<Self> {
        let secret = KemSecret::generate()?;
        Ok(Self {
            public: secret.public()?,
            secret,
        })
    }

    /// What to give the server.
    #[must_use]
    pub fn key(&self) -> &[u8] {
        &self.public
    }

    /// What to show, once the server has said what it calls this send.
    #[must_use]
    pub fn code(&self, address: &str, id: [u8; 16]) -> Code {
        Code {
            address: address.to_owned(),
            id,
            hash: hash(&self.public),
        }
    }

    /// Open what arrived for `code`.
    ///
    /// # Errors
    /// [`Error::Crypto`] if it was changed or meant for another page, or
    /// [`Error::Malformed`].
    pub fn open(self, code: &Code, sealed: &[u8]) -> Result<Shown> {
        let most = pad::padded_len(MOST.saturating_add(2));
        if sealed.len() > most.saturating_add(WRAP_OVERHEAD) {
            return Err(Error::Malformed);
        }
        let plain = self.secret.open(&code.context(), sealed)?;
        let bytes = plain.as_slice();
        let end = pad::content_len(bytes).map_err(|_| Error::Malformed)?;
        let read = || {
            let (count, rest) = bytes.get(..end)?.split_first_chunk::<2>()?;
            let count = usize::from(u16::from_be_bytes(*count));
            let (name, password) = rest.split_at_checked(count)?;
            core::str::from_utf8(name).ok()?;
            core::str::from_utf8(password).ok()?;
            Some(count.saturating_add(2))
        };
        let middle = read().ok_or(Error::Malformed)?;
        Ok(Shown { plain, middle, end })
    }
}

/// What the page shows for a minute. Wiped when dropped.
pub struct Shown {
    plain: LockedBuf,
    middle: usize,
    end: usize,
}

impl core::fmt::Debug for Shown {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("Shown")
    }
}

impl Shown {
    fn part(&self, from: usize, to: usize) -> &str {
        let part = self.plain.as_slice().get(from..to).unwrap_or_default();
        core::str::from_utf8(part).unwrap_or_default()
    }

    /// The username, which may be empty.
    #[must_use]
    pub fn username(&self) -> &str {
        self.part(2, self.middle)
    }

    /// The password.
    #[must_use]
    pub fn password(&self) -> &str {
        self.part(self.middle, self.end)
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used, clippy::indexing_slicing)]
mod tests {
    use super::*;

    const AT: &str = "https://passwords.example";

    #[test]
    fn one_password_goes_to_the_page_with_the_code() {
        let page = Page::new().unwrap();
        let code = page.code(AT, [7; 16]);
        let link = format!("https://app.example/send#{}", code.text());
        let read = Code::read(&link).unwrap();
        assert_eq!(read, code);
        assert_eq!(read.words(), code.words());
        let sealed = read
            .seal(page.key(), b"ada", "pässword".as_bytes())
            .unwrap();
        // Its size says nothing about a usual one.
        let long = read.seal(page.key(), b"ada.lovelace@example", &[b'x'; 60]);
        assert_eq!(sealed.len(), long.unwrap().len());
        let shown = page.open(&code, &sealed).unwrap();
        assert_eq!((shown.username(), shown.password()), ("ada", "pässword"));
        assert_eq!(format!("{shown:?}"), "Shown");
    }

    #[test]
    fn nothing_goes_to_another_key_or_opens_elsewhere() {
        let (page, other) = (Page::new().unwrap(), Page::new().unwrap());
        let code = page.code(AT, [7; 16]);
        let no = code.seal(other.key(), b"", b"x");
        assert!(matches!(no, Err(Error::WrongKey)));
        assert!(matches!(code.seal(&[], b"", b"x"), Err(Error::WrongKey)));
        let big = vec![b'x'; MOST + 1];
        assert!(matches!(
            code.seal(page.key(), b"", &big),
            Err(Error::TooLarge)
        ));
        assert!(code.seal(page.key(), b"", &big[1..]).is_ok());
        // Replayed as another send, or changed, it doesn't open.
        let sealed = code.seal(page.key(), b"", b"x").unwrap();
        let again = Code {
            id: [8; 16],
            ..code.clone()
        };
        assert!(page.open(&again, &sealed).is_err());
        let page = Page::new().unwrap();
        let code = page.code(AT, [7; 16]);
        let mut sealed = code.seal(page.key(), b"", b"x").unwrap();
        sealed[40] ^= 1;
        assert!(page.open(&code, &sealed).is_err());
    }

    #[test]
    fn only_codes_are_read() {
        let id = "07".repeat(16);
        let hash = "0a".repeat(32);
        assert!(Code::read(&format!("x.example/{id}.{hash}")).is_ok());
        assert_eq!(
            Code::read(&format!("http://127.0.0.1:80/{id}.{hash}"))
                .unwrap()
                .address,
            "http://127.0.0.1:80"
        );
        for bad in [
            String::new(),
            format!("https://https://x.example/{id}.{hash}"),
            format!("ftp://x.example/{id}.{hash}"),
            format!("https:///{id}.{hash}"),
            "https://x.example/get".into(),
            format!("/{id}.{hash}"),
            format!("x.example/{id}.{hash}00"),
            format!("x.example/{id}{hash}"),
            format!("x@y/{id}.{hash}"),
            format!("x.example/+7{}.{hash}", &id[2..]),
            format!("x.example/é{}.{hash}", &id[2..]),
        ] {
            assert!(matches!(Code::read(&bad), Err(Error::NotACode)), "{bad}");
        }
    }
}
