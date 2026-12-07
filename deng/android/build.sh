#!/bin/bash
# Experimental Android WebView host for the deng web visual debugger. This is
# not a native Android backend: it only checks whether the current MoonBit JS
# debugger can run inside Android's system WebView on an emulator.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
MODE="${1:-build}"
if [ -z "${ANDROID_HOME:-}" ]; then
  for candidate in \
    "$HOME/Android/Sdk" \
    "$HOME/Android/sdk" \
    /opt/homebrew/share/android-commandlinetools; do
    if [ -d "$candidate/platform-tools" ] || [ -d "$candidate/platforms" ]; then
      ANDROID_HOME="$candidate"
      break
    fi
  done
fi
if [ -z "${ANDROID_HOME:-}" ] || [ ! -d "$ANDROID_HOME/platforms/android-36" ]; then
  echo "error: Android SDK with platforms/android-36 not found; set ANDROID_HOME" >&2
  exit 1
fi
PLATFORM="$ANDROID_HOME/platforms/android-36/android.jar"
BT="$ANDROID_HOME/build-tools/36.0.0"
OUT=_build/android-dengprobe
PKG=dev.wei.dengprobe
APK="$OUT/deng-probe.apk"
KEYSTORE=_build/android-dengprobe-debug.keystore

PATH="$HOME/.moon/bin:$HOME/.local/bin:$PATH" moon build --target js --release deng/web >/dev/null
rm -rf "$OUT"
mkdir -p "$OUT/gen" "$OUT/classes" "$OUT/dex" "$OUT/assets/www"
python3 - <<'PYEOF'
import re
from pathlib import Path
out = Path("_build/android-dengprobe/assets/www")
web = Path("_build/js/release/build/wei/deng/web/web.js").read_text()
app = Path("deng/web/app.js").read_text()
index = Path("deng/web/index.html").read_text()
web = re.sub(
    r"export \{ (\S+) as start, (\S+) as dispatch_event \}",
    r"const start = \1;\nconst dispatch_event = \2;",
    web,
)
app = "\n".join(line for line in app.splitlines() if not line.startswith("import { start, dispatch_event }"))
index = index.replace('<script type="module" src="./app.js"></script>', '<script src="./bundle.js"></script>')
(out / "bundle.js").write_text(web + "\n" + app)
(out / "index.html").write_text(index)
PYEOF
"$BT/aapt2" link -o "$APK" \
  -I "$PLATFORM" \
  --manifest deng/android/AndroidManifest.xml \
  -A "$OUT/assets" \
  --java "$OUT/gen" \
  --min-sdk-version 26 \
  --target-sdk-version 36
javac -source 17 -target 17 \
  -classpath "$PLATFORM" \
  -d "$OUT/classes" \
  "$OUT/gen/dev/wei/dengprobe/R.java" \
  deng/android/src/dev/wei/dengprobe/MainActivity.java
find "$OUT/classes" -name '*.class' -print0 | xargs -0 "$BT/d8" \
  --lib "$PLATFORM" --output "$OUT/dex"
(cd "$OUT/dex" && zip -q -r "$ROOT/$APK" classes.dex)
if [ ! -f "$KEYSTORE" ]; then
  keytool -genkeypair -keystore "$KEYSTORE" -storepass android \
    -keypass android -alias androiddebugkey -keyalg RSA -keysize 2048 \
    -validity 10000 -dname 'CN=Android Debug,O=Android,C=US' >/dev/null 2>&1
fi
"$BT/apksigner" sign --ks "$KEYSTORE" --ks-pass pass:android \
  --key-pass pass:android "$APK"
echo "built: $APK"

case "$MODE" in
  build) ;;
  install|launch)
    "$ANDROID_HOME/platform-tools/adb" wait-for-device
    for _ in $(seq 1 60); do
      if [ "$("$ANDROID_HOME/platform-tools/adb" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; then
        break
      fi
      sleep 2
    done
    if [ "$("$ANDROID_HOME/platform-tools/adb" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" != 1 ]; then
      echo "error: Android emulator did not finish booting" >&2
      exit 1
    fi
    "$ANDROID_HOME/platform-tools/adb" install -r "$APK"
    ;;
  *) echo "unknown mode: $MODE" >&2; exit 2 ;;
esac
if [ "$MODE" = launch ]; then
  "$ANDROID_HOME/platform-tools/adb" shell am start -n "$PKG/.MainActivity"
fi
