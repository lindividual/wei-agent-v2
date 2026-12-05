#!/bin/bash
# Build the in-process native Wayland shell spike.
set -e
set -o pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

moon build --target native wei/shellmain
GEN="$ROOT/_build/wayland-generated"
mkdir -p "$GEN" wei/shell/linux/bin
wayland-scanner client-header \
  /usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml \
  "$GEN/xdg-shell-client-protocol.h"
wayland-scanner private-code \
  /usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml \
  "$GEN/xdg-shell-protocol.c"
gcc -O2 -Wall -Wno-unused-function -o wei/shell/linux/bin/wei-wayland \
  wei/shell/linux/wayland_shell.c "$GEN/xdg-shell-protocol.c" \
  -I"$HOME/.moon/include" -I"$GEN" \
  -Wl,--whole-archive _build/native/debug/build/wei/agent/shellmain/shellmain.a -Wl,--no-whole-archive \
  "$HOME/.moon/lib/libbacktrace.a" \
  $(pkg-config --cflags --libs wayland-client xkbcommon cairo pangocairo libcjson) \
  -lm -lsqlite3 -ldl -lpthread
echo "built: wei/shell/linux/bin/wei-wayland"
