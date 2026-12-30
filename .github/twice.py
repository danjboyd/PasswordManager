#!/usr/bin/python3
"""No class may have a method twice, for instance in two of its categories.

One would silently take the other's place, and the compiler doesn't say so.
"""
import collections
import glob
import re
import sys

# One of each pair is for Windows, or for a build that can't update itself.
EITHER = {"VTWatch", "VTUpdate"}
bad = 0
for top in ("VaultKit", "desktop", "mac"):
    where = collections.defaultdict(list)
    for name in sorted(glob.glob(top + "/*.m")):
        owner = None
        for m in re.finditer(r"^@implementation\s+(\w+)|^@end|^([-+]) ?\([^\n]*?\)\s*((?:[^{;]|\n)*?)\s*\{",
                             open(name, encoding="utf-8").read(), re.M):
            if m[0].startswith("@"):
                owner = m[1]
            elif owner and owner not in EITHER:
                words = re.sub(r"\([^()]*(\([^()]*(\([^()]*\))*[^()]*\))*[^()]*\)", "", m[3])
                where[owner, m[2], "".join(re.findall(r"\w+:", words)) or words.strip()].append(name)
    if not where:
        sys.exit(f"found no methods in {top}")
    for (owner, kind, method), files in where.items():
        if len(files) > 1:
            print(f"FAIL {kind}[{owner} {method}] is in {' and '.join(files)}")
            bad = 1
    print(f"{top}: {len(where)} methods")
sys.exit(bad)
