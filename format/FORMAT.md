# The Vault format, version 1

This document is meant to be enough to write a compatible app. It's a draft:
nothing in it is frozen until the first release, and an outside specialist has
not reviewed it. `format/reader/` holds an independent reader in Python, and
`format/vectors/` holds test vectors.

Numbers in `monospace` are map keys or byte values. `||` joins bytes. `u64` is
8 bytes, big-endian, and `u8` is one byte.

## 1. Primitives

| Name here | What it is |
| --- | --- |
| `H(x)` | SHA-512/256, 32 bytes |
| `KDF(key, info, n)` | HKDF-SHA-512 with an empty salt, `n` bytes out |
| `SEAL(key, aad, m)` | A random 24-byte nonce, then XChaCha20-Poly1305: `nonce \|\| ciphertext \|\| tag` |
| `WRAP(public, info, m)` | X-Wing encapsulation, `key = KDF(shared secret, info, 32)`, then `0x01 \|\| X-Wing ciphertext (1,120) \|\| nonce (24) \|\| ciphertext \|\| tag`, with `info` as the associated data |
| `SIGN(label, m)` | Ed25519 (64 bytes) then ML-DSA-65 (3,309 bytes), both over `"openvault/sig/v1" \|\| u16(length of label) \|\| label \|\| m`. Both MUST verify. ML-DSA uses an empty context. |
| `CHECK(key, label)` | HKDF-SHA-512 with the salt `openvault/kcv/v1`, `key` as input and `label` as info, 32 bytes. It shows that two people hold the same key. |
| `STRETCH(passphrase, salt, cost)` | Argon2id version 1.3, 32 bytes. At least 64 MiB, 3 passes and 4 lanes; readers refuse less. |

`SIGN`, `WRAP` and `CHECK` are OpenVault's, which is why their labels name it.

A device's public signing key is Ed25519 (32 bytes) then ML-DSA-65 (1,952). Its
public opening key is X-Wing (1,216). Private keys are stored as seeds: 32 bytes
of Ed25519, 32 of ML-DSA-65 and 32 of X-Wing.

## 2. Encoding

Structures are deterministic CBOR (RFC 8949, section 4.2), using only unsigned
integers, byte strings, UTF-8 text, arrays, booleans, null and maps whose keys
are unsigned integers. Lengths and numbers take their shortest form, and keys
rise. A reader MUST refuse any other encoding, and nesting deeper than 12.

In **signed** structures, a reader MUST refuse keys it doesn't know. In **entry
contents**, it MUST keep them and write them back.

## 3. Entries

An entry's contents have two parts.

**Summary**, a map:

| Key | Holds |
| --- | --- |
| `1` | Seen: `[[device ID, highest change number], …]`, by rising device ID |
| `2` | Fields: field number to values |
| `3` | Only when deleted forever: the time. Key `2` is then absent. |

**Secrets**, a map:

| Key | Holds |
| --- | --- |
| `2` | Fields: field number to values |
| `4` | Earlier values: `[[field, device, number, time, value], …]`, by rising field, then falling change. Absent if empty. |

Kind 5 is one of this person's servers, and only counts in their private vault. Apps
leave it out of every list, search, count and export. Its title is what they call the
server, its site is the address, and field 29 is the fingerprint of the server's own
certificate as hex, if it has one. It lets their other computers offer that server.

A field's values are `[[device, number, time, value], …]`, highest change first.
There is more than one only while devices disagree. `device` is a position in
the summary's Seen list, counted from 0, and the change MUST be covered by it.
Times are seconds since 1970 and are only for display. Null means cleared.

