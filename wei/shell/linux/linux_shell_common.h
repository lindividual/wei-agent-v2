// Shared Linux-shell protocol/types for thin native backends.
#pragma once

#include <cairo/cairo.h>
#include <pango/pangocairo.h>
#include <cjson/cJSON.h>
#include <moonbit.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern int32_t wei_run(void);
extern int32_t deng_dirty(void);
extern void deng_resize(double width, double height);
extern uint16_t *deng_frame(double width, double height);
extern void deng_tap(double x, double y);
extern void deng_wheel(double x, double y, double dy);
extern void deng_input(uint16_t *text);
extern void deng_submit(void);
extern void deng_key(uint16_t *name);
extern void deng_input_focused(void);
extern void deng_draw_ack(int64_t seq);

#define MAX_COMMANDS 4096
#define INPUT_CAP 65536

typedef enum { CMD_RECT, CMD_TEXT, CMD_CLIP_PUSH, CMD_CLIP_POP } CmdKind;

typedef struct {
  CmdKind kind;
  double x, y, w, h, radius, size, max_w;
  int32_t color;
  int bold;
  char *text;
} Cmd;

typedef struct {
  int present;
  double x, y, w, h;
  char value[INPUT_CAP];
  char placeholder[1024];
  int focused;
} InputSpec;

#define MAX_MOTIONS 4

typedef struct {
  double x, y, w, h, dy;
} MotionSpec;
