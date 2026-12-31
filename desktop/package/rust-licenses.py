#!/usr/bin/env python3
"""Write the licence texts of the Rust libraries that are compiled into Vault.

Usage: rust-licenses.py TARGET FILE [cargo options, such as --features X]
Fails if one has neither a text nor a name for its licence. The versions are the
locked ones. Cargo may fetch a few that the build itself had no use for.
"""
import collections, json, os, re, subprocess, sys

target, out, options = sys.argv[1], sys.argv[2], sys.argv[3:]
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.join(here, "..", "..")
named = re.compile(r"(licen[cs]es?|copying|copyright|notice|unlicense)([-._ ].*)?$", re.I)


def cargo(*words):
    r = subprocess.run(["cargo", *words], cwd=root, capture_output=True, encoding="utf-8")
    if r.returncode:
        sys.exit("rust-licenses.py: " + r.stderr)
    return r.stdout


def texts(p):
    """Its licence files, also those of C sources inside it."""
    top, found = os.path.dirname(p["manifest_path"]), []
    for d, folders, files in os.walk(top):
        folders[:] = sorted(f for f in folders if f not in ("tests", "test", "target", ".git", "fuzz", "benches"))
        found += [os.path.join(d, f) for f in sorted(files)
                  if named.match(f) and not f.endswith((".rs", ".py", ".sh", ".go", ".pl", ".h", ".c"))]
    # One of several in a repository, whose text is at its top.
    if not found and p["source"].startswith("git+"):
        up = top
        while not os.path.exists(os.path.join(up, ".git")) and os.path.dirname(up) != up:
            up = os.path.dirname(up)
            found = [os.path.join(up, f) for f in sorted(os.listdir(up)) if named.match(f)]
            if found:
                break
    return found


known = {(p["name"], "v" + p["version"]): p
         for p in json.loads(cargo("metadata", "--locked", "--format-version", "1",
                                    "--filter-platform", target, *options))["packages"]}
lines = cargo("tree", "--locked", "-p", "vault-ffi", "-p", "vault", "-e", "normal",
              "--target", target, "--prefix", "none", "--format", "{p}", *options).splitlines()
used = sorted({tuple(line.split()[:2]) for line in lines if line.strip()})
who, bare = collections.OrderedDict(), [
    "Rust's own library (MIT OR Apache-2.0)\n  by the Rust Project contributors\n  https://github.com/rust-lang/rust"]
for key in used:
    p = known[key]
    if not p["source"]:
        continue  # ours
    name = "%s %s (%s)" % (p["name"], p["version"], p["license"] or "see its text")
    files = [f for f in texts(p) if os.path.isfile(f)]
    if not files:
        if not p["license"]:
            sys.exit("rust-licenses.py: no licence for " + name)
        bare.append("%s\n  by %s\n  %s" % (name, ", ".join(p["authors"]) or "its authors", p["repository"] or ""))
    for f in files:
        with open(f, encoding="utf-8", errors="replace") as h:
            text = "\n".join(line.rstrip() for line in h.read().strip().splitlines())
        names = who.setdefault(text, [])
        if name not in names:
            names.append(name)

rule = "\n\n" + "-" * 78 + "\n\n"
parts = ["The Rust libraries in Vault, each with its licence. Where a library offers a\n"
         "choice, Vault uses it under any of them."]
if bare:
    with open(os.path.join(here, "licenses", "libobjc2.txt"), encoding="utf-8") as h:
        mit = h.read().strip().split("\n", 1)[1].strip()
    parts.append("These come without a text of their own. Under MIT, it's the one below.\n\n"
                 + "\n".join(bare) + "\n\n" + mit)
parts += ["\n".join(names) + "\n\n" + text for text, names in who.items()]
with open(out, "w", encoding="utf-8", newline="\n") as h:
    h.write(rule.join(parts) + "\n")
print("%d Rust libraries, %d texts, %d without one" % (sum(1 for k in used if known[k]["source"]), len(who), len(bare)))
