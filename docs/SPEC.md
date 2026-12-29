# Vault password manager build spec

Dec 23, 2026 · @Daniel

Vault is a free, open source password manager that syncs single entries through a server you run. This spec covers the shared core, the Arlen server and the Windows, Linux, macOS and iPhone apps, for coding agents to build in milestones. “Vault” is a working name.

## How to use this spec

- Treat every MUST as a hard requirement and every SHOULD as the default unless a documented reason says otherwise.
- Build one milestone at a time. Start the next only when the current one meets its acceptance criteria.
- Do not settle anything under Open decisions alone. Build the recommendation behind a clear seam and record it in `DECISIONS.md`.
- Never invent cryptography. Use only the constructions named here, from the libraries named here. If one can’t do the job, stop and report.
- If this spec and the code disagree, the spec wins. If the spec looks wrong, stop and report.

Three references go with it:

| Reference | What it settles |
| --- | --- |
| [Interactive mockup](https://claude.ai/artifact/UBmhQahNMjVfn33Ry4fmLA) | Screens, wording and behaviour. This spec wins where they differ. |
| Cromatica design kit (Dec 23, 2026), `spec/` and `mobile/` | Colours, type, geometry and component rules |
| [OpenVault](https://github.com/danjboyd/OpenVault) | Source of the crypto, locked-memory and hardware-key crates |

## Overview

Every entry is encrypted on the user’s device, synced as its own small change, and merged by the devices. The server stores and orders changes it can’t read.

### Goals

- Work fully on one computer with no account and no server.
- Sync entry by entry, so two devices can edit at once without damaging anything.
- Stay usable offline, with every device holding a complete encrypted copy.
- Connect one app to several servers, such as home and work, in one list.
- Do what a password manager needs to do, beautifully, and nothing else.
- Leave no lock-in: a public format, a standalone decryptor, and KeePass import and export.

### Non-goals for version 1

- A web version of the vault. A server that supplies the page could steal every password.
- File attachments, folders inside folders, tags and custom icons.
- An Android app.
- Storing company secrets for programs. That stays in OpenVault.

### Platforms

| Component | Platforms | Built with |
| --- | --- | --- |
| Core library | All of the below | Rust, with a C interface |
| Shared app logic (VaultKit) | All of the below | Objective-C, Foundation only |
| Desktop app | Linux x86\_64, Windows 10 22H2 and 11 x64 | GNUstep with the Cromatica theme |
| Mac app | macOS 26 and later, Apple silicon | Cocoa (AppKit) |
| Phone app | iOS 26 and later | SwiftUI |
| Server | Linux x86\_64 and arm64 | Arlen, PostgreSQL |
| Command-line tool | Linux, Windows, macOS | Rust |

## Decisions

### Settled by the owner

- The password manager is separate from OpenVault. It reuses OpenVault’s crates, not its server.
- Entries sync individually. Whole-file sync is ruled out.
- The app works without a server.
- The server is built on Arlen and accepts Entra ID sign-in.
- A company can recover an employee’s vault. Each server chooses, two people must act, and users always see that it’s on.
- There is no web vault. One password at a time can be sent to another computer.
- There is no separate edit mode, and adding happens in place on the desktop.
- Copy password is petrol and Delete is saffron, on desktop and phone.
- Linux and Windows use GNUstep and Cromatica. The iPhone app is SwiftUI and keeps Apple’s behaviour.

### Open

| # | Decision | Recommendation |
| --- | --- | --- |
| 1 | Name and domain | Choose a name of about six letters, because it must fit beside the Dynamic Island. Buy its domain before the phone app ships. |
| 2 | Entry kinds (login, Wi-Fi, card, note) | Keep them. They decide an entry’s fields and colour. Categories stay optional and separate. |
| 3 | macOS approach | A Cocoa app with standard Mac controls and Cromatica in the content only. |
| 4 | Phone header and tab bar | Try the Cromatica versions first. If swipe-back or scroll-to-top breaks, use Apple’s bars with Cromatica colour behind them. |
| 5 | Windows unlock | Ask for the passphrase once after each start, then allow Windows Hello. See Unlocking. |
| 6 | Licence | ISC for everything written here, matching OpenVault. Arlen stays LGPL-2.1-or-later. |
| 7 | Browser filling | Chrome, Edge and Firefox extension after version 1. |
| 8 | Passkeys | Reserve the field in the format now, and add support after version 1. |
| 9 | Oldest iOS and macOS | 26, for Apple’s credential transfer API and one set of behaviours to test. |

## Architecture

All security-relevant work happens in one Rust core on the device. Each app draws its own screens over the same logic.

*Diagram: Only your own devices can open the vault (architecture · what runs where)*

+ Each of your devices
  + Desktop app · Linux and Windows · GNUstep, Cromatica
  + Mac app · Cocoa
  + iPhone app · SwiftUI, password filling
  + VaultKit · Objective-C: lists, search, categories, undo and wording, shared by every app
  + Core · Rust: encryption, signatures, merging, sync and the encrypted local database
+ Vault server, one or more · Arlen and PostgreSQL · Orders changes and passes them on · Sign-in through Entra or another OIDC provider
+ Ways out of the vault · One password sent to another computer · An entry copied to OpenVault for programs · KeePass file or an encrypted saved copy
+ Each of your devices ↔ Vault server, one or more: encrypted, signed changes
+ Each of your devices → Ways out of the vault: chosen by the user

- **Core** owns every key, every plaintext buffer, the merge rules, the sync protocol and the local database. Nothing above it does cryptography.
- **VaultKit** wraps the core’s C interface in Objective-C. It holds search, grouping, undo, clipboard timing and user-facing wording. It MUST use Foundation only, so it compiles under GNUstep and on Apple platforms, and Swift can call it directly.
- **The apps** contain views and platform services only. If a rule applies to two apps, it belongs in VaultKit.
- **The server** checks who may write, assigns order, stores ciphertext and relays. It never holds a key that opens an entry.

The core takes these crates from OpenVault: `crypto` (X-Wing, XChaCha20-Poly1305, HKDF, paired signatures, Shamir), `memlock`, `platform-tpm`, `platform-win`, and the macOS Secure Enclave helper. Pin them to a commit and share fixes upstream. Do not fork them silently.

## Threat model

Assume the server is hostile and the user’s own unlocked device is honest. Everything else follows from those two lines.

| Threat | What protects the user | What remains |
| --- | --- | --- |
| Server database stolen, or read by its operator | Entries, titles, sites and usernames are encrypted on the device | Who syncs, when, how many entries, and rough sizes |
| Server changes, invents or replays data | Every change is signed and chained, and devices check it | None for content |
| Server hides recent changes from one device | Each change records what its author had seen, so devices notice once they share any later change | A device cut off completely can’t tell |
| Attacker signs in with a stolen Entra account | Sign-in gives no key. An existing device must approve the new one. | They see encrypted data only |
| Server offers a false device or member | Keys are approved with a pairing code the server never sees | None if the code is really compared |
| Lost or stolen computer, locked | The local database is encrypted, with its key held by hardware where possible | A weak passphrase, on machines without a security chip |
| Encrypted traffic recorded now, broken later | Keys are shared with X25519 and ML-KEM-768 together | None known |
| Malware running as the user while unlocked | Nothing reliable. Short clipboard life and auto-lock reduce exposure. | It can read what the user can read |
| Borrowed computer watched by malware | Only one chosen password ever reaches it | That password. The app advises changing it. |
| Member removed from a shared vault | A new vault key protects everything written afterwards | Passwords they already saw. The app lists them to change. |
| Malicious app update | Signed, reproducible builds | Trust in the project’s release keys |

The apps MUST NOT claim more than this table. In particular, disabling an Entra account stops syncing but does not erase that person’s offline copy.

## Data model

A person has devices and vaults, a vault has entries, and an entry is a series of encrypted revisions. A private vault is a shared vault with one member, so sharing needs no second format.

| Object | What it is | Visible to the server |
| --- | --- | --- |
| User | A list of signed statements about the person’s devices. The user ID is the hash of the first statement. | Yes: public keys and statements |
| Device | One installation, with its own signing and encryption keys | Public keys. The device name is encrypted. |
| Vault | A log of revisions and membership statements | Random ID, members, order |
| Entry | One login, Wi-Fi network, card or note | Random ID only |
| Revision | A full copy of one entry after a change | Header, sizes, time received |

### Entry contents

Every entry has a title, kind, optional category and optional notes. The kind decides the rest:

| Kind | Colour | Fields | Offered when filling |
| --- | --- | --- | --- |
| Login | Petrol | Username, password, sites, one-time code, passkeys (reserved) | Yes |
| Wi-Fi | Olive | Network name, password, security type | No |
| Card | Saffron | Name on card, number, expiry, security code | Later |
| Note | Aubergine | Text | No |

- Changing the kind MUST keep fields the new kind doesn’t show, so changing back loses nothing.
- A category is plain text the user types. There is no category object, and the server never sees one.
- Each entry keeps its last 20 replaced passwords with the time of each change.

### Encoding

- Contents are deterministic CBOR (RFC 8949, section 4.2). IDs are 128 random bits.
- Each revision has two encrypted parts. The **summary** holds title, kind, category, username, sites and the network name. The **secrets** hold everything else.
- The app opens summaries at unlock to show and search the list. It MUST open secrets only when a value is shown, copied, edited, filled or checked for health.
- Both parts are padded to 256, 512, 1,024 or 2,048 bytes, then to multiples of 4,096. An entry is limited to 64 KiB.
- Unknown fields MUST be kept and written back, so an older app never damages a newer entry.

## Cryptography and keys

The parts are standard and already used in OpenVault. The protocol that joins them is new, so an outside specialist MUST review it before anyone but the owner relies on it.

*Diagram: Each key opens the next, and the server never holds one it can use (keys · what opens what)*

+ Security chip · fingerprint, face or PIN
+ Passphrase · stretched with Argon2id
+ Printed recovery code · 160 random bits
+ Device keys · one set per device
+ Recovery keys · a device that is only paper
+ User key · encrypted to each device, never shared
+ Vault key, numbered · encrypted to each member
+ One key for each revision's summary and secrets
+ Printed recovery code → Recovery keys
+ Device keys → User key
+ Recovery keys → User key
+ User key → Vault key, numbered
+ Vault key, numbered → One key for each revision's summary and secrets
+ Device keys ← Security chip; Passphrase

### Algorithms

| Use | Construction |
| --- | --- |
| Encrypting entries and local data | XChaCha20-Poly1305, random 192-bit nonce |
| Encrypting a key to a device or person | X-Wing (X25519 with ML-KEM-768), then HKDF-SHA-512 and XChaCha20-Poly1305 |
| Deriving keys | HKDF-SHA-512 with a fixed label for each purpose |
| Signatures | Ed25519 and ML-DSA-65 together. Both MUST verify. |
| Hashes | SHA-512/256 |
| Pairing messages | HMAC-SHA-512 |
| Passphrases | Argon2id: at least 64 MiB, 3 passes, 4 lanes (RFC 9106). Desktops raise the memory until it takes about a second. |
| Hardware-held keys | P-256, the only curve common to TPMs and the Secure Enclave. Used only to protect local data. |

### Rules

- Every encryption MUST bind its context: format version, vault, entry, revision, vault key number and part. Moving data to another place then makes it fail to open.
- Every signed message MUST start with a label naming its purpose. Reuse OpenVault’s `sign` interface.
- Each revision’s two keys come from the vault key by HKDF, with the revision ID and part name in the label.
- Keys and opened secrets MUST live in `memlock` buffers and be wiped after use. Text handed to a toolkit’s text field can’t be wiped reliably, so keep it there as briefly as possible.
- The app checks signatures when data arrives and again before showing a change of members or devices.
- No algorithm is negotiated. A format version names one fixed set.

### Pairing a device

The new device creates its keys and a one-time secret. It shows the secret as a QR code (128 bits) or as 20 characters to type (100 bits).

1. The new device sends the server its public keys, with an HMAC under the secret.
2. An unlocked device scans or types the secret, then checks the HMAC.
3. That device adds the new one to the signed user log and encrypts the user key to it.
4. It returns the user ID with its own HMAC, so the server can’t slip the new device into a false account.

The secret works once, expires in 10 minutes and MUST NOT pass through the server. Do not shorten the typed code: an attacker could then guess it offline.

### Removing, sharing and recovering

- Removing a device creates a new user key and new vault keys for that person’s vaults. Old entries are not re-encrypted, because the removed device could already read them.
- Adding a member means confirming their user ID, by QR code or by comparing 20 characters by voice. The app remembers the result.
- Removing a member creates a new vault key and lists the passwords they could see, to be changed.
- The recovery code produces its keys by HKDF and is entered in the user log like any device. It needs no Argon2id because it is random.
- Company recovery adds a recovery member to an employee’s work vaults, shown in the member list. Its key is split between administrators with Shamir’s scheme so that two must act. Each use is a signed statement the employee sees.

## Sync and merging

A device sends each change as one signed revision. The server gives it the next number in the vault’s log, and devices ask for everything after the last number they have.

### Revision header

The server can read these fields and MUST NOT need any others:

| Field | Purpose |
| --- | --- |
| Format version, vault ID, entry ID, revision ID | Identity |
| Parents | The revisions this one replaces |
| Vault key number | Which key opens it |
| Author device, its running count of revisions, and the hash of its last header | Finds missing revisions from one device |
| Last log number and log hash seen | Finds a server showing different histories |
| Hashes and sizes of both parts | Lets the server drop old contents but keep a checkable header |
| Paired signature | Covers all of the above |

The log hash for number *n* is the hash of the previous log hash and the header of revision *n*. The server returns it, and every device computes it too.

### Saving a change

1. The app writes the revision to the local database and shows the result at once.
2. It queues the revision for the server. Offline, the queue waits.
3. The server checks the signature, membership and key number, then assigns the next log number in one transaction.
4. Other devices hear that the vault has something new and fetch it.

Resending is always safe: a known revision ID returns its existing number.

### Merging

Each field stores the device that last set it and a change number, one higher than any that device had seen. Each revision also stores the highest change number it has seen from every device. Comparing the two tells the core whether one change came after another or both happened apart.

| Two devices, apart, changed | Result |
| --- | --- |
| Different fields | Both changes are kept |
| The same password, card number or one-time code | Both are kept, and the app asks which one works. The other goes to earlier passwords. |
| Another field | The higher change number wins, with ties broken by device ID. The other is kept in history. |
| One deleted the entry, one edited it | The entry comes back with the edit, and the status bar says so |
| Both replaced a password with the same value | One value, no question |

Merging MUST give the same result in any order, any grouping and with repeats. Clocks MUST NOT decide anything; times are for display.

### Deleting and tidying

- Delete marks the entry deleted. It stays in Recently deleted for 30 days, and Undo is always there.
- After 30 days, or on Delete forever, the app writes a revision with no contents. An offline device’s later edit brings the entry back in full and tells the user.
- The server MAY drop the contents of a revision once a newer one replaces it and 90 days have passed. It MUST keep headers and every current revision.
- A new device downloads current revisions and all headers, so it can still check the whole log.

### When something is wrong

| Finding | What the app does |
| --- | --- |
| Bad signature or changed contents | Refuses the revision, keeps its own copy, stops syncing that vault and says so |
| Log hash differs from its own | Stops syncing that vault and names the server as the cause |
| Server has fewer revisions than before | Treats it as a restored backup (see Backups) and asks an owner to confirm |
| Vault key number unknown | Fetches membership, then retries once |

## Local storage and unlocking

Each device keeps a complete copy in one SQLite file, with every entry still encrypted inside it. The operating system’s key store protects only the key that opens it.

### Local database

- Entries are stored exactly as signed and received. Device keys, settings, the server list and the send queue are encrypted under a local key.
- Titles, sites and usernames MUST NOT appear in the file, its journal, logs, window titles or crash reports.
- Search runs over opened summaries in memory. Nothing searchable is written to disk.
- Writes are atomic. Killing the app at any moment MUST leave a database that opens.
- One process owns the database. The phone’s filling extension opens it read-only.

### Unlocking

| Platform | Every day | After a restart, or if that fails |
| --- | --- | --- |
| iPhone | Face ID or Touch ID through the Secure Enclave | iPhone passcode, then the app passphrase |
| Mac | Touch ID through the Secure Enclave | App passphrase |
| Windows | Windows Hello, once unlocked since the app started | App passphrase |
| Linux | PIN checked by the TPM, if there is one | App passphrase |

The passphrase belongs to that device, never leaves it and is not a master password. Adding or removing a fingerprint or face on Apple devices MUST require the passphrase again.

Windows needs the passphrase at start because Windows Hello signs rather than encrypts. Bitwarden [combines a Hello signature](https://community.bitwarden.com/t/windows-credentials-manager-has-bitwardens-credentials-in-it-what-why-is-this-a-security-issue/85928/31) with a value held in memory after the first unlock, for the same reason. An earlier design [let any program running as the user](https://blog.redteam-pentesting.de/2024/bitwarden-heist/) fetch the key without a Hello prompt. The core MUST NOT store a usable key in Windows Credential Manager.

### Locking

- Lock after 5 minutes idle by default, and at once on sleep, screen lock or user switch.
- Locking wipes keys and opened text and returns to the list. An unfinished new entry is saved encrypted and reopened after unlock.
- Copied secrets clear from the clipboard after 30 seconds, but only if the clipboard still holds them.
- Copies MUST be marked private: `x-kde-passwordManagerHint` on Linux, the clipboard-history and cloud-clipboard exclusions on Windows, `org.nspasteboard.ConcealedType` on macOS, and local-only with an expiry on iOS.

### Getting back in

Without a server, losing the computer loses the vault unless there is a copy elsewhere. So first-run setup MUST offer a printable recovery code and a saved copy in a folder the user picks. If they skip it, Settings and the status bar keep a quiet reminder until it’s done.

## Server on Arlen

The server is a small Arlen application over PostgreSQL that checks, orders, stores and relays. It serves no vault pages.

### What to use from Arlen

| Need | Use |
| --- | --- |
| Entra and other OIDC sign-in | The auth module’s `authModule.providers`, with authorization code and PKCE |
| Database access and changes | Arlen’s PostgreSQL adapter and migrations |
| Telling devices about news | `ALNPgEventStreamBroker`, carrying only a vault ID and log number |
| The revision log | Our own tables. `ALNPgEventStreamStore` may demand a full resync outside its replay window, and it has no rule for dropping old contents. |
| Checking signatures | A Rust library, `vault-verify`, called through C. It contains no code that opens entries. |
| Rate limits | Counters in PostgreSQL. Arlen’s built-in limiter needs a single worker. |
| Running in production | `propane` behind a TLS proxy |

### Joining and signing in

A server uses one or both of these ways in:

- **Invitation (home).** The administrator makes a link or QR code holding the address, a one-time code and the server’s certificate fingerprint. No email address or account password is needed.
- **Work account.** The app opens the system browser for Entra or another OIDC provider. The server returns a one-time code to the app, which it exchanges with PKCE.

Either way, the device then registers its public keys. From then on it signs a fresh server challenge to get a 15-minute access token. Work accounts MUST sign in again every 30 days by default, which an administrator can change.

Joining only allows a device to connect. It still needs pairing with an existing device, or the recovery code, before it can read anything.

### Interface

Requests and replies are CBOR over HTTPS, under `/v1`:

| Method and path | Does |
| --- | --- |
| `GET /server` | Name, versions, ways to join, recovery policy, restore number |
| `POST /join` | Uses an invitation or sign-in code to register a device |
| `POST /session/challenge`, `POST /session` | Device signature in, access token out |
| `POST /pairings`, `GET` and `PUT /pairings/{id}` | Carries pairing messages |
| `GET` and `POST /users/{id}/log` | Reads or adds device statements |
| `GET /vaults` | Vaults this user belongs to, with latest numbers |
| `GET /vaults/{id}/log?after=N` | Headers and contents after *N*, in pages of 500 |
| `POST /vaults/{id}/revisions` | Adds up to 100 revisions |
| `POST /vaults/{id}/members` | Adds a signed membership statement |
| `GET /notices` | Server-sent events: vault ID and log number |
| `POST /sends`, `PUT /sends/{id}`, `DELETE /sends/{id}` | Relays one password (see Send to computer) |

Errors return a stable code and a request ID. A device that isn’t a member MUST get the same reply as for a vault that doesn’t exist.

### Tables

| Table | Holds |
| --- | --- |
| `users`, `user_statements` | User IDs and signed device lists, plus an OIDC subject for work accounts |
| `devices`, `sessions` | Public keys, last contact, hashed tokens |
| `vaults`, `memberships` | Latest log number and hash, current members, encrypted vault keys |
| `revisions` | Header, log number, log hash, contents until dropped |
| `pairings`, `sends`, `invitations` | Short-lived rows, deleted on use or expiry |
| `events` | Administrator actions, sign-ins and refused requests |

- Adding a revision MUST lock the vault row, check, number, store and commit in one transaction. The notice goes out only after the commit.
- `(vault_id, log_number)` and `revision_id` are unique.
- Logs MUST NOT contain request bodies, tokens, codes or complete IP addresses.

### Administration

There is no administration website in version 1. A command, `vaultserver`, covers `setup`, `invite`, `users`, `devices`, `disable`, `policy`, `backup`, `restore`, `upgrade` and `doctor`. An administrator can disable people and see sizes and dates, but never entry names.

### Installing

Home installation MUST take one command and under 10 minutes on a new Debian or Ubuntu machine.

- Ship a container set with the Arlen app, PostgreSQL and a TLS proxy, started by one Compose file. Ship Debian packages for people who don’t want containers.
- `vaultserver setup` asks for an address, tests it, creates the certificate and prints the first invitation as a QR code.
- With a public address, certificates come from an ACME provider. On a private network, the app trusts the self-signed certificate named in the invitation, and no other.
- `upgrade` makes a backup first, and `doctor` explains every fault in plain words with the fix.

### Backups

A backup is one file of encrypted data, taken nightly by default and kept for 30 days. It needs no key to make and reveals nothing beyond the threat table.

Restoring raises the server’s restore number. Devices then see that the log went backwards, ask a vault owner to confirm, and send back whatever the server lost. The app shows, for example, “Your Home server was restored to December 20. 4 changes were put back.”

## Send to computer

The phone can show one password on a computer that isn’t yours, without signing in there. The computer opens a small page on the user’s own server, and the phone sends the password to it.

### What the person does

1. On the computer, open the address the phone shows, such as `passwords.home.example/get`. The page shows a QR code and two matching words, such as *Maple 47*.
2. Start in either of two ways:
   - In the app, open an entry, tap **Send to computer** and scan.
   - Scan with the iPhone’s Camera. The link opens the app, which offers the open entry first or asks which password to send.
3. The phone shows the entry, the address and the matching words. Tap **Send**.
4. The page shows the username and password for 60 seconds, each with a Copy button, then clears them.

**Type it instead** shows the password in large letters on the phone, for a computer with no internet.

### How it works

- The page makes a one-time X-Wing key. The QR code holds the server address, the send ID and a hash of that key.
- The phone gets the key from the server and MUST check it against the hash. It then encrypts one username and one password to it.
- The code is a link to the project’s own domain, because an iPhone opens an app only for domains built into it. The details sit after the `#`, which browsers don’t send to the site.
- The app MUST refuse servers the user hasn’t added. A send expires after 2 minutes, works once and is deleted on delivery.
- The page MUST have no outside scripts, a strict content security policy, no caching and no storage. Its encryption code is the core’s, compiled to WebAssembly.

### Limits to state plainly

- Whoever runs the server could change this page and read passwords sent through it. That’s why it runs on the user’s own server and only one password is ever sent.
- A bad computer can see what it’s shown. After sending, the app offers a reminder to change that password.
- The confirmation tells people to stop if they can’t see the computer themselves, in case someone sent them the code.
- `/get` and its relay need a public address. The rest of the server MAY stay behind a VPN, so `setup` offers this split.

If the app isn’t installed, the project’s page explains what the code is for. It MUST NOT ask for a password.

## Behaviour shared by all apps

Every app does the same few things in the same words. VaultKit holds these rules, so they are written and tested once.

### First run

The app opens with **Start** and **Connect to a server**. Start asks for a passphrase, offers the recovery code and saved copy, then offers to import from KeePass. It MUST NOT ask for an email address, an account or a server.

Connecting a server later keeps every entry and moves nothing between formats. The user picks which server holds the existing vault.

### Finding and copying

- The list is sorted by name. Typing anywhere searches titles, usernames, sites and categories.
- Search ignores case and accents, and puts matches at the start of a title first.
- On a keyboard, typing part of a name and pressing Return copies its password.
- Results from every server appear together. The server is shown as a word, never as a colour.

### Reading and editing

There is no edit mode. Clicking or tapping a value edits it.

- Return keeps the change, Escape cancels it, and clicking away keeps it. Undo appears in the status bar.
- Replacing a password shows the old and new ones together, because sites ask for both.
- **Changed 12 days ago** opens earlier passwords, each with Copy and Restore.
- Missing optional fields appear as one joined ivory button, such as **+ Category** and **+ Notes**.
- Nothing in the apps looks like a web link.

### Adding

- **Add** opens a joined chooser: Login, Wi-Fi, Card, Note. Login is already selected.
- A new login arrives with a generated password of four words and a number, such as *Velvet-Summit-Raven-83*. It MUST come from the core’s random generator and carry at least 50 bits of randomness.
- Selecting another entry while adding MUST NOT lose anything. The draft stays at the top of the list as **New password** until it’s saved or discarded.
- Categories stay out of sight until the user makes one. After that, the list groups by them.

### One-time codes

**One-time codes** shows every code the vault can make, so nobody needs Google Authenticator beside it. Each line has the entry’s name, the code, and the time it has left.

- A click or tap copies the code. So does Return, for the first one that matches the search.
- A login may have only a code and no password. Codes for sites without a login in the vault arrive that way.
- Codes that count instead of using the time (HOTP) are supported. The new count MUST be stored before the code is given, so that no code is given twice. When devices disagree, the highest count holds.
- A code is added from a QR code: with the camera on an iPhone, from a copied picture or a file elsewhere. Typing the site’s setup key stays possible.
- The secret a code comes from MUST NOT be shown on this screen or copied from it.
- An entry’s sealed outline says whether it has a code. The screen opens only those entries, and only when a new code is due.

A code in the same vault as its password protects against a password that leaked elsewhere, and not against someone who can open the vault. The apps’ help MUST say so. Whoever wants the two apart keeps codes in another app.

### Password advice

- Strength appears only while someone types their own password, using zxcvbn on the device.
- “Also used for Mail” appears when a typed password matches another entry.
- **Health** lists reused, weak and old passwords, worked out on the device. Checking against known breaches is off by default and comes after version 1.

### Servers

- Settings lists each server with its name, state and last sync. Each needs its own sign-in.
- **Bring my servers with me** keeps the server list in the user’s encrypted settings, so a newly paired device knows them.
- Moving an entry to another server creates it there, then deletes it here, with one Undo for both.
- If a server allows company recovery, its row says “Your company can recover this vault” and names the rule.

### Messages

Messages say what happened and what to do, in one sentence, in the status bar. There are no floating notices. Offline is a quiet word beside the server name, not a warning.

## Desktop app: Linux and Windows

One GNUstep app serves both systems, drawn by the Cromatica theme and pack. The screens follow the mockup, and the kit settles every measurement.

### Window

| Part | Contents |
| --- | --- |
| Header, 60 points | Aubergine title plane with the app menu, search field, cinnabar **Add**, window controls |
| List, left | One row per entry: kind tile, title, username, and server when there is more than one |
| Card, right | The selected entry, with a title plane in its kind’s colour |
| Card footer | Saffron **Delete** at far left, petrol **Copy password** at right |
| Status bar | Last action with Undo, sync state, lock countdown under one minute |

- The app menu has two columns: Show, Passwords and Settings. There is no separate menu bar or toolbar.
- Adding happens in the card, in place. Only pairing, import, sharing and first run use a sheet.
- The window works down to 720 × 480 points. Below 860 points wide, the list and card take turns.

### Colour rules

- Saffron means a delete that can be undone. Cinnabar means it can’t, as in **Delete forever**. This overrides the kit’s cinnabar for all deletes, by the owner’s choice.
- White labels on saffron follow the kit. Its Accessible labels setting MUST switch them to dark, because white on saffron has only 2.39:1 contrast.
- A region has at most one strong coloured button. All others are ivory, or graphite in dark mode.

### Keyboard

| Key | Action |
| --- | --- |
| Any letter, or Ctrl+F | Search |
| Up and Down | Move through the list |
| Return | Copy password, or keep an edit |
| Ctrl+B | Copy username |
| Ctrl+T | Copy one-time code |
| Ctrl+Shift+T | Show all one-time codes |
| Ctrl+N | Add |
| Ctrl+Z | Undo |
| Delete | Delete the selected entry |
| Ctrl+L | Lock |

Every action MUST be reachable by keyboard, with the kit’s 2-point focus ring.

### Building

- Use clang, libobjc2 and ARC. All of the UI is built with Trellis, including the list, card and header (changed by the owner on Dec 23, 2026; see `DECISIONS.md`).
- Windows uses the same MSYS2 `CLANG64` tools as Arlen’s Windows preview.
- The kit puts Windows outside Cromatica 1.0. The Windows app therefore needs that port, or an agreed plainer fallback, before it can ship.
- Ship an AppImage and a Debian package for Linux, and a signed installer for Windows. Each includes the theme, fonts and GNUstep libraries.
- The app MUST NOT need administrator rights to run.

## Mac app

Build a Cocoa app that behaves like any good Mac app, with Cromatica inside the content only. The frame belongs to Apple and the entry belongs to Cromatica.

| Option | For | Against |
| --- | --- | --- |
| **Cocoa with Cromatica content (recommended)** | Touch ID, password filling, accessibility and Mac habits come from Apple. Shares VaultKit with the desktop app. | A second set of views to keep |
| GNUstep on macOS | One set of desktop views | Feels foreign, and GNUstep’s theme hooks don’t run inside Cocoa |
| SwiftUI shared with the iPhone | Shares views with the phone | Less control over keyboard, lists and in-place editing |

### Who decides what

| Apple’s | Cromatica’s |
| --- | --- |
| Window frame, buttons, toolbar and full screen | Kind tiles in the list |
| Menu bar, with every command and its shortcut | Title plane on the entry card, in the kind’s colour |
| Buttons, text fields, menus, sheets and alerts | Cromatica Sans for the entry title and values |
| Scrolling, selection, focus and text editing | Petrol as the accent when the user hasn’t chosen one |
| Settings window, light and dark, Reduce Motion | The app icon |

### Requirements

- Write it in Objective-C over VaultKit. Use Swift only where Apple offers no Objective-C interface.
- Use a two-pane split view with a standard toolbar: search, Add and lock.
- Copy password is the prominent button, tinted petrol. Delete is a standard button tinted saffron. Neither imitates Cromatica’s 3D surface.
- Use Command shortcuts in place of Ctrl. Command-comma opens Settings and Command-Z undoes.
- Unlock with Touch ID through a Secure Enclave key that stops working when fingerprints change.
- Include a password-filling extension (`ASCredentialProviderViewController`) sharing its logic with the iPhone’s.
- Ship outside the Mac App Store first, signed and notarised. Keep the sandbox on so the store remains possible.

## iPhone app

The app must first behave like an iPhone app, then look like Cromatica. Where the two conflict, Apple’s behaviour wins.

### Behaviour that MUST work

- Swiping back from the left edge, including halfway and cancelled.
- Tapping the top of the screen to scroll to the top.
- Tapping the selected tab to return to its first screen.
- Standard push, sheet, swipe-to-dismiss and keyboard animations.
- Swipe actions and touch-and-hold menus on rows.
- Dynamic Type to the largest size, VoiceOver, Reduce Motion, Increase Contrast, light and dark.

### Look

The kit’s `mobile/README.md` is a guideline, not a template. Keep these parts:

- One aubergine title plane meeting an ivory or graphite toolbar plane at a single S-shaped seam beside the Dynamic Island.
- Flat rows 58 points high with a coloured kind tile. The kind’s colour appears nowhere else in the row.
- Quiet section labels, shown only when categories exist.
- A joined Show and Copy control at the end of the password field.
- Three tabs: Vault, Health and Settings.

Build the header and tab bar over `NavigationStack` and `TabView`, so Apple’s gestures still work. If any listed behaviour breaks on a real iPhone, use Apple’s bars with aubergine content scrolling behind them.

### Screens

| Screen | Contents |
| --- | --- |
| Vault | Title, **New**, entry list. Pulling down shows search. |
| Entry | Title plane, fields edited by tapping, saffron **Delete**, petrol **Copy password**, ivory **Send to computer** in the header |
| New | A sheet with the kind chooser. Swiping it away with typed content asks whether to keep the draft. |
| Send to computer | Address, scanner, choice of entry, confirmation, **Type it instead** |
| Health | Reused, weak and old, each leading to its entries |
| Settings | Servers, unlocking, recovery, import, saved copy, about |

The server’s name appears at the bottom of an entry, as “On your Home server”, and not under its title. A Wi-Fi entry can show a code that lets a guest’s phone join.

### Filling passwords

The filling extension is part of the first release. It opens the shared encrypted database read-only and unlocks with Face ID.

- It offers logins whose site matches the page’s registered domain, and lists the rest under search.
- It fills passwords and one-time codes. Passkeys follow after version 1.
- Suggestions above the keyboard need sites and usernames stored in Apple’s credential list. This is on by default, explained in one line, and can be turned off.
- The extension MUST stay within its memory limit with 5,000 entries. That’s why it never runs Argon2id.

### Syncing

The app syncs when opened, after each change and during background refresh. Push notifications would need a relay run by the project, so version 1 has none.

## Command line, import and export

Anyone must be able to leave, with everything, using a tool that needs neither the app nor the server.

### Command-line tool

The tool is `vault`, a single file built on the core. It does what the apps do, which also makes it the main test driver.

| Command | Does |
| --- | --- |
| `vault open FILE` | Opens a saved copy with its recovery code or passphrase, with no server |
| `vault list`, `vault get NAME` | Lists entries, or copies one password. Printing needs `--show`. |
| `vault add`, `vault edit`, `vault rm` | Changes entries |
| `vault import`, `vault export` | Converts formats |
| `vault check` | Verifies every signature and hash in a database |
| `vault pair`, `vault sync` | Adds this device, syncs now |

Secrets MUST NOT be accepted as command arguments, because other programs can read those.

### Formats

| Format | In | Out | Notes |
| --- | --- | --- | --- |
| KeePass (KDBX 3.1 and 4) | Yes | Yes, as version 4.1 | Groups become categories. Recognises KeePassXC one-time codes. |
| Saved copy | Yes | Yes | One encrypted file, documented with test vectors |
| CSV | Yes | Yes, after a warning | For other password managers |
| Apple credential transfer | Yes | Yes | iOS and macOS 26, using the FIDO [Credential Exchange Format](https://fidoalliance.org/specs/cx/cxf-v1.0-ps-errata-20260309.html) |
| Google Authenticator’s export QR codes | Yes | No | From a picture or the camera. It says which of several codes are still missing. |
| GNOME Authenticator’s backup (addresses as text) | Yes | No | Steam’s own kind isn’t supported and is listed. |

- Import MUST finish with a list of anything it couldn’t bring, such as attachments or custom fields moved to notes. It never changes the original file.
- Importing the same file twice MUST NOT create duplicates. IDs MUST NOT say anything about what was imported.
- A code goes into the login it belongs to if exactly one in the person’s own vault has the same username and site and no code yet. Otherwise it becomes an entry. The report names each login it changed.
- The Rust `keepass` crate still marks [writing KDBX as experimental](https://docs.rs/crate/keepass/latest). Test every export by opening it in KeePassXC.

### Copying to OpenVault

**Copy to OpenVault** appears only on computers with `vaultctl` set up. The app asks for the secret’s name there and passes the password through standard input. OpenVault’s own rules and approvals then apply. Nothing stays linked, and nothing is read back.

## Repository, standards and testing

One repository holds everything, so a format change and every app that reads it land together.

```
format/         the public format, protocol and test vectors
core/
  crypto-use/   only calls OpenVault's crypto crate
  model/        entries, encoding, merging
  store/        SQLite and locking
  sync/         network client and send queue
  ffi/          C interface
  verify/       signature checks for the server
  web/          WebAssembly for the /get page
cli/            vault
VaultKit/       Objective-C, Foundation only
desktop/        GNUstep app
mac/            Cocoa app and filling extension
ios/            SwiftUI app and filling extension
server/         Arlen app, migrations, vaultserver, packages
```

### Standards

- Rust: no `unsafe` outside `ffi` and platform code, `clippy` clean, `cargo-deny` and `cargo-vet` in every build.
- Objective-C: ARC, all warnings as errors, and builds under both GNUstep and Apple’s tools.
- The C interface returns error codes, never aborts, and says who frees each buffer. A Rust panic MUST NOT cross it.
- Dependencies are pinned. Releases are signed and can be rebuilt to the same bytes where the platform allows.
- `format/` is written so that a stranger could build a compatible app from it.

### Testing

| Area | Test |
| --- | --- |
| Format | Test vectors for every structure, run by the core, the server and an independent Python reader |
| Merging | Random edits on 2 to 5 simulated devices, in any order, always end identical and lose no password |
| Crashes | Stop the app and server at every write step. Both databases still open. |
| Hostile server | A test server that alters, drops, reorders, repeats, forks and rolls back. Each is caught or listed in the threat table. |
| Parsing | Fuzz everything read from the network, files and QR codes |
| Leaks | Search databases, logs, memory dumps after locking, and crash reports for planted passwords |
| Screens | Screenshots in light, dark, large text and right-to-left, compared with approved ones |
| Speed | 5,000 entries: unlock under 1 second after key release, search under 50 ms per letter |
| Real devices | An iPhone with a Dynamic Island and one without, Windows 10 and 11, Debian and Ubuntu |

Tests use invented data only.

## Milestones and acceptance criteria

The first useful release is M2, a Linux app with no server. Nobody but the owner should keep real passwords in it until M7 passes.

*Diagram: Staff use waits for every app and an outside review (milestones · what waits for what)*

+ M0 Proofs · the risky parts, tried first
+ M1 Core and command · format, merging, KeePass
+ M3 Server and sync · pairing, invitations, backups
+ M2 Linux app · needs no server
+ M4 iPhone app · filling, Send to computer
+ M5 Windows and Mac · remaining desktop apps
+ M6 Work features · Entra, sharing, recovery
+ M7 Review and release · outside specialist
+ The owner can use it daily from M2, with KeePass kept as a second copy
+ M0 Proofs → M1 Core and command
+ M1 Core and command → M3 Server and sync
+ M1 Core and command → M2 Linux app
+ M6 Work features → M7 Review and release
+ M6 Work features ← M2 Linux app, M4 iPhone app, M5 Windows and Mac
+ M3 Server and sync → M4 iPhone app, M5 Windows and Mac

| Milestone | Builds | Done when |
| --- | --- | --- |
| M0 Proofs | Small tests of each item in Risks to check first | Each has a yes, or a fallback recorded in `DECISIONS.md` |
| M1 Core and command | `format/`, core, local database, merging, `vault`, KeePass import and export | A real KeePass file goes in and out, and KeePassXC opens the result. The Python reader opens a saved copy. The merge tests pass 1 million random runs. |
| M2 Linux app | VaultKit and the GNUstep app with no server | The owner uses it daily for two weeks. Every mockup behaviour works by keyboard and mouse. Nothing leaks in the leak tests. |
| M3 Server and sync | Arlen server, invitations, pairing, notices, backup and restore, install | Two computers edit offline and end identical. The hostile-server tests pass. A new user installs it in under 10 minutes. A restored backup loses nothing. |
| M4 iPhone app | SwiftUI app, filling extension, `/get` page | Every behaviour in the iPhone list works on real phones. Both ways of sending a password work, including from the Camera. |
| M5 Windows and Mac | Windows build, Cocoa app, Mac filling | Both pass the shared behaviour tests. Windows Hello and Touch ID unlock as described. |
| M6 Work features | Entra sign-in, shared vaults, company recovery, copy to OpenVault | A disabled Entra user can’t sync. A removed member can’t read later entries. Recovery needs two administrators and is visible to the employee. |
| M7 Review and release | Outside review, fixes, signed releases | No open high or medium findings in the protocol, core, server or apps |

Shared vaults still need screens designed before M6 begins. Browser filling and passkeys come after M7.

## Risks to check first

These assumptions have not been tested. Try each in M0, before anything depends on it.

| Assumption | How to check | If it fails |
| --- | --- | --- |
| Cromatica runs well on Windows | Draw the header, list and card on Windows 10 and 11 at 100% and 150% scale | Budget the port, or ship Windows with a plainer theme |
| The phone’s custom header keeps Apple’s gestures | A SwiftUI proof with a list and one entry, on real iPhones | Apple’s bars with Cromatica colour behind |
| A GNUstep app can call Windows Hello | A small test through the Rust core, with the prompt attached to our window | Passphrase only on Windows |
| OpenVault’s `crypto` crate builds for iOS, and its needed parts for WebAssembly | Build both. Its Ed25519, ML-DSA and HKDF come from `aws-lc-rs`. | Use OpenVault’s planned second provider, checked against the same test vectors |
| The filling extension fits Apple’s memory limit | Open 5,000 entries on the oldest supported iPhone | Keep a smaller encrypted index for filling |
| VaultKit compiles unchanged under GNUstep and Apple’s tools | Build it and run its tests on both from the first week | Keep platform differences in one file |
| Arlen’s notices work through a TLS proxy for hours | 1,000 idle connections for 24 hours | Poll every 60 seconds while the app is open |
| Arlen, PostgreSQL and the proxy install as one unit | Clean machines, both processor types | Debian packages first, containers later |

Paired signatures add about 3.4 KB to every revision. For 5,000 entries changed ten times each, that is roughly 170 MB of headers, so M1 MUST measure real sizes and settle whether old headers can be condensed.
