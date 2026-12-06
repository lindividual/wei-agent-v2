#!/bin/bash
# Native Android semantic shell: MoonBit native core over JNI, mirrored into
# Jetpack Compose rather than WebView HTML.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"
MODE="${1:-build}"
if [ -z "${ABI:-}" ]; then
  case "$(uname -m)" in
    arm64|aarch64) ABI=arm64-v8a ;;
    *) ABI=x86_64 ;;
  esac
fi
API=28

if [ -z "${ANDROID_HOME:-}" ]; then
  for candidate in "$HOME/Android/Sdk" "$HOME/Android/sdk"; do
    if [ -d "$candidate/platforms/android-36" ]; then
      ANDROID_HOME="$candidate"
      break
    fi
  done
fi
if [ -z "${ANDROID_HOME:-}" ] || [ ! -d "$ANDROID_HOME/platforms/android-36" ]; then
  echo "error: Android SDK with platforms/android-36 not found; set ANDROID_HOME" >&2
  exit 1
fi
export ANDROID_HOME
export ABI
NDK="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/27.2.12479018}"
HOST_TAG=""
for candidate in linux-x86_64 darwin-arm64 darwin-x86_64; do
  if [ -d "$NDK/toolchains/llvm/prebuilt/$candidate" ]; then
    HOST_TAG="$candidate"
    break
  fi
done
if [ -z "$HOST_TAG" ]; then
  echo "error: Android NDK 27.2.12479018 not found; set ANDROID_NDK_HOME" >&2
  exit 1
fi
case "$ABI" in
  x86_64) TRIPLE=x86_64-linux-android ;;
  arm64-v8a) TRIPLE=aarch64-linux-android ;;
  *) echo "error: unsupported ABI $ABI" >&2; exit 2 ;;
esac

TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG"
CLANG="$TOOLCHAIN/bin/${TRIPLE}${API}-clang"
AR="$TOOLCHAIN/bin/llvm-ar"
OUT="_build/android-wei/$ABI"
PKG=dev.wei.android
APK="$OUT/wei-android.apk"
SQLITE_DIR=_build/sqlite-amalgamation-3500400
SQLITE_SHA256=1d3049dd0f830a025a53105fc79fd2ab9431aea99e137809d064d8ee8356b032

mkdir -p "$SQLITE_DIR"
if [ ! -f "$SQLITE_DIR/sqlite3.c" ]; then
  rm -f "$SQLITE_DIR/sqlite.zip"
  curl -fsSL -o "$SQLITE_DIR/sqlite.zip" https://sqlite.org/2025/sqlite-amalgamation-3500400.zip
  if command -v sha256sum >/dev/null 2>&1; then
    echo "$SQLITE_SHA256  $SQLITE_DIR/sqlite.zip" | sha256sum -c - >/dev/null
  else
    echo "$SQLITE_SHA256  $SQLITE_DIR/sqlite.zip" | shasum -a 256 -c - >/dev/null
  fi
  unzip -q -o "$SQLITE_DIR/sqlite.zip" -d "$SQLITE_DIR"
  cp "$SQLITE_DIR/sqlite-amalgamation-3500400/sqlite3.c" "$SQLITE_DIR/sqlite3.c"
  cp "$SQLITE_DIR/sqlite-amalgamation-3500400/sqlite3.h" "$SQLITE_DIR/sqlite3.h"
fi

rm -rf "$OUT/gen" "$OUT/classes" "$OUT/dex" "$OUT/lib" "$OUT/obj"
mkdir -p "$OUT/gen" "$OUT/classes" "$OUT/dex" "$OUT/lib/$ABI" "$OUT/obj" "$OUT/moon"

CCWRAP="$OUT/android-clang"
cat > "$CCWRAP" <<EOF
#!/bin/sh
exec "$TOOLCHAIN/bin/clang" --target="$TRIPLE$API" -fPIC -I"$ROOT/$SQLITE_DIR" "\$@"
EOF
chmod +x "$CCWRAP"

MOON_BUILD_TYPE=debug
MOON_RELEASE_ARGS=""
if [ "$MODE" = release ]; then
  MOON_BUILD_TYPE=release
  MOON_RELEASE_ARGS="--release"
fi
PATH="$HOME/.moon/bin:$HOME/.local/bin:$PATH" \
MOON_CC="$CCWRAP" \
MOON_AR="$AR" \
moon build -q --target native --target-dir "$OUT/moon" $MOON_RELEASE_ARGS wei/shellmain

