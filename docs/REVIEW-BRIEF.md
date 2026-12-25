# Brief for an outside reviewer

Nobody outside the project has reviewed this yet, and nobody but the owner should
rely on it until someone has. This page says what we'd ask that person to look at.

## The question

Vault promises that the server can't read, change or invent anything. The parts are
standard. The protocol that joins them is ours, and that is what we need reviewed.

> Assume the server is hostile and the user's own unlocked device is honest. Does
> anything in [the threat table](SPEC.md#threat-model) turn out to be false?

A finding is useful even if it only says that the table claims too much.

## What to read, in order

1. The [threat model](SPEC.md#threat-model) and the spec's section on cryptography.
2. [FORMAT.md](../format/FORMAT.md), 11 sections. It is meant to be enough to write
   another reader, and `format/` has one in Python that shares no code with ours.
3. [SERVER.md](../format/SERVER.md), for pairing, signing in, restoring and sending.
4. [DECISIONS.md](../DECISIONS.md), for where we left the spec and why.

## What matters most

| Order | Part | Where | Size |
| --- | --- | --- | --- |
| 1 | Checking a person's list of devices and a vault's log | `core/verify` | 1,400 lines |
| 2 | Pairing a new computer through a server that lies | `core/store/src/pairing.rs` | 280 |
| 3 | Sync: what a server can hide, repeat or reorder | `core/store/src/session/sync.rs` | 1,300 |
| 4 | Sharing, and company recovery | `core/store/src/session/shared.rs`, `company.rs` | 530 |
| 5 | Keys: making, wrapping and replacing them | `core/store/src/keyring.rs`, `seal.rs`, `core/crypto-use` | 1,100 |
| 6 | Several servers beside each other | `core/store/src/session/together.rs` | 900 |
| 7 | Unlocking, saved copies and the recovery code | `core/store/src/session.rs`, `copy.rs` | 1,700 |
| 8 | Sending one password to a browser | `core/send`, `core/store/src/session/send.rs` | 460 |
| 9 | Work accounts, over Arlen's OpenID Connect client | `core/sync/src/signin.rs`, `server/src/VSSignIn.m` | 480 |
| 10 | The server's own checks and its limits | `server/` | 2,900 |
| 11 | Unlocking with hardware, and filling passwords in | `core/store/src/session/pin.rs`, `held.rs`, `core/pin`, `apple/Shared/Keeper.swift`, `mac/VMKeeper.m` | 1,300 |
| 12 | The C interface, the only `unsafe` code besides the server's | `core/ffi` | 2,600 |

Encryption, signatures and locked memory come from
[OpenVault](https://github.com/danjboyd/OpenVault) at a fixed commit, over aws-lc-rs
and RustCrypto. OpenVault hasn't had an outside review either, so its `crypto` and
`memlock` crates belong in the scope.

## Questions we'd like answered

1. **Restored servers.** After the owner confirms, devices accept a shorter log and
   send again what it lacks. Can a server use this to drop a change for good, or to
   split two devices without either noticing?
2. **Hidden changes.** A server can hide the newest changes from a device. We say the
   device notices once it shares any later change. Is that true in every order?
3. **Pairing.** The code is 100 random bits, used as an HMAC key over both offers. A
   server sees the HMACs and can guess offline. Is anything else exposed?
4. **After a removal.** We think this is the weakest part. Our own review found that a
   removed device and a hostile server could undo the removal, delete entries and learn
   new keys. FORMAT.md section 7 now has rules against each way we found, and
   `core/store/tests/removed.rs` tries them. Is there another way?
5. **Sharing.** Can someone in a shared vault, or a server helping them, do more than their
   role allows, reach another vault, or stay after being shut out? DECISIONS.md lists
   what we know sharing can't do.
6. **The recovery code** is a device like any other, made from 160 random bits by
   HKDF. The first 20 bits are its name in the encrypted list. Is that wise?
7. **Two signatures.** Ed25519 and ML-DSA-65 must both verify. Is their joint encoding
   free of ways to swap one half?
8. **Work accounts.** An account decides who may connect, never who can read. Someone who
   opens a sign-in link that a program on their own computer made gives that program a
   place on the server under their name. We think that's all it gives. Is it?
9. **Sending to a browser.** Someone can send a colleague the picture of a code from
   their own screen and ask them to send a password to it. The two words can't show that,
   so the app has to ask plainly. Is there more it should do?
10. **What the server learns** from sizes and times. Is the table honest about it?

11. **Whose recovery code is it?** A code now signs for the person it belongs to, so a server
   can't answer with somebody else's list of devices (`Session::from_server`). A code made
   before that is refused. Is there another way to hand a returning person a false past?
12. **Several servers.** Each has its own account and file. The main file seals the list of
   the others under a key made from the user key (`core/store/src/session/together.rs`).
   Can one server, or two together, learn of the others beyond sizes and times? Someone's
   computers do connect to all of them from the same address.
13. **Only one page on the internet.** Setup can keep all but the Send to computer page to
   private networks, by the caller's address behind Caddy. Is that a fence worth having?
14. **The PIN** (`core/store/src/session/pin.rs`, `core/pin/src/tpm.rs`, FORMAT.md
   section 10). Does counting wrong tries hold against someone who can stop the program or
   replace the file at any moment? A program that may use the TPM can reset its lockout
   (DECISIONS.md says so). The session to the TPM is salted to its primary key, but nothing
   checks that key's public part, so someone who can change what's on the wires could put
   in their own. Is that worth closing? The
   stretched PIN stays in the open vault, to set it again after a restart. Is that wise?
15. **Filling passwords in** (FORMAT.md section 11, `core/store/src/session/held.rs`,
   `core/advice/src/site.rs`). A random key in the Secure Enclave's care opens the vault
   for a face or a finger, and an extension reads the file beside the app. Is a login ever
   offered to a page that isn't its owner's? Whoever can take that key from the system can
   open this device's file without the passphrase. Does the spec say so plainly enough?
16. **After locking.** We search each app's memory for planted names and passwords, and throw
   away or push out what the toolkits keep (DECISIONS.md, "What stays in memory after
   locking"). What would you look for that we don't?

## What we've done ourselves

- A simulator has merged over 50 million random histories on several devices.
- Random days on three computers, with failures and restores, through a simulated and
  a real server.
- The vault file and the server's database, stopped dead at each write step.
- Five security reviews of our own code, on December 24 and 25, 2026. DECISIONS.md lists
  what they found. Three of the findings were critical, which is why we want an outside one.
- A search of the apps' memory after locking, on Linux and macOS.
- Coverage-guided fuzzing of every format, import and server answer (`fuzz/`).
- Test vectors, and the separate Python reader.
- `cargo deny` for known faults in what we use. `cargo vet` is set up, but passes only
  because we listed what nobody has audited: 292 crates.

## What isn't there yet

- The page that receives a password works on a branch, and waits for a change in OpenVault.
- The Mac and iPhone apps have run only on GitHub's Macs and in Apple's simulator. Touch ID
  and Face ID haven't been tried on real hardware, and neither has a physical TPM.
- Windows Hello, and signed releases.

A review now would cover the core before more is built on it. The apps would need their own.

## Practical matters

- Build and test: see the [README](../README.md). Everything but the desktop app and
  the server needs only Rust.
- License: ISC. We'd want to publish the report, after time to fix what it finds.
- The spec's condition for release is no open high or medium findings in the protocol,
  core, server or apps.
