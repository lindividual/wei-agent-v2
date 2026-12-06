#!/bin/bash
# MoonBit/deng iOS Simulator shell. The MoonBit core is cross-compiled as real
# iOS Simulator objects; compat/ contains the narrow platform adaptations needed
# for SDK surfaces Apple does not expose on iOS. OpenSSL is built from a pinned
# source tarball for the same simulator target, with a pinned Mozilla CA bundle.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

MODE="${1:-build}"
IOS_MIN_VERSION="${IOS_MIN_VERSION:-17.0}"
TARGET="arm64-apple-ios${IOS_MIN_VERSION}-simulator"
OUT=wei/shell/ios/WeiShell-iOS.app
DERIVED="_build/iossim-shell"
MOON_OUT="$DERIVED/moon"
OBJ="$DERIVED/objects"
rm -rf "$OUT" "$OBJ"
mkdir -p "$DERIVED" "$MOON_OUT" "$OBJ" "$OUT"

echo "== moon build (iOS Simulator $IOS_MIN_VERSION) =="
CCWRAP="$DERIVED/ios-simulator-clang"
cat > "$CCWRAP" <<EOF
#!/bin/sh
exec xcrun -sdk iphonesimulator clang \
  -target "$TARGET" \
  -fPIC \
  -I"$ROOT/wei/shell/ios/compat/include" \
  -Dposix_spawn_file_actions_addchdir_np=wei_ios_posix_spawn_file_actions_addchdir_np \
  -Ddlopen=wei_ios_dlopen \
  "\$@"
EOF
chmod +x "$CCWRAP"
AR="$(xcrun -sdk iphonesimulator --find ar 2>/dev/null || echo /usr/bin/ar)"
PATH="$HOME/.moon/bin:$PATH" \
MOON_CC="$CCWRAP" \
MOON_AR="$AR" \
moon build -q --target native --target-dir "$MOON_OUT" wei/shellmain
SHELLMAIN_A="$MOON_OUT/native/debug/build/wei/agent/shellmain/shellmain.a"
if [ ! -f "$SHELLMAIN_A" ]; then
  echo "shellmain static library not found" >&2
  exit 1
fi

# Refuse regressions to the old macOS-object probe: shellmain.o must already be
# a platform-7 (iOS Simulator) Mach-O object before it reaches the linker.
mkdir -p "$OBJ/archive-check"
(
  cd "$OBJ/archive-check"
  ar x "$ROOT/$SHELLMAIN_A" shellmain.o 2>/dev/null || ar x "$SHELLMAIN_A" shellmain.o
  otool -l shellmain.o | grep -A2 -m1 LC_BUILD_VERSION | grep -q "platform 7"
) || {
  echo "error: shellmain.o is not an iOS Simulator object" >&2
  exit 1
}

xcrun -sdk iphonesimulator clang -O2 \
  -target "$TARGET" \
  -c wei/shell/ios/compat/ios_compat.c \
  -o "$OBJ/ios_compat.o"

echo "== OpenSSL runtime for MoonBit TLS =="
OPENSSL_VERSION=3.5.10
OPENSSL_SHA256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
OPENSSL_CACHE="_build/openssl-$OPENSSL_VERSION-iossim-arm64-$IOS_MIN_VERSION"
OPENSSL_SRC="$OPENSSL_CACHE/src"
OPENSSL_BUILD="$OPENSSL_CACHE/build"
OPENSSL_TARBALL="$OPENSSL_CACHE/openssl-$OPENSSL_VERSION.tar.gz"
mkdir -p "$OPENSSL_CACHE"
if [ ! -f "$OPENSSL_BUILD/libssl.a" ] || [ ! -f "$OPENSSL_BUILD/libcrypto.a" ]; then
  if [ ! -f "$OPENSSL_TARBALL" ]; then
    curl -fsSL -o "$OPENSSL_TARBALL" \
      "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/openssl-$OPENSSL_VERSION.tar.gz"
  fi
  echo "$OPENSSL_SHA256  $OPENSSL_TARBALL" | shasum -a 256 -c - >/dev/null
  if [ ! -d "$OPENSSL_SRC" ]; then
    mkdir -p "$OPENSSL_SRC"
    tar xzf "$OPENSSL_TARBALL" -C "$OPENSSL_SRC" --strip-components=1
  fi
  rm -rf "$OPENSSL_BUILD"
  mkdir -p "$OPENSSL_BUILD"
  (
    cd "$OPENSSL_BUILD"
    "$ROOT/$OPENSSL_SRC/Configure" iossimulator-arm64-xcrun \
      no-shared no-tests no-apps -fPIC \
      "-mios-simulator-version-min=$IOS_MIN_VERSION" \
      --prefix="$ROOT/$OPENSSL_CACHE/install" >/dev/null
    make -j"$(sysctl -n hw.ncpu)" build_libs >/dev/null
  )
fi
xcrun -sdk iphonesimulator clang -dynamiclib \
  -target "$TARGET" \
  -install_name "@executable_path/ssl" \
  -o "$OUT/ssl" \
  -all_load "$OPENSSL_BUILD/libssl.a" "$OPENSSL_BUILD/libcrypto.a"
codesign -s - "$OUT/ssl" >/dev/null 2>&1 || true

CACERT_VERSION=2026-09-25
CACERT_SHA256=a41b5d356aea97a529fe27e0f7316d2f9d946d75927476cf9cf1b90637d00505
CACERT="$DERIVED/cacert-$CACERT_VERSION.pem"
if [ ! -f "$CACERT" ]; then
  curl -fsSL -o "$CACERT" "https://curl.se/ca/cacert-$CACERT_VERSION.pem"
fi
echo "$CACERT_SHA256  $CACERT" | shasum -a 256 -c - >/dev/null
cp "$CACERT" "$OUT/cacert.pem"

echo "== swiftc link =="
xcrun -sdk iphonesimulator swiftc -O \
  -target "$TARGET" \
  -parse-as-library wei/shell/ios/main.swift wei/shell/macos/measure.swift \
  -import-objc-header wei/shell/macos/bridge.h \
  "$SHELLMAIN_A" "$OBJ/ios_compat.o" \
  -lm -lsqlite3 \
  -o "$OUT/Wei"
cp wei/shell/ios/Info.plist "$OUT/Info.plist"
/usr/libexec/PlistBuddy -c "Set :MinimumOSVersion $IOS_MIN_VERSION" "$OUT/Info.plist" >/dev/null
codesign -s - "$OUT" >/dev/null 2>&1 || true

echo "built: $OUT"
case "$MODE" in
  build) ;;
  install|launch)
    xcrun simctl install booted "$OUT"
    ;;
  *) echo "unknown mode: $MODE (expected build/install/launch)" >&2; exit 2 ;;
esac
if [ "$MODE" = launch ]; then
  xcrun simctl launch booted dev.wei.moonbit
fi
