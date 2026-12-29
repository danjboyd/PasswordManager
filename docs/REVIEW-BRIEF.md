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
5. [MUSTS.md](MUSTS.md): every requirement in the spec, with the test that shows it or a
   plain "gap".

## Start here

With Rust installed, and `keepassxc` for the tests that compare with it:

```sh
cargo test --workspace -- --skip any_step          # the core and the command
cargo test -p vault-store --test removed --test musts   # what the server may not undo
fuzz/run.sh server 60                              # needs cargo-fuzz and clang
```

Then the first three rows below, with `core/verify/src/vault.rs` open. If you have one day,
spend it on questions 1, 2 and 4. `server/test-server.sh` starts a server for the tests
that want a real one: set `VAULT_SERVER_TEST` to its full path.

## What matters most

| Order | Part | Where | Size |
| --- | --- | --- | --- |
| 1 | Checking a person's list of devices and a vault's log | `core/verify` | 1,400 lines |
| 2 | Pairing a new computer through a server that lies | `core/store/src/pairing.rs` | 280 |
| 3 | Sync: what a server can hide, repeat or reorder | `core/store/src/session/sync.rs` | 1,500 |
| 4 | Sharing, and company recovery | `core/store/src/session/shared.rs`, `core/store/src/company.rs` | 730 |
| 5 | Keys: making, wrapping and replacing them | `core/store/src/keyring.rs`, `seal.rs`, `core/crypto-use` | 1,200 |
| 6 | Several servers beside each other | `core/store/src/session/together.rs` | 970 |
| 7 | Unlocking, saved copies and the recovery code | `core/store/src/session.rs`, `copy.rs` | 1,700 |
| 8 | Sending one password to a browser | `core/send`, `core/store/src/session/send.rs` | 480 |
| 9 | Work accounts, over Arlen's OpenID Connect client | `core/sync/src/signin.rs`, `server/src/VSSignIn.m` | 480 |
| 10 | The server's own checks and its limits | `server/` | 3,600 |
| 11 | Unlocking with hardware, and filling passwords in | `core/store/src/session/pin.rs`, `held.rs`, `core/pin`, `core/hello`, `apple/Shared/Keeper.swift`, `mac/VMKeeper.m` | 1,300 |
| 12 | The C interface, the only `unsafe` code besides the server's | `core/ffi` | 3,800 |
| 13 | Fetching a new version, over gnustep-packager's updater | `desktop/VTUpdate.m` | 380 |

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
17. **Windows Hello** (`core/hello`). Hello only signs. After the passphrase, the vault's key
   stays in memory, sealed under a key made from Hello's signature. Is that better than
   asking for the passphrase, given what another program of the same user can do?
18. **New versions.** The feed and the file are signed with one Ed25519 key that the owner
   will keep. An older version is refused. What does a stolen key give, and what should
   someone do then?
19. **A server on a new machine** (`Session::server_moved`). A person compares the new
   certificate's fingerprint. If it's a public certificate, they're asked whether whoever
   runs the server said so. Is a question enough there?
20. **Other programs of the same user** (`desktop/VTAlone.m`, `desktop/VTPaste.m`). GNUstep
   apps can call each other's objects, and we take Vault out of that by replacing methods
   of the toolkit. Is there another way in, through X11, the accessibility bus or files?

21. **One-time codes** (`core/store/src/onetime.rs`, `core/convert`). Codes that count store
   the next number before they show one, and the higher number wins when two computers
   meet. A code can sit beside its password, which the app says weakens it against someone
   who opens the vault. Is that said plainly enough, and can a server learn who has codes?

## Each promise, and what shows it

