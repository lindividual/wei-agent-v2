// Weak stubs for shell-provided primitives, so headless builds and tests
// link without the macOS shell. The real shell supplies strong symbols
// and the linker prefers them — same contract as deng_measure_text.
#include <stdint.h>
#include <moonbit.h>
#include <time.h>

__attribute__((weak)) int32_t wei_shell_init(void) { return 0; }
__attribute__((weak)) int32_t wei_shell_poll(int32_t timeout) {
  (void)timeout;
  // Headless harnesses still need the async runtime to make progress.
  // A short sleep avoids a pure spin while keeping streaming responsive.
  struct timespec ts = {0, 5 * 1000 * 1000};
  nanosleep(&ts, NULL);
  return 0;
}
__attribute__((weak)) void wei_shell_wakeup(void) {}
__attribute__((weak)) void wei_shell_terminate(void) {}

__attribute__((weak)) uint16_t *wei_shell_perf_json(void) {
  uint16_t *s = moonbit_make_string_raw(2);
  s[0] = (uint16_t)'{';
  s[1] = (uint16_t)'}';
  return s;
}
