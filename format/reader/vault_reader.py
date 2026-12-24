#!/usr/bin/env python3
"""An independent reader for Vault saved copies.

Written from format/FORMAT.md alone, sharing no code with the core. It checks
every signature, hash and chain, merges versions, and prints what it finds.

    vault_reader.py FILE              asks for the recovery code or passphrase
    vault_reader.py --show FILE       prints passwords too

Needs: pynacl, argon2-cffi, dilithium-py, kyber-py (see requirements.txt).
"""
import getpass
import hashlib
import hmac
import json
import sys

import nacl.bindings as sodium
from argon2.low_level import Type, hash_secret_raw
from dilithium_py.ml_dsa import ML_DSA_65
from kyber_py.ml_kem import ML_KEM_768

ZERO = bytes(32)


class Bad(Exception):
    """The file breaks the format, or something in it was changed."""


def need(ok, why):
    if not ok:
        raise Bad(why)


# --- 1. Primitives ----------------------------------------------------------

def H(*parts):
    return hashlib.new("sha512_256", b"".join(parts)).digest()


def hkdf(salt, key, info, n):
    prk = hmac.digest(salt or bytes(64), key, "sha512")
    out, block, i = b"", b"", 1
    while len(out) < n:
        block = hmac.digest(prk, block + info + bytes([i]), "sha512")
        out, i = out + block, i + 1
    return out[:n]


def KDF(key, info, n):
    return hkdf(b"", key, info, n)


def CHECK(key, label):
    return hkdf(b"openvault/kcv/v1", key, label, 32)


def unseal(key, aad, sealed):
    try:
        return sodium.crypto_aead_xchacha20poly1305_ietf_decrypt(
            sealed[24:], aad, sealed[:24], key)
    except Exception as e:
        raise Bad("does not open") from e


def check_signature(public, label, message, signature):
    need(len(public) == 1984 and len(signature) == 64 + 3309, "signature size")
    m = b"openvault/sig/v1" + len(label).to_bytes(2, "big") + label + message
    try:
        sodium.crypto_sign_open(signature[:64] + m, public[:32])
    except Exception as e:
        raise Bad("Ed25519 signature") from e
    need(ML_DSA_65.verify(public[32:], m, signature[64:]), "ML-DSA-65 signature")


def unwrap(seed, info, blob):
    """X-Wing (draft-connolly-cfrg-xwing-kem), then HKDF and XChaCha20."""
    need(blob[:1] == b"\x01", "wrap version")
    ct, rest = blob[1:1121], blob[1121:]
    e = hashlib.shake_256(seed).digest(96)
    ek, dk = ML_KEM_768._keygen_internal(e[:32], e[32:64])
    x_secret = e[64:]
    x_public = sodium.crypto_scalarmult_base(x_secret)
    ct_m, ct_x = ct[:1088], ct[1088:]
    ss_m = ML_KEM_768.decaps(dk, ct_m)
    ss_x = sodium.crypto_scalarmult(x_secret, ct_x)
    shared = hashlib.sha3_256(ss_m + ss_x + ct_x + x_public + b"\\.//^\\").digest()
    return unseal(KDF(shared, info, 32), info, rest), ek + x_public


def stretch(passphrase, salt, memory, passes, lanes):
    need(65536 <= memory <= 4 << 20 and 3 <= passes <= 64 and 4 <= lanes <= 16, "cost")
    return hash_secret_raw(passphrase, salt, time_cost=passes, memory_cost=memory,
                           parallelism=lanes, hash_len=32, type=Type.ID)


ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def read_code(text):
    n = 0
    letters = [c for c in text.upper() if c not in "- \n"]
    for c in letters:
        c = {"O": "0", "I": "1", "L": "1"}.get(c, c)
        need(c in ALPHABET, "recovery code")
        n = n << 5 | ALPHABET.index(c)
    need(len(letters) == 32, "recovery code length")
    return n.to_bytes(20, "big")


