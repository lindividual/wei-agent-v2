#!/usr/bin/env python3
"""Deterministic Android emulator semantic-shell automation smoke."""
import json
import os
import platform
import random
import socket
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = "dev.wei.android"
ACTIVITY = PKG + "/.MainActivity"
PORT = random.randint(20000, 50000)
DEVICE_DEBUG_PORT = 9879


def host_abi():
    return "arm64-v8a" if platform.machine() in ("arm64", "aarch64") else "x86_64"


ABI = os.environ.get("ABI", host_abi())
APK = os.path.join(ROOT, "_build/android-wei", ABI, "wei-android.apk")


def run(args, check=True, env=None):
    result = subprocess.run(args, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if check and result.returncode != 0:
        raise RuntimeError(f"{' '.join(args)} failed: {result.stdout}")
    return result


def sdk_tool(*parts):
    android_home = os.environ.get("ANDROID_HOME") or os.path.expanduser("~/Android/Sdk")
    return os.path.join(android_home, *parts)


ADB = sdk_tool("platform-tools", "adb")
EMULATOR = sdk_tool("emulator", "emulator")
AVDMANAGER = sdk_tool("cmdline-tools", "latest", "bin", "avdmanager")


def adb(*args, check=True):
    return run([ADB] + list(args), check=check)


def devices():
    out = adb("devices").stdout.splitlines()[1:]
    return [line.split()[0] for line in out if line.strip().endswith("device")]


def attached_emulators():
    out = adb("devices").stdout.splitlines()[1:]
    return [line.split()[0] for line in out if "\t" in line and line.split()[0].startswith("emulator-")]


def avd_name():
    return "wei-test-api28-" + ABI


def ensure_avd():
    result = run([AVDMANAGER, "list", "avd"], check=False)
    name = avd_name()
    if ("Name: " + name) in result.stdout:
        return name
    image_abi = "arm64-v8a" if ABI == "arm64-v8a" else "x86_64"
    image = f"system-images;android-28;default;{image_abi}"
    create = subprocess.run(
        [AVDMANAGER, "create", "avd", "-n", name, "-k", image, "-d", "pixel_6"],
        input="no\n", stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    if create.returncode != 0:
        raise RuntimeError("avdmanager create failed; install emulator system image " + image + ": " + create.stdout)
    return name


def ensure_device():
    existing = devices()
    if existing:
        return None
    tcg = False
    if platform.system() == "Darwin" and platform.machine() == "arm64":
        hv = subprocess.run(["sysctl", "-n", "kern.hv_support"], stdout=subprocess.PIPE, text=True)
        tcg = hv.stdout.strip() == "0"
    name = ensure_avd()
    args = [EMULATOR, "-avd", name, "-no-window", "-no-audio", "-no-boot-anim", "-no-snapshot-save"]
    env = dict(os.environ)
    if tcg:
        # Nested HVF is unavailable in some macOS VMs. TCG is slow but still
        # provides a deterministic contract-test device; disabling the HVF
        # feature is required, or QEMU silently retries HVF and exits.
        args += ["-accel", "off", "-feature", "-HVF"]
        env["ANDROID_I_WANT_MY_TCG"] = "yes"
    proc = subprocess.Popen(args, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
    deadline = time.time() + (180 if tcg else 30)
    while not attached_emulators() and time.time() < deadline:
        if proc.poll() is not None:
            raise RuntimeError("emulator exited before adb device appeared")
        time.sleep(0.5)
    if not attached_emulators():
        proc.terminate()
        raise RuntimeError("emulator did not register with adb")
    deadline = time.time() + (900 if tcg else 180)
    while time.time() < deadline:
        booted = adb("shell", "getprop", "sys.boot_completed", check=False).stdout.strip()
        pm_ready = adb("shell", "pm", "path", "android", check=False).stdout
        if booted == "1" or "package:" in pm_ready:
            return proc
        if proc.poll() is not None:
            raise RuntimeError("emulator exited before boot")
        time.sleep(1)
    raise RuntimeError("emulator boot timed out")


def connect():
    deadline = time.time() + 20
    while time.time() < deadline:
        try:
            return socket.create_connection(("127.0.0.1", PORT), timeout=8)
        except OSError:
            time.sleep(0.25)
    raise RuntimeError("Android debug bridge did not start")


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
    if not os.path.exists(APK):
        print(f"missing Android APK; run ABI={ABI} bash wei/shell/android/build.sh build", file=sys.stderr)
        return 2
    failures = []

    def check(name, cond, detail=""):
        print(("PASS " if cond else "FAIL ") + name + ((" — " + detail) if detail and not cond else ""))
        if not cond:
            failures.append(name)

    emulator_proc = ensure_device()
    try:
        adb("shell", "am", "force-stop", PKG, check=False)
        adb("uninstall", PKG, check=False)
        adb("install", "-r", APK)
        adb("forward", "tcp:" + str(PORT), "tcp:" + str(DEVICE_DEBUG_PORT))
        launch = adb("shell", "am", "start", "-W", "-n", ACTIVITY, check=False)
        check("emulator app launch", launch.returncode == 0, launch.stdout)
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

        bridge.cmd(cmd="trace_start")
        bridge.cmd(cmd="ui_input", test_id="composer.input", text=text)
        trace = bridge.cmd(cmd="trace_stop")
        check("trace records semantic input", len(trace.get("events", [])) == 1, repr(trace))
        bridge.cmd(cmd="ui_input", test_id="composer.input", text="")
        replay = bridge.cmd(cmd="trace_replay")
        replayed_state = bridge.cmd(cmd="state").get("state", {})
        check("trace replay restores input", replay.get("ok") is True and replayed_state.get("draft_len") == len(text), repr((replay, replayed_state)))

        submit = bridge.cmd(cmd="ui_submit", test_id="composer.input")
        check("ui_submit composer input", submit.get("ok") is True, repr(submit))
        submit_deadline = time.time() + 6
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
        deadline = time.time() + 6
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
        adb("forward", "--remove", "tcp:" + str(PORT), check=False)
        adb("shell", "am", "force-stop", PKG, check=False)
        if emulator_proc is not None:
            emulator_proc.terminate()
            try:
                emulator_proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                emulator_proc.kill()

    if failures:
        print("FAILED: " + ", ".join(failures))
        return 1
    print("Android semantic automation smoke passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
