#!/usr/bin/env python3
"""look.py PORT LOOK-PROGRAM: the iPhone tests ask it, at /lab/look, what's left
in Vault's memory in the simulator. It answers with a line for each planted word,
and below that who made the memory that a word was found in."""
import http.server
import re
import subprocess
import sys

WORDS = ["Planted-Alpha-7731", "Planted Title Charlie", "planted-user-delta", "planted-echo.test",
         "Planted note foxtrot", "Planted-Passphrase-golf", "Planted-Mistyped-kilo"]


def run(*a, limit=90):
    try:
        return subprocess.run(a, capture_output=True, text=True, timeout=limit, errors="replace").stdout
    except subprocess.TimeoutExpired:
        return "(too slow)\n"


def look():
    pids = run("pgrep", "-f", r"CoreSimulator.*/Vault\.app/Vault").split()
    if len(pids) != 1:
        return f"FAIL {len(pids)} Vaults are running\n"
    said = run("sudo", sys.argv[2], pids[0], *WORDS)
    n = dict(re.findall(r"^COUNT (\d+) (\d+)$", said, re.M))
    if len(n) != len(WORDS):
        return "FAIL it couldn't look\n"
    out = "".join(f"{n[str(i)]} {w}\n" for i, w in enumerate(WORDS)) + said.splitlines()[-1] + "\n"
    told = {}
    for at, word, what in re.findall(r"^AT (\S+) word (\d+) (.*)$", said, re.M):
        told.setdefault(word, []).append((at, what))
    for word, places in told.items():
        for at, what in places[:3]:
            out += f"\n=== {WORDS[int(word)]} at {at}, {what}\n"
            made = run("sudo", "malloc_history", pids[0], at)
            out += "\n".join(x[:3000] for x in made.splitlines() if "ALLOC" in x or "FREE" in x)[-6000:] + "\n"
            out += run("sudo", "leaks", f"--trace={at}", pids[0])[-3000:]
    return out


class Asked(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = look().encode() if self.path == "/lab/look" else b"?"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Asked).serve_forever()
