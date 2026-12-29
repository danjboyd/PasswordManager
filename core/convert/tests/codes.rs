//! One-time codes from other authenticators. Everything is invented.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)]
use std::path::Path;
use vault_convert::{Error, codes, csv, keepass};
use vault_crypto::passphrase::Cost;
use vault_model::{EntryId, Kind, field};
use vault_store::{Session, onetime, seal::secret_text};

/// As GNOME Authenticator writes it.
const GNOME: &str = "otpauth://totp/anna%40example%2Ecom?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Big%20Shop&algorithm=SHA1&digits=6&period=30\n\
otpauth://totp/bo?secret=GEZDGNBVGY3TQOJQ&issuer=Library&algorithm=SHA512&digits=8&period=60\n\
otpauth://hotp/anna?secret=MZXW6YTBOI&issuer=Bank&algorithm=SHA256&digits=7&counter=41\n\
otpauth://steam/anna?secret=MZXW6YTB&issuer=Games&algorithm=SHA1&digits=5&period=30";

fn new(dir: &Path) -> Session {
    Session::create(&dir.join("v.vault"), b"invented", "Test", Cost::MINIMUM).unwrap()
}

fn find(s: &Session, title: &str) -> EntryId {
    let mut all = s.list().into_iter();
    all.find(|l| l.summary.text(field::TITLE) == title)
        .unwrap()
        .id
}

fn bytes(field: u8, b: &[u8]) -> Vec<u8> {
    let mut v = vec![field << 3 | 2, u8::try_from(b.len()).unwrap()];
    v.extend(b);
    v
}

/// What one of Google Authenticator's QR codes says.
fn google(accounts: &[(&[u8], &str, &str, [u8; 4])], of: u8, index: u8) -> String {
    let mut all = Vec::new();
    for (secret, name, issuer, [hash, digits, kind, uses]) in accounts {
        let mut a = bytes(1, secret);
        a.extend(bytes(2, name.as_bytes()));
        a.extend(bytes(3, issuer.as_bytes()));
        a.extend([4 << 3, *hash, 5 << 3, *digits, 6 << 3, *kind, 7 << 3, *uses]);
        all.extend(bytes(1, &a));
    }
    all.extend([2 << 3, 1, 3 << 3, of, 4 << 3, index, 5 << 3, 99]);
    let letters = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::from("otpauth-migration://offline?data=");
    for three in all.chunks(3) {
        let n = (0..3).fold(0usize, |n, i| {
            n << 8 | usize::from(*three.get(i).unwrap_or(&0))
        });
        for i in 0..4 {
            match (i <= three.len()).then(|| letters[n >> (18 - 6 * i) & 63]) {
                Some(b'+') => out.push_str("%2B"),
                Some(b'/') => out.push_str("%2F"),
                Some(c) => out.push(char::from(c)),
                None => out.push_str("%3D"),
            }
        }
    }
    out
}

#[test]
fn gnomes_file_comes_in_once() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    assert!(codes::is(GNOME.as_bytes()) && !codes::is(b"Title,Password\n"));
    let done = codes::read(GNOME).unwrap().import(&mut s).unwrap();
    assert_eq!((done.added, done.already), (3, 0));
    assert_eq!(done.notes.len(), 1, "{:?}", done.notes);
    assert!(done.notes[0].contains("1 code is of a kind"));

    let shop = s.entry(find(&s, "Big Shop")).unwrap();
    assert_eq!(shop.summary.kind(), Kind::Login);
    assert_eq!(shop.summary.text(field::USERNAME), "anna@example.com");
    assert!(shop.summary.has_code() && shop.secrets.get(field::PASSWORD).is_none());
    let code = |e: &vault_model::Entry, now| onetime::recipe(&e.secrets).unwrap().code(now);
    assert_eq!(code(&shop, 59).unwrap().digits.as_str(), "287082");

    // A code that counts goes on from the file's count, one use at a time.
    let bank = find(&s, "Bank");
    assert!(code(&s.entry(bank).unwrap(), 59).is_none());
    let r = onetime::recipe(&s.entry(bank).unwrap().secrets).unwrap();
    assert_eq!(s.next_code(bank).unwrap(), r.code_at(41));
    assert_eq!(s.next_code(bank).unwrap(), r.code_at(42));
    assert!(s.next_code(find(&s, "Library")).is_err());

    let again = codes::read(GNOME).unwrap().import(&mut s).unwrap();
    assert_eq!((again.added, again.already), (0, 3));
    assert_eq!(s.next_code(bank).unwrap(), r.code_at(43));

    // Files for others have the count as it stands now.
    let file = csv::write(&s).unwrap();
    assert!(str::from_utf8(&file).unwrap().contains("counter=44"));
    let file = keepass::write(&s, "a password").unwrap();
    let other = tempfile::tempdir().unwrap();
    let mut o = new(other.path());
    let v = o.default_vault().unwrap();
    keepass::read(&file, "a password", None, v)
        .unwrap()
        .import(&mut o)
        .unwrap();
    assert_eq!(o.next_code(find(&o, "Bank")).unwrap(), r.code_at(44));

    // Another code starts at its own count.
    s.edit(bank, |e| {
        let a = secret_text("otpauth://hotp/x?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ").unwrap();
        e.set(field::ONE_TIME_CODE, a);
    })
    .unwrap();
    assert_eq!(s.next_code(bank).unwrap().as_str(), "755224");
}

