#!/usr/bin/env python3
"""Runs T3 Code's server in the background for the T3 Mini widget, and hands
the T3 home back to the desktop app when it is opened.

Only one server may own a T3 home (~/.t3) at a time: the desktop app refuses
to start, and quits, while another server holds it. So opening the app goes
through `open`, which interrupts any running threads (after asking), stops the
background server, waits for it to release the home, and then starts the app.

Commands:
  status        print {"owner": "none"|"app"|"headless", "origin", "up"} as JSON
  start         start the background server unless something already owns the home
  running       print the running threads as JSON
  open [args]   hand off to the desktop app (asks first if threads are running)
  stop          stop the background server (asks first if threads are running)

Talks to the server the way its own web app does: a short-lived bearer token
from `t3 auth session issue`, then JSON RPC over the /ws WebSocket.
"""

import base64
import json
import os
import re
import socket
import sqlite3
import struct
import subprocess
import sys
import time
import urllib.request
import uuid

HOME = os.path.expanduser("~")
T3_HOME = os.path.expanduser(os.environ.get("T3MINI_HOME", "~/.t3"))
T3_CLI = os.path.expanduser(os.environ.get("T3MINI_T3", "~/.t3/bin/t3"))
UNIT = os.environ.get("T3MINI_UNIT", "t3mini-server")
DEFAULT_PORT = int(os.environ.get("T3MINI_PORT", "3773"))
LOG = os.path.join(os.environ.get("XDG_STATE_HOME", os.path.join(HOME, ".local/state")), "t3mini", "t3mini.log")

CUSTOM_HOME = os.path.realpath(T3_HOME) != os.path.realpath(os.path.join(HOME, ".t3"))
BASE_DIR_ARGS = ["--base-dir", T3_HOME] if CUSTOM_HOME else []


def log(msg):
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")
    except OSError:
        pass


# ---- who owns the home ------------------------------------------------------

def runtime():
    try:
        with open(os.path.join(T3_HOME, "userdata", "server-runtime.json")) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def port():
    info = runtime() or {}
    return int(info.get("port") or DEFAULT_PORT)


def home_locked():
    """A live server holds an exclusive transaction on server-owner.sqlite;
    T3's own launch scripts test ownership exactly this way."""
    path = os.path.join(T3_HOME, "userdata", "server-owner.sqlite")
    if not os.path.exists(path):
        return False
    try:
        db = sqlite3.connect(path, timeout=0, isolation_level=None)
    except sqlite3.Error:
        return False
    try:
        db.execute("BEGIN EXCLUSIVE")
        db.rollback()
        return False
    except sqlite3.OperationalError as e:
        return "locked" in str(e) or "busy" in str(e)
    finally:
        db.close()


def headless_active():
    r = subprocess.run(["systemctl", "--user", "is-active", "--quiet", UNIT])
    return r.returncode == 0


def server_up(p=None):
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{p or port()}/api/auth/session", timeout=2) as r:
            return r.status == 200
    except OSError:
        return False


def owner():
    if headless_active():
        return "headless"
    return "app" if home_locked() else "none"


# ---- RPC ----------------------------------------------------------------------

def issue_token():
    r = subprocess.run(
        [T3_CLI, "auth", "session", "issue", *BASE_DIR_ARGS, "--ttl", "2m", "--label", "T3 Mini handoff",
         "--scope", "orchestration:read", "--scope", "orchestration:operate", "--token-only"],
        capture_output=True, text=True, timeout=90)
    token = r.stdout.strip().splitlines()[-1] if r.stdout.strip() else ""
    if r.returncode != 0 or not token:
        raise RuntimeError("could not issue a token: " + (r.stderr.strip() or r.stdout.strip()))
    return token


