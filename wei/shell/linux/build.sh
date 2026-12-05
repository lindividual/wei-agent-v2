#!/bin/bash
# Build the headless Wei core used by the Linux native-shell spike.
# The GTK shell owns pixels/input; this executable owns MoonBit/agent state
# and exposes the development debug bridge on loopback.
set -e
set -o pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

moon build --target native wei/shellmain
mkdir -p wei/shell/linux/bin
cat > /tmp/wei_core_main.c <<'C'
#include <stdint.h>
extern void moonbit_init(void);
extern int32_t wei_run(void);
int main(void) { moonbit_init(); return wei_run(); }
C
gcc -O2 -o wei/shell/linux/bin/wei-core /tmp/wei_core_main.c \
  -Wl,--whole-archive _build/native/debug/build/wei/agent/shellmain/shellmain.a -Wl,--no-whole-archive \
  "$HOME/.moon/lib/libbacktrace.a" -lm -lsqlite3 -ldl -lpthread
echo "built: wei/shell/linux/bin/wei-core"
