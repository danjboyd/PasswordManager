#!/usr/bin/python3
"""Use the whole app without a mouse, on a screen of its own.

    desktop/Tests/keys/keys.py [PICTURES]    needs Xvfb, xdotool, xclip, ImageMagick
                                             and a window manager in $WM

On every screen it presses Tab until it's round, and checks that this reaches
each button, field and line that a mouse could use, that nothing hidden gets the
keyboard, and that one sees where the keyboard is. Invented data only. It takes
two and a half minutes. Build the app first, and source GNUstep.sh. With
$SMALL_SERVER (core/sync/examples/small-server.rs) it also goes through what
needs a server. $SCALE is the size of everything, 1 unless it's given.
"""
import base64
import hmac
import json
import os
import re
import struct
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
DESKTOP = os.path.join(HERE, "..", "..")
TRELLIS = os.environ.get("TRELLIS", os.path.expanduser("~/git/gnustep-trellis"))
SCALE = float(os.environ.get("SCALE", "1"))
WIDE, TALL = round(1100 * SCALE), round(800 * SCALE)
# Of its own at each scale, so that these can run side by side.
PORT = 17776 + 10 * round(SCALE * 100 - 100)
PASS = "plum teal saffron"
pictures = sys.argv[1] if len(sys.argv) > 1 else None
home = tempfile.mkdtemp(prefix="vk.", dir="/tmp")
os.makedirs(home + "/run", mode=0o700)
flags = subprocess.run(["gnustep-config", "--objc-flags"], capture_output=True, text=True, check=True).stdout.split()
subprocess.run(["clang", *[f for f in flags if f not in ("-MMD", "-MP")], "-fobjc-arc", "-shared", "-fPIC",
                "-I" + TRELLIS + "/Source/View", "-I" + TRELLIS + "/Source/Engine",
                HERE + "/probe.m", "-o", home + "/probe.so"], check=True, stderr=subprocess.DEVNULL)
out, into = os.pipe()
screen = subprocess.Popen(["Xvfb", "-displayfd", str(into), "-screen", "0", "%dx%dx24" % (WIDE, TALL)],
                          pass_fds=[into], stderr=subprocess.DEVNULL)
env = dict(os.environ, DISPLAY=":" + os.read(out, 9).decode().strip(), HOME=home, GNUSTEP_HOME=home, TMPDIR=home,
           XDG_RUNTIME_DIR=home + "/run", VAULT_FILE=os.environ.get("VAULT_DISK", home) + "/v.db", PROBE_FILE=home + "/probe",
           LD_LIBRARY_PATH=TRELLIS + "/obj:" + os.environ.get("LD_LIBRARY_PATH", ""))
for gone in ("WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS"):
    env.pop(gone, None)
# A printer: what it's given is on the "paper", until it's "broken". Linked
# without libraries, because a script's shell would load the probe too.
os.mkdir(home + "/bin")
subprocess.run(["clang", "-static", "-Wall", "-Werror", "-x", "c", "-", "-o", home + "/bin/lp"], check=True, text=True,
               input=f"""#include <stdio.h>
#include <unistd.h>
int main(void)
{{
  char b[4096];
  size_t n;
  FILE *f = access("{home}/broken", F_OK) == 0 ? NULL : fopen("{home}/paper.new", "w");
  if (f == NULL)
    return 1;
  while ((n = fread(b, 1, sizeof b, stdin)) > 0)
    fwrite(b, 1, n, f);
  return fclose(f) != 0 || rename("{home}/paper.new", "{home}/paper") != 0;
}}
""")
env["PATH"] = home + "/bin:" + env["PATH"]
running = [screen]
if os.environ.get("WM"):
    running.append(subprocess.Popen([os.environ["WM"]], env=env, stderr=subprocess.DEVNULL))
theme = ["-GSTheme", os.environ["THEME"]] if os.environ.get("THEME") else []
app = subprocess.Popen([DESKTOP + "/Vault.app/Vault", *theme, "-GSScaleFactor", str(SCALE)], env=dict(env, LD_PRELOAD=home + "/probe.so"),
                       stdout=open(home + "/log", "w"), stderr=subprocess.STDOUT)
running.append(app)
bad = 0
section = 1                    # the first menu is the app's own, and not shown


