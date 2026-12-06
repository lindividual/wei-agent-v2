// Weak stubs for shell-provided primitives, so headless builds and tests
// link without the macOS shell. The real shell supplies strong symbols
// and the linker prefers them — same contract as deng_measure_text.
#include <stdint.h>
#include <moonbit.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <time.h>
#endif

// MSVC has neither function-level weak symbols nor a portable way for a
// real shell object to suppress this archive member once a MoonBit object
// references these symbols. Windows shell packages therefore provide the
// real primitives themselves and this translation unit is empty there.
#if defined(_WIN32)
#define WEI_WEAK_SYMBOL
#define WEI_SHELL_STUBS_ENABLED 0
#else
#define WEI_WEAK_SYMBOL __attribute__((weak))
#define WEI_SHELL_STUBS_ENABLED 1
#endif

#if WEI_SHELL_STUBS_ENABLED
WEI_WEAK_SYMBOL int32_t wei_shell_init(void) { return 0; }
WEI_WEAK_SYMBOL int32_t wei_shell_poll(int32_t timeout) {
  (void)timeout;
  // Headless harnesses still need the async runtime to make progress.
  // A short sleep avoids a pure spin while keeping streaming responsive.
#if defined(_WIN32)
  Sleep(5);
#else
  struct timespec ts = {0, 5 * 1000 * 1000};
  nanosleep(&ts, NULL);
#endif
  return 0;
}
WEI_WEAK_SYMBOL void wei_shell_wakeup(void) {}
WEI_WEAK_SYMBOL void wei_shell_terminate(void) {}

WEI_WEAK_SYMBOL uint16_t *wei_shell_perf_json(void) {
  uint16_t *s = moonbit_make_string_raw(2);
  s[0] = (uint16_t)'{';
  s[1] = (uint16_t)'}';
  return s;
}
#endif