| Field | Part | Value |
| --- | --- | --- |
| 1 Title | Summary | Text |
| 2 Kind | Summary | 1 login, 2 Wi-Fi, 3 card, 4 note, 5 server. Others show as a note. |
| 3 Category | Summary | Text |
| 4 Username | Summary | Text |
| 5 Sites | Summary | Array of text |
| 6 Network name | Summary | Text |
| 7 Changed | Summary | `true`. Set by every change except deleting. Required. |
| 8 Deleted | Summary | The Seen list of the deleting device, including the delete itself |
| 9 Password changed | Summary | `true`. Set whenever field 20 is. |
| 10 Has a one-time code | Summary | `true` or `false`. Set whenever field 21 is. Entries from before December 28, 2026 may lack it. |
| 20 Password | Secrets | Text |
| 21 One-time code | Secrets | An `otpauth://` address |
| 22 Notes | Secrets | Text |
| 23 Wi-Fi security | Secrets | Text, such as `WPA` |
| 24 Name on card | Secrets | Text |
| 25 Card number | Secrets | Text, digits only |
| 26 Card expiry | Secrets | Text, `YYYY-MM` |
| 27 Card security code | Secrets | Text |
| 28 Passkeys | Secrets | Reserved |
| 29 Text of a note | Secrets | Text |
| 30 Codes used | Secrets | How often a code that counts (`otpauth://hotp/`) was used, if field 21 says less: an array of which code it was, as the first 8 bytes of SHA-512/256("vault/code-count/v1" and the decoded secret), and the number. While devices disagree, the highest number for the code in field 21 holds. It has no history. |

Each part is padded with `0x80` and then zeros to 256, 512, 1,024 or 2,048 bytes,
or else to a multiple of 4,096. Together they may not exceed 65,536 bytes.

## 4. Changing and merging

One revision is one change. Its number is one higher than any number in the
versions it replaces, and its author sets its own place in Seen to that number.
Changes are ordered by number, then by device ID.

**Heads** are the revisions of an entry that no other revision names as a parent,
directly or through others. To merge the heads:

1. *Deleted forever.* Set those heads aside. If the rest hold a Changed value that
   none of them had seen, and aren't deleted, merge the rest. Otherwise the entry
   is gone.
2. *Each field.* Take every value in any head. Drop a value if some head's Seen
   covers its change but that head doesn't hold it, because that device saw it
   and replaced it. A field with nothing left is gone: that happens only after
   step 1's edit, below. If one change claims two values, keep the one whose
   encoded `[time, value]` sorts highest.
3. *Seen.* The highest number for each device, leaving out the heads set aside in
   step 1.
4. *Earlier values.* All of them, once each. Keep the 20 highest changes for
   fields 20, 21 and 25, and 5 for each other field.

If a field still has different values, the highest change is shown. For fields
20, 21 and 25 the app asks which one works. An entry is **deleted** if every
Changed value is covered by the Seen list inside some Deleted value.

A device shows a merged result but doesn't write it. The next edit does: it names
every head as a parent. When it's written, a field that doesn't ask keeps its
highest value and moves the others to earlier values.

If heads were set aside in step 1, the edit brings the entry back, and its author
has now seen changes it doesn't hold. So it adds those heads' Seen to its own and
sets **every** field again under its own change, keeping each value and time. An
open choice then takes the highest value and the other goes to earlier values.

When a field that asks is changed, its old values go to earlier values. If an
entry outgrows its limit, the oldest earlier values go first, passwords last.

## 5. Revisions

The header is signed with the label `vault/revision/v1`:

| Key | Holds |
| --- | --- |
| `1` | Format version, 1 |
| `2` `3` `4` | Vault ID, entry ID, revision ID: 16 bytes each |
| `5` | Parents: revision IDs, rising, at most 64 |
| `6` | Vault key number, from 1 |
| `7` | Author device ID |
| `8` | The author's running count of revisions in this vault, from 1 |
| `9` | Hash of the author's previous header, or 32 zeros |
| `10` `11` | Last log number and log hash seen, or 0 and 32 zeros |
| `12` `13` | `H` of the sealed summary, and its size |
| `14` `15` | `H` of the sealed secrets, and its size. Size 0 when deleted forever. |

The hash of a header is `H("vault/header/v1" || header)`. It leaves the
signature out, so old signatures could be dropped later without breaking a chain.

For part `p`, which is 1 for the summary and 2 for the secrets:

