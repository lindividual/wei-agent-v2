#!/bin/bash
# Build Wei.app: MoonBit objects + SwiftUI semantic shell, production bundle layout.
# The shell links MoonBit as a library — process entry is Swift main,
# control transfers to wei_run() and never comes back. The AppKit
# display-list fallback remains available via build-appkit.sh.
set -e
set -o pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

echo "== moon build =="
moon build --target native wei/shellmain

# moon now emits one whole static link unit; it already carries the
# runtime and dependency objects. Link it whole, as the Linux shell does.
SHELLMAIN_A=_build/native/debug/build/wei/agent/shellmain/shellmain.a
if [ ! -f "$SHELLMAIN_A" ]; then
  echo "shellmain static library not found" >&2
  exit 1
fi

OUT=wei/shell/macos/WeiShell/Wei.app
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp wei/shell/macos/Info.plist "$OUT/Contents/Info.plist"

echo "== swiftc link =="
swiftc -O \
  wei/shell/macos/swiftui/main.swift wei/shell/macos/measure.swift \
  -import-objc-header wei/shell/macos/bridge.h \
  "$SHELLMAIN_A" "$HOME/.moon/lib/libbacktrace.a" \
  -lm -lsqlite3 \
  -o "$OUT/Contents/MacOS/Wei" 2>&1 | head -30

echo "built: $OUT"