def look():
    open(home + "/probe.go", "w").close()
    for _ in range(3000):
        if os.path.exists(home + "/probe.out"):
            with open(home + "/probe.out") as f:
                seen = json.load(f)
            os.unlink(home + "/probe.out")
            return seen
        if app.poll() is not None:
            break
        time.sleep(0.01)
    sys.exit("the app %s:\n" % ("doesn't answer" if app.poll() is None else f"ended with {app.poll()}")
             + open(home + "/log").read()[-2000:])


def keys(*names):
    subprocess.run(["xdotool", "key", "--delay", "25", *names], env=env, check=True)
    time.sleep(0.12)


def write(text):
    subprocess.run(["xdotool", "type", "--delay", "12", text], env=env, check=True)
    time.sleep(0.12)


def shot(name=None):
    if name and pictures:
        subprocess.run(["import", "-window", "root", os.path.join(pictures, name + ".png")], env=env, check=True)
    return subprocess.run(["import", "-window", "root", "-depth", "8", "rgb:-"], env=env, check=True,
                          capture_output=True).stdout


def differ(one, two, x, y, w, h):
    """Whether two pictures of the screen differ there."""
    left, right = max(x, 0) * 3, min(x + w, WIDE) * 3
    return any(one[r * WIDE * 3 + left:r * WIDE * 3 + right] != two[r * WIDE * 3 + left:r * WIDE * 3 + right]
               for r in range(max(y, 0), min(y + h, TALL)))


def until(what, words, seconds=15):
    """Wait for a screen that says this."""
    for _ in range(seconds * 10):
        seen = look()
        if any(words in w for w in seen["words"]) or words == seen["title"]:
            return seen
        time.sleep(0.1)
    shot("lost")
    sys.exit(f"FAIL {what}: “{words}” never came. It says {seen['words'][:12]}")


def fail(where, what):
    global bad
    bad += 1
    print(f"FAIL {where}: {what}")


def called(v):
    return f"{v['name'] or v['action'] or v['kind']} ({v['kind']})"


def around(where, but=(), again=3):
    """Press Tab until it's round, and compare with what a mouse could use."""
    seen = look()
    want = {v["id"]: v for v in seen["use"]}
    first = seen.get("focus", {}).get("id")
    if first is None:
        fail(where, "the keyboard is on nothing at first")
    stops, before, last = {}, shot(where.replace(" ", "-")), seen.get("focus")
    for _ in range(60):
        keys("Tab")
        now = look()
        f = now.get("focus")
        if f is None or now["gone"]:
            fail(where, f"after {called(last) if last else 'nothing'} the keyboard went to the {now['holder']}" if f is None else f"it went to {called(f)}, which isn't on the screen")
            break
        after = shot()
        if last and last["id"] != f["id"]:
            for v in (last, f):
                x, y, w, h = v["at"]
                if not differ(before, after, int(x) - 5, int(y) - 5, int(w) + 10, int(h) + 10):
                    fail(where, f"nothing shows that the keyboard is on {called(v)}")
        before, last = after, f
        if f["id"] in stops:
            break
        stops[f["id"]] = f
    # A sync that ended meanwhile made the page anew: the same buttons, but
    # others to this test. The keyboard was never lost, which is checked above.
    if again and set(want) - {v["id"] for v in look()["use"]}:
        around(where, but, again - 1)
        return
    for i, v in want.items():
        if i not in stops and i != first and not any(b in called(v) for b in but):
            fail(where, f"Tab doesn't reach {called(v)}")
    print(f"     {where}: {len(stops)} stops for {len(want)} things")


def backwards(where):
    """Shift-Tab goes round too."""
    seen = look()
    met = set()
    for _ in range(60):
        keys("shift+Tab")
        now = look()
        f = now.get("focus")
        if f is None or now["gone"]:
            fail(where, "Shift-Tab leaves the keyboard nowhere")
            return
        if f["id"] in met:
            break
        met.add(f["id"])
    if len(met - {"menu"}) != len(seen["use"]):
        fail(where, f"Shift-Tab reaches {len(met)} of {len(seen['use'])} things")


def menu(top, item):
    """Choose from the menu with F10 and the arrows. It opens where it was last."""
    global section
    all_of = look()["menus"]
    names = [m[0].strip("\u00a0 ") for m in all_of]
    to = names.index(top)
    items = [i for i in all_of[to][1] if i[1]]
    at = [i[0] for i in items].index(item)
    keys("F10")
    time.sleep(0.3)
    keys("Left", *["Down" if to > section else "Up"] * abs(to - section), "Right", *["Down"] * at)
    keys("Return")
    time.sleep(0.3)
    section = to