- `key = KDF(vault key, "vault/revision-key/v1" || vault ID || revision ID || u8(p), 32)`
- `aad = "vault/part/v1" || u8(1) || vault ID || entry ID || revision ID || u64(key number) || u8(p)`
- The sealed part is `SEAL(key, aad, padded contents)`.

## 6. People and devices

A person is a list of signed statements, label `vault/user/v1`. The user ID is
`H("vault/user-id/v1" || first statement)`.

| Key | Holds |
| --- | --- |
| `1` | Format version, 1 |
| `2` | Statement number, from 1 |
| `3` | `H("vault/user-statement/v1" \|\| previous statement)`, or 32 zeros |
| `4` | Author device ID |
| `5` | 16 random bytes in the first statement, repeated in every later one |
| `6` | Devices added: a list of device maps |
| `7` | Devices removed: a list of device IDs, rising |
| `8` | User key number, from 1 |
| `9` | The user key's public X-Wing key |
| `10` | The user key for devices: `[[device ID, wrap], …]`, by rising device ID |
| `11` | Only when removing: `[[device ID, sealed name], …]` for every device that stays, by rising device ID |

A device map holds `1` device ID, `2` public signing key, `3` public opening key,
`4` type (1 a device, 2 a printed recovery code) and `5` its sealed name. A recovery
code's may hold `6`, its own signature, described below. The
device ID is the first 16 bytes of `H("vault/device/v1" || signing key || opening key)`.

- A statement's author MUST be a device in the list before it, or, in the first
  statement, a device it adds.
- Removing a device MUST raise the user key number by one and wrap the new user
  key for every device that remains. Otherwise the number and public key stay
  the same, and the user key is wrapped for each device added.
- `wrap = WRAP(device's opening key, "vault/wrap-user-key/v1" || nonce (key 5) || u64(user key number) || device ID, user key seed)`
- A name is `SEAL(KDF(user key seed, "vault/device-name/v1", 32), device ID, name)`.
  A new user key can't open the old names, so a removal seals them again in key 11,
  which replaces them.

**Recovery code.** 160 random bits, written in Crockford's base 32 in groups of
four. `KDF(code, "vault/recovery-keys/v1", 96)` gives its three seeds, in the
order of section 1. It's a device of type 2.

When it's made, it signs whose it is, with its own signing key, the label
`vault/recovery-code/v1` and the message `user ID || key 3 of the statement that adds it`.
Whoever uses a code MUST NOT accept a list in which it hasn't signed, from a server or from a
file. The code's public keys are in both, so someone could otherwise put them in a list of
their own and read whatever is saved next. The first statement can't hold such a signature,
and a code that was added again after a list changed on both sides (`reconnect`) has none.

## 7. Vaults and their log

The server numbers a vault's items from 1. An item is a revision or a statement
about membership. `log hash 0` is 32 zeros, and
`log hash n = H("vault/log/v1" || log hash n-1 || item hash)`. An item's hash is its
header hash, or for a statement `H("vault/vault-statement/v1" || statement)`.

Statements are signed with the label `vault/vault/v1`:

| Key | Holds |
| --- | --- |
| `1` | Format version, 1 |
| `2` | Type: 1 create, 2 members, keys or name changed, 3 restored, 4 let in by company recovery |
| `3` | Vault ID |
| `4` | Hash of the previous statement about this vault, or 32 zeros |
| `5` | Author device ID |
| `6` | Vault key number after this statement |
| `7` | `CHECK(vault key, "vault/vault-key/v1")` for that number |
| `8` | Members after this statement: `[[user ID, role], …]`, by rising user ID. Role 1 is owner, 2 member, 3 recovery. |
| `9` | Keys: `[[user ID, user key number, wrap], …]`, by rising user ID, for everyone whose wrap is new |
| `10` | Create only: 16 random bytes |
| `11` | Restored only: `[log number, log hash]` up to which the log still stands |
| `12` | Shared vaults only: the name, as `[n, SEAL(KDF(vault key n, "vault/vault-name/v1", 32), vault ID || u64(n), name)]` |

