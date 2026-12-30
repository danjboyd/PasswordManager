#!/usr/bin/env python3
"""Does the app's memory grow with use? Locks and unlocks it, and searches,
changes entries and walks through the screens, many times each. Needs what
keys/keys.py needs. With hours as its argument, it goes on that long and
only prints: python3 desktop/Tests/grow.py 3
"""
import os
import re
import sys
import time

hours = float(sys.argv[1]) if len(sys.argv) > 1 else 0
sys.argv = ["keys.py"]
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "keys"))
import keys as k                                                     # noqa: E402


def size():
    status = open(f"/proc/{k.app.pid}/status").read()
    return [int(re.search(n + r":\s+(\d+)", status)[1]) for n in ("RssAnon", "FDSize", "Threads")]


def lock(n):
    k.keys("ctrl+l")
    k.until("locked", "Vault is locked")
    k.write(k.PASS)
    k.keys("Return")
    k.until("open", "Entry 00", 20)


def change(n):
    k.keys("ctrl+f")
    k.write(f"entry {n % 20:02d}")
    k.tab_to("Change sign-in name")
    k.keys("Return", "ctrl+a")
    k.write(f"user{n}")
    k.keys("Return")
    k.keys("ctrl+f", "Escape")


def walk(n):
    for item in ("Health", "Vaults", "Recently deleted", "One-time codes", "All passwords"):
        k.menu("Show", item)


bad = 0
try:
    k.until("start", "Your passwords, on your computer")
    k.keys("Return")
    k.write(k.PASS)
    k.keys("Tab")
    k.write(k.PASS)
    k.keys("Return")
    k.until("new", "In case something goes wrong", 20)
    k.tab_to("finish:")
    k.keys("Return")
    k.until("list", "No passwords yet")
    for i in range(20):
        k.keys("ctrl+n")
        k.write(f"Entry {i:02d}")
        k.keys("Tab")
        k.write(f"user{i}")
        k.keys("Return")
        time.sleep(.2)
    t0 = time.time()
    n = 0
    while time.time() - t0 < hours * 3600:
        if n % 20 == 0:
            print(n, round((time.time() - t0) / 60), *size(), flush=True)
        n += 1
        for do in (lock, change, walk):
            do(n)
    if not hours:
        # A leaked screen was 1100 kB each time. Caches fill up in the first rounds.
        for do, first, times, most in ((lock, 8, 25, 200), (change, 5, 20, 100), (walk, 4, 12, 200)):
            for i in range(first):
                do(i)
            before = size()
            for i in range(times):
                do(i + first)
            after = size()
            each = (after[0] - before[0]) / times
            ok = each <= most and after[1] <= before[1] and after[2] <= before[2] + 1
            bad += not ok
            print(f"{'ok  ' if ok else 'FAIL'} {do.__name__}: {each:.0f} kB more each time, "
                  f"files {before[1]} to {after[1]}, threads {before[2]} to {after[2]}", flush=True)
finally:
    for p in reversed(k.running):
        p.terminate()
sys.exit(bad > 0)
