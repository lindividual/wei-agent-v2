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

// The application entry: shell calls once after moonbit_init; it does
// not return until the app quits. Ownership inversion is intentional —
// the async runtime drives the main thread from inside wei_run.
int32_t wei_run(void);
int32_t wei_init(void);

// Shell bridge exports (deng/shell). Frames are pull-based: mutating
// entries return nothing; the poll loop checks deng_dirty after every
// wake and pulls when needed — the only correct design once async
// streaming can dirty the model with no shell-visible cause.
const uint16_t *deng_frame(double width, double height);
int32_t deng_dirty(void);
void deng_draw_ack(int64_t frame_seq);
void deng_tap(double x, double y);
void deng_wheel(double x, double y, double delta_y);
void deng_input(const uint16_t *text);
void deng_submit(void);
void deng_key(const uint16_t *name);
void deng_input_focused(void);

// Experimental semantic-backend surface. `deng_ops` returns a JSON op
// batch for a widget-mirror backend; `deng_ui_event` resolves one backend
// event by handler id and routes it through the app's effect-aware dispatch.
const uint16_t *deng_ops(void);
void deng_ui_event(int32_t handler_id, const uint16_t *payload);
void deng_platform_info(const uint16_t *json);