# --- 2. Encoding ------------------------------------------------------------

def decode(b, at=0, depth=0):
    """Read one value: returns it and where it ends."""
    need(depth <= 12 and at < len(b), "encoding")
    major, info = b[at] >> 5, b[at] & 31
    at += 1
    n = info
    if major == 7:
        need(info in (20, 21, 22), "encoding")
        return {20: False, 21: True, 22: None}[info], at
    if info >= 24:
        need(info <= 27, "encoding")
        size = 1 << info - 24
        need(at + size <= len(b), "encoding")
        n = int.from_bytes(b[at:at + size], "big")
        at += size
        need(n >= {1: 24, 2: 1 << 8, 4: 1 << 16, 8: 1 << 32}[size], "not the shortest form")
    if major == 0:
        return n, at
    if major in (2, 3):
        need(at + n <= len(b), "encoding")
        s = b[at:at + n]
        return (s if major == 2 else s.decode("utf-8")), at + n
    if major == 4:
        out = []
        for _ in range(n):
            v, at = decode(b, at, depth + 1)
            out.append(v)
        return out, at
    need(major == 5, "encoding")
    out, last = {}, -1
    for _ in range(n):
        need(at < len(b) and b[at] >> 5 == 0, "map key")
        k, at = decode(b, at, depth + 1)
        need(k > last, "map order")
        out[k], at = decode(b, at, depth + 1)
        last = k
    return out, at


def loads(b):
    v, end = decode(b)
    need(end == len(b), "extra bytes")
    return v


def head(major, n):
    if n < 24:
        return bytes([major << 5 | n])
    size, info = next((s, i) for s, i in ((1, 24), (2, 25), (4, 26), (8, 27)) if n < 1 << 8 * s)
    return bytes([major << 5 | info]) + n.to_bytes(size, "big")


def dumps(v):
    if v is None or isinstance(v, bool):
        return {None: b"\xf6", True: b"\xf5", False: b"\xf4"}[v]
    if isinstance(v, int):
        return head(0, v)
    if isinstance(v, bytes):
        return head(2, len(v)) + v
    if isinstance(v, str):
        return head(3, len(v.encode())) + v.encode()
    if isinstance(v, (list, tuple)):
        return head(4, len(v)) + b"".join(map(dumps, v))
    return head(5, len(v)) + b"".join(head(0, k) + dumps(v[k]) for k in sorted(v))


# --- 3 and 4. Entries and merging -------------------------------------------
# A change is (number, device), so Python's own order is the format's order.

ASKS = (20, 21, 25)


class Entry:
    def __init__(self, summary, secrets):
        self.seen = {bytes(d): n for d, n in summary[1]}
        ids = [d for d, _ in summary[1]]
        need(ids == sorted(set(ids)), "seen order")
        self.purged = 3 in summary
        need(self.purged != (2 in summary), "summary fields")

        def one(row):
            device, number, time, value = row
            change = (number, ids[device])
            need(self.covers(change), "a change its author had not seen")
            return change, time, value

        self.fields = {}
        for part in (summary, secrets or {}):
            for f, rows in part.get(2, {}).items():
                sets = [one(r) for r in rows]
                need(sets == sorted(sets, key=lambda s: s[0], reverse=True) and sets, "field order")
                self.fields[f] = sets
        self.history = {(f, *one(r)[:1]): one(r)[1:] for f, *r in (secrets or {}).get(4, [])}

    def covers(self, change):
        return self.seen.get(change[1], 0) >= change[0]


