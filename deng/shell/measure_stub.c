// Weak-stub measure for headless builds and tests: monospace approximation.
// The macOS shell provides the strong CoreText implementation; the linker
// prefers it over this weak symbol. Keeping this here means `moon test`
// and headless native builds link without the shell.
#include <stdint.h>
#include <stdio.h>

#if defined(_WIN32)
#define WEI_WEAK_SYMBOL
#else
#define WEI_WEAK_SYMBOL __attribute__((weak))
#endif

WEI_WEAK_SYMBOL int64_t deng_measure_text(uint16_t *text, double size,
                                                int bold, double max_w) {
  (void)bold;
  int len = 0;
  while (text[len] != 0) len++;
  double char_w = size * 0.5;
  double line_h = size * 1.2;
  double natural = len * char_w;
  double w = natural, h = line_h;
  if (natural > max_w && max_w > 0) {
    double lines = natural / max_w;
    int ilines = (int)lines;
    if (lines > ilines) ilines++;
    w = max_w;
    h = line_h * ilines;
  }
  int64_t wi = (int64_t)(w * 64 + 0.5);
  int64_t hi = (int64_t)(h * 64 + 0.5);
  return ((wi & 0xffffffff) << 32) | (hi & 0xffffffff);
}

// Port discovery is an operator contract, so it must be observable even when
// stdout is piped through a fully buffered launcher. stderr is unbuffered on
// the supported desktop shells and visible in Android logcat.
void deng_debug_port_actual(int32_t port) {
  fprintf(stderr, "WEI_DEBUG_ACTUAL_PORT=%d\n", (int)port);
  fflush(stderr);
}
