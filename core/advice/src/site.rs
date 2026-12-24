//! Whether a login belongs to a web page, for filling it in.

use psl::{List, Psl as _};

/// The host in what a person typed or a browser gave: `mail.example` in
/// `https://Mail.Example:443/inbox`.
fn host(site: &str) -> String {
    let rest = site.trim();
    // Only at the start: an address may carry another one, as in
    // `bank.example/login?next=https://shop.example`.
    let rest = match rest.split_once("://") {
        Some((scheme, r)) if !scheme.contains(['/', '\\', '?', '#']) => r,
        _ => rest,
    };
    // Browsers take \ for /, so what comes after it isn't the host.
    let rest = rest.split(['/', '\\', '?', '#']).next().unwrap_or_default();
    let rest = rest.rsplit('@').next().unwrap_or_default();
    let host = match rest.strip_prefix('[') {
        Some(six) => six.split(']').next().unwrap_or_default(),
        None => rest.split(':').next().unwrap_or_default(),
    };
    host.strip_suffix('.').unwrap_or(host).to_lowercase()
}

/// The domain that one owner registered: `mail.example` for
/// `www.mail.example`, but `anna.github.io` for itself. Nothing for an
/// address in numbers or a name such as `router`.
fn registered(host: &str) -> Option<&[u8]> {
    if host.parse::<std::net::IpAddr>().is_ok() {
        return None;
    }
    let domain = List.domain(host.as_bytes())?;
    // An ending nobody has heard of could have several owners under it.
    domain.suffix().is_known().then(|| domain.as_bytes())
}

/// How well a login's site suits a page: best first, or nothing if it doesn't.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Suits {
    /// The same host.
    Exactly,
    /// Another host of the same owner's.
    SameOwner,
}

/// Whether to offer a login with this site on a page. Ports don't matter.
///
/// Anyone on the way can stand in for a public site that isn't encrypted, so
/// nothing is offered there. A router at home seldom is, and is asked by name.
#[must_use]
pub fn suits(site: &str, page: &str) -> Option<Suits> {
    let open = page
        .trim()
        .get(..7)
        .is_some_and(|s| s.eq_ignore_ascii_case("http://"));
    let (site, page) = (host(site), host(page));
    if open && registered(&page).is_some() {
        return None;
    }
    if site.is_empty() || page.is_empty() {
        return None;
    }
    if site == page {
        return Some(Suits::Exactly);
    }
    (registered(&site)? == registered(&page)?).then_some(Suits::SameOwner)
}

#[cfg(test)]
mod tests {
    use super::{Suits, suits};

    #[test]
    fn a_login_is_offered_to_its_owner_only() {
        let yes = Some(Suits::Exactly);
        let near = Some(Suits::SameOwner);
        for (site, page, want) in [
            ("bank.com", "https://bank.com/login?a=b", yes),
            ("https://Bank.com:8443/", "bank.com", yes),
            ("bank.com.", "https://bank.com", yes),
            ("bank.com", "https://www.bank.com", near),
            ("login.bank.co.uk", "https://www.bank.co.uk", near),
            ("router", "http://router/", yes),
            ("192.168.1.1", "http://192.168.1.1/", yes),
            ("[fe80::1]:80", "http://[fe80::1]/x", yes),
            // Someone else's.
            ("bank.com", "https://bank.com.evil.net", None),
            ("bank.com", "https://notbank.com", None),
            ("bank.com", "https://bank.com@evil.net/", None),
            ("bank.com", "https://evil.net/bank.com", None),
            ("bank.com", "https://evil.net\\@bank.com", None),
            ("bank.com", "https://evil.net/?x=://bank.com", None),
            (
                "bank.com/login?next=https://evil.net/x",
                "https://evil.net/",
                None,
            ),
            (
                "bank.com/login?next=https://evil.net/x",
                "https://bank.com/",
                yes,
            ),
            ("bank.com#://evil.net", "https://evil.net/", None),
            ("bank.co.uk", "https://evil.co.uk", None),
            ("co.uk", "https://bank.co.uk", None),
            ("anna.github.io", "https://evil.github.io", None),
            ("github.io", "https://evil.github.io", None),
            ("192.168.1.1", "http://192.168.1.2/", None),
            ("1.1.1.1", "http://2.1.1.1/", None),
            ("a.router", "http://b.router/", None),
            ("a.corp.internal", "http://b.corp.internal/", None),
            ("", "https://bank.com", None),
            ("", "", None),
            ("https://", "https:///", None),
        ] {
            assert_eq!(suits(site, page), want, "{site} on {page}");
            assert_eq!(suits(page, site), want, "{page} on {site}");
        }
        // Not encrypted.
        assert_eq!(suits("bank.com", "http://bank.com/"), None);
        assert_eq!(suits("bank.com", "HTTP://www.bank.com/"), None);
    }
}