def merge(heads):
    """The merged Entry, or None if it was deleted forever."""
    purges = [h for h in heads if h.purged]
    heads = [h for h in heads if not h.purged]
    if not heads:
        return None
    out = Entry({1: [], 2: {}}, {})
    for h in heads:
        for d, n in h.seen.items():
            out.seen[d] = max(n, out.seen.get(d, 0))
    rank = lambda s: dumps([s[1], s[2]])
    for f in {f for h in heads for f in h.fields}:
        best = {}
        for h in heads:
            for s in h.fields.get(f, []):
                if s[0] not in best or rank(s) > rank(best[s[0]]):
                    best[s[0]] = s
        kept = [s for c, s in best.items() if all(
            not h.covers(c) or any(x[0] == c for x in h.fields.get(f, [])) for h in heads)]
        if kept:
            out.fields[f] = sorted(kept, key=lambda s: s[0], reverse=True)
    for h in heads:
        for k, v in h.history.items():
            if k not in out.history or dumps(list(v)) > dumps(list(out.history[k])):
                out.history[k] = v
    for f in {f for f, _ in out.history}:
        ranked = sorted((c for g, c in out.history if g == f), reverse=True)
        for c in ranked[20 if f in ASKS else 5:]:
            del out.history[f, c]
    if purges:
        unseen = any(all(not p.covers(s[0]) for p in purges) for s in out.fields.get(7, []))
        if not unseen or is_deleted(out):
            return None
    return out


def is_deleted(e):
    lists = [dict((bytes(d), n) for d, n in s[2]) for s in e.fields.get(8, []) if s[2]]
    return bool(lists) and all(
        any(seen.get(s[0][1], 0) >= s[0][0] for seen in lists) for s in e.fields.get(7, []))


def encode_entry(e):
    """Back to the two encoded parts, to compare with the core's."""
    ids = sorted(e.seen)
    rows = lambda sets: [[ids.index(c[1]), c[0], t, v] for c, t, v in sets]
    summary = {1: [[d, e.seen[d]] for d in ids],
               2: {f: rows(s) for f, s in e.fields.items() if f < 20}}
    secrets = {2: {f: rows(s) for f, s in e.fields.items() if f >= 20}}
    past = sorted(e.history.items(), key=lambda kv: (kv[0][0], -kv[0][1][0], [-x for x in kv[0][1][1]]))
    if past:
        secrets[4] = [[f, ids.index(c[1]), c[0], t, v] for (f, c), (t, v) in past]
    return dumps(summary), dumps(secrets)