def tab_to(name):
    for _ in range(60):
        f = look().get("focus")
        if f and name in (f["name"], f["action"]):
            return
        keys("Tab")
    shot("lost")
    sys.exit(f"FAIL can't get to {name}")


def choose(where):
    """The arrows, Return and Escape on the pop-up that has the keyboard."""
    def value():
        time.sleep(0.4)
        return look().get("focus", {}).get("value")

    first = value()
    for what, press_, other in (("Escape", ["Down", "Down", "Escape"], False), ("Return", ["Down", "Down", "Return"], True),
                                ("Up", ["Down", "Up", "Return"], False)):
        for k in press_:
            keys(k)
            time.sleep(0.3)
        now = value()
        if not now or (now != first) != other:
            fail(where, f"{what} in the pop-up's menu: it had {first!r} and has {now!r}")


def dialog(name, *said):
    """A dialog: try it, and close it again."""
    time.sleep(0.4)
    if not look()["dialog"]:
        fail(name, "its dialog didn't open")
        return
    around(name)
    keys("Escape")
    time.sleep(0.3)
    if look()["dialog"]:
        fail(name, "Escape doesn't close it")


def paper(where, *words):
    """What was printed. It has to say all of this."""
    with open(home + "/paper") as f:
        said = f.read()
    os.unlink(home + "/paper")
    for w in words:
        if w not in said:
            fail(where, f"the paper doesn't say “{w}”: {said}")
    return said


def walk():
    until("start", "Your passwords, on your computer")
    around("first screen")
    backwards("first screen")
    for button, name in (("joinOther:", "join another computer"), ("recover:", "get them back")):
        tab_to(button)
        keys("Return")
        time.sleep(0.3)
        around(name)
        keys("Escape")
        until(name, "Your passwords, on your computer")
    tab_to("start:")
    keys("Return")
    around("choose a passphrase")
    backwards("choose a passphrase")
    tab_to("Passphrase")
    write(PASS)
    keys("Tab")
    write(PASS)
    keys("Return")
    until("a new vault", "In case something goes wrong")
    around("ways back")
    tab_to("makeCode:")
    keys("Return")
    for _ in range(200):
        shown = [w for w in look()["words"] if re.fullmatch(r"([0-9A-Z]{4}-){7}[0-9A-Z]{4}", w)]
        if shown:
            break
        time.sleep(0.1)
    else:
        sys.exit("FAIL a recovery code never came")
    around("the code")
    tab_to("printCode:")
    keys("Return")
    until("printing", "Sent to your printer.")
    paper("the code on paper", "Vault recovery code", shown[0], "without the passphrase", "show it to nobody")
    open(home + "/broken", "w").close()
    tab_to("printCode:")
    keys("Return")
    until("a broken printer", "It couldn’t be printed.")
    os.unlink(home + "/broken")
    tab_to("finish:")
    keys("Return")
    until("the list", "No passwords yet")
    around("empty list")
    for i, kind in enumerate(("Login", "Wi-Fi", "Card", "Note")):
        keys("ctrl+n")
        time.sleep(0.3)
        tab_to("pickKind:")
        # The space bar or Return. Only a Wi-Fi entry has a network.
        keys(*["Right"] * i, "Return" if kind == "Wi-Fi" else "space") if i else None
        time.sleep(0.3)
        if (kind == "Wi-Fi") != any(v["name"] == "Network name" for v in look()["use"]):
            fail("new " + kind, f"it's for another kind: {[v['name'] for v in look()['use']]}")
        around("new " + kind)
        tab_to("Name")
        write("Invented " + kind)
        if kind == "Login":
            tab_to("Site")
            write("shop.example")
        if kind == "Card":
            # Refused: the keyboard goes to what's wrong. It once went nowhere,
            # and Tab and Return then pressed a button of the first screen.
            tab_to("Expires")
            write("13/27")
            keys("Return")
            time.sleep(0.3)
            if look().get("focus", {}).get("name") != "Expires":
                fail("a wrong date", "the keyboard isn't in its field")
            keys("ctrl+a")
            write("09/29")
        keys("ctrl+Return" if kind == "Note" else "Return")
        time.sleep(0.5)
        if "Invented " + kind not in look()["words"]:
            fail("new " + kind, "it isn't there")
        around("a " + kind)
        backwards("a " + kind)
    keys("ctrl+f")
    write("Login")
    time.sleep(0.4)
    tab_to("Change password") if any(v["name"] == "Change password" for v in look()["use"]) else tab_to("Change sign-in name")
    keys("Return")
    time.sleep(0.3)
    around("changing a value")
    keys("Escape")
    time.sleep(0.3)
    if not look().get("focus"):
        fail("changing a value", "after Escape the keyboard is nowhere")
    keeps_a_new_password()
    refuses()
    keys("ctrl+Delete")
    time.sleep(0.5)
    if look().get("focus", {}).get("name") != "Search":
        fail("deleting", "the keyboard stays where the space bar deletes the next one")
    around("after deleting")
    keys("ctrl+f", "Escape")
    for top, item in (("Show", "Recently deleted"), ("Show", "Health"), ("Settings", "Server and devices"),
                      ("Settings", "Locking and passphrase"), ("Show", "Vaults")):
        menu(top, item)
        time.sleep(0.6)
        around(item)
    codes()
    menu("Show", "All passwords")
    menu("Settings", "New recovery code…")
    dialog("ask for a new code")
    menu("Settings", "Locking and passphrase")
    tab_to("changePassphrase:")
    keys("Return")
    time.sleep(0.5)
    write(PASS)
    if PASS in look()["words"]:
        fail("changing the passphrase", "it shows what's typed")
    tab_to("Show what you type")
    keys("space")
    time.sleep(0.3)
    if PASS not in look()["words"]:
        fail("changing the passphrase", "the eye doesn't show what's typed")
    dialog("change the passphrase, shown")
    keys("Return")
    time.sleep(0.5)
    write(PASS)
    if PASS in look()["words"]:
        fail("changing the passphrase", "the next time it shows what's typed")
    keys("Escape")
    time.sleep(0.3)
    menu("Passwords", "Export to KeePass…")
    dialog("export to KeePass")
    menu("Passwords", "Export to CSV…")
    dialog("export to CSV")
    menu("Settings", "Lock")
    until("locking", "Vault is locked")
    around("locked")
    tab_to("forgot:")
    keys("Return")
    time.sleep(0.3)
    around("forgot the passphrase")
    keys("Escape")
    until("back", "Vault is locked")
    write(PASS)
    keys("Return")
    until("unlocking", "Invented Card")
    narrow()
    if os.environ.get("SMALL_SERVER"):
        with_server()
        another_certificate()
    print("ok   everything can be done without a mouse" if bad == 0 else f"{bad} things to fix")


