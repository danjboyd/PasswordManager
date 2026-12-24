#!/usr/bin/env python3
"""Checks the reader against format/vectors, which the core made."""
import json
import pathlib
import unittest

import vault_reader as r

VECTORS = pathlib.Path(__file__).parent.parent / "vectors"
x = bytes.fromhex


def load(name):
    return json.loads((VECTORS / name).read_text())


class Crypto(unittest.TestCase):
    v = load("crypto.json")

    def test_all(self):
        v, key, m = self.v, x(self.v["key"]), x(self.v["message"])
        self.assertEqual(r.H(m).hex(), v["hash"])
        self.assertEqual(r.hmac.digest(key, m, "sha512").hex(), v["hmac"])
        self.assertEqual(r.KDF(key, x(v["derive"]["info"]), 80).hex(), v["derive"]["out"])
        self.assertEqual(r.CHECK(key, v["check"]["label"].encode()).hex(), v["check"]["out"])
        self.assertEqual(r.unseal(key, x(v["seal"]["aad"]), x(v["seal"]["sealed"])), m)
        s = v["stretch"]
        out = r.stretch(m, x(s["salt"]), s["memory_kib"], s["passes"], s["lanes"])
        self.assertEqual(out.hex(), s["out"])
        self.assertEqual(r.read_code(v["code"]["text"]).hex(), v["code"]["bytes"])

    def test_wrap(self):
        w = self.v["wrap"]
        plain, public = r.unwrap(x(w["seed"]), x(w["info"]), x(w["wrapped"]))
        self.assertEqual((plain.hex(), public.hex()), (self.v["message"], w["public"]))

    def test_signature_needs_both_halves(self):
        s, m = self.v["sign"], x(self.v["message"])
        public, sig, label = x(s["public"]), x(s["signature"]), s["label"].encode()
        r.check_signature(public, label, m, sig)
        for at in (0, 64):
            bad = bytearray(sig)
            bad[at] ^= 1
            with self.assertRaises(r.Bad):
                r.check_signature(public, label, m, bytes(bad))
        with self.assertRaises(r.Bad):
            r.check_signature(public, b"vault/other/v1", m, sig)


class Merge(unittest.TestCase):
    def test_same_as_the_core(self):
        gone = 0
        for case in load("merge.json"):
            heads = [r.Entry(r.loads(x(a)), r.loads(x(b)) if b else None) for a, b in case["heads"]]
            for order in (heads, heads[::-1]):
                got = r.merge(order)
                if case["result"] is None:
                    self.assertIsNone(got, case["seed"])
                    gone += 1
                else:
                    want = tuple(x(p) for p in case["result"])
                    self.assertEqual(r.encode_entry(got), want, case["seed"])
        self.assertGreater(gone, 0)


class SavedCopy(unittest.TestCase):
    file = (VECTORS / "sample.vaultcopy").read_bytes()
    want = load("sample.json")

    def check(self, entries):
        got = {}
        for i, e in entries:
            fields = {str(f): s[0][2] for f, s in e.fields.items() if f not in (7, 8, 9)}
            earlier = sorted((c, v[1]) for (f, c), v in e.history.items() if f == 20)
            got[i.hex()] = (r.is_deleted(e), fields, [v for _, v in reversed(earlier)])
        want = {e["id"]: (e["deleted"], e["fields"], e["earlier_passwords"]) for e in self.want["entries"]}
        self.assertEqual(got, want)

    def test_recovery_code(self):
        self.check(r.open_copy(self.file, code=self.want["recovery_code"]))

    def test_passphrase(self):
        self.check(r.open_copy(self.file, passphrase=self.want["passphrase"]))

    def test_wrong_keys_and_changed_files(self):
        with self.assertRaises(r.Bad):
            r.open_copy(self.file, passphrase="wrong")
        bad = bytearray(self.file)
        bad[-100] ^= 1
        with self.assertRaises((r.Bad, KeyError)):
            r.open_copy(bytes(bad), code=self.want["recovery_code"])


if __name__ == "__main__":
    unittest.main()
