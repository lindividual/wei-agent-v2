#!/usr/bin/env python3
"""Deterministic iOS Simulator semantic-shell automation smoke."""
import json
import os
import random
import socket
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.join(ROOT, "wei/shell/ios/WeiShell-iOS.app")
BUNDLE = "dev.wei.moonbit"
PORT = random.randint(20000, 50000)


def run(args, env=None, check=True):
    result = subprocess.run(args, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if check and result.returncode != 0:
        raise RuntimeError(f"{' '.join(args)} failed: {result.stdout}")
    return result


def connect():
    deadline = time.time() + 15
    while time.time() < deadline:
        try:
            return socket.create_connection(("127.0.0.1", PORT), timeout=8)
        except OSError:
            time.sleep(0.2)
    raise RuntimeError("iOS debug bridge did not start")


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


def ensure_booted_device():
    result = run(["xcrun", "simctl", "list", "devices", "-j"])
    devices = json.loads(result.stdout).get("devices", {})
    for runtime_devices in devices.values():
        for device in runtime_devices:
            if device.get("state") == "Booted":
                return
    for runtime_devices in devices.values():
        for device in runtime_devices:
            if device.get("isAvailable") and "iPhone" in device.get("name", ""):
                run(["xcrun", "simctl", "boot", device["udid"]])
                return
    raise RuntimeError("no available iPhone simulator")


def main():
    if not os.path.exists(APP):
        print("missing iOS app; run bash wei/shell/ios/build.sh", file=sys.stderr)
        return 2
    failures = []

    def check(name, cond, detail=""):
        print(("PASS " if cond else "FAIL ") + name + ((" — " + detail) if detail and not cond else ""))
        if not cond:
            failures.append(name)

    ensure_booted_device()
    run(["xcrun", "simctl", "uninstall", "booted", BUNDLE], check=False)
    run(["xcrun", "simctl", "install", "booted", APP])
    env = dict(os.environ)
    env[f"SIMCTL_CHILD_WEI_DEBUG_PORT"] = str(PORT)
    launched = run(["xcrun", "simctl", "launch", "booted", BUNDLE], env=env, check=False)
    try:
        check("simulator app launch", launched.returncode == 0, launched.stdout)
        bridge = Bridge(connect())
        check("debug ping", bridge.cmd(cmd="ping").get("ok") is True)
        tree_response = bridge.cmd(cmd="ui_tree")
        tree = json.dumps(tree_response.get("ui_tree", {}), ensure_ascii=False)
        check("ui_tree composer ids", tree_response.get("ok") is True and "composer.input" in tree and "composer.send" in tree)
        text = "整理一下"
        check("ui_input by test_id", bridge.cmd(cmd="ui_input", test_id="composer.input", text=text).get("ok") is True)
        state = bridge.cmd(cmd="state").get("state", {})
        check("controlled input reached model", state.get("draft_len") == len(text), repr(state))
        settle = bridge.cmd(cmd="wait_settle")
        check("wait_settle", settle.get("ok") is True and settle.get("settled") is True, repr(settle))
        wait_for = bridge.cmd(cmd="wait_for", test_id="composer.input", text=text, timeout_ms=1000)
        check("wait_for semantic input", wait_for.get("ok") is True and wait_for.get("matched") is True, repr(wait_for))
        submit = bridge.cmd(cmd="ui_submit", test_id="composer.input")
        check("ui_submit composer input", submit.get("ok") is True, repr(submit))
        submit_deadline = time.time() + 5
        submit_state = {}
        while time.time() < submit_deadline:
            bridge.cmd(cmd="wait_settle")
            submit_state = bridge.cmd(cmd="state").get("state", {})
            if not submit_state.get("sending", True):
                break
            time.sleep(0.2)
        check("submit failure restores draft", submit_state.get("draft_len") == len(text), repr(submit_state))
        bridge.cmd(cmd="ui_input", test_id="composer.input", text=text)
        tap = bridge.cmd(cmd="ui_tap", test_id="composer.send")
        check("ui_tap composer send", tap.get("ok") is True, repr(tap))
        deadline = time.time() + 5
        final_state = {}
        while time.time() < deadline:
            bridge.cmd(cmd="wait_settle")
            final_state = bridge.cmd(cmd="state").get("state", {})
            if not final_state.get("sending", True):
                break
            time.sleep(0.2)
        check("missing-runtime send completes", not final_state.get("sending", True), repr(final_state))
        check("unsent draft restored", final_state.get("draft_len") == len(text), repr(final_state))
        missing = bridge.cmd(cmd="ui_input", test_id="missing.input", text="x")
        check("missing test_id rejected", missing.get("ok") is False)
    finally:
        run(["xcrun", "simctl", "terminate", "booted", BUNDLE], check=False)

    if failures:
        print("FAILED: " + ", ".join(failures))
        return 1
    print("iOS semantic automation smoke passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