def keeps_a_new_password():
    """One that was copied, on the way to the site, isn't lost before it's in use."""
    menu("Passwords", "Change password")
    time.sleep(0.4)
    keys("ctrl+a")
    write("copied it 1 time")
    tab_to("copyNew:")
    keys("Return")
    takes("copied it 1 time", "copying a new password")
    keys("ctrl+f", "ctrl+a", "Escape", "Down")
    until("leaving a new password", "The new password for Invented Login is kept, but not in use yet.")
    keys("ctrl+l")
    until("locking", "Vault is locked")
    write(PASS)
    keys("Return")
    until("unlocking", "The new password for Invented Login isn’t in use yet.")
    write("Login")
    time.sleep(0.4)
    if "copied it 1 time" not in look()["words"]:
        fail("a new password", "it's gone after locking")
    keys("Return")
    time.sleep(0.4)
    if "copied it 1 time" not in look()["words"]:
        fail("a new password", "Return in the search put it in place")
    press("replacePassword:")
    until("putting it in place", "Invented Login: password replaced.")


def refuses():
    """What can't be kept stays in its field, with the reason."""
    tab_to("Add more")
    keys("space")
    time.sleep(0.4)
    write("123456")
    keys("Return")
    said = until("a six-digit code as a key", "That can’t make one-time codes.")
    if said.get("focus", {}).get("name") != "One-time code" or "123456" not in said["words"]:
        fail("a refused key", "it isn't there to be put right")
    # The card is made anew each time, so this can't count its stops.
    for to in ("cancelEdit:", "saveEdit:", "One-time code"):
        tab_to(to)
        if "123456" not in look()["words"]:
            fail("a refused key", "it's gone once the keyboard moves on")
    keys("Escape", "ctrl+f")