- The vault ID is the first 16 bytes of
  `H("vault/vault-id/v1" || random bytes (key 10) || author device ID || key check (key 7))`.
- `wrap = WRAP(user's public key, "vault/wrap-vault-keys/v1" || vault ID || u64(vault key number) || user ID, vault keys 1 to n joined)`.
- There MUST always be an owner. Removing a member MUST raise the key number.
- What a statement may do depends on its author's role:
  - An **owner** may do anything but type 4.
  - A **member** may only make a type 2 that raises the key number and leaves members
    and name as they are. That's for removing a device of their own.
  - **Recovery** may only make a type 4. It adds exactly one person, as an owner, and
    leaves everything else as it was. It may not make revisions.
- If a device is on the lists of several members, it acts for the one who may do most.
- For each member, the user key number in key 9 MUST never go down.
- Restored statements change neither members, keys nor name.
- A revision MUST use the key number in force at its place in the log.
- A **restored** statement's key 11 MUST be the number and log hash just before
  it. After it, a device accepts new numbers for changes it already holds. Without
  one, a log hash that differs stops syncing. It isn't the "previous statement"
  of any other, so statements the server lost still fit when they're sent again.
- If the server lost a whole vault, its create statement goes back first, and the
  restored statement follows it.
- A header's keys 10 and 11 MUST be a number below the revision's own and the log hash
  at that number.
- After a restored statement, a revision's keys 10 and 11 may name a number and hash
  that were lost. That excuse ends for each device with its first revision that has
  seen the latest restored statement: from then on they MUST match again.
- A device that was removed still counts for changes it had not yet sent, but only
  while the vault's keys are sealed to a user key older than the one its removal
  made. Removing a device therefore also makes new vault keys, in the same request.
- A statement by a removed device MUST NOT name, for its own person, the user key its
  removal made or a later one.

**What a device also checks for itself.** These depend on what it already knows, so
the server doesn't check them:

- It opens vault keys only from a wrap for its person's *current* user key. A vault
  whose keys are sealed to an older one isn't taken from the server.
- A restored statement counts only if one of a member's current devices signed it.
- Once it holds a vault key that a device's removal made, it takes nothing more
  signed by that device, whatever number the server gives it.
- It believes a change of members by a since-removed device only once a later item
  comes from one of that person's current devices.

**Private and shared vaults.** A vault is private if this person made it, it has no
name, and nobody but recovery was ever in it. Only a private vault takes new entries
without being told to. A shared vault always has a name.

If one of these checks fails in a vault that others are in, that vault stops syncing
and the rest go on. In a vault that's this person's alone, everything stops. If two
vaults hold the same entry ID, the one in this person's own vault counts.

**Finding a person.** A person's code is the first 100 bits of their user ID, as 20
letters of Crockford's base 32. People give it to each other by voice or by any means
they trust. A device MUST check that the list of devices it gets for a code starts
with the statement that ID is made from.

**Company recovery** is a person whose only device has type 2 and whose seeds are
`KDF(secret, "vault/company-recovery/v1", 96)`. The secret is 32 random bytes, split with
OpenVault's Shamir pieces (`shamir::split`) so that any two make it whole. It is never
stored. The user ID of that person is printed, as a code, with each piece.

**A queued change under an old key.** If the server refuses a change because the
key number moved on, its author first fetches the log and checks the change isn't
in it. Then it writes the change again with a new revision ID, the new key number
and the *same* running count and previous header hash, because the first version
never entered the log. Changes queued after it are rewritten the same way, in
order, with their previous hashes and parents updated. The originals are kept
until the server accepts the replacements. Two different headers with one count
from one device are a fault, and syncing stops.

A device may also hold unsent changes by another, such as those made on it before it
was opened with a recovery code. It sends them as they are if they still fit. If not,
it writes them again in the same way as its own author, in its own chain.

## 8. A log item as bytes

A map: for a revision, `1` the header, `2` its signature, and if not dropped `3`
the sealed summary and `4` the sealed secrets. For a statement, `5` the statement
and `2` its signature.

