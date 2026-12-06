#!/bin/bash
# Generate the Xcode project and build/test it against a fresh iPhone simulator.
# Creating a simulator here keeps CI independent from image-specific preinstalled devices.
set -euo pipefail

ACTION="${1:-test}"
case "$ACTION" in
  build|test) ;;
  *) echo "usage: $0 [build|test]" >&2; exit 2 ;;
esac

cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is required: brew install xcodegen" >&2
  exit 1
fi

bash generate-xcode.sh

read -r DEVICE_TYPE RUNTIME <<EOF
$(python3 - <<'PY'
import json
import re
import subprocess

runtimes = json.loads(subprocess.check_output([
    "xcrun", "simctl", "list", "runtimes", "-j"
]))["runtimes"]
ios_runtimes = [
    item for item in runtimes
    if item.get("platform") == "iOS" and item.get("isAvailable")
]
if not ios_runtimes:
    raise SystemExit("no available iOS simulator runtime")

def version_key(item):
    return tuple(int(part) for part in item["version"].split("."))

xcode_version = subprocess.check_output(["xcodebuild", "-version"], text=True).splitlines()[0]
xcode_major = int(xcode_version.split()[1].split(".")[0])
preferred = [
    item for item in ios_runtimes
    if int(item["version"].split(".")[0]) == xcode_major
]
runtime = max(preferred or ios_runtimes, key=version_key)
types = json.loads(subprocess.check_output([
    "xcrun", "simctl", "list", "devicetypes", "-j"
]))["devicetypes"]
iphones = [item for item in types if item.get("productFamily") == "iPhone"]
plain = [
    item for item in iphones
    if re.fullmatch(r"iPhone \d+", item.get("name", ""))
]
if plain:
    def device_key(item):
        return int(item["name"].split()[-1])
    device = max(plain, key=device_key)
elif iphones:
    device = iphones[0]
else:
    raise SystemExit("no iPhone simulator device type")
print(device["identifier"], runtime["identifier"])
PY
)
EOF

UDID="$(xcrun simctl create "Wei Xcode Test" "$DEVICE_TYPE" "$RUNTIME")"

# Install an English and a Simplified Chinese Pinyin keyboard before first boot.
# XCUITest then exercises the real UIKit input-method pipeline rather than
# faking marked text through the semantic automation bridge.
python3 - "$UDID" <<'PY_KEYBOARD_CONFIG'
import plistlib
import sys
from pathlib import Path

udid = sys.argv[1]
prefs = Path.home() / "Library/Developer/CoreSimulator/Devices" / udid / "data/Library/Preferences/.GlobalPreferences.plist"
prefs.parent.mkdir(parents=True, exist_ok=True)
try:
    with prefs.open("rb") as handle:
        data = plistlib.load(handle)
except Exception:
    data = {}
data["AppleKeyboardsExpanded"] = 1
data["AppleLanguages"] = ["en-US"]
data["AppleKeyboards"] = [
    "en_US@sw=QWERTY;hw=Automatic",
    "zh_Hans-Pinyin@sw=Pinyin-Simplified;hw=Automatic",
]
data["KeyboardLastUsed"] = "en_US@sw=QWERTY;hw=Automatic"
with prefs.open("wb") as handle:
    plistlib.dump(data, handle)

host = Path.home() / "Library/Preferences/com.apple.iphonesimulator.plist"
try:
    with host.open("rb") as handle:
        host_data = plistlib.load(handle)
except Exception:
    host_data = {}
devices = host_data.setdefault("DevicePreferences", {})
devices[udid] = {"ConnectHardwareKeyboard": False}
with host.open("wb") as handle:
    plistlib.dump(host_data, handle)
PY_KEYBOARD_CONFIG

# The plist pre-seeds deterministic defaults; CoreSimulator then validates and
# activates input modes. If the runtime does not know an input method, fail here
# instead of silently skipping keyboard coverage.
xcrun simctl bootstatus "$UDID" -b >/dev/null
DEVELOPER_DIR_PATH="$(xcode-select -p)"
configure_simulator() {
  RESULT="$(osascript -l JavaScript configure-simulator-keyboard.jxa "$DEVELOPER_DIR_PATH" "$UDID" "$@")"
  if [ "$RESULT" != '{"ok":true}' ]; then
    echo "failed to configure simulator keyboard ($*): $RESULT" >&2
    xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
    exit 1
  fi
}
# Register both keyboards, then make English the initial input mode for the
# general native-editing tests. The IME test run explicitly switches to Pinyin.
configure_simulator language en_US
configure_simulator language zh_Hans-Pinyin
configure_simulator language en_US
configure_simulator hardware 0 204

cleanup() {
  xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
  sleep 1
  python3 - "$UDID" <<'PY_CLEANUP_KEYBOARD' >/dev/null 2>&1 || true
import plistlib
import sys
from pathlib import Path

host = Path.home() / "Library/Preferences/com.apple.iphonesimulator.plist"
try:
    with host.open("rb") as handle:
        data = plistlib.load(handle)
    data.get("DevicePreferences", {}).pop(sys.argv[1], None)
    with host.open("wb") as handle:
        plistlib.dump(data, handle)
except Exception:
    pass
PY_CLEANUP_KEYBOARD
}
trap cleanup EXIT

DERIVED="${WEI_XCODE_DERIVED:-/tmp/wei-ios-xcode-derived}"
EXTRA_ARGS=()
if [ -n "${TEST_FILTER:-}" ]; then
  EXTRA_ARGS+=("-only-testing:$TEST_FILTER")
fi
XCODEBUILD=(
  xcodebuild
  -project WeiShell.xcodeproj
  -scheme Wei
  -configuration "${CONFIGURATION:-Debug}"
  -destination "platform=iOS Simulator,id=$UDID"
  -derivedDataPath "$DERIVED"
)

if [ "$ACTION" = build ]; then
  "${XCODEBUILD[@]}" "${EXTRA_ARGS[@]}" build
elif [ -n "${TEST_FILTER:-}" ]; then
  IME_TEST="WeiUITests/WeiUITests/testPinyinIMECompositionCommitsThroughNativeEditor"
  if [ "$TEST_FILTER" = "$IME_TEST" ]; then
    configure_simulator language zh_Hans-Pinyin
  fi
  python3 xcodebuild-test.py "${XCODEBUILD[@]}" "${EXTRA_ARGS[@]}" test
else
  IME_TEST="WeiUITests/WeiUITests/testPinyinIMECompositionCommitsThroughNativeEditor"
  "${XCODEBUILD[@]}" build-for-testing
  python3 xcodebuild-test.py "${XCODEBUILD[@]}" "-skip-testing:$IME_TEST" test-without-building
  configure_simulator language zh_Hans-Pinyin
  python3 xcodebuild-test.py "${XCODEBUILD[@]}" "-only-testing:$IME_TEST" test-without-building
fi
