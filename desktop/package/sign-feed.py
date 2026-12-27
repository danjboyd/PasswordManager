#!/usr/bin/env python3
"""Sign what an update feed offers, before both are published.

    sign-feed.py FEED.json FOLDER <SEED

FOLDER holds the files that the feed names. The key's 32-byte seed comes on
standard input, as 64 hexadecimal digits, and is never written anywhere. The
public half goes to standard error, for the manifest's updates.publicEDKey.
`sign-feed.py --public <SEED` prints only that. `sign-feed.py --test` checks this against gnustep-packager's test vector.
"""
import base64, hashlib, json, os, subprocess, sys, tempfile, threading

PRIVATE, PUBLIC = "302e020100300506032b657004220420", 12


def through_a_pipe(data):
    """A path that openssl can read `data` from, without a file."""
    if os.name == "nt":
        # No such paths there. Only tests sign on Windows, with a key for once.
        if os.environ.get("VAULT_THROWAWAY_KEY") != "yes":
            sys.exit("sign-feed.py: sign real releases on Linux")
        r, path = tempfile.mkstemp()
        os.write(r, data)
        return r, path
    r, w = os.pipe()

    def write():
        with os.fdopen(w, "wb") as f:
            f.write(data)
    threading.Thread(target=write).start()
    return r, f"/dev/fd/{r}"


def openssl(seed, *arguments, message=None):
    r, path = through_a_pipe(bytes.fromhex(PRIVATE) + seed)
    try:
        return subprocess.run(["openssl", *arguments, "-inkey" if message else "-in", path, "-keyform" if message else "-inform", "DER",
                               *(["-in", message] if message else [])], check=True, capture_output=True,
                              pass_fds=[] if os.name == "nt" else [r]).stdout
    finally:
        os.close(r)
        if os.name == "nt":
            os.remove(path)


def public(seed):
    return base64.b64encode(openssl(seed, "pkey", "-pubout", "-outform", "DER")[PUBLIC:]).decode()


def sign(seed, path):
    return base64.b64encode(openssl(seed, "pkeyutl", "-sign", "-rawin", message=path)).decode()


def sign_words(seed, words, folder):
    # openssl wants a file it can measure. This one isn't secret.
    path = os.path.join(folder, ".to-sign")
    with open(path, "wb") as f:
        f.write(words)
    try:
        return sign(seed, path)
    finally:
        os.remove(path)


def message(package, version, channel, platform, sha256):
    parts = ["gnustep-packager-update-v1", package, version, channel, platform, sha256]
    if any(not p or "\n" in p for p in parts):
        sys.exit("sign-feed.py: the feed lacks a part that must be signed")
    return "\n".join(parts).encode()


def test():
    seed = b"gnustep-packager test key, never"
    with tempfile.TemporaryDirectory() as d:
        path = os.path.join(d, "asset")
        with open(path, "wb") as f:
            f.write(b"not really an installer")
        sha = hashlib.sha256(b"not really an installer").hexdigest()
        assert public(seed) == "Ll6BcPIwCiJWeu8fUhAG52rU62luKpZdTNsdJBfgxIs="
        assert sign(seed, path) == "OontQOUseqhwI8bs9WutMZpDP8CsAJ7VAmIO0CC3B40C29NAXAk7mHaLJVtbDOQxK+tUxuneXomb1b8VAoQ7Bw=="
        m = message("com.example.MyGNUstepApp", "1.2.3", "stable", "windows-x64", sha)
        assert sign_words(seed, m, d) == "OznddanxdN2fuBl7/hJlwqj+rFthQ+ItcaDcH25RKtjymCuDudMpn+23Ynocc+6d8im05LYjMhCWnaGyK39+BA=="
    print("sign-feed.py: the test vector fits")


def main():
    if sys.argv[1:] == ["--test"]:
        return test()
    if len(sys.argv) != 3 and sys.argv[1:] != ["--public"]:
        sys.exit(__doc__)
    seed = bytes.fromhex(sys.stdin.read().strip())
    if len(seed) != 32:
        sys.exit("sign-feed.py: the seed is 32 bytes, as 64 hexadecimal digits")
    if len(sys.argv) == 2:
        return print(public(seed))
    path, folder = sys.argv[1:]
    with open(path, encoding="utf-8-sig") as f:
        feed = json.load(f)
    for release in feed["releases"]:
        for asset in release["assets"]:
            if os.path.basename(asset["name"]) != asset["name"]:
                sys.exit("sign-feed.py: a file name with a folder in it")
            file = os.path.join(folder, asset["name"])
            with open(file, "rb") as f:
                sha = hashlib.file_digest(f, "sha256").hexdigest()
            if sha != asset["sha256"].lower():
                sys.exit(f"sign-feed.py: {asset['name']} isn't the file the feed was made for")
            asset["edSignature"] = sign(seed, file)
            asset["versionSignature"] = sign_words(seed, message(
                feed["package"]["id"], release["version"], feed.get("channel") or "stable", asset["platform"], sha), folder)
    with open(path + ".new", "w", encoding="utf-8") as f:
        json.dump(feed, f, indent=2)
    os.replace(path + ".new", path)
    print("public key:", public(seed), file=sys.stderr)


main()
