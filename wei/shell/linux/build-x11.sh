#!/bin/bash
# Build the in-process Linux X11/Cairo/Pango shell spike.
set -e
set -o pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

moon build --target native wei/shellmain
mkdir -p wei/shell/linux/bin
gcc -O2 -Wall -Wno-unused-function -o wei/shell/linux/bin/wei-x11 \
  wei/shell/linux/x11_shell.c \
  -I"$HOME/.moon/include" \
  -Wl,--whole-archive _build/native/debug/build/wei/agent/shellmain/shellmain.a -Wl,--no-whole-archive \
  "$HOME/.moon/lib/libbacktrace.a" \
  $(pkg-config --cflags --libs x11 cairo pangocairo libcjson) \
  -lm -lsqlite3 -ldl -lpthread
echo "built: wei/shell/linux/bin/wei-x11"
