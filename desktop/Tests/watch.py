#!/usr/bin/python3
"""Test VTWatch on a private bus, with a stand-in for systemd-logind.

    desktop/Tests/watch.py [PROGRAM]

The program prints "away" when the vault would lock. Nothing here touches the
real buses.
"""
import os
import select
import subprocess
import sys
import tempfile
import time

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

HERE = os.path.dirname(os.path.abspath(__file__))
PROGRAM = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "obj", "watch")
MANAGER = "org.freedesktop.login1.Manager"
SESSION = "org.freedesktop.login1.Session"
PROPERTIES = "org.freedesktop.DBus.Properties"
MINE = "/org/freedesktop/login1/session/_31"
OTHER = "/org/freedesktop/login1/session/_32"

config = tempfile.NamedTemporaryFile("w", suffix=".conf")
config.write("""<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen>
<policy context="default"><allow send_destination="*" eavesdrop="true"/>
<allow eavesdrop="true"/><allow own="*"/></policy></busconfig>""")
config.flush()
daemon = subprocess.Popen(["dbus-daemon", "--config-file=" + config.name, "--nofork",
                           "--print-address"], stdout=subprocess.PIPE, text=True)
address = daemon.stdout.readline().strip()
dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.bus.BusConnection(address)
name = dbus.service.BusName("org.freedesktop.login1", bus)
holds = []


class Manager(dbus.service.Object):
    @dbus.service.method(MANAGER, in_signature="u", out_signature="o")
    def GetSessionByPID(self, pid):
        return dbus.ObjectPath(MINE)

    @dbus.service.method(MANAGER, in_signature="ssss", out_signature="h")
    def Inhibit(self, what, who, why, mode):
        assert (what, mode) == ("sleep", "delay")
        ours, theirs = os.pipe()
        holds.append(ours)
        fd = dbus.types.UnixFd(theirs)
        os.close(theirs)
        return fd

    @dbus.service.signal(MANAGER, signature="b")
    def PrepareForSleep(self, start):
        pass


class Session(dbus.service.Object):
    @dbus.service.signal(SESSION, signature="")
    def Lock(self):
        pass

    @dbus.service.signal(PROPERTIES, signature="sa{sv}as")
    def PropertiesChanged(self, interface, changed, gone):
        pass


class Saver(dbus.service.Object):
    @dbus.service.signal("org.gnome.ScreenSaver", signature="b")
    def ActiveChanged(self, on):
        pass


def turn(seconds):
    loop = GLib.MainLoop()
    GLib.timeout_add(int(seconds * 1000), loop.quit)
    loop.run()


def lines(seconds=0.4):
    turn(seconds)
    got = b""
    while select.select([app.stdout], [], [], 0)[0]:
        part = os.read(app.stdout.fileno(), 4096)
        if not part:
            break
        got += part
    return got.decode().split("\n")[:-1]


def held(fd):
    """Whether the app still holds sleep back."""
    return not select.select([fd], [], [], 0)[0]


def expect(what, act, aways):
    act()
    got = lines()
    assert got == ["away"] * aways, (what, got)
    print("ok:", what)


manager = Manager(bus, "/org/freedesktop/login1")
mine, other = Session(bus, MINE), Session(bus, OTHER)
saver = Saver(bus, "/org/gnome/ScreenSaver")
env = {k: v for k, v in os.environ.items() if k != "XDG_SESSION_ID"}
env.update(DBUS_SYSTEM_BUS_ADDRESS=address, DBUS_SESSION_BUS_ADDRESS=address)
app = None
try:
    # A desktop that says nothing about its lock screen: nothing is promised.
    app = subprocess.Popen([PROGRAM], stdout=subprocess.PIPE, env=env)
    got = lines(6)
    assert got == ["notices the computer sleeps"], got
    app.kill()
    holds.clear()
    print("ok: a desktop without a screen saver")
    has_one = dbus.service.BusName("org.gnome.ScreenSaver", bus)
    app = subprocess.Popen([PROGRAM], stdout=subprocess.PIPE, env=env)
    got = lines(1.5)
    assert got == ["notices the computer sleeps, the screen locks"], got
    assert len(holds) == 1 and held(holds[0])
    expect("going to sleep", lambda: manager.PrepareForSleep(True), 1)
    assert not held(holds[0]), "sleep is still held back"
    expect("waking up", lambda: manager.PrepareForSleep(False), 0)
    assert len(holds) == 2 and held(holds[1]), "the next sleep isn't held back"
    expect("this session locks", mine.Lock, 1)
    expect("another session locks", other.Lock, 0)
    off = {"Active": dbus.Boolean(False)}
    expect("someone else takes the screen", lambda: mine.PropertiesChanged(SESSION, off, []), 1)
    expect("another session leaves", lambda: other.PropertiesChanged(SESSION, off, []), 0)
    expect("this one comes back",
           lambda: mine.PropertiesChanged(SESSION, {"Active": dbus.Boolean(True)}, []), 0)
    expect("the lock screen is up",
           lambda: mine.PropertiesChanged(SESSION, {"LockedHint": dbus.Boolean(True)}, []), 1)
    expect("other news", lambda: mine.PropertiesChanged(
        SESSION, {"IdleHint": dbus.Boolean(True), "Name": "x"}, []), 0)
    expect("the screen saver starts", lambda: saver.ActiveChanged(True), 1)
    expect("the screen saver stops", lambda: saver.ActiveChanged(False), 0)
    daemon.terminate()
    daemon.wait()
    time.sleep(0.5)
    assert app.poll() is None, "it ended with the bus"
    print("ok: the bus going away")
finally:
    if app is not None:
        app.kill()
    daemon.kill()
