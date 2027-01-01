#!/usr/bin/env python3
"""look.py PORT LOOK-PROGRAM: the iPhone tests ask it, at /lab/look, what's left
in Vault's memory in the simulator. It answers with a line for each planted word,
and below that who made the memory that a word was found in, which can take minutes. /lab/count only counts. At /lab/crash it
makes Vault crash, and answers with what the crash report, the system's log and
the simulator's files have of those words. /lab/contrast-on and /lab/contrast-off
switch Increase Contrast."""
import glob
import http.server
import json
import os
import re
import subprocess
import sys
import threading
import time

WORDS = ["Planted-Alpha-7731", "Planted Title Charlie", "planted-user-delta", "planted-echo.test",
         "Planted note foxtrot", "Planted-Passphrase-golf", "Planted-Mistyped-kilo",
         "Planted Typed India", "planted-typed-juliet"]
NAMES = WORDS[1:4] + WORDS[7:]

DEVICES = os.path.expanduser("~/Library/Developer/CoreSimulator/Devices")


SLOW = "(too slow)\n"


def run(*a, limit=90):
    try:
        return subprocess.run(a, capture_output=True, text=True, timeout=limit, errors="replace").stdout
    except subprocess.TimeoutExpired:
        return SLOW


def look(history=True):
    pids = run("pgrep", "-f", r"CoreSimulator.*/Vault\.app/Vault").split()
    if len(pids) != 1:
        return f"FAIL {len(pids)} Vaults are running\n"
    clip = glob.glob(DEVICES + "/*/data/Library/Caches/com.apple.Pasteboard")
    kept = [w for w in WORDS if clip and run("grep", "-rlaF", "--", w, *clip).strip()]
    # Without the last letters: what keeps a word letter by letter may lack them.
    said = run("sudo", sys.argv[2], pids[0], *[w[:-3] for w in WORDS])
    n = dict(re.findall(r"^COUNT (\d+) (\d+)$", said, re.M))
    if len(n) != len(WORDS):
        return "FAIL it couldn't look\n"
    out = "".join(f"{n[str(i)]} {w}\n" for i, w in enumerate(WORDS)) + said.splitlines()[-1] + "\n"
    out += f"CLIPBOARD {len(kept)} of them are in the clipboard's own files\n"
    told = {}
    if not history:
        return out
    # Apple's test library leaves names all over, and asking who made each takes
    # many minutes. alone.sh looks for names without it.
    tests = " 0 more in what the test wrote" not in said
    for at, word, what in re.findall(r"^AT (\S+) word (\d+) (.*)$", said, re.M):
        if not (tests and WORDS[int(word)] in NAMES):
            told.setdefault(word, []).append((at, what))
    for word, places in told.items():
        for at, what in places[3:]:
            out += f"\n--- {WORDS[int(word)]} at {at}, {what}\n"
        for at, what in places[:3]:
            out += f"\n=== {WORDS[int(word)]} at {at}, {what}\n"
            made = run("sudo", "malloc_history", pids[0], at)
            out += "\n".join(x[:3000] for x in made.splitlines() if "ALLOC" in x or "FREE" in x)[-6000:] + "\n"
            out += run("sudo", "leaks", f"--trace={at}", pids[0])[-3000:]
    return out


def let_off(line):
    try:
        e = json.loads(line)
    except ValueError:
        return False
    if e.get("subsystem", "").startswith("com.apple.dt.xctest") or "XCT" in e.get("senderImagePath", ""):
        return True
    # A real iPhone's log hides what is marked like this. The simulator shows it.
    # Only Apple's own messages are let off; Vault shouldn't log such a thing at all.
    return bool(re.search(r"%\{[^}]*(sensitive|private)", e.get("formatString") or "")) and "/Vault.app/" not in e.get("senderImagePath", "")


def crash():
    pids = run("pgrep", "-f", r"CoreSimulator.*/Vault\.app/Vault").split()
    if len(pids) != 1:
        return f"FAIL {len(pids)} Vaults are running\n"
    where = os.path.expanduser("~/Library/Logs/DiagnosticReports/")
    before = set(glob.glob(where + "**/Vault*", recursive=True))
    run("kill", "-SEGV", pids[0])
    for _ in range(90):
        new = set(glob.glob(where + "**/Vault*", recursive=True)) - before
        if new:
            break
        time.sleep(1)
    else:
        return "FAIL the crash left no report\n"
    time.sleep(2)
    texts = {"report": open(new.pop(), "rb").read()}
    texts["log"] = run("xcrun", "simctl", "spawn", "booted", "log", "show", "--last", "10m", "--info", "--debug", "--style", "ndjson",
                       "--predicate", 'process == "Vault" OR process == "SpringBoard" OR process == "ReportCrash"',
                       limit=240)
    # Apple's test library runs inside the app, and writes down what it types and sees.
    kept = [l for l in texts["log"].splitlines() if l.startswith("{") and not let_off(l)]
    if len(kept) < 50:
        return f"FAIL the log has {len(kept)} lines\n"
    texts["log"] = "\n".join(kept).encode()
    out = f"report {len(texts['report'])} bytes, log {len(texts['log'])} bytes\n"
    for name, text in texts.items():
        flat = text.replace(b"\0", b"")
        out += "".join(f"BAD “{w}” is in the {name}\n" for w in WORDS if w.encode() in flat)
        for line in flat.splitlines():
            if any(w.encode() in line for w in WORDS):
                out += "  " + line.decode(errors="replace")[:3000] + "\n"
    # What was typed might also be kept, by the keyboard for one. The test's own
    # program has the words in it, and writes down what it types.
    # All words at once: it's a lot to read, and GitHub's disks can be slow.
    data = DEVICES
    found = run("grep", "-rlaF", *[x for w in WORDS for x in ("-e", w)], data, limit=600)
    if found == SLOW:
        return out + "FILE nobody knows: the search took too long\n"
    for f in found.splitlines():
        for w in WORDS:
            if run("grep", "-laF", "-e", w, f).strip():
                out += f"FILE “{w}” is in {f[len(data):]}\n"
    return out


def contrast(on):
    return lambda: "done " + run("xcrun", "simctl", "ui", "booted", "increase_contrast", on)


ANSWERS = {"/lab/look": look, "/lab/count": lambda: look(False), "/lab/crash": crash,
           "/lab/contrast-on": contrast("enabled"), "/lab/contrast-off": contrast("disabled")}


# A sign-in page for the filling extension. It shows what it was given, which
# tells the test that the right words arrived.
PAGE = """<!doctype html><meta name=viewport content="width=device-width"><title>Sign in</title>
<style>input{display:block;font-size:20px;margin:12px;width:80%}</style><h1>Sign in</h1>
<form onsubmit="return false"><input id=u name=username autocomplete=username placeholder="Name" aria-label="Name">
<input id=p type=password name=password autocomplete=current-password placeholder="Password" aria-label="Password">
<input id=c name=code inputmode=numeric autocomplete=one-time-code placeholder="Code" aria-label="Code"></form>
<p id=got>nothing yet</p>
<script>const e=i=>document.getElementById(i);setInterval(()=>{const g=e("u").value+"|"+e("p").value+"|"+e("c").value;
if(g!="||")e("got").textContent="got "+g},300)</script>"""


# One look at a time.
ONE = threading.Lock()


class Asked(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        with ONE:
            body = ANSWERS.get(self.path, lambda: "?")().encode()
        self.send_response(200)
        if self.path == "/login":
            body = PAGE.encode()
            self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


# Safari also opens connections that it says nothing on. They mustn't hold up
# the one that asks for the page.
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Asked).serve_forever()
