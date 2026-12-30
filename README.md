# Vault

A password manager that keeps its vault on your own computer. "Vault" is a
working name.

**Don't keep real passwords in it yet.** It's early, and nobody outside the
project has reviewed it. See the release rules in [docs/SPEC.md](docs/SPEC.md).

| Part | Where |
| --- | --- |
| The core, in Rust: encryption, storage, merging, import and export | `core/` |
| The `vault` command | `cli/` |
| The server, on Arlen and PostgreSQL. It can't open anything it stores | `server/` |
| What every app shares, in Objective-C | `VaultKit/` |
| The Linux app: GNUstep, Trellis and the Cromatica theme | `desktop/` |
| The Mac app: AppKit, for macOS 26 | `mac/` |
| The iPhone app: SwiftUI, for iOS 26 | `apple/` |
| The written format and server protocol, test vectors and a separate reader in Python | `format/` |
| What we decided, and where that differs from the spec | [DECISIONS.md](DECISIONS.md) |

## Build the core and the command

```sh
cargo build -p vault
cargo test --workspace
target/debug/vault help
```

Some tests compare our files with KeePassXC's own command, so they need
`keepassxc` installed.

On Windows, PowerShell 5.1 and `cmd` change letters such as "ü" before a pipe gives them to the
command. What's typed when it asks is always right. Before piping, set it to UTF-8:

| Where | First |
| --- | --- |
| PowerShell | `$OutputEncoding = [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)` |
| cmd | `chcp 65001` |

## Build the Linux app

It needs clang, a GNUstep built for ARC, and a built
[Trellis](https://github.com/danjboyd/gnustep-trellis) checkout at the commit in
DECISIONS.md, with `.github/trellis-fields.patch` applied. Source `GNUstep.sh` first.

```sh
cargo build -p vault-ffi -p vault --features vault-ffi/tpm
make -C VaultKit check
make -C desktop TRELLIS=/path/to/gnustep-trellis
make -C desktop/Tests && desktop/Tests/watch.py
```

`watch.py` tests locking with the computer. It needs `dbus-daemon` and Python's
`dbus` and `gi`.

`desktop/Tests/quick.sh` is what a test build has to pass before anyone gets it. Everything
else, here and on GitHub, runs while it's in use. A version for other people waits for all of it.

Run `desktop/Vault.app/Vault -GSTheme /path/to/Cromatica.theme`. To try it apart
from your own vault, set `VAULT_FILE` to a new file name.

`--features vault-ffi/tpm` is for unlocking with a PIN. It needs `libtss2-dev`; leave it
out to build without. To use a PIN on Debian or Ubuntu, install `tpm-udev`, then an
administrator runs `sudo usermod -aG tss NAME`, and that person signs in again.

`desktop/package/` makes the installers: an AppImage and a Debian package. Each brings its
own GNUstep. `machine-test.sh` tries one on a clean machine. Nothing is published yet, and
neither is signed.

| | To install | To remove |
| --- | --- | --- |
| AppImage | Nothing: make it executable and start it | Delete the file |
| Debian package | `sudo apt install ./vault-app_*.deb` | `sudo apt remove vault-app` |

Removing the app leaves your vault, in `~/.local/share/Vault`.

## Build the Windows app

`.github/workflows/windows.yml` has every step, from an empty Windows machine to an MSI made
with gnustep-packager. `desktop/package/windows/` has its parts, and `try.ps1` installs it,
uses it and removes it. The MSI isn't signed, so Windows warns about it. It needs no
administrator, and removing it leaves your vault.

## Build the Mac and iPhone apps

These need Xcode 26. Both have only run on GitHub's machines: the Mac app on a Mac, the
iPhone app in Apple's simulator.

```sh
make -C mac              # mac/build/Vault.app, signed for this Mac only
make -C mac SIGN="Apple Development: …"   # the same with Touch ID and password filling
make -C mac pictures     # drives it and keeps pictures of its screens
make -C mac leftovers    # looks for names and passwords in its memory after locking
make -C mac many         # times it with 5,000 entries
xcodebuild test -project apple/Phone.xcodeproj -scheme Phone -destination 'name=iPhone 17'
```

`mac/package/` makes a disk image with gnustep-packager; `try.sh` installs it the way a person
does. It isn't signed by a registered developer, so another Mac refuses to open it at first.

## Build the server

See [server/README.md](server/README.md). It installs with one command on Debian, or in
containers.

## License

ISC. See [LICENSE](LICENSE). The parts it's built with keep their own licenses:
Cromatica, Trellis, GNUstep and Arlen are LGPL-2.1-or-later.