def narrow():
    """In a small window the list and the card take turns."""
    w = subprocess.run(["xdotool", "getwindowfocus"], env=env, check=False, capture_output=True, text=True).stdout.strip()
    subprocess.run(["xdotool", "windowsize", w, str(round(640 * SCALE)), str(round(560 * SCALE))], env=env, check=False)
    time.sleep(1)
    keys("ctrl+f")
    write("Card")
    time.sleep(0.4)
    if any(v["name"].startswith("Change ") for v in look()["use"]):
        return fail("a small window", "it didn't get small")
    keys("Tab")
    time.sleep(0.3)
    if not any(v["name"].startswith("Change ") for v in look()["use"]):
        fail("a small window", "Tab doesn't open the entry")
    # The first time the card comes to the front, too: it had no place yet then.
    if look().get("focus", {}).get("name") in (None, "Search"):
        fail("a small window", "Tab opens the entry and leaves the keyboard behind")
    around("an entry in a small window")
    # As small as a screen of 1,024 dots at 200%: search and Add are still there.
    keys("Escape", "ctrl+f", "ctrl+a", "BackSpace")
    subprocess.run(["xdotool", "windowsize", w, str(round(512 * SCALE)), str(round(480 * SCALE))], env=env, check=False)
    time.sleep(1)
    there = [v["name"] for v in look()["use"]]
    for name in ("Search", "Add"):
        if name not in there:
            fail("a very small window", f"{name} isn't in it: {there}")
    around("the list in a very small window")
    subprocess.run(["xdotool", "windowsize", w, str(round(900 * SCALE)), str(round(700 * SCALE))], env=env, check=False)
    time.sleep(1)
    keys("Escape", "ctrl+f", "ctrl+a", "BackSpace")


def copied(*args, text=b""):
    """Put something on the clipboard, as another program would."""
    subprocess.run(["xclip", "-selection", "clipboard", *args], input=text, env=env, check=True)


def takes(code, where):
    """Wait for this on the clipboard."""
    for _ in range(50):
        has = subprocess.run(["xclip", "-o", "-selection", "clipboard"], env=env, check=False,
                             capture_output=True, text=True).stdout
        if has == code or has in code and isinstance(code, tuple):
            return
        time.sleep(0.1)
    fail(where, f"the clipboard has {has!r}, not {code}")


