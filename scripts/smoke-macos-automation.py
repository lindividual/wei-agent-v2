#!/usr/bin/env python3
"""Deterministic macOS semantic-shell automation smoke.

Launches the real SwiftUI shell with isolated WEI_HOME and drives it only
through the agent automation bridge: ui_tree + test_id actions + settle.
No coordinates, screenshots, or live model dependency.
"""
import json
import os
import random
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.join(ROOT, "wei/shell/macos/WeiShell/Wei.app/Contents/MacOS/Wei")
PORT = random.randint(20000, 50000)


def connect():
    deadline = time.time() + 12
    while time.time() < deadline:
        try:
            return socket.create_connection(("127.0.0.1", PORT), timeout=8)
        except OSError:
            time.sleep(0.15)
    raise RuntimeError("debug bridge did not start")


class Bridge:
    def __init__(self, sock):
        self.sock = sock
        self.buf = b""

    def cmd(self, **kw):
        self.sock.sendall((json.dumps(kw, ensure_ascii=False) + "\n").encode())
        while b"\n" not in self.buf:
            chunk = self.sock.recv(262144)
            if not chunk:
                raise RuntimeError("debug bridge closed")
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        return json.loads(line)


def main():
    if not os.path.exists(APP):
        print("missing app binary; run bash wei/shell/macos/build.sh", file=sys.stderr)
        return 2
    home = tempfile.mkdtemp(prefix="wei-macos-smoke-")
    env = dict(os.environ)
    env["WEI_HOME"] = home
    env["WEI_DEBUG_PORT"] = str(PORT)
    proc = subprocess.Popen([APP], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    failures = []

    def check(name, cond, detail=""):
        print(("PASS " if cond else "FAIL ") + name + ((" — " + detail) if detail and not cond else ""))
        if not cond:
            failures.append(name)

    try:
        bridge = Bridge(connect())
        r = bridge.cmd(cmd="ping")
        check("debug ping", r.get("ok") is True)

        r = bridge.cmd(cmd="ui_tree")
        tree = json.dumps(r.get("ui_tree", {}), ensure_ascii=False)
        check("ui_tree available", r.get("ok") is True and "composer.input" in tree)
        check("stable composer ids", "composer.send" in tree and "composer.submit_task" in tree)

        text = "整理一下"
        r = bridge.cmd(cmd="ui_input", test_id="composer.input", text=text)
        check("ui_input by test_id", r.get("ok") is True, repr(r))
        r = bridge.cmd(cmd="state")
        state = r.get("state", {})
        check("controlled input reached model", state.get("draft_len") == len(text), repr(state))

        r = bridge.cmd(cmd="wait_settle")
        check("settle after input", r.get("ok") is True and r.get("settled") is True, repr(r))
        r = bridge.cmd(cmd="wait_for", test_id="composer.input", text=text, timeout_ms=1000)
        check("wait_for semantic input", r.get("ok") is True and r.get("matched") is True, repr(r))

        bridge.cmd(cmd="trace_start")
        bridge.cmd(cmd="ui_input", test_id="composer.input", text=text)
        r = bridge.cmd(cmd="trace_stop")
        trace_events = r.get("events", [])
        check("trace records semantic input", len(trace_events) == 1, repr(r))
        bridge.cmd(cmd="ui_input", test_id="composer.input", text="")
        r = bridge.cmd(cmd="trace_replay")
        replayed_state = bridge.cmd(cmd="state").get("state", {})
        check("trace replay restores input", r.get("ok") is True and replayed_state.get("draft_len") == len(text), repr((r, replayed_state)))

        r = bridge.cmd(cmd="ui_submit", test_id="composer.input")
        check("ui_submit composer input", r.get("ok") is True, repr(r))
        deadline = time.time() + 8
        submit_state = {}
        submit_settled = False
        while time.time() < deadline:
            bridge.cmd(cmd="wait_settle")
            submit_state = bridge.cmd(cmd="state").get("state", {})
            submit_settled = not submit_state.get("sending", True)
            if submit_settled:
                break
            time.sleep(0.2)
        check("submit failure restores draft", submit_settled and submit_state.get("draft_len") == len(text), repr(submit_state))

        bridge.cmd(cmd="ui_input", test_id="composer.input", text=text)
        r = bridge.cmd(cmd="ui_tap", test_id="composer.send")
        check("ui_tap composer send", r.get("ok") is True, repr(r))
        deadline = time.time() + 8
        final_state = {}
        settled = False
        while time.time() < deadline:
            bridge.cmd(cmd="wait_settle")
            final_state = bridge.cmd(cmd="state").get("state", {})
            settled = not final_state.get("sending", True)
            if settled:
                break
            time.sleep(0.2)
        check("composer send leaves sending state", settled, repr(final_state))
        check("unsent controlled input restored after failed send", final_state.get("draft_len") == len(text), repr(final_state))

        r = bridge.cmd(cmd="ui_input", test_id="missing.input", text="x")
        check("missing test_id rejected", r.get("ok") is False)
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
            try:
                proc.wait(timeout=4)
            except subprocess.TimeoutExpired:
                proc.kill()
        shutil.rmtree(home, ignore_errors=True)

    if failures:
        print("FAILED: " + ", ".join(failures))
        return 1
    print("macOS semantic automation smoke passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
