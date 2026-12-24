#!/usr/bin/env python3
"""Hold many people's notice connections open at once, for a long time.

Usage: soak.py [CONNECTIONS] [MINUTES] [PORT]

Starts its own server with test-server.sh. Each connection is a different
person, all invented. Every minute it announces a change to everyone, one by
one, and measures how long each takes to arrive. It fails if a connection
drops, a notice is missed or goes to someone else, or memory keeps growing.
"""
import asyncio, hashlib, os, pathlib, secrets, statistics, subprocess, sys, time

COUNT = int(sys.argv[1]) if len(sys.argv) > 1 else 1000
MINUTES = float(sys.argv[2]) if len(sys.argv) > 2 else 5
PORT = int(sys.argv[3]) if len(sys.argv) > 3 else 28443
HERE = pathlib.Path(__file__).resolve().parent.parent


def say(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


class Person:
    def __init__(self, n):
        self.id, self.device, self.token = (secrets.token_bytes(k) for k in (16, 16, 32))
        self.heard = asyncio.Event()
        self.notices = 0
        self.last = time.monotonic()
        self.lost = None

    async def listen(self):
        reader, writer = await asyncio.open_connection("127.0.0.1", PORT)
        writer.write((f"GET /v1/notices HTTP/1.1\r\nHost: localhost\r\n"
                      f"Authorization: Bearer {self.token.hex()}\r\n"
                      "Accept: text/event-stream\r\n\r\n").encode())
        head = await reader.readuntil(b"\r\n\r\n")
        if b" 200 " not in head.split(b"\r\n")[0]:
            raise RuntimeError(head.split(b"\r\n")[0].decode())
        self.ready.set()
        try:
            while line := await reader.readline():
                self.last = time.monotonic()
                if line.startswith(b"data:"):
                    self.notices += 1
                    self.heard.set()
            self.lost = "closed"
        except OSError as e:
            self.lost = str(e)

    async def start(self):
        self.ready = asyncio.Event()
        self.task = asyncio.create_task(self.listen())
        done, _ = await asyncio.wait(
            [self.task, asyncio.create_task(self.ready.wait())],
            timeout=30, return_when=asyncio.FIRST_COMPLETED)
        if not self.ready.is_set():
            raise RuntimeError(f"couldn't connect: {self.task.exception() if self.task.done() else 'no answer'}")


def usage(pid):
    s = dict(l.split(":", 1) for l in open(f"/proc/{pid}/status") if ":" in l)
    t = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
    cpu = (int(t[11]) + int(t[12])) / os.sysconf("SC_CLK_TCK")
    return (int(s["VmRSS"].split()[0]) // 1024, int(s["Threads"]),
            len(os.listdir(f"/proc/{pid}/fd")), cpu)


async def main():
    server = subprocess.Popen([HERE / "test-server.sh", str(PORT)], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    folder = server.stdout.readline().strip()
    bad = []
    try:
        def sql(text):
            return subprocess.run(["psql", "-XAtq", "-v", "ON_ERROR_STOP=1", "-d",
                                   f"host={folder} user=vault dbname=postgres"],
                                  input=text, text=True, check=True, capture_output=True).stdout
        pid = int(subprocess.run(["pgrep", "-f", f"build/vaultserver --port {PORT}$"],
                                 text=True, capture_output=True, check=True).stdout.split()[0])
        everyone = [Person(n) for n in range(COUNT)]
        x = lambda b: f"'\\x{b.hex()}'"
        sql("BEGIN;" + "".join(
            f"INSERT INTO users (id) VALUES ({x(p.id)});"
            f"INSERT INTO devices (id, user_id, signing) VALUES ({x(p.device)}, {x(p.id)}, '');"
            f"INSERT INTO sessions VALUES ({x(hashlib.new("sha512_256", p.token).digest())}, {x(p.device)}, now() + interval '2 days');"
            for p in everyone) + "COMMIT;")
        say("before: %d MB, %d threads, %d files" % usage(pid)[:3])
        start = time.monotonic()
        for i in range(0, COUNT, 50):
            await asyncio.gather(*(p.start() for p in everyone[i:i + 50]))
        say(f"{COUNT} connected in {time.monotonic() - start:.1f} s")

        psql = await asyncio.create_subprocess_exec(
            "psql", "-XAtq", "-d", f"host={folder} user=vault dbname=postgres",
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.DEVNULL)
        end, sizes, rounds, before = time.monotonic() + MINUTES * 60, [], 0, usage(pid)[3]
        while time.monotonic() < end and not bad:
            begun = time.monotonic()
            times = []
            for p in everyone:
                p.heard.clear()
                sent = time.monotonic()
                psql.stdin.write(f"NOTIFY vault_notices, '{p.id.hex()} {'0' * 32} 1';\n".encode())
                await psql.stdin.drain()
                try:
                    await asyncio.wait_for(p.heard.wait(), 5)
                    times.append((time.monotonic() - sent) * 1000)
                except TimeoutError:
                    bad.append("a notice didn't arrive")
                    break
            rounds += 1
            await asyncio.sleep(0.2)
            wrong = sum(p.notices != rounds for p in everyone)
            lost = [p.lost for p in everyone if p.lost]
            quiet = sum(time.monotonic() - p.last > 40 for p in everyone)
            if wrong or lost or quiet:
                bad.append(f"{wrong} heard too much or too little, {len(lost)} dropped, {quiet} silent")
            took = time.monotonic() - begun
            rest = max(0, min(60 - took, end - time.monotonic()))
            await asyncio.sleep(rest)
            mb, threads, files, cpu = usage(pid)
            sizes.append(mb)
            times.sort()
            say(f"round {rounds}: {mb} MB, {threads} threads, {files} files, "
                f"CPU {100 * (cpu - before) / (time.monotonic() - begun):.1f}%, "
                f"notice median {statistics.median(times):.1f} ms, "
                f"99th {times[len(times) * 99 // 100]:.1f} ms, worst {times[-1]:.1f} ms")
            before = cpu
        if len(sizes) >= 20:
            early, late = (statistics.mean(s) for s in (sizes[5:10], sizes[-5:]))
            if late > early * 1.1 + 5:
                bad.append(f"memory grew from {early:.0f} to {late:.0f} MB")
        for p in everyone:
            p.task.cancel()
    finally:
        server.stdin.close()
        server.wait()
        subprocess.run(["rm", "-r", folder])
    say("FAILED: " + "; ".join(bad) if bad else "passed")
    return bool(bad)


sys.exit(asyncio.run(main()))