def unpad(b):
    end = len(b.rstrip(b"\0")) - 1
    need(end >= 0 and b[end] == 0x80, "padding")
    sizes = (256, 512, 1024, 2048)
    size = next((s for s in sizes if end < s), -(-(end + 1) // 4096) * 4096)
    need(len(b) == size, "padding size")
    return b[:end]


# --- 6. People ---------------------------------------------------------------

class Person:
    def __init__(self, statements):
        self.devices, self.all, self.wraps, self.removed = {}, {}, {}, {}
        last, count, self.key_number, self.key_public = ZERO, 0, 0, b""
        for raw, signature in statements:
            s = loads(raw)
            need(sorted(s) == list(range(1, 12 if s[7] else 11)) and s[1] == 1, "user statement")
            if count == 0:
                self.id, self.nonce = H(b"vault/user-id/v1", raw), s[5]
            need(s[2] == count + 1 and s[3] == last and s[5] == self.nonce, "user chain")
            added = {}
            for d in s[6]:
                need(sorted(d) in ([1, 2, 3, 4, 5], [1, 2, 3, 4, 5, 6]), "device")
                need(d[1] == H(b"vault/device/v1", d[2], d[3])[:16], "device ID")
                if 6 in d:
                    need(count > 0 and d[4] == 2, "who may vouch")
                    check_signature(d[2], b"vault/recovery-code/v1", self.id + last, d[6])
                added[d[1]] = d
            author = (added if count == 0 else self.devices)[s[4]]
            check_signature(author[2], b"vault/user/v1", raw, signature)
            for d in s[7]:
                del self.devices[d]
                self.removed[d] = s[8]
            names = [d for d, _ in s.get(11, [])]
            need(names == (sorted(self.devices) if s[7] else []), "device names")
            self.devices = {i: {**d, 5: dict(s[11])[i]} if s[7] else d
                            for i, d in self.devices.items()}
            need(not set(added) & set(self.all), "a device came back")
            self.devices.update(added)
            self.all.update(added)
            new_key = count == 0 or bool(s[7])
            need(s[8] == self.key_number + new_key, "user key number")
            need((s[9] != self.key_public) == new_key, "user key")
            wraps = {d: w for d, w in s[10]}
            need(set(wraps) == set(self.devices if new_key else added), "wrapped user keys")
            self.wraps = wraps if new_key else {**self.wraps, **wraps}
            self.key_number, self.key_public = s[8], s[9]
            last, count = H(b"vault/user-statement/v1", raw), count + 1
        need(count, "no statements")

    def open_with_code(self, code):
        seeds = KDF(code, b"vault/recovery-keys/v1", 96)
        for d in self.devices.values():
            if d[4] == 2:
                info = (b"vault/wrap-user-key/v1" + self.nonce
                        + self.key_number.to_bytes(8, "big") + d[1])
                try:
                    seed, public = unwrap(seeds[64:], info, self.wraps[d[1]])
                except Bad:
                    continue
                need(public == d[3], "recovery key")
                return seed
        raise Bad("that recovery code doesn't open this copy")


# --- 5 and 7. Vaults ---------------------------------------------------------

OWNER, MEMBER, RECOVERY = 1, 2, 3


class Vault:
    def __init__(self, vault_id, log, unsent, person, people, user_seed):
        self.id, self.person, self.people, self.key_number = vault_id, person, people, 0
        self.previous, self.check, self.sealed_name = ZERO, ZERO, None
        self.members, self.wraps, self.ever, self.recovered = {}, {}, set(), []
        self.made_by = None
        self.chains, self.revisions, replaced = {}, {}, set()
        self.log, self.restored, self.saw = [ZERO], None, {}
        for n, item in enumerate(log + unsent):
            h = self.statement(item) if 5 in item else self.revision(item)
            if n < len(log):
                self.log.append(H(b"vault/log/v1", self.log[-1], h))
        # Someone who was removed from a vault can still read what was there then.
        number, user_key, blob = self.wraps_of_mine
        self.is_open = user_key == person.key_number
        self.entries = {}
        if not self.is_open:
            return
        info = (b"vault/wrap-vault-keys/v1" + self.id
                + number.to_bytes(8, "big") + person.id)
        joined, public = unwrap(user_seed, info, blob)
        need(public == person.key_public, "user key")
        self.keys = [joined[i:i + 32] for i in range(0, len(joined), 32)]
        need(len(self.keys) == number, "vault keys")
        if person.id in self.members:
            need(number == self.key_number, "vault key number")
            need(CHECK(self.keys[-1], b"vault/vault-key/v1") == self.check, "vault key check")
        self.name = None
        if self.sealed_name and self.sealed_name[0] <= number:
            n, sealed = self.sealed_name
            self.name = unseal(KDF(self.keys[n - 1], b"vault/vault-name/v1", 32),
                               self.id + n.to_bytes(8, "big"), sealed).decode()
        self.is_private = (self.made_by == person.id and not self.sealed_name
                           and all(self.roles[u] == {RECOVERY} for u in self.ever - {person.id}))
        for h, _ in self.revisions.values():
            replaced.update(h[5])
        for h, item in self.revisions.values():
            if h[4] not in replaced:
                self.entries.setdefault(h[3], []).append(self.open(h, item))

    def author(self, members, device):
        """Whom a device acts for: (user ID, role, signing key, key its removal made)."""
        found = []
        for user, role in members.items():
            p = self.people.get(user)
            if p is None or device not in p.all:
                continue
            removed = p.removed.get(device)
            # A removed device counts until the vault is sealed to a newer user key.
            if removed is None or self.wraps.get(user, (0, 0))[1] < removed:
                found.append((role, user, p.all[device][2], removed))
        need(found, "its author isn't a member")
        role, user, key, removed = min(found, key=lambda f: f[0])
        return user, role, key, removed

    def statement(self, item):
        raw = item[5]
        s = loads(raw)
        first = self.key_number == 0
        need(set(s) <= set(range(1, 13)) and s[1] == 1 and s[3] == self.id, "vault statement")
        need(s[2] in (1, 2, 3, 4) and (s[2] == 3) == (11 in s), "vault statement")
        need(s[4] == self.previous and (s[2] == 1) == first, "vault chain")
        members, name = {u: r for u, r in s[8]}, s.get(12)
        need(list(members) == sorted(members) and len(members) == len(s[8]), "members")
        user, role, key, removed = self.author(members if first else self.members, s[5])
        check_signature(key, b"vault/vault/v1", raw, item[2])
        if first:
            need(self.id == H(b"vault/vault-id/v1", s[10], s[5], s[7])[:16], "vault ID")
            self.made_by, self.roles, self.ever = user, {}, set()
        need(OWNER in members.values(), "no owner")
        raised = s[6] != self.key_number
        need(s[6] in (self.key_number, self.key_number + 1), "vault key number")
        need(raised == (s[7] != self.check), "vault key")
        same = members == self.members and name == self.sealed_name
        new = [u for u in members if u not in self.members]
        if s[2] == 4:
            need(role == RECOVERY and not raised and name == self.sealed_name
                 and len(new) == 1 and members == {**self.members, new[0]: OWNER}, "recovery")
            self.recovered.append(new[0])
        else:
            need(role == OWNER or role == MEMBER and s[2] == 2 and raised and same, "not an owner")
        if s[2] == 3:
            number, seen = s[11]
            need(same and not raised, "restored")
            need(number < len(self.log) and self.log[number] == seen, "restored elsewhere")
            lowest = min(number, self.restored[0]) if self.restored else number
            self.restored = (lowest, len(self.log))
        need(raised or set(self.members) <= set(members), "a removal without a new key")
        wraps = {u: (s[6], n, blob) for u, n, blob in s[9]}
        need(set(members if raised else new) <= set(wraps) <= set(members), "vault keys")
        for u, (_, n, _) in wraps.items():
            need(n >= self.wraps.get(u, (0, 0))[1], "an older user key")
        need(removed is None or user not in wraps or wraps[user][1] < removed, "a removed device")
        self.wraps = {u: w for u, w in {**self.wraps, **wraps}.items() if u in members}
        if self.person.id in self.wraps:
            self.wraps_of_mine = self.wraps[self.person.id]
        self.members, self.sealed_name = members, name
        self.ever |= set(members)
        for u, r in members.items():
            self.roles.setdefault(u, set()).add(r)
        self.key_number, self.check = s[6], s[7]
        digest = H(b"vault/vault-statement/v1", raw)
        if s[2] != 3:
            self.previous = digest
        return digest

    def revision(self, item):
        raw = item[1]
        h = loads(raw)
        need(sorted(h) == list(range(1, 16)) and h[1] == 1 and h[2] == self.id, "header")
        need(h[6] == self.key_number, "vault key number")
        _, role, key, _ = self.author(self.members, h[7])
        need(role != RECOVERY, "recovery can't write")
        check_signature(key, b"vault/revision/v1", raw, item[2])
        count, last = self.chains.get(h[7], (0, ZERO))
        need(h[8] == count + 1 and h[9] == last, "a change is missing")
        need(h[5] == sorted(set(h[5])) and h[4] not in self.revisions, "revision")
        for p in h[5]:
            need(self.revisions[p][0][3] == h[3], "parent")
        number, seen = h[10], h[11]
        if number < len(self.log) and self.log[number] == seen:
            self.saw[h[7]] = number
        else:
            # Numbers a restored server lost, unless it had seen the new ones.
            need(self.restored and number > self.restored[0]
                 and self.saw.get(h[7], 0) < self.restored[1], "another log")
        digest = H(b"vault/header/v1", raw)
        self.chains[h[7]] = (h[8], digest)
        self.revisions[h[4]] = (h, item)
        return digest

    def open(self, h, item):
        parts = []
        for p, key, hash_at in ((1, 3, 12), (2, 4, 14)):
            sealed = item[key]
            need(H(sealed) == h[hash_at] and len(sealed) == h[hash_at + 1], "contents")
            if not sealed:
                parts.append(None)
                continue
            k = KDF(self.keys[h[6] - 1], b"vault/revision-key/v1" + h[2] + h[4] + bytes([p]), 32)
            aad = (b"vault/part/v1\x01" + h[2] + h[3] + h[4]
                   + h[6].to_bytes(8, "big") + bytes([p]))
            parts.append(loads(unpad(unseal(k, aad, sealed))))
        return Entry(*parts)


# --- 9. Saved copy ------------------------------------------------------------

def open_vaults(file, passphrase=None, code=None):
    """Returns the copy's vaults, everything in them checked."""
    need(file[:10] == b"VAULTCOPY\x01", "not a saved copy")
    body, tag = file[:-64], file[-64:]
    copy = loads(body[10:])
    person = Person(copy[1])
    if code is not None:
        seed = person.open_with_code(read_code(code))
    else:
        need(3 in copy, "this copy has no passphrase")
        salt, memory, passes, lanes, box = copy[3]
        key = stretch(passphrase.encode(), salt, memory, passes, lanes)
        seed = unseal(key, b"vault/copy-passphrase/v1" + person.id, box)
    mac = hmac.digest(KDF(seed, b"vault/copy-mac/v1", 64), body, "sha512")
    need(hmac.compare_digest(mac, tag), "the file was changed")
    people = {p.id: p for p in [person, *map(Person, copy.get(5, []))]}
    return [Vault(i, log, unsent, person, people, seed) for i, log, unsent in copy[2]]


def open_copy(file, passphrase=None, code=None):
    """Returns [(entry ID, merged Entry)], leaving out entries deleted forever."""
    vaults = open_vaults(file, passphrase, code)
    # If two vaults hold one entry ID, this person's own counts.
    all_entries = {}
    for v in sorted(vaults, key=lambda v: v.is_open and v.is_private):
        all_entries.update(v.entries)
    merged = [(i, merge(heads)) for i, heads in all_entries.items()]
    return [(i, e) for i, e in merged if e]


NAMES = {1: "title", 2: "kind", 3: "category", 4: "username", 5: "sites", 6: "network",
         20: "password", 21: "one-time code", 22: "notes", 23: "security", 24: "name on card",
         25: "card number", 26: "expiry", 27: "security code", 29: "text"}


def main():
    show = "--show" in sys.argv
    names = [a for a in sys.argv[1:] if a != "--show"]
    if len(names) != 1:
        sys.exit(__doc__)
    with open(names[0], "rb") as f:
        file = f.read()
    key = getpass.getpass("Recovery code or passphrase: ")
    try:
        try:
            read_code(key)
            entries = open_copy(file, code=key)
        except Bad:
            entries = open_copy(file, passphrase=key)
    except (Bad, KeyError, IndexError, ValueError, TypeError) as e:
        sys.exit(f"This copy can't be opened: {e}")
    for _, e in entries:
        if e.fields.get(2) and e.fields[2][0][2] == 5:
            continue  # one of this person's servers, not an entry of theirs
        fields = {NAMES[f]: s[0][2] for f, s in sorted(e.fields.items()) if f in NAMES}
        if not show:
            fields = {k: v for k, v in fields.items() if k in list(NAMES.values())[:6]}
        if is_deleted(e):
            fields["deleted"] = True
        print(json.dumps(fields, ensure_ascii=False))


if __name__ == "__main__":
    main()
