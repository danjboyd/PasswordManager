//! The page for people who scan a code without having the app.

/// It can't take a password, run anything or fetch anything.
#[test]
fn it_only_explains() {
    let page = include_str!("../open/index.html").to_lowercase();
    for bad in [
        "<script",
        "<form",
        "<input",
        "<textarea",
        "<iframe",
        "<img",
        "<link",
        "<a ",
        "http://",
        "https://",
        "url(",
        "@import",
        "javascript:",
        " onload",
        " onclick",
        "contenteditable",
    ] {
        assert!(!page.contains(bad), "{bad}");
    }
    assert!(page.contains("default-src 'none'") && page.contains("form-action 'none'"));
    assert!(page.contains("never asks for a password"));
}