#[test]
fn googles_pictures_join_the_logins_they_belong_to() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    let v = s.default_vault().unwrap();
    let mut login = |title: &str, site: &str, user: &str| {
        s.add(v, |e| {
            e.set_kind(Kind::Login);
            e.set_text(field::TITLE, title);
            e.set_text(field::USERNAME, user);
            e.set_sites(&[site]);
            e.set(field::PASSWORD, secret_text("Invented-1").unwrap());
        })
        .unwrap()
        .entry
    };
    let shop = login(
        "Where I buy things",
        "www.bigshop.example",
        "Anna@example.com",
    );
    login("Library", "library.example", "someone else");
    login("Twice", "twice.example", "anna");
    login("Twice", "twice.example", "anna");

    let one = google(
        &[
            (
                b"12345678901234567890",
                "Big Shop:anna@example.com",
                "Big Shop",
                [1, 1, 2, 0],
            ),
            (b"another secret", "bo", "Library", [3, 2, 2, 0]),
            (b"md5 isn't ours", "bo", "Old", [4, 1, 2, 0]),
        ],
        2,
        0,
    );
    let two = google(
        &[
            (b"counting", "Bank:anna", "", [2, 1, 1, 5]),
            (b"which of the two?", "anna", "Twice", [1, 1, 2, 0]),
        ],
        2,
        1,
    );
    let done = codes::read(&one).unwrap().import(&mut s).unwrap();
    assert_eq!((done.added, done.already), (2, 0));
    let notes = done.notes.join("\n");
    assert!(
        notes.contains("“Where I buy things” is in that login"),
        "{notes}"
    );
    assert!(
        notes.contains("showed 2 QR codes, and one isn’t here"),
        "{notes}"
    );
    assert!(notes.contains("1 code is of a kind"), "{notes}");
    let e = s.entry(shop).unwrap();
    let r = onetime::recipe(&e.secrets).unwrap();
    assert_eq!(r.code(59).unwrap().digits.as_str(), "287082");
    assert!(e.secrets.get(field::PASSWORD).is_some());

    let done = codes::read(&format!("{one}\n{two}")).unwrap();
    assert_eq!(done.notes.len(), 1, "{:?}", done.notes);
    let done = done.import(&mut s).unwrap();
    assert_eq!((done.added, done.already), (2, 2));
    // Four logins, and codes for the library, the bank and one of two logins.
    assert_eq!(s.list().len(), 7);
    let bank = s.entry(find(&s, "Bank")).unwrap();
    assert_eq!(bank.summary.text(field::USERNAME), "anna");
    let r = onetime::recipe(&bank.secrets).unwrap();
    assert_eq!(r.moves, onetime::Moves::Count(5));
    let library = s
        .list()
        .iter()
        .filter(|l| l.summary.text(field::TITLE) == "Library")
        .count();
    assert_eq!(library, 2);
}

