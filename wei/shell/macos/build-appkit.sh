#!/bin/bash
# Build the AppKit display-list fallback shell. Kept as the performance
# baseline and rollback path while SwiftUI is the default macOS backend.
set -e
set -o pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

echo "== moon build =="
moon build --target native wei/shellmain

SHELLMAIN_A=_build/native/debug/build/wei/agent/shellmain/shellmain.a
if [ ! -f "$SHELLMAIN_A" ]; then
  echo "shellmain static library not found" >&2
  exit 1
fi

OUT=wei/shell/macos/WeiAppKitShell/Wei.app
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp wei/shell/macos/Info.plist "$OUT/Contents/Info.plist"

echo "== swiftc link =="
swiftc -O \
  wei/shell/macos/main.swift wei/shell/macos/measure.swift \
  -import-objc-header wei/shell/macos/bridge.h \
  "$SHELLMAIN_A" "$HOME/.moon/lib/libbacktrace.a" \
  -lm -lsqlite3 \
  -o "$OUT/Contents/MacOS/Wei" 2>&1 | head -30

echo "built: $OUT"
