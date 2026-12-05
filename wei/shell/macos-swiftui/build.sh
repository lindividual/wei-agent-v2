#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."

echo "== moon build =="
moon build --target native wei/shellmain

SHELLMAIN_A=_build/native/debug/build/wei/agent/shellmain/shellmain.a
if [ ! -f "$SHELLMAIN_A" ]; then
  echo "shellmain static library not found" >&2
  exit 1
fi

OUT=wei/shell/macos-swiftui/WeiSwiftUIShell/WeiSwiftUI.app
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp wei/shell/macos/Info.plist "$OUT/Contents/Info.plist"

echo "== swiftc link =="
swiftc -O \
  wei/shell/macos-swiftui/main.swift wei/shell/macos/measure.swift \
  -import-objc-header wei/shell/macos/bridge.h \
  "$SHELLMAIN_A" "$HOME/.moon/lib/libbacktrace.a" \
  -lm -lsqlite3 \
  -o "$OUT/Contents/MacOS/WeiSwiftUI" 2>&1 | head -80

echo "built: $OUT"