#[test]
fn what_isnt_one_is_refused() {
    let good = google(&[(b"secret", "a", "b", [1, 1, 2, 0])], 1, 0);
    assert_eq!(codes::read(&good).unwrap().codes.len(), 1);
    for n in 0..good.len() {
        // Cut short, it says so or gives a whole code, and never stops the app.
        let _ = codes::read(&good[..n]);
    }
    for bad in [
        "",
        "hello",
        "otpauth-migration://offline?data=",
        "otpauth-migration://offline?data=!!",
    ] {
        assert!(
            matches!(codes::read(bad), Err(Error::Unreadable(_))),
            "{bad}"
        );
    }
    let mixed =
        codes::read("\u{feff}otpauth://totp/a?secret=MZXW6YTB\r\n\r\nnonsense\r\n").unwrap();
    assert_eq!((mixed.codes.len(), mixed.notes.len()), (1, 1));
}

#[test]
fn a_picture_of_two_codes() {
    use qrcodegen::{QrCode, QrCodeEcc};
    let texts = [
        GNOME.lines().next().unwrap(),
        "otpauth-migration://offline?data=CgA",
    ];
    let codes = texts.map(|t| QrCode::encode_text(t, QrCodeEcc::Low).unwrap());
    let (width, height) = (700usize, 400usize);
    let mut grey = vec![240u8; width * height];
    for (n, c) in codes.iter().enumerate() {
        for y in 0..usize::try_from(c.size()).unwrap() * 4 {
            for x in 0..usize::try_from(c.size()).unwrap() * 4 {
                if c.get_module(i32::try_from(x / 4).unwrap(), i32::try_from(y / 4).unwrap()) {
                    grey[(y + 40) * width + x + 40 + n * 330] = 20;
                }
            }
        }
    }
    let read = codes::squares(&grey, width).unwrap();
    let mut read: Vec<&str> = read.lines().collect();
    read.sort_unstable();
    assert_eq!(read, [texts[1], texts[0]]);
    // The same from a BMP file, whose rows start at the bottom.
    let mut file = b"BM\0\0\0\0\0\0\0\0\x36\0\0\0\x28\0\0\0".to_vec();
    file.extend(u32::try_from(width).unwrap().to_le_bytes());
    file.extend(u32::try_from(height).unwrap().to_le_bytes());
    file.extend([1, 0, 24, 0]);
    file.extend([0; 24]);
    for row in grey.chunks(width).rev() {
        file.extend(row.iter().flat_map(|p| [*p; 3]));
    }
    let (points, wide) = codes::bitmap(&file).unwrap();
    assert!(points.as_slice() == grey && wide == width);
    file.truncate(file.len() - 1);
    assert!(codes::bitmap(&file).is_none());
    assert!(codes::squares(&[255; 10_000], 100).is_none());
    assert!(codes::squares(&[], 0).is_none() && codes::squares(&[0; 5], 9).is_none());
}

/// Our fuzzer made this picture. Its false corners keep the QR library busy for
/// half a minute, and larger ones for hours.
#[test]
fn a_picture_full_of_false_corners_is_given_up() {
    let grey = include_bytes!("data/false-corners");
    let start = std::time::Instant::now();
    assert!(codes::squares(&grey[2..], 111).is_none());
    assert!(start.elapsed().as_secs() < 10);
}

/// IDs depend on a key of the vault.
#[test]
fn an_id_tells_nothing_about_what_was_imported() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    let v = s.default_vault().unwrap();
    let file = "name,url,username,password\nInvented Shop,https://shop.example,anna,Sommer2019!\n";
    let read = || vault_convert::csv::read(file.as_bytes(), v).unwrap();
    assert_eq!(read().import(&mut s).unwrap().added, 1);
    let guess = read().drafts[0].id;
    let id = find(&s, "Invented Shop");
    assert_ne!(id, guess);
    assert_eq!(id, s.import_id(v, &guess.0).unwrap());
    assert_eq!(read().import(&mut s).unwrap().already, 1);
}

/// Entries that came in before that keep their IDs, and don't come in again.
#[test]
fn a_file_from_before_is_still_known() {
    let dir = tempfile::tempdir().unwrap();
    let mut s = new(dir.path());
    let v = s.default_vault().unwrap();
    let file = "name,username,password\nInvented Shop,anna,Invented-Word\n";
    let read = || vault_convert::csv::read(file.as_bytes(), v).unwrap();
    s.import(v, read().drafts).unwrap();
    let again = read().import(&mut s).unwrap();
    assert_eq!((again.added, again.already), (0, 1));
}
