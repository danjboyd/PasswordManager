# Decisions

The build spec is [docs/SPEC.md](docs/SPEC.md). Where this file records an
owner decision that differs from the spec, this file wins.

## Decided by the owner, December 23, 2026

- **Milestone order.** The core may start once the M0 proofs it depends on are
  done. The Windows, Mac and iPhone proofs run as machines become available.
  A milestone still passes only when its own acceptance criteria are met.
- **Repository.** Public from the start, under `danjboyd` on GitHub.
- **Installers.** All three desktop apps are packaged with
  [gnustep-packager](https://github.com/danjboyd/gnustep-packager): an AppImage
  for Linux, an MSI for Windows and a DMG for macOS. The spec also asks for a
  Debian package of the Linux app; that is on hold unless the owner asks for
  it. The server's packages are not affected.
  The Linux and Windows installers bundle gnustep-cli's patched GNUstep
  libraries and the Cromatica theme with its fonts. The Mac app uses neither.
- **Desktop UI.** 100% of the desktop UI is built with
  [Trellis](https://github.com/danjboyd/gnustep-trellis): every window, sheet
  and dialog, including the header, list and entry card. This replaces the
  spec's plan for native list, card and header views. We read "desktop" as the
  Linux, Windows and Mac apps; the iPhone app stays SwiftUI, as the spec says.
- **Fixing UI problems at the right layer.** When Trellis or Cromatica's Trellis
  pack doesn't give the UI we want, we fix the cause where it belongs, and don't
  work around it with hand-built views:

  | Problem | Fix it in |
  | --- | --- |
  | How something is drawn: colours, surfaces, shapes, standard controls | Cromatica theme |
  | How a Trellis role or component looks or is spaced under Cromatica | Cromatica's Trellis pack |
  | Layout, binding, or an element or behaviour Trellis lacks | Trellis |
  | Something only this app needs | This app, as a Trellis component |

  Another project's agent makes the change there. Any temporary workaround here
  is listed in this file with a link to the fix it waits for.
- **Profiling.** The GNUstep app is checked for leaks, hangs and slow paths with
  [Performance Dashboard](https://github.com/danjboyd/gnustep-performance-dashboard),
  using invented data only.

The owner also accepted these five additions to the spec:

1. **Restored servers.** A vault owner signs a "restored" statement that starts
   a new stretch of the log. Devices accept renumbered changes only after that
   statement. A log hash mismatch without one still stops syncing.
2. **Changes made under an old vault key.** If the server refuses a queued
   change because the vault key has moved on, the device re-encrypts and
   re-signs it as a new revision. It keeps the original until the server
   accepts the replacement. The format must say how this affects the author's
   running count and header chain.
3. **Merges.** A device shows a merged result locally. It writes a merged
   revision only when someone next edits the entry or picks a password.
4. **Membership.** Membership statements share the vault's numbered log with
   revisions, and the log hash covers both.
5. **Missing primitives.** Argon2id and HMAC-SHA-512 are added to OpenVault's
   `crypto` crate from established libraries, not written here. So is a second
   provider, if iOS or WebAssembly needs one.

## Pinned tools

| Tool | Version |
| --- | --- |
| GNUstep | gnustep-cli v0.1.16, patched variant |
| Trellis | v0.14.9, commit 67a41d4d |
| gnustep-packager | v0.1.37 |
| Performance Dashboard | v0.1.16 |
| Cromatica | [danjboyd/cromatica-theme](https://github.com/danjboyd/cromatica-theme) v0.1.8, commit 52d14fb5 |

Set `GNUSTEP_CONFIG_FILE` to the toolchain's own `GNUstep.conf` when running an
app. Without it, GNUstep can't find its display backend. The AppImage needs the
same care.

## Open

These follow the spec's recommendations behind a clear seam until the owner
decides. The numbers match the spec's Open table.

| # | Decision | Building for now |
| --- | --- | --- |
| 1 | Name and domain | "Vault" as a working name. The `vault` command clashes with HashiCorp's and must change before release. |
| 2 | Entry kinds | Login, Wi-Fi, card and note |
| 3 | macOS approach | Cocoa, with Cromatica in the content only |
| 4 | Phone header and tab bar | Cromatica versions first, Apple's bars as the fallback |
| 5 | Windows unlock | Passphrase after each start, then Windows Hello |
| 6 | Licence | ISC |
| 7 | Browser filling | After version 1 |
| 8 | Passkeys | Field reserved in the format |
| 9 | Oldest iOS and macOS | 26 |

## M0 proofs

| Assumption | Result |
| --- | --- |
| `crypto` builds for Linux | **Yes.** OpenVault 83af9b7 (now e1a5863) with Rust 1.98.1 on Debian 13: `crypto` and `memlock` build and pass their tests. |
| Its needed parts build for WebAssembly | **Not as it stands.** `aws-lc-rs` needs a C library that `wasm32-unknown-unknown` doesn't have. X-Wing, XChaCha20-Poly1305, HKDF-SHA-512 and SHA-512/256 do compile there from the RustCrypto crates (compiled only, not run). Fallback: the spec's second provider, asked of OpenVault, needed by M4. |
| `crypto` builds for iOS | **Not known.** `aws-lc-sys` needs Apple's `xcrun`, so this waits for a Mac. |
| The other M0 proofs | Not run yet. They need Windows, a Mac, an iPhone or a server. |

## Choices made while building

These go beyond the spec's text. Each is in [the format](format/FORMAT.md) and
open to change until the first release.

- **Device and vault IDs** are the start of a hash, not random: a device's of its
  public keys, a vault's of its creating statement. Nobody can then claim another's
  ID. Entry and revision IDs are random, as the spec says.
- **A header's hash leaves out its signature,** so old signatures could be dropped
  later without breaking the chains.
- **An entry's Seen list is inside its encrypted summary,** so the server can't
  tell which device changed which field.
- **Fields other than passwords, card numbers and one-time codes** keep 5 earlier
  values, and only ones that lost to another device's change.
- **Argon2id and HMAC-SHA-512** sit in `core/crypto-use` as thin wrappers until
  OpenVault's crate has them (addition 5).
- **Generated passwords** are four words from BIP 39's list of 2,048 and a
  two-digit number, such as `Velvet-Summit-Raven-Piano-83`: 50.5 bits. The spec's
  example shows three words, which with a number would be under its own 50-bit
  minimum.
- **Importing a file twice** adds nothing, because an entry's ID is a hash of the
  vault, the KeePass entry's own ID, or a CSV row. An entry deleted here stays
  deleted.
- **KeePass's recycle bin** isn't imported; the report says how many entries it held.
- **What KeePass has no field for** (Wi-Fi, cards) goes out as named extra fields and
  is recognised on the way back.
- **While converting,** passwords pass through the `keepass` and `csv` crates' own
  memory, which isn't locked. The command and app hold them only that long.
- **Two exceptions to the dependency policy:** `chrono` is unmaintained, with no known
  flaw, and comes with `keepass`. Two Windows clipboard crates use the BSL-1.0
  licence, which is as permissive as ours.

## Measurements

On iep-agent3 (8 cores, Debian 13, release build), with invented data in memory
rather than on disk: `cargo run --release -p vault-store --example measure`.

| What | Result |
| --- | --- |
| 5,000 entries, one revision each | 24 MB file |
| 5,000 entries, ten revisions each | 239 MB file with old contents; 186 MB saved copy with every header and only current contents |
| Unlock with those 50,000 revisions, after Argon2id | 0.09 s (goal: under 1 s) |
| List, sort and search 5,000 entries | 3 ms (goal: under 50 ms) |
| Check all 50,000 signatures | 6.4 s |

The spec estimated 170 MB of headers. The real figure is about 180 MB, and 3,373
bytes of each revision are its paired signature.

**Can old headers be condensed?** Yes, and the format already allows for it, since
no hash covers a signature. *Recommended, waiting for the owner:* an owner's device
signs the log number and log hash from time to time, and signatures below that
point may then be left out. The same vault would need about 21 MB. The cost is that
a new device trusts that one signature for older history, where today it checks
each author's own. Nothing is built, and nothing needs it before M3.

## Desktop app (Dec 23, 2026)

- **One-time codes** follow RFC 6238, which the spec needs but doesn't name. The
  HMAC comes from aws-lc-rs, so there's no new library. SHA-1, SHA-256 and SHA-512
  with 6 to 8 digits are known. Steam's and counter-based codes aren't, and the app
  says so rather than show a wrong one. Copying copies the code, never its secret.
- **The first screen** offers **Join my other computer** instead of the spec's
  **Connect to a server**, because a new vault can connect at any time from its
  settings. It also offers **Use a saved copy**.
- **Settings are cards** beside the list, like entries, not a window of their own:
  **Server and computers**, and **Locking and passphrase**. **Health** is one too.
- **Password strength** comes from `zxcvbn`, a Rust port of the well-known estimator.
  It adds 11 crates, all plain Rust with no network or files. Only passwords people
  type get advice; ours are strong by construction. Health calls a password weak below
  3 of 4, and old after three years.
- **Recovery codes are named by their first four letters**, so that two on paper can
  be told apart. The name is encrypted, and 140 random bits remain.
- **Locking with the computer** (`VTWatch`) uses systemd-logind for sleep, the screen
  lock and user switching, and the desktop's screen saver signal. libdbus is loaded
  only if it's there. The settings card names only what this computer really reports.
- **Everything works without a mouse.** F10 opens the app menu, and Tab goes round the
  search field, **Add** and the card. When the card is made anew, the keyboard goes back to the same place on it. Return presses what has the
  focus, or copies the password when that is the search field.
- **Printing the recovery code** hands it to the computer's own `lp`, through a pipe and not
  a file. **Print it** only shows where there is one. The printing system may keep a job
  for a day where only administrators can read it. Paper by hand avoids that.
  On Windows it goes to the default printer, as plain lines of text. One that makes files asks
  for a name first, and then the code is in that file.
- **File panels** are GNUstep's own, drawn by the theme. Everything else on screen
  is a Trellis file in `desktop/Screens`.
- **Only web addresses open.** A site that isn't http or https has no open button,
  because an imported file could name anything.

## Sync and the server (Dec 23, 2026)

- **One set of checks.** The server calls `core/verify` through `server/check`, the
  same Rust that devices use. The Arlen part stores, orders and answers.
- **One request for a vault's log.** The spec's separate requests for revisions and
  statements are one, `POST /vaults/{id}/log`, because their order matters.
- **Pairing needs no invitation,** since a device already in the vault vouches for it.
- **One kind of code.** Pairing uses a 100-bit code whether it's typed or, later, shown
  as a QR code.
- **A new device connects before it can check a self-signed certificate.** The answer
  from the other device names the right one, so a false one is caught.
- **A removed device's unsent changes** stop counting as soon as the vault has new
  keys. FORMAT.md section 7 has the rule.
- **Restoring a backup** needs an owner's word on one device. Every device then sends
  again what the server lost.
- **The network client** is `ureq` over `rustls` with aws-lc-rs. It's in `core/sync`, so
  the rest of the core still has no network code.
- **Back with the recovery code.** Opening a vault with its code makes a new device
  and forgets the server. `vault reconnect` signs in with the code, which the server
  already knows as a device, and adds the new one. Devices added on both sides are
  joined. If a device was *removed* here while the server's list also changed, it
  stops and says so, because dropping a removal in silence would let that device in.
- **A new computer with nothing but the recovery code** can fetch everything from the
  server (`vault recover`). The server knows the code's public keys, so it could make up a
  person who holds them and collect what's saved next. So a code signs whose it is when it's
  made, and nothing is fetched without that. What it can't show is whether the server holds
  back the newest changes. The app then asks for the lost computers to be removed.
  With a work account that's due to sign in, only the command can do it so far.
- **A server with its own certificate** can't be checked by a recovery code, so
  `reconnect` shows the fingerprint and asks.
- **Another device's unsent change** that no longer fits is put forward under this
  device's name. That happens to edits made before the recovery code was used.
- **Removing a device seals the other names again** (FORMAT.md section 6, key 11).
  Until Dec 24 they were left under the old user key and showed as blank.
- **Notices** come from PostgreSQL's own `NOTIFY` inside the transaction, so they go out
  only after the commit and reach every worker. They aren't stored.
- **An administrator can name people** when inviting them, or there would be no telling
  whom to disable. Only the administrator sees that name.
- **Restoring** happens in one database transaction, after a backup of what's there.
  It keeps the server's address and whoever is disabled, and cancels invitations. It
  refuses another server's backup, and one from before an earlier restore: devices
  never accept a second version of a past they've seen.
- **`vaultserver nightly`** makes the backup, then clears old backups and the contents
  of changes replaced over 90 days ago. The spec allows no less than 90.
- **A first download holds the vault** until it's all in, so the app can stall while a
  large one arrives. Later changes are small and don't.

## Installing the server (Dec 24, 2026)

- **A Debian package first,** in `server/package`. `sudo vaultserver setup` then asks for an
  address and does the rest. `server/package` also has containers for people who prefer
  Docker: the server, its database and Caddy.
- **The proxy is Debian's Caddy.** It gets and renews public certificates by itself. Setup
  replaces its settings only if they're as Debian shipped them or setup wrote them.
  Otherwise it says what to add. Caddy's error log is off, since it names callers.
- **Its own certificate** lasts 20 years and is never replaced, because devices trust that
  one and no other. Names that no public authority serves always get one.
- **The program never runs as root.** The installed `vaultserver` is a short script that
  hands over to the user `vaultserver`, and does the root part of setup itself.
- **systemd instead of `propane`,** which the spec names. It already restarts the server
  and limits what it can reach, and one process holds 1,000 open apps.
- **The package brings the patched GNUstep libraries,** and nothing of theirs outside its own
  folder. It runs on the release it was built on and newer, so Ubuntu 24.04 needs its own.
- **Removing it, even for good, keeps the database, backups and certificate,** and says how
  to delete them.
- **Only the page on the internet:** setup can give Send to computer a name of its own, with
  a public certificate, while the rest stays behind a VPN. The proxy passes on that page and
  its relay and nothing else. Both names lead to one computer, and anyone can ask it for the
  other one. So the server's own name then answers only private networks, including those of
  WireGuard and Tailscale. A router or container that hides where callers come from
  defeats that, so keep the server's name out of public DNS too. Home computers that reach
  the server by a public IPv6 address are refused, and need its IPv4 address.
  Setup asks about this. The page is part of the package since Dec 28.
- **Tried on clean machines:** the Debian package on Debian 13, and it and the containers
  on Ubuntu 24.04. `server/package/test.sh` also runs setup in throwaway folders, with
  stand-ins for systemd and separate users.
- **Not done:** a real public certificate, a real router and ARM.

## Work accounts (Dec 24, 2026)

In the server, the command and the desktop app. Only tried with a stand-in for a sign-in
provider so far.

- **Arlen's provider client, without its accounts.** The spec names Arlen's auth module.
  The server uses that module's OpenID Connect class, which does the talking and all the
  checks, but not the rest of the module: its own users, passwords, pages and browser
  sessions would be a second way in to look after.
- **The settings are in the database,** set with `vaultserver sign-in`, so a new version
  doesn't overwrite them. The provider's secret is only ever in the environment.
- **Nobody lets the whole world in by mistake.** Google needs a domain, and Microsoft a
  tenant's ID.
- **Signing in again counts for the person,** not one computer. When a company closes an
  account, all of its owner's computers stop syncing within 30 days. `vaultserver
  disable` does it at once.
- **One account, one person.** Someone who lost their vault for good needs the
  administrator's `unlink`, which also shuts the old vault out. Otherwise whoever took
  over an account could quietly take a colleague's place.
- **A public certificate is needed,** since the person's browser goes to the server too.
  `doctor` says so.
- **Not tried:** Entra or any other real provider. The tests use a stand-in.

## Send to computer (Dec 24, 2026)

The server's relay, the sealing (`core/send`), `vault send` and the page (`page/`) are built.
Its WebAssembly is tested in an
interpreter against a password sealed the way the apps do it, and its script with a
stand-in for the browser.

- **OpenVault has a second provider for this,** for hashing and HKDF, since aws-lc-rs
  doesn't build for WebAssembly. The apps and the server keep using aws-lc-rs.
- **No bindings generator.** The page and its WebAssembly share a few plain functions, and
  the module can ask for nothing but random numbers.
- **The page's memory can't be locked.** It's wiped, but a browser may copy a password it shows.
- **`make -C server page`** builds the page. A server without it has no `/get`, and the package isn't made without it.
- **Collecting is a `POST` with the page's own secret,** where the spec had `DELETE`, so
  that nobody who only photographs the code can take or spoil the message.
- **The link's own domain isn't chosen.** The core reads only what follows `#`.

**From the apps (Dec 25, 2026).**

- **A password goes only through the server that it's on.** The iPhone reads the code, finds which of the person's servers it names, and lists that server's logins. A code from any other server is refused. A password that's on no server can't be sent.
- **The person confirms one password for one page.** The page's three words are on both screens.
- **What someone without the app sees** is `page/open/index.html`: one file without any script, for the link's domain once there is one. It says what the code is for, and to stop if somebody sent it. Nothing serves it yet.
- **The Camera can't open the app yet.** iOS does that only for a domain named in a signed app, and the project has neither. The app's own scanner works without either, and so does typing the page's code.
- Tested in Apple's simulator with a picture of a code. No real camera has been tried.

## Sharing (Dec 24, 2026)

In the core, the server and the command. The apps have no screens for it yet: the spec
asks for those to be designed first.

- **One private vault, and any number of shared ones.** The private one can't be shared,
  so nothing private is shared by mistake. Entries move between vaults one at a time.
- **People are named by code.** The owner types 20 letters that the other person reads
  out. They're the start of a user ID, which is a hash of that person's first keys, so the
  server can't answer with someone else. There's no list of people to look through.
- **The code can be scanned too (Dec 27).** Every app shows it as a QR code, and the iPhone
  reads it, straight from the other person's screen. It's the same 20 letters and nothing
  else, so there's no new format.
- **Names for people** exist only on the device where they were typed.
- **A member can change the vault's key** but nothing else about it, so that removing a
  lost phone works for members too.
- **A fault in a shared vault stops that vault only.** Otherwise one hostile member could
  stop a person's own passwords from syncing.
- **Moving an entry** leaves its earlier passwords behind, in Recently deleted of the vault
  it came from.
- **Company recovery** is a person with no devices, whose key is in pieces. Any two
  administrators can let one new owner into a vault that allows it. Everyone in the vault
  sees that it was done and whom it let in. The server doesn't give recovery the contents
  of entries. **It isn't proof against two administrators acting together**: they can let
  themselves in, and then read everything. Everyone in the vault sees
  that, unless they can also read the server's data: see below.

- **On a Mac and an iPhone, an owner can allow company recovery and stop it,** on the vault's page, and sees when it was used. Making the pieces and using them stays on Linux and Windows: it's done once, by administrators, side by side.
- **Company recovery in the app (Dec 27),** on Linux and Windows, from the server's card.
  One screen has its three steps: administrators set it up and write down their pieces, a
  vault's owner allows it, and two administrators let someone in. Each piece is typed on a
  screen of its own, so neither sees the other's. The whole key is in memory only while
  those questions are open, and goes when the vault locks. The Mac and iPhone apps show
  that a vault allows it and who was let in, but can't set it up or use it.

What sharing can't do:

- Someone who was in a vault may have kept what they saw. The command lists those entries.
- A hostile member can spoil a shared vault for the others, though not read more by it.
- A server can hide from others that someone removed a device a moment ago. New changes
  then go on being readable by that device until the news arrives.
- After removing a device, a person can no longer open vaults they had left before.
- Two administrators who can also read the server's database, or a backup of it, can read a
  vault that allows company recovery without leaving a trace: they put the key together
  themselves. The spec says "each use is a signed statement the employee sees", which is
  only so for those who use the app. The apps say this before a vault allows it.
- Company recovery knows nothing but its pieces, so a server can show it a vault from before
  someone was removed. They would get the new key too. The app lists who is in the vaults
  and says to stop if one of them has left.

## Several servers (Dec 24, 2026)

In the core, the command and the desktop app.

- **Each server gets an account of its own,** with other keys, in a file of its own beside
  the main one. Two servers that compare notes can't tell that they know the same person.
  It also keeps every rule about logs, removal and restoring as it was: a file still has
  one server.
- **The first server holds the main file.** It keeps a sealed list of the others: a random
  name, a random key that opens each file, and what the person calls it. The list is
  sealed with a key made from the user key, so it outlives a changed or forgotten
  passphrase and is sealed again whenever the user key changes.
- **The list is written before a file is made.** What was never finished is removed the
  next time the vault opens, so stopping halfway leaves nothing behind.
- **Bring my servers with me** is a hidden entry for each server in the private vault, so
  the main server only ever sees one more encrypted entry. It holds the name, address and
  certificate, but no key: a new computer still pairs with each server, or uses that
  server's recovery code.
- **So there's a recovery code and a saved copy for each server.** One code for all would
  have to be stored on one of them, which would then hold the others' keys. We may offer
  that later as a choice.
- **Moving an entry** adds it there and then deletes it here. Undo puts back the old one
  and deletes the new one for good, unless somebody changed it meanwhile. Earlier
  passwords stay behind, and leaving a shared vault lists the password as seen.
- **At most 16 servers.**

## What our own security review found (Dec 24, 2026)

Four reviews of our own code before anyone relied on it. All of these are fixed. The tests
in `core/store/tests/removed.rs` repeat the worst of the attacks.

- **A removed computer, working with the server,** could offer a false vault, undo its own
  removal, swap the new vault key for its own, and make your computers delete entries.
  FORMAT.md section 7 has the rules that stop it.
- **After one confirmed restore,** a server could show devices different pasts for good.
- **Removing a lost computer** didn't mention others it had let in.
- **A new computer** could be shown older vaults than the one that let it in had.
- **Small requests or files could take gigabytes of memory or hours,** on the server, in a
  device and in an import. Each now has a limit.
- **Everyone behind the TLS proxy shared one limit on tries.**
- **A backup put back** let removed computers sign in again.
- **A slow server could keep the app from locking.** Locking now waits for nothing.
- **A password sent to a page could stay on the server,** sealed, if nobody collected it,
  and go into that night's backup. So could a half-finished sign-in. Both are now swept
  every half minute and left out of backups.
- **A work account's name** went to the administrator's terminal as the person had written
  it, with an address the provider hadn't checked.
- **One office behind one address** could use up its tries by working normally.
- **Locking while the vault was being opened** did nothing. And the app said it locks with
  the screen on desktops that never tell it.
- **Connecting for the first time with a shared vault** made the app say that the server had
  been put back from a backup. It mixed old answers with what it had just sent.
- **A damaged KeePass file** could crash the app. The library that reads them panics on some,
  so that's now caught. Fuzzing found it.
- **Open site** did nothing on a desktop without GNUstep's own workspace. It now uses
  `xdg-open`, as does signing in at work.
- **A login could be offered on someone else's page.** A pasted sign-in address that carries
  another one, as in `bank.com/login?next=https://shop.example`, was read as the other's.
- **The filling extension synced,** kept the vault open for as long as its sheet was, and could
  fill in a deleted login from Apple's older list.

## A PIN through the security chip (Dec 24, 2026)

- **The key goes with the restart.** It's in the TPM's null hierarchy, and we keep only a saved context that the TPM refuses after any start, so the spec's "after a restart, the passphrase" is kept by the chip itself. A stolen computer that's off can't be opened with the PIN at all. Nor can one that was asleep when the thief cut the power: the null hierarchy alone would have allowed that. Waking from sleep keeps the PIN.
- **The PIN is against people, not programs.** Any program that may use the TPM can tell it to forget the wrong tries, unless an administrator gave the TPM a lockout password, and few do. So a program that runs as you, even while the vault is locked, could guess a short PIN. It could as well wait for you to unlock. We don't refuse such TPMs, because almost no computer would be left.
- **At least 6 characters.** At the TPM's own pace of about one guess in 10 minutes, a million PINs take years. We refuse a TPM that allows one more often than every 32 seconds, and don't change its settings: other programs depend on them.
- **5 wrong ones, then the passphrase,** even if the chip would allow more. Someone who puts an old copy of the file back after each try only meets the chip's own limit. Both are tested.
- **An old copy of the file opens as it did.** Removing the PIN or changing the passphrase doesn't change copies someone already has, such as a backup. Until the next restart, the old PIN still opens an old copy on this computer, and an old passphrase opens it anywhere and for good. The device's keys in it are still the same, so a new key for today's file wouldn't help. If you think someone has both, remove the computer from another one, and join again.
- **Setting a PIN asks for the passphrase.** Otherwise someone at an unlocked computer could let themselves in later.
- **A user may not be allowed to use the TPM.** On Debian and Ubuntu it belongs to the group `tss` with the package `tpm-udev` (our package recommends it), and to root alone without it. Vault can't change that without administrator rights, so the setting appears only where it works. An administrator can allow it with `sudo usermod -aG tss NAME`, then signing in again.
- **OpenVault's `platform-tpm` wasn't enough:** it seals without a PIN and in the owner hierarchy. `core/pin` uses the same library, `tss-esapi`, and is 250 lines. It could move to OpenVault later.
- `tss-esapi` brings 15 packages, about 160,000 lines, mostly generated bindings. They're exempted in `cargo vet` like the others, not read. They're only in the Linux app: the server, the command and the other systems are built without them.
- Tried with a software TPM (`swtpm`), and with the installed Debian package on a virtual machine that has one as its `/dev/tpmrm0`, through a restart. Never on a real chip.

## The Linux installers (Dec 24, 2026)

- An AppImage made with gnustep-packager, and a Debian package called `vault-app`. Both carry the patched GNUstep, the Cromatica theme, Trellis and every library that a plain desktop may lack.
- **Bundled libraries get no updates from the distribution,** among them ICU, GnuTLS, libtiff and the TPM's. A security fix in one needs a new Vault release.
- `vault-app` conflicts with a package named `vault`, because both have `/usr/bin/vault`.
- Tried on clean Debian 13 and Ubuntu 24.04 machines (`desktop/package/machine-test.sh`): install, start, make a vault, draw, remove.
- The icon is a stand-in.

## What a review of the new code found (Dec 24, 2026)

A second agent attacked the code for several servers and the PIN, and proved what it found with tests. It isn't an outside review.

- **Fixed: someone in a shared vault could keep the whole app closed.** They could send a deleted entry with noise for contents. After 30 days, clearing it out failed, and so did unlocking. Clearing out no longer opens the contents, and can't stop an unlock.
- **Fixed: an entry in a shared vault could hide a private one on another server,** if someone gave it the same ID. The next password typed would have gone to them. A person's own vaults now come first in every file. If shared vaults on two servers have the same ID, both entries are shown and neither can be opened or changed.
- **Fixed: a power cut during sleep left the PIN working,** and a recovered computer went on offering an old one. See above.
- **Corrected here:** what the PIN doesn't protect against.

## Many entries, large text and right to left (Dec 24, 2026)

- 5,000 entries come in from a file in 2 to 3 seconds. This failed before: every imported secret took its own locked page, and Linux lets a program lock 2,048. Drafts made from a file are now wiped but not locked, as the file itself can't be.
- With 5,000 entries, the Linux app shows the result of each letter typed in Search in about 40 ms, and uses 130 MB.
- The Linux app follows the desktop's scale and text size, which desktops give together as `Xft.dpi`. Everything grows, not only the text. It reads this when it starts. At 125% and 150% Vault crashed right after unlocking until Dec 29: Trellis's list and its scroller sent each other round without end. Trellis 0.13.7 stops that, and `desktop/Tests/scale.sh` tries seven scales.
- Laid out right to left, nothing is cut off. The text itself stays at the left of its place, and Cromatica's slanted shapes don't turn round. There's no translation yet, so nobody sees this.
- On Windows, a program can lock little memory and keep only 512 blocks out of crash reports. OpenVault's pull request 8 fixes a failure when threads compete, and we use it since Dec 28.

## A leak on ARM, from blocks on the stack (Dec 24, 2026)

GitHub's ARM machine found it: every request to the server kept its whole contents in memory. libobjc2's `objc_retain` copies a block that's still on the stack and returns the copy. Clang assumes it got the same pointer back. On x86 it happens to use the one returned; on ARM, with `-O2`, it releases the first one, and the copy is never freed. The server now copies such blocks itself (`VSStore`'s `transaction:`). The server's memory test runs on ARM for every change. The cause belongs in the runtime, and Arlen passes blocks of its own this way, so smaller leaks may remain on ARM until that's fixed.

**Which code it affects (Dec 25, 2026).** `server/tests/block-leak.m` tries six ways of passing a block, on GitHub's ARM machine with clang 18 and toolchain 0.1.16. It leaks when a method or function compiled with ARC and `-O1` or more keeps its block parameter across other calls: it calls the block inside `@try`, calls it twice, or uses it in a block of its own. Every such call keeps the block and all it refers to. It doesn't leak at `-O0`, on x86, when the method only passes straight on to the block, in Foundation's own methods such as `enumerateObjectsUsingBlock:` (built without ARC), or when the caller copies the block first. So any program on ARM is affected that calls such methods with a block literal. In Arlen those are `withTransaction:`, `withTransactionUsingBlock:`, `withTransactionReplayingOnConnectionLoss:`, `startWithBody:` and `updateSession:`, by their shape; only our own use of the first was measured. The way round it is `[^{ … } copy]` at the call.

## Copy to OpenVault (Dec 24, 2026)

`vault openvault NAME SECRET` and the Linux app's **Copy to OpenVault…** run `vaultctl put` and pass the secret through a pipe. Only the secret's name is an argument. "Set up" means that `vaultctl` is on the PATH and the five `OPENVAULT_…` settings it needs are in the environment; otherwise the menu has no such line. A desktop app only sees settings made for the whole session, not those in a shell's own file. OpenVault doesn't say whether a name is taken, so both warn that programs would get this secret from then on. Tried against a real `vaultd` in a virtual machine, with invented secrets.

## Filling passwords on Apple devices (Dec 24, 2026)

- **The hardware holds a random key, not the passphrase or the local key.** It opens only this device's file. Making a new one, forgetting it and recovering the vault each make the old one useless for today's file. As with the PIN, an old copy of the file still opens as it did.
- **The extension only reads,** in a connection that SQLite itself opens read-only. On an iPhone the app no longer keeps the file locked while it's open: iOS stops an app that does so in the background, and the extension couldn't read. On a Mac it doesn't either, but it holds a lock on a second, empty file, so that no other program opens the vault to write. On Linux and Windows it still keeps the file to itself.
- **It never syncs,** and the core refuses to on a file that was opened to read: it couldn't write down what it had sent. It locks when unused, like the app.
- **A suggestion from Apple's list is checked again.** The list may be older than the vault, so a login is filled in from it only if it still belongs to that page.
- If the app was stopped in the middle of a write, the extension can't put that right, and asks the person to open Vault once.
- **5,000 entries open in 0.07 seconds and take about 28 MB,** measured on Linux (55 MB until Dec 28). Apple doesn't publish an extension's limit; developers report about 120 MB. Still to measure on an iPhone.
- **A login is offered on a page with the same host or the same registered domain,** by the public suffix list (the crate `psl`, exempted in `cargo vet` like the others). So `bank.com` is offered on `www.bank.com`, never on `bank.com.evil.net`, and one `github.io` site's login never on another's. An unknown ending needs the same host. Ports don't matter. On a page that isn't encrypted (`http://`) nothing is offered for a public site, because anyone on the way could be answering; a router at home is still offered its own login. Everything else is under search, where the person chooses.
- **Turning on a face or a finger asks for the passphrase,** as setting a PIN does. Someone at an unlocked device could otherwise add their own way in.
- **After a face or a finger is added or removed, the system drops the key.** The next unlock with the passphrase makes a new one, without asking again.
- **The iPhone's own passcode isn't a way in,** though the spec allows it after a restart. The passphrase is. A passcode is often seen over a shoulder.
- **Suggestions are on as soon as Face ID or Touch ID is,** and one line in Settings says what Apple's list then holds: sites and sign-in names. They stay while the vault is locked, or they would be of no use.
- **The Mac's Touch ID and filling need a build signed by a registered Apple developer.** macOS ends a program that claims them without one. Our own test builds leave them out, so GitHub tests everything but Touch ID's question and the system's part. `make -C mac SIGN="…"` puts them in.

## The Windows app so far (Dec 24, 2026)

Tried on GitHub's Windows machines. The command, VaultKit
and the app build and run there, and a locked Windows session locks the vault.

- **Cromatica draws it (Dec 25),** with a small Windows part of its own. It's in the theme since v0.1.3, so our build changes nothing in it any more. Menus keep square corners there. Dark mode, high contrast and display scaling haven't been tried on Windows.
- **There's a test MSI (Dec 25),** made with gnustep-packager. A test installs it, starts it from the Start menu, makes a vault, copies a password and removes it (`desktop/package/windows/try.ps1`). It installs for one person and needs no administrator. It goes into `VaultApp`, because `Vault` in the same place holds the vault itself, and removing the app must leave that. It isn't signed.
- **It looks for libraries only in its own folder and Windows'.** The packager would also look in `C:\clang64`, where another program could put one of its own, so that's off.
- **A scripted walk (Dec 27)** does the everyday tasks with keys and mouse on GitHub's Windows machine and takes pictures (`.github/windows-walk`). It refuses to type when another program is in front.
- **The menu is in the window, and the left Ctrl is Ctrl.** GNUstep's defaults
  on Windows are a menu beside the window and a Mac's Command key.
- **Windows Hello** came later: see below.

## Windows Hello (Dec 27, 2026)

- **It works once the passphrase was typed since the app started,** as the spec says. Windows Hello signs and can't encrypt, so the key that opens the vault has to wait somewhere. It waits in the app's memory, encrypted under a key made from Windows Hello's signature of a random number. Nothing goes into Windows' own store of passwords or into a file.
- **So it asks once more at each start,** right after the passphrase, to make that signature. The alternative is to keep the key unencrypted in memory until the first lock, and we don't.
- **It's off until someone turns it on,** and that asks for the passphrase, as with a PIN.
- **It hasn't met real hardware.** The part that talks to Windows compiles and is otherwise untried. Everything around it was tested with a stand-in that always says yes, which the packaging refuses to ship. It relies on Windows Hello signing the same bytes the same way each time (RSA, PKCS #1 v1.5). If that were ever wrong, the passphrase goes on working.
- **It adds Microsoft's `windows` crate** and four small ones it needs, exempted in `cargo vet` like the others.

## Syncing in the background on an iPhone (Dec 25, 2026)

The spec asks for a sync during iOS's background refresh. **We don't do that.** A sync needs the vault's keys, and a locked vault has none. Keeping one within reach while it's locked would let whoever has the phone past Face ID. Instead, the app syncs when it's opened and after each change, and asks iOS for the time to finish sending when someone leaves it right after a change. What others changed arrives when the app is next opened.

## What stays in memory after locking (Dec 25, 2026)

The core wipes its own secrets. A toolkit's text fields and lists don't, so we looked: a test uses the app with invented names, sites and passwords, locks it, and searches all of its memory for them.

- **Linux: nothing is found,** after the first locking and after the second (`desktop/Tests/memory/leftovers.sh`). Before today's fixes no password was found either, but titles, sign-in names and sites were.
- Three things held them. The hidden screen kept its labels, so it's now thrown away. GNUstep keeps the last 16 pieces of text it drew, so the app gives it others. Freed memory keeps its contents, so the program now wipes whatever it gives back (`desktop/VTWipe.c`). That costs no time we could measure.
- The test looks at the app's own memory, not at the desktop's: the X server or the compositor may keep a picture of a window for a while, and an input method sees what's typed.
- Nothing was found in the vault's folder or the app's messages.
- **What wiping costs:** glibc notices some mistakes by a mark that it leaves in freed memory, such as freeing the same piece twice. Wiping removes that mark for small pieces, so such a mistake would go unnoticed. We think names and sites left in memory are the likelier harm. With another allocator in glibc's place, nothing is wiped.

## Names that others choose (Dec 25, 2026)

Whoever shares a vault names it, so a name could copy one of yours and draw a password to the wrong people. Vaults that would look the same get a number, and those a person made keep their names (`tell_apart` in `core/store/src/session/shared.rs`). Of the others, the first to come keeps its name; when several come together, as on a new computer, each gets a number. "Private" is taken from the start. Names lose what can't be seen, such as characters that turn text round, and end after 80. They're compared by their looks, with Unicode's list of letters that can be taken for each other (`unicode-security`). That list isn't complete, so the apps also say how many people are in a shared vault wherever an entry can be moved.

## What a review of today's code found (Dec 25, 2026)

A second agent attacked the day's additions, and proved some of what it found. It isn't an outside review. It found no way to have a password sent without the person's confirmation, through a server that the entry isn't on, or while the vault is locked.

- **Fixed: an iPhone's app switcher could show an open sheet,** such as a password in large letters, a guest's Wi-Fi code or a recovery code. The cover was behind it. It's now a window above everything.
- **Fixed: the Mac kept the Servers and Vaults pages in memory after locking,** with the names on them.
- **Fixed: people without a name couldn't be told apart** when one was to be removed. Their codes are now shown, in all three apps.
- **Fixed: one server out of order kept a password from being sent through another.**
- **Fixed: the Linux app didn't start with another memory allocator** in glibc's place. This was hours old and never on `main`.
- **Fixed: "Nothing was changed" could be wrong** on an iPhone, if pairing finished just as someone pressed Stop.

## Polish on Linux and Windows (Dec 25, 2026)

We walked through the everyday tasks, looked at every screen, and had an agent that had never seen the app try 13 tasks. What was decided:

- **A forgotten passphrase.** The setup promised that the recovery code opens the vault, but only the command could do that. The locked screen now offers it, in all four apps (`vault_recover_here`). The device gets new keys and a new passphrase. Its settings were sealed under the lost key and are gone, so a server has to be connected again. Vaults on other servers stay connected. The old device stays in the list with keys that nobody has, until it's removed.
- **File windows are the system's own,** the one exception to "100% Trellis": people know them, and they have their folders in them. On Windows that's the common dialog. On Linux it's the desktop's portal, which refuses a program it can't look into, and ours is protected from that. So the app starts itself a second time, without any secrets, only to ask for a file. Without a portal, GNUstep's window comes.
- **Vault's made password is only offered for logins.** A Wi-Fi network already has its password.
- **"Very hard to guess" needs 10^14 guesses.** The library's best score starts at 10^10, which is two words and a number.
- **A copy of an empty vault doesn't count as a saved copy,** and Settings says when the last one was made.
- **One-time codes** are checked when they're typed: a six-digit code isn't a setup key.
- **A click counts once.** The second click of a double click doesn't delete or restore the next entry.

With 5,000 entries on Linux, measured with Performance Dashboard: a letter in the search takes 18 ms of processor time (38 before), a row while an arrow is held about 20 ms (27 before), starting 0.2 s, and showing the list after unlocking 0.29 s. Idle, there was nothing to measure. Memory in use is 138 MB. It peaks at 1.1 GB for the moment that the passphrase is stretched. Six rounds of locking and unlocking leaked nothing in our code.

Measured again on January 1, 2027, by the processor time the system counts, with Trellis 0.14.8 and Cromatica 0.1.7: a letter takes 20 to 25 ms, a row 27 ms while an arrow is held and 31 to 37 ms one press at a time, and the app uses 110 MB. Trellis 0.14.6 gave the same.

**Windows after locking.** Two readings of the app's memory after locking (Windows Server 2025) find none of the planted passwords, names or notes, as on Linux. The wiping replaces what gives memory back. On Windows the Objective-C runtime does that with `_aligned_free`, which was missed at first, so every object went without being wiped. What a search looks through is in memory of our own, and is wiped on locking.

**Health** names the entries that share a password. An entry that's opened from there says why it's listed, until its password is replaced. The new password has its own copy button, because it has to go to the site first.

**The Mac after locking (finished Dec 27).** Nothing is found after the first or the second locking. Three things were needed. Locking empties the caches in which AppKit keeps measured text, through a call of the system's cache library that isn't documented; the app does without it if it's missing. AppKit's newer text system, TextKit 2, never let go of what was typed in a field, so fields use the older one. And the typesetter that all text shares keeps the last lines it set, so locking has it set a few that say nothing (`forgetMeasuredText` in `mac/VMApp.m`).

**The iPhone's largest letters.** A field's buttons go below it there. Beside them, a password had a column one letter wide. The bar with Undo stops growing at the first of the accessibility sizes, as the tabs do.

## New versions (Dec 27, 2026)

The owner asked for gnustep-packager's updater. It's built into the AppImage and the MSI when `PACKAGER` names a checkout, and **it isn't switched on**: the manifests have no key, and without one the app doesn't mention updates. Before the first release the owner makes the key, keeps it, and says whether Vault looks by itself.

- **We use its core and its helper, not its windows.** Ours is a card like the others (`desktop/VTUpdate.m`, `buildUpdate` in `VTPanels.m`).
- **It never looks by itself unless someone turns that on.** Looking tells GitHub that this address has Vault.
- **What's fetched must be signed twice,** once over the file and once over the version, the system and the file's sum. An older version, another system's or a changed file is refused. The list of versions isn't signed, so whoever controls that page can hide a new version, but not offer a false one.
- **The file gets a name of ours,** always the same.
- **It works in a folder that only this person can write to,** not in the shared `/tmp`, because a script in it is run.
- **It goes in when someone presses Restart Vault,** never by surprise. The app locks, ends, and is opened again by the script. If that fails, the next start says why.
- **Debian's package doesn't have it.** Packages are replaced by the system's own tools. The Mac would use Sparkle, which isn't built in.
- **Signing** is `desktop/package/sign-feed.py`, which reads the key from standard input and never writes it. It's checked against the packager's test values.
- `desktop/package/update-test.sh` and `windows/update-test.ps1` make two versions with a key for once and let the first find the second.
- **Tried with gnustep-packager v0.1.21 (Dec 28):** on Linux and on GitHub's Windows, 0.0.1 found, checked and put in 0.0.2, and the entries were still there. On Linux the helper also refused seven files or lists that weren't right.
- **`desktop/package/update-walk.sh`** does that with the finished AppImage and a server on the same machine (Dec 29): Vault doesn't look by itself, refuses a file with one other byte, changes nothing before Restart Vault is pressed, then opens again as the new version with the entries there. What's missing before Vault can really update itself is the owner's key and a release.
- **The packager says which script puts the new version in** (v0.1.36, January 1, 2027). Vault used to know its place, and that moved: Vault closed and nothing was put in. `update-walk.sh` caught it, so run it with every new version of the packager.

## An iPhone with 5,000 entries (Dec 27, 2026)

- **The list has its first 200 rows,** and gets 200 more each time someone scrolls near the end. The same goes for what a search finds. Making the rows, and working out which of thousands went away, is what takes time. We first kept the whole list under what was found: that was slower still, and VoiceOver found the rows underneath.
- **The filling extension looks up the page's site first** and gets the rest only when someone searches.

## When the server's machine is lost (Dec 27, 2026)

We tried it: two computers, a server that's gone, and last night's backup on a new machine. `server/package/machine-test.sh lost` does it again. It didn't work before, for two reasons.

- **A new server refused the backup,** as one from another server, because setup gives each one an identity. One that nobody has joined yet now takes over the identity in the backup.
- **Nothing in Vault could accept a new certificate.** Now the Server page says that something else answers at that address, and offers to compare. It's quiet, and the state stays "Offline", since the same thing happens on someone else's network. Vault goes on only if a person says that the fingerprint matches and the server names itself as the same one. If the new certificate is a public one, there's nothing to compare, and a network in between can have one too. Then Vault asks whether whoever runs the server said so. The command is `vault server-moved`, which can also take a new address.
- **A server's name for itself proves nothing,** since it's no secret. The person's comparison is what counts. Someone who gets it wrong gives that machine nothing it can read, but it can hold changes back.
- **The backup doesn't hold the server's certificate and key.** With them, whoever finds a backup could pose as the server. `server/README.md` says how to keep them apart.

## What a stranger learns from the server's answers (Dec 27, 2026)

Someone signed in to a server who isn't in a vault gets the same answer as for one that doesn't exist. The time it took told them apart, though: writing to a vault that nobody has took 2.4 ms, and to someone else's 1.8 ms. Signing in with a device ID that the server knows took longer than with an unknown one. An attacker needs the ID first, which is random and 128 bits long, so this mostly told former members something. Now the same work is done either way, and a test compares the middle one of 150 tries for reading, writing and signing in. They were within 2% of each other. That's on one computer: over a network there's more noise, not less.

## What two reviews found (Dec 27, 2026)

One agent attacked the core and one the apps, with proofs. They aren't an outside review either. All of this is fixed, with tests where a test can show it (`core/store/tests/reviews.rs`, `core/convert/tests/limits.rs`, `VaultKit/Tests/test.m`, `desktop/Tests/memory`).

- **The worst: an entry named in Korean wrote past its memory on Macs and iPhones,** because what a search looks through is longer than the name, and was measured before. It was never in a release. The Mac's run now also has VaultKit's own tests, stopping at the first byte out of place.
- **Someone who shares a vault could take the name of one of yours,** by making you its owner, and with letters that look the same.
- **A swapped vault file would open with the owner's recovery code.** The attacker could then read what was saved next. A code now only opens a vault that it has signed for, from a file as from a server. A code that was added again after a change on two computers can't do that, so the apps ask for a new one.
- **On Linux and Windows, a typed recovery code and a password made for a change stayed in the app's memory after locking.** The new memory test found one more: the field that all others share keeps its letters after it's emptied, so others are written over them.
- **Fuzzing for five hours each** (Dec 27) found no crash, hang or runaway memory: 8.9 million files, 478 million server messages and 37 million send codes.
- **Fuzzing the readers for one-time codes** (Dec 28) for two and a half hours: 6.6 million texts and pictures, no crash, hang or runaway memory. Before that it found damaged pictures that took up to 31 seconds to read. Reading a picture now stops after 4.
- **A refused passphrase stayed in memory on the lock screen** until something was typed again, on Linux and Windows. It’s often the right one with a slip in it. The lock screen kept it for its layout, the toolkit in the text it drew last, and the thread that tried it on its stack. The stack is now cleared wherever VaultKit turns a secret into bytes, on Apple’s systems too, and the memory tests type a wrong passphrase. The iPhone has no memory test after locking.
- **Searching on the iPhone froze for up to 456 ms a letter** with 5,000 entries. Every letter also redrew the Settings screen, which asked iOS each time whether there’s Face ID. Now only the list is redrawn, and the longest freeze in the simulator was 83 ms on a quiet run (`testManyEntries`, limit 150). GitHub’s machines are shared, and on a busy one single letters took up to 283 ms, also on a screen that hadn’t changed. So the test types the word three times and counts each letter’s best time, which hides what’s slow only once. A real iPhone hasn’t been measured.
- **On Windows the vault didn't lock with the screen while a file window was open.**
- **A KeePass file could ask for hours of work,** with numbers of an odd length.
- **Recovering on the same computer forgot which passwords to change,** which vaults someone had left, and which servers stay there. Those are now sealed under a key from the user key (`vault/kept/v1`).
- **Smaller:** another program on the desktop's bus could answer for the file window; a file chosen while the vault locked was brought in; an administrator's piece stayed in its field after Cancel; notes about a new version could open any page of GitHub; pieces of secrets were left in freed memory in three places.
- **Company recovery promised too much.** See "What sharing can't do".

## What a first-time user stumbled over (Dec 27, 2026)

An agent that hadn't seen the app tried 16 tasks on Linux and looked at the other apps' pictures. It finished all of them.

- **A dialog could go behind the main window,** also the one that shows a recovery code once. A click on that window now brings a covered one back. (Trellis already told the desktop which window a dialog belongs to. The window manager of our tests ignores that, so a real desktop may never have shown this.)
- **A new recovery code is only made after a question.** Each click made one that works.
- **An easy passphrase needs a second press.** It isn't refused: it's their vault.
- **Delete alone deletes nothing,** because the keyboard is nearly always in the search field. It's Ctrl+Delete.
- **After "Forgot your passphrase?" this computer is listed twice,** once with keys that nobody has. The question for removing that one now says so. It isn't removed by itself: a server that still counts on it might be connected later.
- **On the iPhone, a password shown in large letters keeps its words whole.**
- **An eye shows what's typed** on the lock screen and where a passphrase is chosen. The memory test uses it too. Since Dec 28 every dialog that asks for a passphrase or a password has it.
- **A card can't expire in month 13.** Only digits, a mark and digits are looked at. Anything else is the user's own way of writing it, and a date in the past is fine.
- **The keyboard stays where it was** after Return or Escape in a field, and goes to the wrong field when saving is refused. It went nowhere before, and Tab and Return then pressed the first screen's **Start**, which showed that screen over an open vault. The vault wasn't at risk: Vault never makes one where a file already is.
- **Without a printer, Vault says so** where it shows a code that's only shown once.
- **Not changed:** what's typed in GNUstep's own file window is ignored until a file is clicked, which only happens without a desktop's portal.

## Installers for laptops and Macs (Dec 27, 2026)

- **An AppImage and a small script** put Vault into one account on a Debian desktop, with an entry in the menu. Nothing needs administrator rights.
- **A disk image for Macs,** made with gnustep-packager. It's signed for tests only, so macOS refuses it on other computers until there's an Apple developer account. The `vault` command in it only runs when the app starts it, because it shares the app's sandbox.

## The same package from anyone's computer (Dec 27, 2026)

The spec wants reproducible builds, so that someone else can build a release and compare it. `desktop/package/reproduce.sh` builds a commit twice, in two folders, and compares the Debian packages byte for byte. They are the same.

- **What differed before:** the folder's name, in our debug information. The core is now built without any, and the app's names a made-up folder.
- **What has to be the same:** the compilers, GNUstep, Trellis and Cromatica, which this doesn't build again. It was only tried on one computer.
- **The AppImage** (Dec 28) differed only by one date, in a report of gnustep-packager's. With a small change there it's the same byte for byte; that isn't in a version of theirs yet.
- **The Windows installer isn't the same:** the packager gives each build new product and component codes.
- **Not looked at:** the Mac and iPhone apps. A signature and its time differ by nature.
- **GitHub's actions are pinned to commits,** because a tag can be moved.

## Without a mouse (Dec 27, 2026)

`desktop/Tests/keys/keys.py` goes through 27 screens and dialogs on Linux with Tab, Shift-Tab, the arrows, Return and F10. On each it compares what Tab reaches with everything a mouse could use, and looks for the ring in pictures of the screen. Everything can be reached and seen. Since Dec 28 it also goes through 29 that need a server, such as sharing, company recovery and letting in a computer. Letting someone in with two pieces of a company's key isn't among them.

## Half the memory for 5,000 entries (Dec 28, 2026)

The core used 47 MB for 5,000 entries and now uses 28, opened the way the filling extension does. Nothing is cached less: it no longer reads all summaries into one list first, holds an entry's one version once instead of twice, and doesn't reserve room that a normal entry never needs. The Linux app takes 112 MB with the same vault open.

## Secrets are only opened when needed, and a test counts (Dec 28, 2026)

`core/store/tests/opened.rs` counts how often sealed secrets are opened. Unlocking, lists, searching, syncing, saved copies and tidying open none. Showing, copying, editing or filling one opens that entry's. The exceptions open only the entry concerned: deleting it, because it's written again; one that two devices changed apart; and a person's own list of servers.

## High contrast on Linux and Windows (Dec 28, 2026)

Vault asks the system once, when it starts, and then uses Cromatica's stronger outlines. A change shows at the next start, because the theme reads its settings once. On Linux it asks GNOME's `gsettings`, and only from the system's own folders. Changing the system's colours made the rows' icons vanish, through GNUstep's `-[NSCell setFont:]`. Vault draws them again until Trellis has a version with its fix.

## A second review, and a week of use (Dec 28, 2026)

A fresh agent looked at everything since the first two reviews. It found no way to read, forge, hide or replace an entry. It isn't an outside review.

- **"Compare…" took a public certificate in place of the server's own without a word.** See "When the server's machine is lost". Someone in between couldn't have read an entry, but could have seen who syncs when, and held changes back.
- **A new machine lets in people who were disabled after the backup was made.** It can't know of them, so `restore` now says so.
- **Vault could start a `gsettings` from the current folder,** if someone's `PATH` includes it.

A scripted week with an app, two more computers and a server showed these:

- **Computers with the same name couldn't be told apart,** just when one was lost. If two share a name, each now shows the start of its ID, in every app as in the command.
- **A server in trouble is "offline", not a refusal.** What's waiting is sent once it's well.
- **F10 didn't open the menu** while the vault picker had the keyboard.

## What Apple's accessibility check found on the iPhone (Dec 28, 2026)

- **Text fields had no names for VoiceOver.** Their label stood above them, but nothing tied it to the field.
- **Small grey words on a darker band had 4.33:1,** just under the 4.5:1 that small text should have. The grey is a shade darker than the design kit's now, and has 4.8:1.
- **The check also reports most buttons,** because it measures contrast in a picture, with satin and shadows. Calculated for the tone behind the letters, buttons with light letters have at least 5.1:1 and saffron 4.8:1.
- **The bars at the top and bottom stop growing** at large letter sizes on purpose, or they'd cover the page.

## The icon (Dec 28, 2026)

A keyhole where two Cromatica colours, plum and petrol, meet at the curved seam. The owner picked it from three drafts. `design/icons.sh` makes every size from two drawings: one with Cromatica's own outline for Linux and Windows, and a full one for Apple's systems.

## Searching and filling with 5,000 entries on an iPhone (Dec 28, 2026)

- **A row keeps its place while someone types, and only its words change.** Before, each letter took all rows away and made new ones. The slowest letter now takes 50 ms in the app and 48 in the filling extension's screen; it was 82 and 116. That's in Apple's simulator on GitHub's shared Macs, by the best of three tries for each letter. Single tries took up to 205 ms.
- **The filling screen takes 90 MB in the simulator,** down from 107 to 110. There it runs inside the app, whose own share is counted too. On a Mac the extension takes 51 MB.
- **Settings has "Allow…"** until iOS lets Vault fill passwords in. iOS then asks its own question. Suggestions are sent to Apple's list again after that, because iOS refuses them before.

## What an iPhone keeps in memory after locking (Dec 28, 2026)

We searched the simulator app's memory for planted words, and found two that Vault had left:

- **A copied password.** iOS takes it off the clipboard after 30 seconds, but an app's own memory holds what it handed over until something else is copied. Vault now takes that back too, or when it's next in front. If something else was copied in the meantime, that stays.
- **A passphrase that was refused.** The text field kept it, even once it was empty. A refusal now brings a new field.

Apple's test library runs inside the app and writes down what's on the screen. Words inside such lines are counted apart. Repeated runs on Dec 29 still found names after locking, in torn pieces of such lines and in archives of the screen, and those can't always be told from Vault's own. So `apple/Memory/alone.sh` looks without that library: the app shows every tab and an entry with its password, locks, and every word that's found counts. The test with the library goes on typing, copying and trying a wrong passphrase, and judges passwords, notes and passphrases only. With an entry open, its title stayed after locking: iOS remembers the last text that it broke into lines. Vault now gives it words without meaning when it locks (`LastText.swift`). Nothing looks for a name that was typed in by hand. The same goes for the log: Apple's accessibility messages hold a title there, marked as sensitive, which only the simulator shows. In the test, a password that was copied just before a crash was still in a file of iOS's own clipboard.

## No other program can talk to an open vault (Dec 28, 2026)

- **What was wrong.** Every GNUstep app offers itself to the others under its name, and any program of the same user can then call its objects. A small test program read the titles in an open vault this way, though the operating system kept Vault's memory closed to it. We tried it on Linux. The Windows app is built from the same parts, so we count it in. Memory protection doesn't help against a door that the toolkit opens itself.
- **Vault is no longer on that exchange** (`desktop/VTAlone.m`). It offers no name, doesn't join GNUstep's shared notifications, and hangs up on any call that reaches it all the same. If a GNUstep comes along that works differently, Vault says so and doesn't start.
- **It also depends on less.** A stuck notification helper of GNUstep's used to keep Vault's window from coming up, or Vault from ending. It isn't asked any more.
- **Vault reads the clipboard itself** (`desktop/VTPaste.m`). GNUstep's own way goes through a helper that keeps what it fetched, and that misses what was copied while it was already running: then **Paste** did nothing.
- **Three ways out for a password are closed.** GNUstep copied whatever was selected, for the middle mouse button. The menu under the right button had its own **Copy**, which never cleared. And a right click sent the word under it to a program that checks spelling. Now selecting copies nothing, every **Copy** leaves after 30 seconds, and there's no spell checker. Text can't be dragged out of a field either.
- `desktop/Tests/alone/alone.sh` tries all of this from outside. It first makes sure that it can get into an app that isn't closed.
- **What it doesn't change:** a program that runs as you can still watch your keyboard on X11, or show a window that looks like Vault. The threat table doesn't claim otherwise.

## What the iPhone's own tests found (Dec 28, 2026)

- **A form forgot what was typed** when a message at the bottom ran out, 30 seconds after the last change. iOS then said again that the form appears, and it started afresh. The text now belongs to the question and not to its view.
- **Turning on Face ID tries it once.** iOS asks whether an app may use Face ID the first time it does. So the question comes where people expect it, and not over Safari.
- **Filling from Safari failed at Face ID.** Vault asked for the face before iOS had brought its screen to the front, and iOS refuses that. It now asks once the screen is there, and tries again for up to 5 seconds if iOS says it's too early. In the simulator Safari's page then got the name and the password.
- **An entry's outline says whether it has a one-time code** (field 10). iOS and macOS offer a code only from an app that listed which logins have one, and opening every secret to find out would break a rule of the spec. The server can't read the mark: the outline is sealed like the rest. An entry from before gets it at its next change.
- **Two rows in Settings that Apple's check calls clipped aren't.** We looked at them in three sizes of letters, and every word is whole.

## One-time codes in place of an authenticator app (Dec 28, 2026)

The owner asked for this. The spec had codes only as a field of a login.

- **Every code on one screen,** in all apps. A code without a password is an ordinary login with the rest empty, so it syncs, shares and exports like any other.
- **Two new fields:** 10 says in the sealed outline that there's a code, 30 is how often a counting code was used. An older Vault keeps both without understanding them.
- **The count is stored first.** A crash in between skips a code, which sites allow for. The other way round, a code would come twice and be refused.
- **Codes from Google Authenticator and GNOME Authenticator.** Google's QR code isn't documented by Google. We read the fields everyone knows and refuse the rest, with a line in the report.
- **Codes of MD5 and of seconds under 1 are refused,** and Steam's own kind too.
- **The QR reader is `rqrr`.** Our fuzzer stopped it within seconds with a damaged picture, so a panic in it now counts as "no code here". It runs without `unsafe` code of its own.
- **A copied picture is fetched by Vault itself on Linux** (`core/clip/src/picture.rs`). The clipboard library would have brought 18 more libraries. GNUstep decodes the PNG.
- **On Windows the `vault` command fetches what's pasted,** and ends, so that no copy stays in Vault.
- **Password and code in one place** is a trade. It still helps against a password that leaked from a site or was used twice. It doesn't help against someone who opens the vault. The screen says so before the first code is added.
- **Offering codes to Safari** needs the mark in the outline. iOS asks for a password for every login it's told of, so an entry with only a code is offered for codes and not for passwords.

## Hardening after a review of our own (Dec 28, 2026)

- **The ID of an imported entry** also depends on a key that no server has. Entries imported from CSV before this keep their old ID. Before such a vault goes to a server, start again with a new one, or change those passwords.
- **Vault loads only parts of its own installation or the system's.**
- **Codes that count:** the higher count goes along when an entry moves, and a count belongs to one token.

## A second look at the Mac and iPhone screens (Dec 29, 2026)

Someone new went through the pictures of both apps. What changed:

- **"Your code" is "Your sharing code" everywhere.** Vault also has one-time codes and a recovery code, and somebody asked for "your code" could read out one of those. The app now says never to ask for them.
- **"Devices" instead of "computers"** where a phone counts too.
- **After losing the device, a recovery code alone isn't enough.** It also takes a saved copy or a server. Every app says so now where the code is made. On the Mac that's the first button after starting, and on the iPhone the reminder has a button.
- **Company recovery said that everyone sees its use.** That isn't so for two administrators who also have the server's data, and the line in the list no longer claims it.
- **On the iPhone, moving a password to a shared vault asks once more,** because Undo can't make people forget it.
- **What's wrong with a code no longer replaces the advice** about where to get it from.
- **Changing a password has a button** on both, and the search field is always there on an iPhone with more than six entries.

Left as it was: the red main buttons, which are Cromatica's, and that a message stays for up to 30 seconds, because one of them says when the clipboard is emptied.

## 1,000 one-time codes among 5,000 entries (Dec 29, 2026)

On Linux a letter in the search took 260 ms of processor time on the screen with the codes, because every code found was worked out and 200 rows were made anew. Now only a code that's shown opens its entry, and a search shows 25 rows at most: 56 ms. Without the codes on the screen a letter takes 24 ms. The app uses 131 MB with them and 109 MB without. The large vault in the Mac's and the iPhone's tests has 1,000 codes from now on. On the Mac a letter takes 7 to 13 ms there. In the iPhone simulator, opening the codes held the screen up for 0.7 s, because all 1,000 rows were made at once. Now it makes 24 and adds more as someone scrolls. That takes 0.38 to 0.46 s on GitHub's Mac: about 0.25 s for the screen and the rest for the rows. Reading the codes takes under 25 ms of it. Bringing the rows in after the rest of the screen made it worse (0.44 to 0.69 s), because adding to a list that's shown costs iOS more than making it full. It's only the first opening since the app started. Drawing the screen only once, one clock for all rows, and both together made no difference that could be measured (Dec 30, six openings each): the unchanged app took between 0.28 and 0.64 s on that shared Mac. So the screen stayed as it was, and the test opens it up to six times and needs one opening under 0.4 s. It hasn't been measured on a real iPhone.

- **The `vault` command drops the invisible mark that PowerShell can put in front of what it pipes.** It was kept as part of the passphrase, so a vault made that way opened with the same pipe and never by typing. A Windows test with 5,000 entries found it.
- **On GitHub's Windows machine:** opening takes 1.7 s of processor time and 112 MB, the list 41 ms for each letter, and the codes 143 ms for each letter with 138 MB. The codes are over the 50 ms of the spec there, and just over it on Linux (56 ms).
- **Then the lines were kept.** A letter of a search now fills the 25 lines that are there with other entries, and lines that wait hold no names. That's 27 ms for each letter on Linux and 25 ms on GitHub's Windows machine. The keyboard test checks that a line that held another entry copies and opens the new one.

## Locking, right before and right after (Dec 29, 2026)

- **Unlocking straight after a lock could fail on a Mac** with "open in another program". A thread that's using the vault when it locks lets go of it some milliseconds later. SQLite waits for that, but the lock file beside the vault didn't. Now it waits up to two seconds too.
- **A file that's chosen after Vault locked does nothing.** On Linux and Windows a KeePass file asked for its password then, in front of the locked screen. The Windows walk locks Vault behind Windows' own file window.

## The command on Windows (Dec 29, 2026)

`.github/windows-walk/command.ps1` goes through it in PowerShell 7, PowerShell 5.1, cmd and a window of its own, with umlauts everywhere.

- **A new passphrase must be UTF-8 text.** cmd pipes "ü" in an alphabet from DOS, and a vault started with that never opened for anyone who typed the same words. An old vault with such a passphrase still opens.
- **PowerShell 5.1 pipes "?" for "ü"** and the command can't tell. The README says what to set first. What's typed when it asks is right everywhere.
- **Notes keep plain line ends** when Windows pipes them.

## Text drawn over itself on scaled screens (Dec 29, 2026)

At every scale but 100, 150 and 200%, letters on the codes screen got bolder with each second, and on Windows the seconds stood on top of each other.

- **The cause** is in GNUstep's `NSView`. It checks whether all that had to be drawn again is covered, and compares almost exactly. Places converted between views differ by a rounding error at 125%, so some labels counted as unfinished and were drawn again without what's behind them. `desktop/VTDraw.m` lets a hundredth of a point pass. GNUstep's gui 0.33 has a fix of its own, so the file can go when the toolchain has that version (it has 7892137b, 0.32).
- **The bottom of a "p" in the search field was cut off,** at 100% by one dot. Cromatica made the strip as high as ascender and descender, which is less than a line. It's in the theme since v0.1.3.
- **The test** is `desktop/Tests/drawn.sh`: seven scales, each compared with itself nine seconds later. The version before fails it at all six above 100%.
- **Fields without a right edge (Dec 30).** Above 100%, the fields of a form ended up to a point past their row, and the search past its bar, so the edge there was cut off. Trellis rounded a field's width up as it does for a label, whose last word mustn't be lost. Trellis 0.14.1 rounds a field like a box, and nothing past the view it's in. `desktop/Tests/edges.sh` looks for fields and buttons that stick out, on six screens at seven scales.

## A new password isn't lost on the way to the site (Dec 29, 2026)

Someone who saw Vault for the first time used it for a day's errands. What came of it:

- **A new password that was typed or copied waits,** encrypted beside the unfinished new entry, until "Replace password" puts it in place or Cancel drops it. Before, going to another entry or a lock lost it, and the site might have had it already. Copying writes it down at once.
- **What's refused stays in its field,** with the reason under it, in an entry and in a new one.
- **On the screen with the one-time codes, Control-V does what "Paste a code" does.** It went into the search and showed the key there.
- **After deleting, the keyboard is in the search.** It stayed on the next entry's Delete button.
- **On an iPhone, what a server sends waits while someone types.** Drawing the screens again closed the keyboard over a form. It's drawn as soon as no field has the cursor. Vault asks the screen for that once a second and doesn't count on iOS's keyboard notices, so it's also right with a keyboard on a cable. Locking never waits.
- **In a small window Tab goes from the search into the entry.** There was no way in without a mouse.
- **An earlier password says how long it was used** ("Until 12 Dec"). It said when it was set, which read as when it was replaced.
- **A message about a change names the entry,** because clicking elsewhere saves too.

## The page in real browsers (Dec 24, 2026)

Tried in Firefox 153 and Chromium 156 on Debian 13, with the code read from a picture of the screen and the password sent by the command. It arrived, and Show, Copy and Done work. After Done, a minute, or leaving and pressing Back, the password is gone, and a code can't be used twice. Not tried: Safari, Windows, a phone's camera, or a real certificate (it was `http://localhost`).

## A full disk (Dec 30, 2026)

Tried on Linux with the vault on a small disk that was filled to the last byte (`desktop/Tests/full.py`).

- **Nothing is lost.** The command refuses a new entry, an import, a new passphrase, a recovery code and a saved copy whole, leaves no piece of a file, and the vault stays as it was. In the app, a new entry and a change stay in their fields with the reason, also across a lock, and Return tries again once there's room.
- **Fixed:** after a new entry was refused for this, the keyboard was on nothing. It now stays in its field.
- **The command says "the disk is full, so nothing was changed".** It used to pass on SQLite's words, or the name of a file nobody had heard of.
- Not tried on Windows, a Mac or an iPhone, and not on the server.

## Hours of use (Dec 30, 2026)

`desktop/Tests/grow.py` locks and unlocks the Linux app, changes entries and walks through the screens, many times each, and measures its memory, open files and threads.

- **Fixed: each unlock kept 1.1 MB.** Vault gave its list of vaults another class once it was on the screen (`object_setClass`), so that arrows work in it. The runtime keeps what's attached to an object in a class of its own, and that was lost with the whole layout of the screen in it. Pop-up buttons now get this for good, and only the marked ones use it. An unlock keeps about 1 kB now.
- **The menu keeps about 19 kB each time it opens.** That's the theme's, and reported there.
- **Windows' own file window** held up the thread that hears of a screen lock, until the window was closed. The vault did lock within a quarter of a second, but Windows waited. It now waits two seconds at most.
- **Fixed: told to end, the Linux app sometimes stayed.** That happens at a logout, for one. GNUstep's screen part quits inside its signal handler, and at a bad moment the app then waited for itself for good, with the vault's file still taken: 2 of 4 times after using its text menu on a busy computer. Vault now has a handler of its own that only passes the word on, and quits as from its menu, or by force after 10 seconds. 12 of 12 times it ended.
- **What's left:** a lock and a change together keep about 45 kB, in many small drawing states of GNUstep's. A hundred of them are 4.5 MB.

## Licence texts in the packages (Dec 30, 2026)

- gnustep-packager 0.1.28 puts the licence texts of the bundled system libraries into both packages and names those it has none for. `desktop/package/licenses` has the rest: libobjc2, libdispatch, and on Windows also GnuTLS, Nettle, GMP, libidn2, p11-kit, giflib and libxslt. MSYS2 has these seven without a text.
- **The packages lacked the texts of the Rust libraries inside Vault,** about 190 on Linux and 160 on Windows. `desktop/package/rust-licenses.py` now collects them from the sources of the build into `Rust.txt`. Three libraries have no text of their own, so it names their authors and adds the MIT text.
- **The Mac and iPhone apps carry one text with all of it (Dec 31),** which `apple/licenses.sh` puts together at each build. The iPhone shows it under Settings, About, and the Mac in the app menu, both as "Licences".

## Without a mouse, at every size (Dec 30, 2026)

`desktop/Tests/keys/keys.py` passes at 100%, 150% and 200% (`SCALE=1.5`), on a screen that's as much larger, on Linux.

- **Search and Add stay in the bar down to 500 points (Dec 31),** such as a screen 1,024 dots wide at 200%. They used to move into a "…" menu that Tab doesn't reach. Now the search field gets narrower, and below 610 points Add is a plus. The test looks at 512 points too.
- **The keyboard went nowhere when the window changed its size,** because GNUstep lays the bar out anew. It goes back to the search field.
