#!/bin/bash
# Experimental MoonBit/deng iOS Simulator shell. This is a spike, not a
# production cross-compilation path: MoonBit currently emits macOS-targeted
# arm64 objects, so the script relinks them into one relocatable object and
# removes the platform load command; the iOS Simulator linker then treats the
# object as simulator code. Any macOS-only runtime dependency will still fail
# at link or runtime, which is exactly what the spike is meant to expose.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

MODE="${1:-build}"
OUT=wei/shell/ios/WeiShell-iOS.app
DERIVED="_build/iossim-shell-objects"
rm -rf "$OUT"
mkdir -p "$DERIVED" "$OUT"

echo "== moon build =="
PATH="$HOME/.moon/bin:$PATH" moon build --target native wei/shellmain
SHELLMAIN_A=_build/native/debug/build/wei/agent/shellmain/shellmain.a
if [ ! -f "$SHELLMAIN_A" ]; then
  echo "shellmain static library not found" >&2
  exit 1
fi

echo "== repack objects for iOS Simulator probe =="
ld -r -arch arm64 -platform_version macos 26.0 26.0 \
  -force_load "$ROOT/$SHELLMAIN_A" -o "$DERIVED/shellmain-combined.o" 2>/dev/null
xcrun vtool -remove-build-version macos \
  -output "$DERIVED/shellmain-iossim.o" "$DERIVED/shellmain-combined.o" >/dev/null
ld -r -arch arm64 -platform_version macos 26.0 26.0 \
  -force_load "$HOME/.moon/lib/libbacktrace.a" -o "$DERIVED/backtrace-combined.o"
xcrun vtool -remove-build-version macos \
  -output "$DERIVED/backtrace-iossim.o" "$DERIVED/backtrace-combined.o" >/dev/null

# The async runtime dynamically loads /usr/lib/libssl.48.dylib, which does not
# exist in the iOS Simulator runtime. Build one merged OpenSSL dylib for the
# simulator and patch the probe object's literal lookup path to it. This is
# intentionally local to the spike; a production port needs a real iOS TLS
# runtime instead of binary patching.
OSSL_PREFIX="${OPENSSL_PREFIX:-$(brew --prefix openssl@3 2>/dev/null || true)}"
if [ ! -f "$OSSL_PREFIX/lib/libssl.a" ] || [ ! -f "$OSSL_PREFIX/lib/libcrypto.a" ]; then
  echo "error: openssl@3 static libraries are required (brew install openssl@3)" >&2
  exit 1
fi
ld -r -arch arm64 -platform_version macos 26.0 26.0 \
  -force_load "$OSSL_PREFIX/lib/libssl.a" \
  -force_load "$OSSL_PREFIX/lib/libcrypto.a" \
  -o "$DERIVED/openssl-combined.o" 2>/dev/null
xcrun vtool -remove-build-version macos \
  -output "$DERIVED/openssl-iossim.o" "$DERIVED/openssl-combined.o" >/dev/null
cat >"$DERIVED/darwin-extsn-shim.s" <<'ASM'
.text
.globl _syslog$DARWIN_EXTSN
_syslog$DARWIN_EXTSN:
  b _syslog
ASM
xcrun -sdk iphonesimulator clang \
  -target arm64-apple-ios26.0-simulator \
  -c "$DERIVED/darwin-extsn-shim.s" -o "$DERIVED/darwin-extsn-shim.o"
xcrun -sdk iphonesimulator clang -dynamiclib \
  -target arm64-apple-ios26.0-simulator \
  "$DERIVED/openssl-iossim.o" "$DERIVED/darwin-extsn-shim.o" \
  -o "$OUT/ssl"
python3 - "$DERIVED/shellmain-iossim.o" <<'PYEOF'
import sys
path = sys.argv[1]
data = open(path, "rb").read()
old = b"/usr/lib/libssl.48.dylib\0"
replacement = b"@executable_path/ssl\0"
replacement += b"\0" * (len(old) - len(replacement))
if len(replacement) != len(old) or data.count(old) != 1:
    raise SystemExit("unexpected OpenSSL loader path in shellmain object")
open(path, "wb").write(data.replace(old, replacement))
PYEOF

echo "== swiftc link =="
xcrun -sdk iphonesimulator swiftc -O \
  -target arm64-apple-ios26.0-simulator \
  -parse-as-library wei/shell/ios/main.swift wei/shell/macos/measure.swift \
  -import-objc-header wei/shell/macos/bridge.h \
  "$DERIVED/shellmain-iossim.o" "$DERIVED/backtrace-iossim.o" \
  -lm -lsqlite3 \
  -o "$OUT/Wei"
cp wei/shell/ios/Info.plist "$OUT/Info.plist"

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