## 9. Saved copy

`"VAULTCOPY" || 0x01`, then a map, then 64 bytes of
`HMAC-SHA-512(KDF(user key seed, "vault/copy-mac/v1", 64), everything before)`.

| Key | Holds |
| --- | --- |
| `1` | The person's statements: `[[statement, signature], …]` |
| `2` | Vaults: `[[vault ID, [log items], [items not yet sent]], …]` |
| `3` | Optional passphrase: `[salt (16), memory in KiB, passes, lanes, box]` |
| `4` | When it was made |
| `5` | Optional: the same as `1` for each other person who was ever in one of the vaults |

`box = SEAL(STRETCH(passphrase), "vault/copy-passphrase/v1" || user ID, user key seed)`.

A copy holds one server's vaults. Someone with several servers has an account of its own
on each, with other keys, so they get one copy for each.

With the recovery code, open the user key from the statements instead. A copy
holds no device's private keys. Contents of replaced revisions may be left out,
but never headers.

## 10. A PIN on this device

A device may also unlock with a PIN that its security chip checks. None of this leaves the device or is needed to read a vault. It has two parts in the database.

`meta["pin"]`, not sealed, is empty or an array:

1. a 16-byte salt;
2. what the system gives as the ID of this start of the computer;
3. how many wrong PINs were typed since the last right one;
4. what the chip needs to give the key back, which only it can read;
5. the local key, sealed with XChaCha20-Poly1305 under a random 32-byte key, with `"vault/pin/v1"` and the user ID as associated data.

The random key is in no file. The chip has it, sealed under an authorization value: the PIN stretched with Argon2id (the salt in 1, and the least cost of section 1).

On Linux the chip is a TPM 2.0. The key is sealed under an ECC P-256 primary key of the null hierarchy, in an object with `stClear` set. Part 4 is that object's saved context (`TPM2_ContextSave`): the sequence number (8 bytes), the saved handle and the hierarchy (4 bytes each), all big-endian, then the context blob. The TPM refuses it after every start except waking from sleep, even if the power was cut during sleep. The object itself is never written down, because it could be loaded again after such a cut. It has `noDA` clear, so wrong PINs count towards the TPM's lockout. Commands that carry the key or use the PIN run in an HMAC session salted to the primary key, with AES-128-CFB parameter encryption. A TPM whose lockout is off, or gives a new try in less than 32 seconds, isn't used.

The setting `pin`, sealed under the local key like every setting, has the salt and the stretched PIN. After a restart, unlocking with the passphrase uses it to have the chip keep a new random key.

A wrong try is counted in the file before the chip is asked. After 5 in a row, or when the chip refuses, part 1 is emptied, and only the passphrase opens the vault.

## 11. A key that the device's hardware holds

A phone or a Mac may unlock with a face or a fingerprint. None of this leaves the device or is needed to read a vault.

`meta["held"]` is empty, or the local key, sealed with XChaCha20-Poly1305 under a random 32-byte key, with `"vault/held-key/v1"` and the user ID as associated data. The random key is in no file. The system's secure hardware has it, and gives it only to the person it knows.

Windows Hello can't keep it: it only signs. So on Windows the app makes a new random key each time that someone types the passphrase, and has it in memory only, until the app ends. While the vault is locked, that copy is sealed with XChaCha20-Poly1305, with `"vault/hello/v1"` as associated data. The key for that is HKDF-SHA-512 of Windows Hello's signature of `"vault/hello/v1"` and 32 random bytes, with the same words and those bytes as the info.

While there is one, the setting `locals`, sealed under the local key like every setting, is an array of `[place, local key]`, one for each other server's file. A filling extension opens those files with it, because stretching their passphrases would take more memory than it may use.

An extension opens the files read-only. On an iPhone, the app keeps them unlocked between transactions, so that both can have them open. On a Mac it does too, and holds a lock (`flock`) on an empty file with `-owner` after the name, so that no other program opens them to write.
