#pragma once
#include <stdint.h>

void moonbit_init(void);

// MoonBit runtime: strings are refcounted objects with an 8-byte header
// (rc + meta) before the UTF-16 data; meta holds the length in units.
// Never pass a raw UTF-16 buffer where a MoonBit string is expected.
typedef uint16_t *moonbit_string_t;
moonbit_string_t moonbit_make_string_raw(int32_t size);
void moonbit_incref(void *obj);
void moonbit_decref(void *obj);

// Frames: JSON display lists. The returned pointer is a MoonBit string;
// copy it out and decref it immediately, do not retain.
const uint16_t *deng_frame(double width, double height);
const uint16_t *deng_tap(double x, double y, double width, double height);
const uint16_t *deng_input(const uint16_t *text, double width, double height);
const uint16_t *deng_submit(double width, double height);
