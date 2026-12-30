#!/usr/bin/python3
"""A disk that's full: nothing is lost, and what's refused says why.

    unshare -rm desktop/Tests/full.py     needs what keys/keys.py needs

The vault lies on a small disk of its own, in memory, that only this program and
what it starts can see. Invented data only.
"""
import os
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
disk = tempfile.mkdtemp(prefix="vf.", dir="/tmp")
subprocess.run(["mount", "-t", "tmpfs", "-o", "size=1500k,mode=700", "none", disk], check=True)
os.environ["VAULT_DISK"] = disk
VAULT = os.environ.get("VAULT", HERE + "/../../target/release/vault")
SAID = "disk is full"
bad = 0


def check(what, right, said=""):
    global bad
    bad += not right
    print(("ok   " if right else "FAIL ") + what + ("" if right else f": {said}"))


def fill():
    with open(disk + "/fill", "ab", buffering=0) as f:
        try:
            while True:
                f.write(b"\0" * 512)
        except OSError:
            pass


def vault(typed, *words):
    r = subprocess.run([VAULT, *words], input="".join(t + "\n" for t in typed), text=True, capture_output=True, cwd=disk,
                       env=dict(os.environ, VAULT_FILE=disk + "/c.db", HOME=disk))
    return r.returncode, r.stdout + r.stderr


vault(["pp", "pp"], "start")
vault(["pp", "one"], "add", "One", "--username", "anna", "--password")
with open("/dev/shm/full.csv", "w") as f:
    f.write("title,username,password\n" + "".join(f"Many {i},u{i},p{i}\n" for i in range(3000)))
fill()
for typed, words in ((["pp", "two"], ["add", "Two", "--username", "bo", "--password"]), (["pp"], ["import", "/dev/shm/full.csv"]),
                     (["pp", "qq", "qq"], ["passphrase"]), (["pp"], ["recovery-code"]), (["pp"], ["export", "copy.vaultcopy"])):
    code, said = vault(typed, *words)
    check(f"vault {words[0]} is refused", code != 0 and SAID in said, said)
os.unlink("/dev/shm/full.csv")
check("no pieces of a file are left", sorted(os.listdir(disk)) == ["c.db", "fill"], os.listdir(disk))
os.unlink(disk + "/fill")
code, said = vault(["pp"], "list")
check("all that was there is there, and no more", code == 0 and len(said.splitlines()) == 1 and "One" in said, said)
code, said = vault(["pp"], "check")
check("the vault is whole", code == 0 and "Everything is as it was signed." in said, said)

sys.argv = ["keys.py"]
sys.path.insert(0, HERE + "/keys")
import keys as k  # noqa: E402  (starts the app)

FULL = "Check that the disk isn’t full."


def names():
    return k.look()["words"]


try:
    k.until("start", "Your passwords, on your computer")
    k.keys("Return")
    k.write(k.PASS)
    k.keys("Tab")
    k.write(k.PASS)
    k.keys("Return")
    k.until("a new vault", "In case something goes wrong", 20)
    k.tab_to("finish:")
    k.keys("Return")
    k.until("the list", "No passwords yet")

    def add(name):
        k.keys("ctrl+n")
        time.sleep(0.3)
        k.tab_to("Name")
        k.write(name)
        k.keys("Tab")
        k.write("anna")
        k.keys("Return")
        time.sleep(1)

    add("Before")
    fill()
    add("While full")
    seen = k.look()
    check("a new entry stays in its form, with the reason", "While full" in seen["words"] and any(FULL in w for w in seen["words"]), seen["words"])
    check("the keyboard stays in its field", (seen.get("focus") or {}).get("name") == "Sign-in name", seen.get("focus"))
    k.keys("ctrl+l")
    time.sleep(2)
    k.write(k.PASS)
    k.keys("Return")
    time.sleep(4)
    seen = names()
    check("it's still there after locking", "While full" in seen, seen)
    k.keys("ctrl+f")
    k.write("Before")
    time.sleep(0.5)
    k.tab_to("Change sign-in name")
    k.keys("Return")
    time.sleep(0.3)
    k.keys("ctrl+a")
    k.write("anna@shop.example")
    k.keys("Return")
    time.sleep(1)
    seen = names()
    check("a change stays in its field, with the reason", "anna@shop.example" in seen and any(FULL in w for w in seen), seen)
    os.unlink(disk + "/fill")
    k.keys("Return")
    time.sleep(1)
    seen = names()
    check("with room again, Return is enough", "anna@shop.example" in seen and not any(FULL in w for w in seen), seen)
finally:
    for p in reversed(k.running):
        p.terminate()
    time.sleep(0.5)
    subprocess.run(["umount", "-l", disk])
    os.rmdir(disk)
if bad == 0:
    print("full: all checks passed")
sys.exit(bad != 0)