One row for each row of the [threat table](SPEC.md#threat-model). Tests are named by their
function: `cargo test NAME` runs one. Those in *italics* need a server
(`server/test-server.sh`). "Not shown" is what we know our tests leave open.

| Threat | Tests to read first | Not shown |
| --- | --- | --- |
| Server's database stolen or read | `nothing_planted_is_in_files_or_in_memory_after_locking`, *`a_hostile_client_gets_nothing_past_the_server`*, `contents_open_only_where_they_belong` | What sizes and times say about a person over months. Sizes are rounded (`sizes`), times aren't hidden |
| Server changes, invents or replays | `a_lying_server_is_caught_and_nothing_it_says_is_kept`, `a_header_needs_both_signatures_and_its_label`, `a_rollback_is_never_silent`, `different_pasts_for_different_devices_are_caught`, `fuzz/` (`hostile`, `server`) | A proof. These are attacks we thought of, or that fuzzing found |
| Server hides recent changes | `a_rollback_is_never_silent`, `two_histories_are_noticed_even_after_a_restore`, `a_restored_server_loses_nothing` | A device that is cut off for good, as the spec says |
| Stolen work account | *`people_join_with_a_work_account_and_sign_in_again_each_month`*, *`a_removed_computer_and_strangers_are_shut_out`*, `only_the_right_state_is_heard` | A real Entra tenant. The tests bring their own provider |
| False device or member | `pairing_resists_the_server`, *`a_pairing_code_works_once_and_not_after_ten_minutes`*, `others_cant_put_a_server_on_the_list`, `a_shared_vault_cannot_take_the_name_of_yours` | Whether people really compare the 20 characters |
| Lost computer, locked | `stopping_at_any_step_leaves_a_vault_that_opens`, `a_pin_opens_the_vault_until_a_restart_or_too_many_wrong_ones`, `the_chip_itself_stops_guessing`, `another_chip_cannot_open_it` | A physical TPM, a real Secure Enclave and real Hello hardware. The TPM is a simulated one |
| Traffic recorded now, broken later | `sealed_wrapped_and_signed` and the vectors in `format/` | The strength of X-Wing itself, and OpenVault's use of it |
| Malware while unlocked | Nothing is claimed. `desktop/Tests/alone` and `desktop/Tests/memory` show what we do about the easy ways | Most ways |
| Watched borrowed computer | `one_password_goes_to_the_page_with_the_code`, `nothing_goes_to_another_key_or_opens_elsewhere`, *`one_password_reaches_a_page_and_then_its_gone`* | The page in Safari |
| Removed member | `someone_removed_reads_nothing_written_later`, `a_removed_device_cant_undo_its_removal`, `a_removed_device_and_the_server_together_add_nothing`, `passwords_that_others_saw_are_listed_until_they_change` | Every order of removals and restores. This is where we found the most |
| Malicious update | `desktop/package/update-walk.sh` refuses a changed file on Linux. `desktop/package/reproduce.sh` builds twice and compares | A changed file on Windows, where only the good one was tried. The release key's care, because there's no key yet |

## What we've done ourselves

- A simulator has merged over 50 million random histories on several devices.
- Random days on three computers, with failures and restores, through a simulated and
  a real server.
- The vault file and the server's database, stopped dead at each write step.
- Eight security reviews of our own code, from December 24 to 28, 2026. DECISIONS.md lists
  what they found. Three of the findings were critical, which is why we want an outside one.
- A search of the apps' memory after locking, on Linux, macOS and Windows, and in the iPhone
  simulator.
- Coverage-guided fuzzing of every format, import and server answer (`fuzz/`).
- Test vectors, and the separate Python reader.
- `cargo deny` for known faults in what we use. `cargo vet` is set up, but passes only
  because we listed what nobody has audited: 301 crates.

## What isn't there yet

- The page that receives a password hasn't been tried in Safari.
- The Mac and iPhone apps have run only on GitHub's Macs and in Apple's simulator. Touch ID
  and Face ID haven't been tried on real hardware, and neither has a physical TPM.
- Windows Hello is built and off by default. It has met only a stand-in, not real hardware.
- Updating is built and tested against a server of our own, and switched off: there's no
  release key and no signed release yet.

A review now would cover the core before more is built on it. The apps would need their own.

## Practical matters

- Build and test: see the [README](../README.md). Everything but the desktop app and
  the server needs only Rust.
- License: ISC. We'd want to publish the report, after time to fix what it finds.
- The spec's condition for release is no open high or medium findings in the protocol,
  core, server or apps.