def totp(secret):
    h = hmac.new(base64.b32decode(secret), struct.pack(">Q", int(time.time()) // 30), "sha1").digest()
    at = h[-1] & 15
    return f"{(struct.unpack('>I', h[at:at + 4])[0] & 0x7fffffff) % 1000000:06}"


def shown():
    return look()["words"]


def codes():
    """One-time codes: brought in, copied and searched. RFC 4226's own values."""
    keys("ctrl+shift+t")
    time.sleep(0.4)
    around("no codes")
    if not any("same vault as its password" in w for w in look()["words"]):
        fail("no codes", "it doesn't say what a code beside its password is good for")
    copied(text=b"nothing to see")
    press("pasteCode:")
    until("pasting something else", "There’s no QR code on the clipboard.")
    copied(text=b"otpauth://hotp/Old%20Token:anna?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=1\n"
                b"otpauth://totp/Invented%20Books:anna?secret=MFRGGZDFMZTWQ2LK")
    press("pasteCode:")
    until("pasting two codes", "Brought in 2 codes.")
    time.sleep(0.5)
    around("two codes")
    copied("-t", "image/png", "-i", HERE + "/../code.png")
    keys("ctrl+f", "ctrl+v")
    until("pasting a picture", "Brought in 1 code.")
    time.sleep(0.5)
    around("three codes")
    # With each letter the lines there are filled anew. Each has to be the new
    # entry's in full: its words, the code that's copied, and where it leads.
    keys("ctrl+f")
    for _ in range(2):
        write("ol")
        time.sleep(0.4)
        if any("Invented Books" in w for w in shown()) or "Old Token" not in shown():
            fail("a search of codes", f"only Old Token should be there: {shown()}")
        keys("ctrl+a")
        write("bo")
        time.sleep(0.4)
        if any("Old Token" in w for w in shown()) or "Invented Books" not in shown():
            fail("a search of codes", f"only Invented Books should be there: {shown()}")
        now = totp("MFRGGZDFMZTWQ2LK")
        keys("Return")
        takes((now, totp("MFRGGZDFMZTWQ2LK")), "the first line, after another entry was in it")
        keys("ctrl+a")
    write("o")
    time.sleep(0.4)
    if not {"Old Token", "Invented Books"} <= set(shown()):
        fail("a search of codes", f"both should be there: {shown()}")
    tab_to("Open Old Token")
    keys("Return")
    time.sleep(0.5)
    if not any("Old Token" in w for w in look()["words"]) or any("Paste a code" in w for w in look()["words"]):
        fail("a search of codes", "the arrow led elsewhere")
    keys("ctrl+f", "Escape", "ctrl+shift+t")
    time.sleep(0.5)
    keys("ctrl+f")
    write("token")
    time.sleep(0.4)
    for code in ("287082", "359152"):
        keys("Return")
        takes(code, "Return in the search of codes")
    if "359 152" not in look()["words"]:
        fail("codes that count", "the code isn't shown")
    tab_to("Open Old Token")
    keys("Return")
    time.sleep(0.5)
    around("an entry with a code")
    keys("ctrl+t")
    takes("969429", "Ctrl+T on a code that counts")
    keys("ctrl+f", "Escape")


def press(button, wait=0.5):
    tab_to(button)
    keys("Return")
    time.sleep(wait)


def lab(what, port=PORT):
    """Ask the small server to do something."""
    for _ in range(50):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/lab/{what}", timeout=20) as r:
                return r.read().decode()
        except urllib.error.URLError:
            time.sleep(0.1)
    sys.exit("FAIL the small server doesn't answer")


def another_certificate():
    """What answers at a server's address isn't it, or has a new certificate."""
    running.append(subprocess.Popen([os.environ["SMALL_SERVER"], str(PORT + 2), str(PORT + 3)], stdout=subprocess.DEVNULL))
    menu("Settings", "Server and devices")
    time.sleep(0.4)
    press("addServer:")
    write("Cabin")
    keys("Return")
    time.sleep(0.5)
    press("useInvitation:")
    tab_to("Invitation")
    write(lab("secure", PORT + 2))
    keys("Return")
    until("connecting with a certificate", "Take it off this computer", 20)
    until("syncing with a certificate", "Synced", 20)
    print_ = lab("new-certificate", PORT + 2)
    press("syncNow:")
    seen = until("another certificate", "has another certificate than your server had", 20)
    if "Synced" in seen["words"]:
        fail("another certificate", "it still says Synced")
    around("another certificate")
    press("syncNow:", 3)
    if "Synced" in look()["words"]:
        fail("another certificate", "it syncs with it")
    press("compareCertificate:")
    said = " ".join(until("comparing", "Is this the right server?", 20)["words"])
    if print_ not in re.sub(r"\W", "", said).lower():
        fail("comparing", f"the fingerprint isn't there: {said}")
    dialog("compare the certificate")
    if "Synced" in look()["words"]:
        fail("comparing", "Escape accepts it")
    press("compareCertificate:")
    until("comparing again", "Is this the right server?", 20)
    tab_to("It matches")
    keys("Return")
    until("trusting it", "Synced", 20)
    if any("another certificate" in w for w in look()["words"]):
        fail("trusting it", "it still warns")
    around("a server that's trusted again")


def with_server():
    """Connecting, sharing, people, company recovery and moving entries."""
    server = subprocess.Popen([os.environ["SMALL_SERVER"], str(PORT)], stdout=subprocess.DEVNULL)
    running.append(server)

    menu("Settings", "Server and devices")
    time.sleep(0.4)
    for button, name in (("connectWork:", "sign in at work"), ("connectAgain:", "connect again")):
        press(button)
        dialog(name)
    press("useInvitation:")
    around("an invitation")
    tab_to("Invitation")
    write(lab("invitation"))
    keys("Return")
    until("connecting", "Synced", 20)
    time.sleep(0.5)
    around("a server")
    press("letInComputer:")
    dialog("let in a computer")
    press("addServer:")
    dialog("another server")
    press("showCompany:")
    around("company recovery")
    press("startCompany:")
    around("set up company recovery")
    keys("Escape")
    time.sleep(0.3)

    menu("Show", "Vaults")
    time.sleep(0.4)
    around("vaults")
    press("showMyCode:")
    dialog("your code")
    press("makeVault:")
    around("a new vault's name")
    tab_to("Name")
    write("Invented family")
    keys("Return")
    until("a shared vault", "Made Invented family.", 20)
    press("renameVault:")
    dialog("rename a vault")
    press("letSomeoneIn:")
    around("add someone")
    tab_to("Their sharing code")
    write(lab("person"))
    keys("Tab")
    write("Bo Invented")
    keys("Return")
    until("adding someone", "Bo Invented can now use Invented family.", 20)
    around("people in a vault")

    # The company's key in three pieces, and a vault that allows it.
    menu("Settings", "Server and devices")
    time.sleep(0.4)
    press("showCompany:")
    press("startCompany:")
    tab_to("Invitation")
    write(lab("invitation"))
    keys("Return")
    said = until("a company's key", "Piece 1 of 3", 20)["words"]
    code = said[said.index("Code") + 1]
    around("a piece")

    def printed(n):
        """The piece on paper, which is the one that's shown."""
        said = until("a piece", f"Piece {n} of 3")["words"]
        tab_to("Print it")
        keys("space")
        until("printing a piece", "It’s sent to your printer.")
        text = paper(f"piece {n} on paper", f"piece {n} of 3", code, "Any two pieces", "show it to nobody")
        piece = text.split("Piece\n", 1)[1].split("\n\n", 1)[0].split()
        if " ".join(piece) not in " ".join(" ".join(said).split()):
            fail(f"piece {n} on paper", "it isn't what the screen shows")
        until("the same piece again", f"Piece {n} of 3")
        return " ".join(piece)

    one = printed(1)
    keys("Return")
    until("the next piece", "Piece 2 of 3")
    keys("Return")
    until("the last piece", "Piece 3 of 3")
    three = printed(3)
    keys("Return")
    until("the company's code", "The code on every piece")
    around("the company's code")
    keys("Escape")
    time.sleep(0.3)
    press("allowCompany:")
    around("allow company recovery")
    tab_to("The code on the pieces")
    write(code)
    keys("Return")
    until("allowing it", "Your company can recover Invented family now.", 20)
    press("useCompany:")
    dialog("use the company's key")

    # Two administrators type what's on their papers, and let someone in.
    press("useCompany:")
    write(code)
    keys("Tab")
    write(one[:-1])
    keys("Return")
    until("a mistake in a piece", "That isn’t a whole piece.")
    keys("ctrl+a")
    write(one)
    keys("Return")
    until("the second administrator", "The second administrator")
    around("the second administrator")
    if one in " ".join(look()["words"]):
        fail("the second administrator", "sees the first one's piece")
    tab_to("Piece")
    write(three)
    keys("Return")
    until("both pieces", "Choose whose vaults", 20)
    around("whose vaults")
    tab_to("The code of who gets in")
    write(lab("person?Cy"))
    keys("Return")
    until("before letting someone in", "will be an owner of: Invented family")
    around("before letting someone in")
    if look()["dialog"]:
        tab_to("Let them in")
        keys("space")
    until("letting someone in", "They’re in.", 20)

    # Into the vault, by the menu.
    menu("Show", "All passwords")
    keys("ctrl+f")
    write("Card")
    time.sleep(0.4)
    # The list still shows the new vault only.
    around("nothing in this vault")
    press("doNext:")
    around("found in another vault")
    tab_to("pickVault:")
    choose("which vault to show")
    # F10 works there too.
    menu("Passwords", "Move to another vault…")
    time.sleep(0.5)
    around("move an entry")
    keys("Return")
    until("moving", "Moved Invented Card", 20)
    around("a shared entry")
    menu("Show", "Vaults")
    time.sleep(0.4)
    around("vaults, one shared")
    press("showPeople:")
    press("removePerson:")
    around("remove someone")
    # Bo or Cy: they're listed by code, and Cy has no name here.
    bo = any("Bo Invented" in w for w in look()["words"])
    tab_to("Remove Bo Invented" if bo else "Remove them")
    keys("Return")
    if not look()["dialog"]:
        fail("remove someone", "Return is enough to do it")
    keys("space")
    until("removing someone", "Bo Invented could see" if bo else "could see", 20)
    around("what they could see")


if __name__ == "__main__":
    try:
        walk()
    finally:
        for p in reversed(running):
            p.terminate()
        subprocess.run(["rm", "-r", home], check=False)
    sys.exit(1 if bad else 0)
