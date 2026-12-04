#!/bin/bash
# Build Wei.app: MoonBit objects + Swift shell, production bundle layout.
# The shell links MoonBit as a library — process entry is Swift main,
# control transfers to wei_run() and never comes back.
set -e
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

echo "== moon build =="
moon build --target native wei/shellmain 2>&1 | grep -vE 'Finished|^\s*$' | head -20 || true

# collect objects: shellmain link unit + runtime archives
LINK_DIR=$(find _build/native/debug/build/wei/agent/shellmain/__moonbit_link_core__ -type d 2>/dev/null | head -1)
if [ -z "$LINK_DIR" ]; then
  echo "shellmain link objects not found" >&2
  exit 1
fi
OBJS=$(find "$LINK_DIR" -name '*.o')
RT_A=_build/native/debug/build/libruntime.a
# dependency static archives (sqlite stub, posix stub, async natives)
DEP_AS=$(find _build/native/debug/build -name '*.a' ! -name 'libruntime.a' 2>/dev/null | tr '\n' ' ')

OUT=wei/shell/macos/WeiShell/Wei.app
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp wei/shell/macos/Info.plist "$OUT/Contents/Info.plist"

echo "== swiftc link =="
swiftc -O \
  wei/shell/macos/main.swift wei/shell/macos/measure.swift \
  -import-objc-header wei/shell/macos/bridge.h \
  $OBJS "$RT_A" $DEP_AS "$HOME/.moon/lib/libmoonbitrun.o" \
  -lm -lsqlite3 "$HOME/.moon/lib/libbacktrace.a" \
  -o "$OUT/Contents/MacOS/Wei" 2>&1 | head -30

echo "built: $OUT"