class Rpc:
    """Just enough of a WebSocket client (RFC 6455, text frames) for T3's RPC."""

    def __init__(self, token, p):
        self.sock = socket.create_connection(("127.0.0.1", p), timeout=15)
        key = base64.b64encode(os.urandom(16)).decode()
        req = (f"GET /ws?orchestrationProtocol=2 HTTP/1.1\r\nHost: 127.0.0.1:{p}\r\n"
               "Upgrade: websocket\r\nConnection: Upgrade\r\n"
               f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n"
               f"Authorization: Bearer {token}\r\n\r\n")
        self.sock.sendall(req.encode())
        self.buf = b""
        while b"\r\n\r\n" not in self.buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                break
            self.buf += chunk
        head, _, self.buf = self.buf.partition(b"\r\n\r\n")
        if b" 101 " not in head.split(b"\r\n")[0]:
            raise RuntimeError("WebSocket upgrade refused: " + head.split(b"\r\n")[0].decode(errors="replace"))
        self.next_id = 1

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass

    def _send(self, obj):
        data = json.dumps(obj).encode()
        hdr = bytearray([0x81])
        n = len(data)
        if n < 126:
            hdr.append(0x80 | n)
        elif n < 65536:
            hdr.append(0x80 | 126)
            hdr += struct.pack(">H", n)
        else:
            hdr.append(0x80 | 127)
            hdr += struct.pack(">Q", n)
        mask = os.urandom(4)
        self.sock.sendall(bytes(hdr) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def _need(self, n):
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise EOFError("server closed the connection")
            self.buf += chunk
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def _message(self):
        parts = []
        while True:
            b1, b2 = self._need(2)
            op, n = b1 & 0x0F, b2 & 0x7F
            if n == 126:
                n = struct.unpack(">H", self._need(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", self._need(8))[0]
            if b2 & 0x80:
                self._need(4)
            data = self._need(n)
            if op == 8:
                raise EOFError("server closed the connection")
            if op in (9, 10):
                continue
            parts.append(data)
            if b1 & 0x80:
                return json.loads(b"".join(parts))

    def _request(self, tag, payload):
        rid = str(self.next_id)
        self.next_id += 1
        self._send({"_tag": "Request", "id": rid, "tag": tag, "payload": payload, "headers": []})
        return rid

    def _reply(self, rid):
        while True:
            msg = self._message()
            if msg.get("_tag") == "Ping":
                self._send({"_tag": "Pong"})
                continue
            if msg.get("requestId") == rid:
                return msg

    def threads(self):
        """The sidebar's snapshot: every thread with its status."""
        rid = self._request("orchestration.subscribeShell", {})
        msg = self._reply(rid)
        for value in msg.get("values", []):
            if value.get("kind") == "snapshot":
                return value["snapshot"]["threads"]
        raise RuntimeError("no thread snapshot in reply: " + json.dumps(msg)[:300])

    def stop(self, thread_id):
        rid = self._request("orchestration.dispatchCommand", {
            "type": "thread.stop", "commandId": "t3mini-" + str(uuid.uuid4()),
            "threadId": thread_id, "reason": "Stopped by T3 Mini to open the T3 Code app"})
        msg = self._reply(rid)
        exit_ = msg.get("exit", {})
        if exit_.get("_tag") != "Success":
            raise RuntimeError(json.dumps(exit_)[:400])


def running_threads(rpc):
    return [{"id": t["id"], "title": t.get("title") or "Untitled"}
            for t in rpc.threads() if t.get("status") == "running"]


# ---- actions --------------------------------------------------------------------

def start():
    if home_locked() or headless_active():
        return 0
    p = port()
    log(f"starting background server on 127.0.0.1:{p}")
    # stdout is discarded: `t3 serve` prints a pairing token there.
    subprocess.run(
        ["systemd-run", "--user", "--quiet", "--collect", f"--unit={UNIT}",
         f"--working-directory={HOME}", "-p", "StandardOutput=null",
         "-p", "Description=T3 Code background server (T3 Mini)",
         T3_CLI, "serve", *BASE_DIR_ARGS, "--no-browser", "--host", "127.0.0.1", "--port", str(p), HOME],
        check=True)
    deadline = time.time() + 90
    while time.time() < deadline:
        if server_up(p):
            log("background server is up")
            return 0
        if not headless_active():
            log("background server exited during startup; see: journalctl --user -u " + UNIT)
            return 1
        time.sleep(0.5)
    log("background server did not answer within 90 s")
    return 1


def stop_server():
    subprocess.run(["systemctl", "--user", "stop", UNIT])
    deadline = time.time() + 30
    while home_locked() and time.time() < deadline:
        time.sleep(0.25)
    log("background server stopped" + ("" if not home_locked() else ", but the home is still locked"))
    return not home_locked()


def dialog(args):
    return subprocess.run(["kdialog", "--title", "T3 Code", *args]).returncode


def interrupt_then(action_label):
    """Ask before interrupting running threads on the background server.
    Returns True when it is safe to stop the server."""
    try:
        rpc = Rpc(issue_token(), port())
    except Exception as e:  # noqa: BLE001 - shown to the user
        log(f"could not reach the background server: {e}")
        return dialog(["--warningcontinuecancel",
                       "Couldn't check the background T3 server for running threads.\n\n"
                       f"{e}\n\n{action_label} anyway?",
                       "--continue-label", action_label]) == 0
    try:
        threads = running_threads(rpc)
        if not threads:
            return True
        titles = "\n".join("• " + t["title"] for t in threads)
        head = ("A thread is running, it must first be interrupted or finish."
                if len(threads) == 1 else
                f"{len(threads)} threads are running, they must first be interrupted or finish.")
        if dialog(["--warningcontinuecancel", f"{head}\n\n{titles}", "--continue-label", "Interrupt"]) != 0:
            log("handoff cancelled: threads running: " + ", ".join(t["id"] for t in threads))
            return False
        for t in threads:
            log(f"interrupting {t['id']} ({t['title']})")
            rpc.stop(t["id"])
        deadline = time.time() + 30
        while time.time() < deadline:
            time.sleep(1)
            if not running_threads(rpc):
                return True
        left = running_threads(rpc)
        log("threads still running after interrupt: " + ", ".join(t["id"] for t in left))
        return dialog(["--warningcontinuecancel",
                       "The thread didn't stop within 30 seconds. Stopping the server now will cut it off.",
                       "--continue-label", action_label]) == 0
    finally:
        rpc.close()


def appimage():
    """The AppImage the t3 launcher points at, so this follows T3's own record."""
    try:
        with open(T3_CLI) as f:
            m = re.search(r"^app='([^']+)'", f.read(), re.M)
            if m and os.path.exists(m.group(1)):
                return m.group(1)
    except OSError:
        pass
    return os.path.join(HOME, ".local/bin/T3-Code-x86_64.AppImage")


def open_app(args):
    if headless_active():
        if not interrupt_then("Open T3 Code"):
            return 1
        if not stop_server():
            dialog(["--sorry", "The background T3 server didn't release ~/.t3 in time, so T3 Code can't open yet."])
            return 1
        log("handing off to the T3 Code app")
    app = appimage()
    os.execv(app, [app, *args])


def stop():
    if not headless_active():
        return 0
    if not interrupt_then("Stop server"):
        return 1
    return 0 if stop_server() else 1


def main(argv):
    cmd = argv[1] if len(argv) > 1 else "status"
    rest = [a for a in argv[2:] if a != "--"]
    if cmd == "status":
        info = runtime() or {}
        p = int(info.get("port") or DEFAULT_PORT)
        print(json.dumps({"owner": owner(), "origin": f"http://127.0.0.1:{p}", "up": server_up(p)}))
        return 0
    if cmd == "start":
        return start()
    if cmd == "running":
        rpc = Rpc(issue_token(), port())
        try:
            print(json.dumps(running_threads(rpc)))
        finally:
            rpc.close()
        return 0
    if cmd == "open":
        return open_app(rest)
    if cmd == "stop":
        return stop()
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