"$CLANG" -fPIC -O2 \
  -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS5 -DSQLITE_OMIT_LOAD_EXTENSION \
  -c "$SQLITE_DIR/sqlite3.c" -o "$OUT/obj/sqlite3.o"
"$CLANG" -fPIC -O2 -I"$TOOLCHAIN/sysroot/usr/include" \
  -c wei/shell/android/jni/wei_android_shell.c -o "$OUT/obj/wei_android_shell.o"
"$CLANG" -shared -O2 -o "$OUT/lib/$ABI/libwei_core.so" \
  "$OUT/obj/wei_android_shell.o" \
  "$OUT/moon/native/$MOON_BUILD_TYPE/build/wei/agent/shellmain/shellmain.a" \
  "$OUT/obj/sqlite3.o" \
  -llog -ldl -lm

GRADLE_DIR=_build/gradle-dist
GRADLE="$GRADLE_DIR/gradle-8.13/bin/gradle"
GRADLE_SHA256=20f1b1176237254a6fc204d8434196fa11a4cfb387567519c61556e8710aed78
if [ ! -x "$GRADLE" ]; then
  mkdir -p "$GRADLE_DIR"
  curl -fsSL -o "$GRADLE_DIR/gradle.zip" https://services.gradle.org/distributions/gradle-8.13-bin.zip
  if command -v sha256sum >/dev/null 2>&1; then
    echo "$GRADLE_SHA256  $GRADLE_DIR/gradle.zip" | sha256sum -c - >/dev/null
  else
    echo "$GRADLE_SHA256  $GRADLE_DIR/gradle.zip" | shasum -a 256 -c - >/dev/null
  fi
  unzip -q -o "$GRADLE_DIR/gradle.zip" -d "$GRADLE_DIR"
fi

USE_GRADLE_MIRROR=0
if [ -n "${MAVEN_MIRROR_URL:-}" ]; then
  cat > "$ROOT/$OUT/gradle-mirror.init.gradle" <<'EOF'
settingsEvaluated { settings ->
    def mirror = System.getenv("MAVEN_MIRROR_URL")
    settings.pluginManagement.repositories.clear()
    settings.pluginManagement.repositories.maven { url = settings.uri(mirror) }
    settings.pluginManagement.repositories.google()
    settings.pluginManagement.repositories.mavenCentral()
    settings.pluginManagement.repositories.gradlePluginPortal()
    settings.dependencyResolutionManagement.repositories.clear()
    settings.dependencyResolutionManagement.repositories.maven { url = settings.uri(mirror) }
    settings.dependencyResolutionManagement.repositories.google()
    settings.dependencyResolutionManagement.repositories.mavenCentral()
}
EOF
  USE_GRADLE_MIRROR=1
fi

GRADLE_TASK=":app:assembleDebug"
APK_SOURCE="wei/shell/android/app/build/outputs/apk/debug/app-debug.apk"
if [ "$MODE" = release ]; then
  GRADLE_TASK=":app:assembleRelease"
  APK="$OUT/wei-android-release.apk"
  if [ -n "${WEI_ANDROID_KEYSTORE:-}" ]; then
    APK_SOURCE="wei/shell/android/app/build/outputs/apk/release/app-release.apk"
  else
    APK_SOURCE="wei/shell/android/app/build/outputs/apk/release/app-release-unsigned.apk"
  fi
fi

if [ "$USE_GRADLE_MIRROR" = 1 ]; then
  "$GRADLE" -p wei/shell/android --no-daemon --init-script "$ROOT/$OUT/gradle-mirror.init.gradle" "$GRADLE_TASK"
else
  "$GRADLE" -p wei/shell/android --no-daemon "$GRADLE_TASK"
fi
if [ ! -f "$APK_SOURCE" ]; then
  echo "error: expected APK missing: $APK_SOURCE" >&2
  exit 1
fi
cp "$APK_SOURCE" "$APK"
echo "built: $APK"

case "$MODE" in
  build|release) ;;
  install|launch)
    "$ANDROID_HOME/platform-tools/adb" wait-for-device
    for _ in $(seq 1 60); do
      if [ "$("$ANDROID_HOME/platform-tools/adb" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; then
        break
      fi
      sleep 2
    done
    "$ANDROID_HOME/platform-tools/adb" install -r "$APK"
    ;;
  *) echo "unknown mode: $MODE" >&2; exit 2 ;;
esac
if [ "$MODE" = launch ]; then
  "$ANDROID_HOME/platform-tools/adb" shell am start -n "$PKG/.MainActivity"
fi
