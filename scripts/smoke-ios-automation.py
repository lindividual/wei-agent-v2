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
APP = os.environ.get("WEI_IOS_APP", os.path.join(ROOT, "wei/shell/ios/WeiShell-iOS.app"))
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
                return device["udid"]
    for runtime_devices in devices.values():
        for device in runtime_devices:
            if device.get("isAvailable") and "iPhone" in device.get("name", ""):
                run(["xcrun", "simctl", "boot", device["udid"]])
                return device["udid"]
    raise RuntimeError("no available iPhone simulator")


def collect_texts(node, out):
    if isinstance(node, dict):
        if node.get("text"):
            out.append(node.get("text"))
        for child in node.get("children") or []:
            collect_texts(child, out)


def main():
    if not os.path.exists(APP):
        print("missing iOS app; run bash wei/shell/ios/build.sh", file=sys.stderr)
        return 2
    failures = []

    def check(name, cond, detail=""):
        print(("PASS " if cond else "FAIL ") + name + ((" — " + detail) if detail and not cond else ""))
        if not cond:
            failures.append(name)

    device = ensure_booted_device()
    run(["xcrun", "simctl", "ui", device, "content_size", "large"], check=False)
    run(["xcrun", "simctl", "uninstall", device, BUNDLE], check=False)
    run(["xcrun", "simctl", "install", device, APP])
    live_key = os.environ.get("WEI_LIVE_API_KEY", "")
    env = dict(os.environ)
    env[f"SIMCTL_CHILD_WEI_DEBUG_PORT"] = str(PORT)
    if live_key:
        env["SIMCTL_CHILD_WEI_API_KEY"] = live_key
    launched = run(["xcrun", "simctl", "launch", device, BUNDLE], env=env, check=False)
    try:
        check("simulator app launch", launched.returncode == 0, launched.stdout)
        bridge = Bridge(connect())
        check("debug ping", bridge.cmd(cmd="ping").get("ok") is True)
        tree_response = bridge.cmd(cmd="ui_tree")
        tree = json.dumps(tree_response.get("ui_tree", {}), ensure_ascii=False)
        check("ui_tree composer ids", tree_response.get("ok") is True and "composer.input" in tree and "composer.send" in tree)
        platform = {}
        platform_deadline = time.time() + 3
        while time.time() < platform_deadline:
            platform = bridge.cmd(cmd="platform").get("platform", {})
            if platform.get("os") == "ios" and platform.get("scene_phase") == "active":
                break
            time.sleep(0.1)
        screen = platform.get("screen", {})
        safe_area = platform.get("safe_area", {})
        keyboard = platform.get("keyboard", {})
        check("platform diagnostics active", platform.get("os") == "ios" and platform.get("scene_phase") == "active", repr(platform))
        check("screen and safe area metrics", screen.get("width", 0) > 0 and screen.get("height", 0) > 0 and (safe_area.get("top", 0) > 0 or safe_area.get("bottom", 0) > 0), repr(platform))
        check("initial content size category", platform.get("content_size_category") == "large", repr(platform))
        check("keyboard diagnostic schema", "visible" in keyboard and "bottom_inset" in keyboard, repr(platform))
        check("semantic focus command", bridge.cmd(cmd="input_focused").get("ok") is True)
        keyboard_platform = {}
        keyboard_deadline = time.time() + 4
        while time.time() < keyboard_deadline:
            keyboard_platform = bridge.cmd(cmd="platform").get("platform", {})
            if keyboard_platform.get("keyboard", {}).get("visible") is True:
                break
            time.sleep(0.1)
        check("software keyboard avoidance active", keyboard_platform.get("keyboard", {}).get("visible") is True and keyboard_platform.get("keyboard", {}).get("bottom_inset", 0) > 0, repr(keyboard_platform))
        text = "只回复 ok" if live_key else "整理一下"
        check("ui_input by test_id", bridge.cmd(cmd="ui_input", test_id="composer.input", text=text).get("ok") is True)
        state = bridge.cmd(cmd="state").get("state", {})
        check("controlled input reached model", state.get("draft_len") == len(text), repr(state))
        settle = bridge.cmd(cmd="wait_settle")
        check("wait_settle", settle.get("ok") is True and settle.get("settled") is True, repr(settle))
        wait_for = bridge.cmd(cmd="wait_for", test_id="composer.input", text=text, timeout_ms=1000)
        check("wait_for semantic input", wait_for.get("ok") is True and wait_for.get("matched") is True, repr(wait_for))
        bridge.cmd(cmd="trace_start")
        bridge.cmd(cmd="ui_input", test_id="composer.input", text=text)
        trace_response = bridge.cmd(cmd="trace_stop")
        check("trace records semantic input", len(trace_response.get("events", [])) == 1, repr(trace_response))
        bridge.cmd(cmd="ui_input", test_id="composer.input", text="")
        replay = bridge.cmd(cmd="trace_replay")
        replayed_state = bridge.cmd(cmd="state").get("state", {})
        check("trace replay restores input", replay.get("ok") is True and replayed_state.get("draft_len") == len(text), repr((replay, replayed_state)))
        submit = bridge.cmd(cmd="ui_submit", test_id="composer.input")
        check("ui_submit composer input", submit.get("ok") is True, repr(submit))
        if live_key:
            live_deadline = time.time() + 35
            live_state = {}
            while time.time() < live_deadline:
                bridge.cmd(cmd="wait_settle")
                live_state = bridge.cmd(cmd="state").get("state", {})
                if not live_state.get("sending", True):
                    break
                time.sleep(0.5)
            live_tree = bridge.cmd(cmd="ui_tree").get("ui_tree", {})
            live_texts = []
            for root in live_tree.get("tree", []):
                collect_texts(root, live_texts)
            check("live provider TLS roundtrip", not live_state.get("sending", True) and live_state.get("draft_len") == 0 and any(item.strip().lower() == "ok" for item in live_texts), repr((live_state, live_texts[-8:])))
            tap = bridge.cmd(cmd="ui_tap", test_id="composer.send")
            check("ui_tap composer send", tap.get("ok") is True, repr(tap))
        else:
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
        run(["xcrun", "simctl", "ui", device, "content_size", "accessibility-extra-extra-extra-large"], check=False)
        dynamic_platform = {}
        dynamic_deadline = time.time() + 4
        while time.time() < dynamic_deadline:
            dynamic_platform = bridge.cmd(cmd="platform").get("platform", {})
            if dynamic_platform.get("content_size_category") == "accessibility-extra-extra-extra-large":
                break
            time.sleep(0.1)
        check("dynamic type category reaches shell", dynamic_platform.get("content_size_category") == "accessibility-extra-extra-extra-large", repr(dynamic_platform))
        check("app survives accessibility text size", bridge.cmd(cmd="ui_tree").get("ok") is True)
        run(["xcrun", "simctl", "ui", device, "content_size", "large"], check=False)
        safari = run(["xcrun", "simctl", "launch", device, "com.apple.mobilesafari"], check=False)
        check("lifecycle backgrounding app", safari.returncode == 0, safari.stdout)
        time.sleep(0.5)
        relaunch = run(["xcrun", "simctl", "launch", device, BUNDLE], env=env, check=False)
        check("lifecycle foreground relaunch", relaunch.returncode == 0, relaunch.stdout)
        lifecycle_platform = {}
        lifecycle_deadline = time.time() + 5
        while time.time() < lifecycle_deadline:
            lifecycle_platform = bridge.cmd(cmd="platform").get("platform", {})
            if lifecycle_platform.get("scene_phase") == "active":
                break
            time.sleep(0.1)
        check("lifecycle resume publishes active scene", lifecycle_platform.get("scene_phase") == "active", repr(lifecycle_platform))
        run(["xcrun", "simctl", "terminate", device, "com.apple.mobilesafari"], check=False)
        missing = bridge.cmd(cmd="ui_input", test_id="missing.input", text="x")
        check("missing test_id rejected", missing.get("ok") is False)
    finally:
        run(["xcrun", "simctl", "ui", device, "content_size", "large"], check=False)
        run(["xcrun", "simctl", "terminate", device, "com.apple.mobilesafari"], check=False)
        run(["xcrun", "simctl", "terminate", device, BUNDLE], check=False)

    if failures:
        print("FAILED: " + ", ".join(failures))
        return 1
    print("iOS semantic automation smoke passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
