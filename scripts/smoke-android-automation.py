#!/usr/bin/env python3
"""Deterministic Android emulator semantic-shell automation smoke."""
import hashlib
import json
import os
import platform
import random
import re
import socket
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = "dev.wei.android"
ACTIVITY = PKG + "/.MainActivity"
PORT = random.randint(20000, 50000)
DEVICE_DEBUG_PORT = 9879
TEST_IME_COMPONENT = PKG + "/.TestInputMethodService"
DEFAULT_LATIN_IME = "com.android.inputmethod.latin/.LatinIME"


def host_abi():
    return "arm64-v8a" if platform.machine() in ("arm64", "aarch64") else "x86_64"


ABI = os.environ.get("ABI", host_abi())
APK = os.path.join(ROOT, "_build/android-wei", ABI, "wei-android.apk")


def run(args, check=True, env=None, timeout=30):
    try:
        result = subprocess.run(
            args,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as error:
        output = error.stdout or ""
        if isinstance(output, bytes):
            output = output.decode(errors="replace")
        if check:
            raise RuntimeError(f"{' '.join(args)} timed out: {output}")
        return subprocess.CompletedProcess(args, 124, output)
    if check and result.returncode != 0:
        raise RuntimeError(f"{' '.join(args)} failed: {result.stdout}")
    return result


def sdk_tool(*parts):
    android_home = os.environ.get("ANDROID_HOME") or os.path.expanduser("~/Android/Sdk")
    return os.path.join(android_home, *parts)


ADB = sdk_tool("platform-tools", "adb")
EMULATOR = sdk_tool("emulator", "emulator")
AVDMANAGER = sdk_tool("cmdline-tools", "latest", "bin", "avdmanager")


def adb(*args, check=True, serial=None, timeout=None):
    if timeout is None:
        timeout = 60 if host_requires_tcg() else 30
    command = [ADB]
    if serial:
        command += ["-s", serial]
    return run(command + list(args), check=check, timeout=timeout)


def devices():
    out = adb("devices").stdout.splitlines()[1:]
    return [line.split()[0] for line in out if line.strip().endswith("device")]


def attached_emulators():
    out = adb("devices").stdout.splitlines()[1:]
    return [line.split()[0] for line in out if "\t" in line and line.split()[0].startswith("emulator-")]


def avd_name():
    return "wei-test-api28-" + ABI


def avd_entries():
    result = run([AVDMANAGER, "list", "avd"], check=False)
    entries = {}
    current_name = None
    for line in result.stdout.splitlines():
        text = line.strip()
        if text.startswith("Name: "):
            current_name = text.split(": ", 1)[1]
        elif current_name and text.startswith("Path: "):
            entries[current_name] = text.split(": ", 1)[1]
    return result.stdout, entries


def configure_avd(name, avd_path):
    config = os.path.join(avd_path, "config.ini")
    if not os.path.exists(config):
        return
    # Keep the contract device small. Semantic and native-editor behavior do
    # not need a high-resolution Pixel 6 panel, and the smaller raster/input
    # workload makes unaccelerated emulator validation substantially cheaper.
    overrides = {
        "hw.keyboard": "no",
        "hw.lcd.width": "720",
        "hw.lcd.height": "1280",
        "hw.lcd.density": "320",
        "hw.ramSize": "1024M",
        "hw.cpu.ncore": "4",
    }
    with open(config) as handle:
        lines = handle.readlines()
    seen = set()
    with open(config, "w") as handle:
        for line in lines:
            key = line.split("=", 1)[0].strip()
            if key in overrides:
                handle.write(key + "=" + overrides[key] + "\n")
                seen.add(key)
            else:
                handle.write(line)
        for key, value in overrides.items():
            if key not in seen:
                handle.write(key + "=" + value + "\n")


def ensure_avd():
    name = avd_name()
    _listing, entries = avd_entries()
    if name in entries and os.path.isdir(entries[name]):
        configure_avd(name, entries[name])
        return name
    image_abi = "arm64-v8a" if ABI == "arm64-v8a" else "x86_64"
    image = f"system-images;android-28;default;{image_abi}"
    create = subprocess.run(
        [AVDMANAGER, "create", "avd", "-f", "-n", name, "-k", image, "-d", "pixel"],
        input="no\n", stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    created_listing, created_entries = avd_entries()
    avd_path = created_entries.get(name)
    avd_dir = avd_path or os.path.expanduser(os.path.join("~/.android/avd", name + ".avd"))
    files = "missing"
    if os.path.isdir(avd_dir):
        files = "\n".join(sorted(os.listdir(avd_dir)))
    valid = bool(avd_path) and os.path.exists(os.path.join(avd_path, "config.ini"))
    if not valid:
        raise RuntimeError(
            "avdmanager create failed; install emulator system image " + image + ": "
            + create.stdout + "\navdmanager list: " + created_listing[-2000:]
            + "\n" + avd_dir + ":\n" + files
        )
    configure_avd(name, avd_path)
    return name


def host_requires_tcg():
    if platform.system() == "Darwin" and platform.machine() == "arm64":
        hv = subprocess.run(["sysctl", "-n", "kern.hv_support"], stdout=subprocess.PIPE, text=True)
        return hv.stdout.strip() == "0"
    return False


def test_timeout(seconds):
    return seconds * (8 if host_requires_tcg() else 1)


def prepare_booted_device(serial, timeout=180, proc=None):
    deadline = time.time() + timeout
    while time.time() < deadline:
        probe = adb(
            "shell",
            "echo boot=$(getprop sys.boot_completed); "
            "echo pm=$(pm path android 2>/dev/null | head -1); "
            "echo anim=$(getprop service.bootanim.exit); "
            "echo provisioned=$(settings get global device_provisioned); "
            "echo setup=$(settings get secure user_setup_complete); "
            "echo winanim=$(settings get global window_animation_scale); "
            "echo transanim=$(settings get global transition_animation_scale); "
            "echo animator=$(settings get global animator_duration_scale); "
            "echo crashdialog=$(settings get global show_first_crash_dialog); "
            "echo hideerrors=$(settings get global hide_error_dialogs)",
            check=False,
            serial=serial,
            timeout=20,
        ).stdout
        values = {}
        for line in probe.splitlines():
            if "=" in line:
                key, value = line.strip().split("=", 1)
                values[key] = value
        booted = values.get("boot", "")
        pm_ready = values.get("pm", "")
        anim_done = values.get("anim", "")
        settings_ready = (
            values.get("provisioned") == "1"
            and values.get("setup") == "1"
            and values.get("winanim") in ("0", "0.0")
            and values.get("transanim") in ("0", "0.0")
            and values.get("animator") in ("0", "0.0")
            and values.get("crashdialog") == "0"
            and values.get("hideerrors") == "1"
        )
        if booted == "1" and "package:" in pm_ready and anim_done == "1":
            setup_commands = "" if settings_ready else (
                "settings put global device_provisioned 1; "
                "settings put secure user_setup_complete 1; "
                "settings put global window_animation_scale 0; "
                "settings put global transition_animation_scale 0; "
                "settings put global animator_duration_scale 0; "
                "settings put global show_first_crash_dialog 0; "
                "settings put global hide_error_dialogs 1; "
            )
            adb(
                "shell",
                setup_commands + "input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard",
                check=False,
                serial=serial,
                timeout=30,
            )
            return
        if proc is not None and proc.poll() is not None:
            raise RuntimeError("emulator exited before boot")
        time.sleep(1)
    raise RuntimeError("device boot timed out: " + serial)


def snapshot_path(name):
    _listing, entries = avd_entries()
    avd_path = entries.get(name)
    if not avd_path:
        return ""
    return os.path.join(avd_path, "snapshots", "default_boot", "ram.bin")


def ensure_device():
    existing = devices()
    requested = os.environ.get("ANDROID_SERIAL")
    if requested:
        if requested not in existing:
            raise RuntimeError("ANDROID_SERIAL is not attached: " + requested)
        prepare_booted_device(requested, timeout=(900 if host_requires_tcg() else 180))
        return None, requested
    if existing:
        serial = existing[0]
        prepare_booted_device(serial, timeout=(900 if host_requires_tcg() else 180))
        return None, serial
    tcg = host_requires_tcg()
    name = ensure_avd()
    before = set(attached_emulators())
    args = [
        EMULATOR,
        "-avd",
        name,
        "-no-window",
        "-no-audio",
        "-no-boot-anim",
        "-no-snapshot-save",
        "-vsync-rate",
        "15",
        "-camera-back",
        "none",
        "-camera-front",
        "none",
    ]
    snapshot_mode = os.environ.get("WEI_ANDROID_SNAPSHOT", "auto")
    snapshot_available = os.path.exists(snapshot_path(name))
    gpu = os.environ.get("WEI_ANDROID_GPU")
    if gpu:
        args += ["-gpu", gpu]
    if snapshot_mode != "off" and snapshot_available:
        args += ["-snapshot", "default_boot"]
    env = dict(os.environ)
    _listing, entries = avd_entries()
    avd_path = entries.get(name)
    if avd_path:
        env["ANDROID_AVD_HOME"] = os.path.dirname(avd_path)
    if tcg:
        # Nested HVF is unavailable in some macOS VMs. TCG is slow but still
        # provides a deterministic contract-test device; disabling the HVF
        # feature is required, or QEMU silently retries HVF and exits.
        args += ["-accel", "off", "-feature", "-HVF"]
        env["ANDROID_I_WANT_MY_TCG"] = "yes"
    emulator_log_path = os.path.join(ROOT, "_build", "android-emulator.log")
    os.makedirs(os.path.dirname(emulator_log_path), exist_ok=True)
    emulator_log = open(emulator_log_path, "wb")
    proc = subprocess.Popen(args, env=env, stdout=emulator_log, stderr=subprocess.STDOUT)
    deadline = time.time() + (180 if tcg else 30)
    serial = None
    while serial is None and time.time() < deadline:
        new_devices = [item for item in attached_emulators() if item not in before]
        if new_devices:
            serial = new_devices[0]
        if proc.poll() is not None:
            emulator_log.flush()
            output = ""
            try:
                with open(emulator_log_path, errors="replace") as handle:
                    output = handle.read()[-4000:]
            except OSError:
                pass
            raise RuntimeError("emulator exited before adb device appeared: " + output)
        time.sleep(0.5)
    if serial is None:
        proc.terminate()
        emulator_log.flush()
        output = ""
        try:
            with open(emulator_log_path, errors="replace") as handle:
                output = handle.read()[-4000:]
        except OSError:
            pass
        raise RuntimeError("emulator did not register with adb: " + output)
    prepare_booted_device(serial, timeout=(900 if tcg else 180), proc=proc)
    if tcg:
        # SystemUI is orthogonal to the semantic-shell contract but can starve
        # itself into repeated ANR dialogs under TCG. Disable it only on the
        # harness-owned emulator; never mutate a caller-supplied device this way.
        adb(
            "shell",
            "pm disable-user --user 0 com.android.systemui 2>/dev/null || true",
            check=False,
            serial=serial,
            timeout=20,
        )
    if tcg and not snapshot_available and snapshot_mode in ("auto", "save"):
        adb(
            "emu",
            "avd",
            "snapshot",
            "save",
            "default_boot",
            check=False,
            serial=serial,
            timeout=180,
        )
    return proc, serial


def connect():
    deadline = time.time() + test_timeout(20)
    while time.time() < deadline:
        try:
            return socket.create_connection(("127.0.0.1", PORT), timeout=test_timeout(8))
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


def ui_nodes(serial):
    dumped = adb(
        "shell",
        "uiautomator dump /data/local/tmp/wei-ui.xml >/dev/null 2>&1; cat /data/local/tmp/wei-ui.xml",
        check=False,
        serial=serial,
    )
    xml = dumped.stdout
    try:
        return list(ET.fromstring(xml).iter("node"))
    except Exception:
        return []


def bounds_center(bounds):
    match = re.fullmatch(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", bounds or "")
    if not match:
        raise RuntimeError("bad UI bounds: " + repr(bounds))
    left, top, right, bottom = [int(part) for part in match.groups()]
    return ((left + right) // 2, (top + bottom) // 2)


def node_matches(node, pattern):
    needle = re.compile(pattern, re.IGNORECASE)
    resource_id = node.attrib.get("resource-id", "")
    values = [
        node.attrib.get("text", ""),
        node.attrib.get("content-desc", ""),
        resource_id,
        resource_id.rsplit("/", 1)[-1],
    ]
    return any(needle.search(value) for value in values)


def wait_ui(serial, pattern, timeout=5):
    deadline = time.time() + test_timeout(timeout)
    visible = ""
    while time.time() < deadline:
        nodes = ui_nodes(serial)
        visible = ", ".join(
            (node.attrib.get("text") or node.attrib.get("resource-id") or node.attrib.get("class", ""))
            for node in nodes[:20]
        )[:600]
        anr_wait = next((node for node in nodes if node.attrib.get("resource-id") == "android:id/aerr_wait"), None)
        anr_close = next((node for node in nodes if node.attrib.get("resource-id") == "android:id/aerr_close"), None)
        anr_title = next((node.attrib.get("text", "") for node in nodes if node.attrib.get("resource-id") == "android:id/alertTitle"), "")
        if anr_close is not None and "System UI" in anr_title:
            # TCG emulation can starve the nonessential SystemUI process. Waiting
            # keeps a crash/render loop alive and occludes the product shell;
            # closing it is the deterministic contract-device recovery path.
            tap_node(serial, anr_close)
            time.sleep(1)
            continue
        if anr_wait is not None:
            tap_node(serial, anr_wait)
            time.sleep(1)
            continue
        for node in nodes:
            if node_matches(node, pattern):
                return node
        time.sleep(0.3)
    raise RuntimeError("UI element not found: " + pattern + "; visible: " + visible)


def tap_node(serial, node):
    x, y = bounds_center(node.attrib.get("bounds", ""))
    adb("shell", "input", "tap", str(x), str(y), serial=serial)


def tap_ui(serial, pattern, timeout=5):
    tap_node(serial, wait_ui(serial, pattern, timeout))


def long_press_ui(serial, pattern, timeout=5, duration_ms=1100):
    x, y = bounds_center(wait_ui(serial, pattern, timeout).attrib.get("bounds", ""))
    adb("shell", "input", "swipe", str(x), str(y), str(x), str(y), str(duration_ms), serial=serial)


def wait_draft_len(bridge, expected, timeout=15):
    deadline = time.time() + test_timeout(timeout)
    state = {}
    while time.time() < deadline:
        state = bridge.cmd(cmd="state").get("state", {})
        if state.get("draft_len") == expected:
            return state
        time.sleep(0.15)
    raise RuntimeError("draft_len did not become " + str(expected) + ": " + repr(state))


def main():
    if not os.path.exists(APK):
        print(f"missing Android APK; run ABI={ABI} bash wei/shell/android/build.sh build", file=sys.stderr)
        return 2
    failures = []

    def check(name, cond, detail=""):
        print(("PASS " if cond else "FAIL ") + name + ((" — " + detail) if detail and not cond else ""))
        if not cond:
            failures.append(name)

    emulator_proc, serial = ensure_device()
    initial_settings = adb(
        "shell",
        "echo font=$(settings get system font_scale); echo ime=$(settings get secure default_input_method)",
        check=False,
        serial=serial,
    ).stdout
    initial_values = {}
    for line in initial_settings.splitlines():
        if "=" in line:
            key, value = line.strip().split("=", 1)
            initial_values[key] = value
    original_font_scale = initial_values.get("font", "").strip()
    if original_font_scale in ("", "null"):
        original_font_scale = "1.0"
    original_input_method = initial_values.get("ime", "").strip()
    if not original_input_method or original_input_method in ("null", TEST_IME_COMPONENT):
        original_input_method = DEFAULT_LATIN_IME
    try:
        adb(
            "shell",
            "ime set " + original_input_method + "; settings put system font_scale 1.0; am force-stop " + PKG,
            check=False,
            serial=serial,
        )
        install_service_deadline = time.time() + (180 if host_requires_tcg() else 30)
        while time.time() < install_service_deadline:
            install_service = adb("shell", "cmd", "package", "path", "android", check=False, serial=serial, timeout=15).stdout
            if "package:" in install_service:
                break
            time.sleep(2)
        else:
            raise RuntimeError("Android package install service did not become ready")
        with open(APK, "rb") as apk_file:
            apk_hash = hashlib.sha256(apk_file.read()).hexdigest()
        marker = "/data/local/tmp/wei-android-apk.sha256"
        install_probe = adb(
            "shell",
            "echo installed=$(pm path " + PKG + " 2>/dev/null | head -1); echo hash=$(cat " + marker + " 2>/dev/null)",
            check=False,
            serial=serial,
            timeout=20,
        ).stdout
        install_values = {}
        for line in install_probe.splitlines():
            if "=" in line:
                key, value = line.strip().split("=", 1)
                install_values[key] = value
        installed = "package:" in install_values.get("installed", "")
        installed_hash = install_values.get("hash", "").strip()
        install_error = ""
        if installed and installed_hash == apk_hash:
            cleared = adb("shell", "pm", "clear", PKG, check=False, serial=serial, timeout=(180 if host_requires_tcg() else 60))
            install_error = "" if cleared.returncode == 0 else cleared.stdout
        else:
            adb("uninstall", PKG, check=False, serial=serial)
            for _ in range(5):
                install = adb("install", "-r", APK, check=False, serial=serial, timeout=(360 if host_requires_tcg() else 120))
                if install.returncode == 0:
                    install_error = ""
                    adb("shell", "echo " + apk_hash + " > " + marker, check=False, serial=serial)
                    break
                install_error = install.stdout
                time.sleep(5)
        check("debug APK install", not install_error, install_error)
        if install_error:
            raise RuntimeError("debug APK install failed: " + install_error)
        adb("forward", "tcp:" + str(PORT), "tcp:" + str(DEVICE_DEBUG_PORT), serial=serial)
        launch = adb("shell", "am", "start", "-W", "-n", ACTIVITY, check=False, serial=serial)
        check("emulator app launch", launch.returncode == 0, launch.stdout)
        bridge = Bridge(connect())
        check("debug ping", bridge.cmd(cmd="ping").get("ok") is True)
        tree_response = bridge.cmd(cmd="ui_tree")
        tree = json.dumps(tree_response.get("ui_tree", {}), ensure_ascii=False)
        check("ui_tree composer ids", tree_response.get("ok") is True and "composer.input" in tree and "composer.send" in tree)
        platform = {}
        platform_deadline = time.time() + test_timeout(4)
        while time.time() < platform_deadline:
            platform = bridge.cmd(cmd="platform").get("platform", {})
            if platform.get("os") == "android" and platform.get("scene_phase") == "active":
                break
            time.sleep(0.1)
        screen = platform.get("screen", {})
        safe_area = platform.get("safe_area", {})
        check("platform diagnostics active", platform.get("os") == "android" and platform.get("scene_phase") == "active", repr(platform))
        check("screen and safe area metrics", screen.get("width", 0) > 0 and screen.get("height", 0) > 0 and "top" in safe_area, repr(platform))
        check("keyboard diagnostic schema", "visible" in platform.get("keyboard", {}) and "bottom_inset" in platform.get("keyboard", {}), repr(platform))
        check("semantic focus command", bridge.cmd(cmd="input_focused").get("ok") is True)
        try:
            tap_ui(serial, "^composer.input$", timeout=3)
        except Exception:
            pass
        keyboard_platform = {}
        keyboard_deadline = time.time() + test_timeout(5)
        while time.time() < keyboard_deadline:
            keyboard_platform = bridge.cmd(cmd="platform").get("platform", {})
            if keyboard_platform.get("keyboard", {}).get("visible") is True:
                break
            time.sleep(0.1)
        check("software keyboard avoidance active", keyboard_platform.get("keyboard", {}).get("visible") is True and keyboard_platform.get("keyboard", {}).get("bottom_inset", 0) > 0, repr(keyboard_platform))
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

        native_typing_error = ""
        ime_component = TEST_IME_COMPONENT
        try:
            adb("shell", "ime enable " + ime_component + "; ime set " + ime_component, serial=serial)
            bridge.cmd(cmd="ui_input", test_id="composer.input", text="")
            bridge.cmd(cmd="wait_settle")
            tap_ui(serial, "^composer.input$")
            for character in "hello":
                tap_ui(serial, "^" + re.escape(character) + "$", timeout=2)
            wait_draft_len(bridge, 5)
        except Exception as error:
            native_typing_error = str(error)
        check("native software-key typing reaches model", not native_typing_error, native_typing_error)

        selection_error = ""
        try:
            bridge.cmd(cmd="ui_input", test_id="composer.input", text="selectme")
            bridge.cmd(cmd="wait_settle")
            long_press_ui(serial, "^composer.input$")
            tap_ui(serial, "select all", timeout=3)
            tap_ui(serial, "^cut$", timeout=3)
            wait_draft_len(bridge, 0)
            long_press_ui(serial, "^composer.input$")
            tap_ui(serial, "^paste$", timeout=3)
            wait_draft_len(bridge, len("selectme"))
        except Exception as error:
            selection_error = str(error)
        check("native selection cut paste roundtrip", not selection_error, selection_error)

        ime_error = ""
        try:
            bridge.cmd(cmd="ui_input", test_id="composer.input", text="")
            bridge.cmd(cmd="wait_settle")
            tap_ui(serial, "^composer.input$")
            tap_ui(serial, "^compose$", timeout=2)
            for character in "nihao":
                tap_ui(serial, "^" + re.escape(character) + "$", timeout=2)
            time.sleep(0.5)
            composition_state = bridge.cmd(cmd="state").get("state", {})
            if composition_state.get("draft_len") != 0:
                raise RuntimeError("composing IME text leaked into semantic model: " + repr(composition_state))
            tap_ui(serial, "^space$", timeout=2)
            wait_draft_len(bridge, 2)
        except Exception as error:
            ime_error = str(error)
        check("real IME composition commits without marked-text leak", not ime_error, ime_error)
        if original_input_method and original_input_method != "null":
            adb("shell", "ime", "set", original_input_method, check=False, serial=serial)

        adb("shell", "settings", "put", "system", "font_scale", "1.3", check=False, serial=serial)
        font_platform = {}
        font_deadline = time.time() + test_timeout(5)
        while time.time() < font_deadline:
            font_platform = bridge.cmd(cmd="platform").get("platform", {})
            if font_platform.get("font_scale", 0) >= 1.29:
                break
            time.sleep(0.1)
        check("font scale reaches shell", font_platform.get("font_scale", 0) >= 1.29, repr(font_platform))
        adb("shell", "settings", "put", "system", "font_scale", original_font_scale, check=False, serial=serial)

        adb("shell", "input", "keyevent", "KEYCODE_HOME", check=False, serial=serial)
        background_platform = {}
        background_deadline = time.time() + test_timeout(5)
        while time.time() < background_deadline:
            background_platform = bridge.cmd(cmd="platform").get("platform", {})
            if background_platform.get("scene_phase") in ("inactive", "background"):
                break
            time.sleep(0.1)
        check("lifecycle backgrounding app", background_platform.get("scene_phase") in ("inactive", "background"), repr(background_platform))
        relaunch = adb("shell", "am", "start", "-W", "-n", ACTIVITY, check=False, serial=serial)
        check("lifecycle foreground relaunch", relaunch.returncode == 0, relaunch.stdout)
        lifecycle_platform = {}
        lifecycle_deadline = time.time() + test_timeout(5)
        while time.time() < lifecycle_deadline:
            lifecycle_platform = bridge.cmd(cmd="platform").get("platform", {})
            if lifecycle_platform.get("scene_phase") == "active":
                break
            time.sleep(0.1)
        check("lifecycle resume publishes active scene", lifecycle_platform.get("scene_phase") == "active", repr(lifecycle_platform))

        missing = bridge.cmd(cmd="ui_input", test_id="missing.input", text="x")
        check("missing test_id rejected", missing.get("ok") is False)
    finally:
        if original_input_method and original_input_method != "null":
            adb("shell", "ime", "set", original_input_method, check=False, serial=serial)
        adb("shell", "settings", "put", "system", "font_scale", original_font_scale, check=False, serial=serial)
        adb("forward", "--remove", "tcp:" + str(PORT), check=False, serial=serial)
        adb("shell", "am", "force-stop", PKG, check=False, serial=serial)
        if emulator_proc is not None and os.environ.get("WEI_ANDROID_SNAPSHOT") == "save":
            adb(
                "emu",
                "avd",
                "snapshot",
                "save",
                "default_boot",
                check=False,
                serial=serial,
                timeout=(180 if host_requires_tcg() else 30),
            )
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
