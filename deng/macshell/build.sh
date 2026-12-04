#!/bin/bash
set -e
cd "$(dirname "$0")/.."
moon build --target native mac 2>&1 | grep -v Finished || true
MAC_O=$(find _build/native/debug/build/mac/__moonbit_link_core__ -name '*.o' | head -1)
RT_A=_build/native/debug/build/libruntime.a
echo "linking with $MAC_O"
swiftc -O \
  macshell/main.swift macshell/measure.swift \
  -import-objc-header macshell/bridge.h \
  "$MAC_O" "$RT_A" "$HOME/.moon/lib/libmoonbitrun.o" \
  -lm \
  -o macshell/DengDemo 2>&1 | grep -vE '^$' | head -20
echo "built: macshell/DengDemo"
