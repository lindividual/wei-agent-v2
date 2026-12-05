// Minimal native Wayland shell spike for Wei/Deng.
//
// Wayland owns the window/event pump, Cairo/Pango own pixels/text, and
// MoonBit owns semantics, layout and hit testing. This intentionally uses
// xdg-shell + wl_shm directly rather than GTK/Qt. No IME, clipboard,
// selection editing or accessibility yet.

#define _GNU_SOURCE
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include <cairo/cairo.h>
#include <pango/pangocairo.h>
#include <cjson/cJSON.h>
#include <moonbit.h>
#include "xdg-shell-client-protocol.h"

#include <linux/input-event-codes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/select.h>

extern int32_t wei_run(void);
extern int32_t deng_dirty(void);
extern uint16_t *deng_frame(double width, double height);
extern void deng_tap(double x, double y);
extern void deng_wheel(double x, double y, double dy);
extern void deng_input(uint16_t *text);
extern void deng_submit(void);
extern void deng_key(uint16_t *name);
extern void deng_input_focused(void);
extern void deng_draw_ack(int64_t seq);

#define MAX_COMMANDS 4096
#define INPUT_CAP 4096
#define BUFFER_COUNT 2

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

typedef struct {
  int busy;
  int fd;
  size_t size;
  uint8_t *data;
  struct wl_buffer *wlbuf;
  cairo_surface_t *cairo_surface;
} Buffer;

typedef struct {
  struct wl_display *display;
  struct wl_registry *registry;
  struct wl_compositor *compositor;
  struct wl_shm *shm;
  struct xdg_wm_base *wm_base;
  struct wl_seat *seat;
  struct wl_surface *surface;
  struct xdg_surface *xdg_surface;
  struct xdg_toplevel *toplevel;
  struct wl_pointer *pointer;
  struct wl_keyboard *keyboard;
  struct xkb_context *xkb_context;
  struct xkb_keymap *xkb_keymap;
  struct xkb_state *xkb_state;
  Buffer buffers[BUFFER_COUNT];
  int width, height;
  int open;
  Cmd cmds[MAX_COMMANDS];
  int ncmds;
  int64_t frame_seq;
  InputSpec input;
  char input_text[INPUT_CAP];
  int input_active;
  double pointer_x, pointer_y;
} Shell;

static Shell sh = {0};

static long long monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int mb_len(const uint16_t *s) {
  const unsigned char *base = (const unsigned char *)s - 8;
  uint32_t meta;
  memcpy(&meta, base + 4, 4);
  return (int)meta;
}

static void append_utf8(char **out, size_t *cap, unsigned cp) {
  if (cp < 0x80) {
    *(*out)++ = (char)cp;
  } else if (cp < 0x800) {
    *(*out)++ = (char)(0xc0 | (cp >> 6));
    *(*out)++ = (char)(0x80 | (cp & 63));
  } else if (cp < 0x10000) {
    *(*out)++ = (char)(0xe0 | (cp >> 12));
    *(*out)++ = (char)(0x80 | ((cp >> 6) & 63));
    *(*out)++ = (char)(0x80 | (cp & 63));
  } else {
    *(*out)++ = (char)(0xf0 | (cp >> 18));
    *(*out)++ = (char)(0x80 | ((cp >> 12) & 63));
    *(*out)++ = (char)(0x80 | ((cp >> 6) & 63));
    *(*out)++ = (char)(0x80 | (cp & 63));
  }
  (void)cap;
}

static char *utf16_to_utf8(const uint16_t *s, int len) {
  size_t cap = (size_t)len * 4 + 1;
  char *buf = (char *)malloc(cap);
  if (!buf) return NULL;
  char *out = buf;
  for (int i = 0; i < len; i++) {
    unsigned cp = s[i];
    if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < len &&
        s[i + 1] >= 0xdc00 && s[i + 1] <= 0xdfff) {
      cp = 0x10000 + ((cp - 0xd800) << 10) + (s[++i] - 0xdc00);
    }
    append_utf8(&out, &cap, cp);
  }
  *out = 0;
  return buf;
}

static char *take_mb_string(uint16_t *s) {
  if (!s) return strdup("");
  char *out = utf16_to_utf8(s, mb_len(s));
  moonbit_decref(s);
  return out ? out : strdup("");
}

static uint16_t *mb_string_from_utf8(const char *utf8) {
  int units = 0;
  const unsigned char *p = (const unsigned char *)utf8;
  while (*p) {
    unsigned cp;
    if (*p < 0x80) { cp = *p++; }
    else if ((*p & 0xe0) == 0xc0) { cp = (*p & 31) << 6 | (p[1] & 63); p += 2; }
    else if ((*p & 0xf0) == 0xe0) { cp = (*p & 15) << 12 | (p[1] & 63) << 6 | (p[2] & 63); p += 3; }
    else if ((*p & 0xf8) == 0xf0) {
      cp = (*p & 7) << 18 | (p[1] & 63) << 12 | (p[2] & 63) << 6 | (p[3] & 63);
      p += 4;
      units++;
      cp -= 0x10000;
      units++;
      continue;
    } else { cp = *p++; }
    (void)cp;
    units++;
  }
  uint16_t *s = moonbit_make_string_raw(units);
  if (!s) return NULL;
  p = (const unsigned char *)utf8;
  int i = 0;
  while (*p && i < units) {
    unsigned cp;
    if (*p < 0x80) { cp = *p++; }
    else if ((*p & 0xe0) == 0xc0) { cp = (*p & 31) << 6 | (p[1] & 63); p += 2; }
    else if ((*p & 0xf0) == 0xe0) { cp = (*p & 15) << 12 | (p[1] & 63) << 6 | (p[2] & 63); p += 3; }
    else {
      cp = (*p & 7) << 18 | (p[1] & 63) << 12 | (p[2] & 63) << 6 | (p[3] & 63);
      p += 4;
      cp -= 0x10000;
      s[i++] = (uint16_t)(0xd800 + (cp >> 10));
      if (i < units) s[i++] = (uint16_t)(0xdc00 + (cp & 1023));
      continue;
    }
    s[i++] = (uint16_t)cp;
  }
  return s;
}

static void send_mb_input(void) {
  uint16_t *s = mb_string_from_utf8(sh.input_text);
  if (s) {
    deng_input(s);
    moonbit_decref(s);
  }
}

static void send_mb_key(const char *name) {
  uint16_t *s = mb_string_from_utf8(name);
  if (s) {
    deng_key(s);
    moonbit_decref(s);
  }
}

static double num(cJSON *obj, const char *key) {
  cJSON *v = cJSON_GetObjectItem(obj, key);
  return cJSON_IsNumber(v) ? v->valuedouble : 0.0;
}

static int boolean(cJSON *obj, const char *key) {
  cJSON *v = cJSON_GetObjectItem(obj, key);
  return cJSON_IsTrue(v);
}

static const char *text(cJSON *obj, const char *key) {
  cJSON *v = cJSON_GetObjectItem(obj, key);
  return cJSON_IsString(v) ? v->valuestring : "";
}

static void clear_commands(void) {
  for (int i = 0; i < sh.ncmds; i++) free(sh.cmds[i].text);
  sh.ncmds = 0;
}

static void parse_frame_json(const char *json) {
  clear_commands();
  sh.input.present = 0;
  cJSON *root = cJSON_Parse(json);
  if (!root) return;
  sh.frame_seq = (int64_t)num(root, "seq");
  cJSON *commands = cJSON_GetObjectItem(root, "commands");
  cJSON *item = NULL;
  cJSON_ArrayForEach(item, commands) {
    if (sh.ncmds >= MAX_COMMANDS) break;
    Cmd *c = &sh.cmds[sh.ncmds];
    memset(c, 0, sizeof(*c));
    const char *kind = text(item, "cmd");
    if (!strcmp(kind, "rect")) c->kind = CMD_RECT;
    else if (!strcmp(kind, "text")) c->kind = CMD_TEXT;
    else if (!strcmp(kind, "clipPush")) c->kind = CMD_CLIP_PUSH;
    else if (!strcmp(kind, "clipPop")) c->kind = CMD_CLIP_POP;
    else continue;
    c->x = num(item, "x");
    c->y = num(item, "y");
    c->w = num(item, "w");
    c->h = num(item, "h");
    c->radius = num(item, "radius");
    c->size = num(item, "size");
    c->max_w = num(item, "maxW");
    c->color = (int32_t)num(item, "color");
    c->bold = boolean(item, "bold");
    const char *t = text(item, "text");
    c->text = strdup(t);
    sh.ncmds++;
  }
  cJSON *input = cJSON_GetObjectItem(root, "input");
  if (cJSON_IsObject(input)) {
    sh.input.present = 1;
    sh.input.x = num(input, "x");
    sh.input.y = num(input, "y");
    sh.input.w = num(input, "w");
    sh.input.h = num(input, "h");
    sh.input.focused = boolean(input, "focused");
    snprintf(sh.input.placeholder, sizeof(sh.input.placeholder), "%s", text(input, "placeholder"));
    const char *value = text(input, "value");
    snprintf(sh.input.value, sizeof(sh.input.value), "%s", value);
    if (strcmp(sh.input_text, sh.input.value) != 0) {
      snprintf(sh.input_text, sizeof(sh.input_text), "%s", sh.input.value);
    }
  }
  cJSON_Delete(root);
}

static void pull_frame(void) {
  uint16_t *s = deng_frame((double)sh.width, (double)sh.height);
  char *json = take_mb_string(s);
  parse_frame_json(json);
  free(json);
}

static void rgba_from_argb(cairo_t *cr, int32_t color) {
  uint32_t u = (uint32_t)color;
  cairo_set_source_rgba(cr,
    ((u >> 16) & 255) / 255.0,
    ((u >> 8) & 255) / 255.0,
    (u & 255) / 255.0,
    ((u >> 24) & 255) / 255.0);
}

static void rounded_rect(cairo_t *cr, double x, double y, double w, double h, double r) {
  if (r > w / 2) r = w / 2;
  if (r > h / 2) r = h / 2;
  cairo_new_sub_path(cr);
  cairo_arc(cr, x + w - r, y + r, r, -1.5707963, 0);
  cairo_arc(cr, x + w - r, y + h - r, r, 0, 1.5707963);
  cairo_arc(cr, x + r, y + h - r, r, 1.5707963, 3.1415927);
  cairo_arc(cr, x + r, y + r, r, 3.1415927, 4.712389);
  cairo_close_path(cr);
}

static PangoLayout *text_layout(cairo_t *cr, const char *text_value, double size, int bold, double max_w) {
  PangoLayout *layout = pango_cairo_create_layout(cr);
  PangoFontDescription *font = pango_font_description_new();
  pango_font_description_set_family(font, "Sans");
  pango_font_description_set_size(font, (int)(size * PANGO_SCALE));
  if (bold) pango_font_description_set_weight(font, PANGO_WEIGHT_SEMIBOLD);
  pango_layout_set_font_description(layout, font);
  pango_font_description_free(font);
  if (max_w > 0) {
    pango_layout_set_width(layout, (int)(max_w * PANGO_SCALE));
    pango_layout_set_wrap(layout, PANGO_WRAP_WORD_CHAR);
  }
  pango_layout_set_text(layout, text_value, -1);
  return layout;
}

static void draw_input_overlay(cairo_t *cr) {
  if (!sh.input.present) return;
  double x = sh.input.x, y = sh.input.y, w = sh.input.w, h = sh.input.h;
  cairo_set_source_rgba(cr, 1, 1, 1, 1);
  rounded_rect(cr, x, y, w, h, 6);
  cairo_fill_preserve(cr);
  if (sh.input_active || sh.input.focused) cairo_set_source_rgba(cr, 0.04, 0.52, 1.0, 1);
  else cairo_set_source_rgba(cr, 0.72, 0.72, 0.75, 1);
  cairo_set_line_width(cr, 1.4);
  cairo_stroke(cr);

  const char *shown = sh.input_text;
  int placeholder = sh.input_text[0] == 0 && sh.input.placeholder[0] != 0;
  if (placeholder) shown = sh.input.placeholder;
  cairo_save(cr);
  cairo_rectangle(cr, x + 2, y, w - 4, h);
  cairo_clip(cr);
  PangoLayout *layout = text_layout(cr, shown, 15, 0, w - 12);
  if (placeholder) cairo_set_source_rgba(cr, 0.48, 0.48, 0.52, 1);
  else cairo_set_source_rgba(cr, 0.08, 0.08, 0.1, 1);
  cairo_move_to(cr, x + 7, y + (h - 21) / 2);
  pango_cairo_show_layout(cr, layout);
  g_object_unref(layout);
  if ((sh.input_active || sh.input.focused) && !placeholder) {
    int tw = 0, th = 0;
    layout = text_layout(cr, sh.input_text, 15, 0, w - 12);
    pango_layout_get_pixel_size(layout, &tw, &th);
    g_object_unref(layout);
    cairo_set_source_rgba(cr, 0.05, 0.05, 0.08, 1);
    cairo_set_line_width(cr, 1);
    cairo_move_to(cr, x + 7 + tw + 1, y + 6);
    cairo_line_to(cr, x + 7 + tw + 1, y + h - 6);
    cairo_stroke(cr);
  }
  cairo_restore(cr);
}

static int inside_input(double x, double y) {
  return sh.input.present && x >= sh.input.x && x <= sh.input.x + sh.input.w &&
         y >= sh.input.y && y <= sh.input.y + sh.input.h;
}

static void backspace_input(void) {
  size_t n = strlen(sh.input_text);
  while (n > 0) {
    unsigned char c = (unsigned char)sh.input_text[--n];
    sh.input_text[n] = 0;
    if ((c & 0xc0) != 0x80) break;
  }
  send_mb_input();
}

static void append_input_bytes(const char *bytes, int len) {
  size_t have = strlen(sh.input_text);
  if ((int)have + len >= INPUT_CAP - 1) len = INPUT_CAP - 1 - (int)have;
  if (len <= 0) return;
  memcpy(sh.input_text + have, bytes, (size_t)len);
  sh.input_text[have + len] = 0;
  send_mb_input();
}

static void buffer_release(void *data, struct wl_buffer *wl_buffer) {
  (void)wl_buffer;
  ((Buffer *)data)->busy = 0;
}

static const struct wl_buffer_listener buffer_listener = {
  .release = buffer_release,
};

static int create_buffer(Buffer *b) {
  int stride = sh.width * 4;
  size_t size = (size_t)stride * sh.height;
  int fd = memfd_create("wei-wayland", MFD_CLOEXEC);
  if (fd < 0) return -1;
  if (ftruncate(fd, (off_t)size) < 0) {
    close(fd);
    return -1;
  }
  uint8_t *data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (data == MAP_FAILED) {
    close(fd);
    return -1;
  }
  struct wl_shm_pool *pool = wl_shm_create_pool(sh.shm, fd, (int)size);
  struct wl_buffer *wlbuf = wl_shm_pool_create_buffer(pool, 0, sh.width, sh.height,
      stride, WL_SHM_FORMAT_ARGB8888);
  wl_shm_pool_destroy(pool);
  cairo_surface_t *surface = cairo_image_surface_create_for_data(data,
      CAIRO_FORMAT_ARGB32, sh.width, sh.height, stride);
  b->busy = 0;
  b->fd = fd;
  b->size = size;
  b->data = data;
  b->wlbuf = wlbuf;
  b->cairo_surface = surface;
  wl_buffer_add_listener(wlbuf, &buffer_listener, b);
  return 0;
}

static void destroy_buffer(Buffer *b) {
  if (!b->wlbuf) return;
  if (b->cairo_surface) cairo_surface_destroy(b->cairo_surface);
  wl_buffer_destroy(b->wlbuf);
  munmap(b->data, b->size);
  close(b->fd);
  memset(b, 0, sizeof(*b));
}

static void recreate_buffers(void) {
  for (int i = 0; i < BUFFER_COUNT; i++) {
    if (!sh.buffers[i].busy) destroy_buffer(&sh.buffers[i]);
  }
  for (int i = 0; i < BUFFER_COUNT; i++) {
    if (!sh.buffers[i].wlbuf) create_buffer(&sh.buffers[i]);
  }
}

static Buffer *pick_buffer(void) {
  for (int i = 0; i < BUFFER_COUNT; i++) {
    if (!sh.buffers[i].busy) return &sh.buffers[i];
  }
  return NULL;
}

static void draw_frame(int ack) {
  Buffer *b = pick_buffer();
  if (!b || !sh.surface) return;
  cairo_t *cr = cairo_create(b->cairo_surface);
  cairo_set_source_rgb(cr, 1, 1, 1);
  cairo_paint(cr);
  int clip_depth = 0;
  for (int i = 0; i < sh.ncmds; i++) {
    Cmd *c = &sh.cmds[i];
    if (c->kind == CMD_CLIP_PUSH) {
      cairo_save(cr);
      cairo_rectangle(cr, c->x, c->y, c->w, c->h);
      cairo_clip(cr);
      clip_depth++;
    } else if (c->kind == CMD_CLIP_POP) {
      if (clip_depth > 0) {
        cairo_restore(cr);
        clip_depth--;
      }
    } else if (c->kind == CMD_RECT) {
      rgba_from_argb(cr, c->color);
      if (c->radius > 0) rounded_rect(cr, c->x, c->y, c->w, c->h, c->radius);
      else cairo_rectangle(cr, c->x, c->y, c->w, c->h);
      cairo_fill(cr);
    } else if (c->kind == CMD_TEXT) {
      rgba_from_argb(cr, c->color);
      PangoLayout *layout = text_layout(cr, c->text ? c->text : "", c->size > 0 ? c->size : 13, c->bold, c->max_w);
      cairo_move_to(cr, c->x, c->y);
      pango_cairo_show_layout(cr, layout);
      g_object_unref(layout);
    }
  }
  while (clip_depth-- > 0) cairo_restore(cr);
  draw_input_overlay(cr);
  cairo_destroy(cr);
  cairo_surface_flush(b->cairo_surface);

  wl_surface_attach(sh.surface, b->wlbuf, 0, 0);
  wl_surface_damage_buffer(sh.surface, 0, 0, sh.width, sh.height);
  wl_surface_commit(sh.surface);
  wl_display_flush(sh.display);
  b->busy = 1;
  if (ack && sh.frame_seq > 0) deng_draw_ack(sh.frame_seq);
}

static void registry_global(void *data, struct wl_registry *registry, uint32_t name,
                            const char *interface, uint32_t version) {
  (void)data;
  (void)version;
  if (!strcmp(interface, wl_compositor_interface.name)) {
    sh.compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 4);
  } else if (!strcmp(interface, wl_shm_interface.name)) {
    sh.shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
  } else if (!strcmp(interface, xdg_wm_base_interface.name)) {
    sh.wm_base = wl_registry_bind(registry, name, &xdg_wm_base_interface, 1);
  } else if (!strcmp(interface, wl_seat_interface.name)) {
    sh.seat = wl_registry_bind(registry, name, &wl_seat_interface, 5);
  }
}

static void registry_remove(void *data, struct wl_registry *registry, uint32_t name) {
  (void)data; (void)registry; (void)name;
}

static const struct wl_registry_listener registry_listener = {
  .global = registry_global,
  .global_remove = registry_remove,
};

static void wm_ping(void *data, struct xdg_wm_base *base, uint32_t serial) {
  (void)data;
  xdg_wm_base_pong(base, serial);
}

static const struct xdg_wm_base_listener wm_listener = { .ping = wm_ping };

static void xdg_surface_configure(void *data, struct xdg_surface *surface, uint32_t serial) {
  (void)data;
  xdg_surface_ack_configure(surface, serial);
}

static const struct xdg_surface_listener xdg_surface_listener = {
  .configure = xdg_surface_configure,
};

static void toplevel_configure(void *data, struct xdg_toplevel *toplevel,
                               int32_t width, int32_t height, struct wl_array *states) {
  (void)data; (void)toplevel; (void)states;
  if (width > 0 && height > 0 && (width != sh.width || height != sh.height)) {
    sh.width = width;
    sh.height = height;
    recreate_buffers();
  }
}

static void toplevel_close(void *data, struct xdg_toplevel *toplevel) {
  (void)data; (void)toplevel;
  sh.open = 0;
}

static const struct xdg_toplevel_listener toplevel_listener = {
  .configure = toplevel_configure,
  .close = toplevel_close,
};

static void pointer_enter(void *data, struct wl_pointer *pointer, uint32_t serial,
                          struct wl_surface *surface, wl_fixed_t x, wl_fixed_t y) {
  (void)data; (void)pointer; (void)serial; (void)surface;
  sh.pointer_x = wl_fixed_to_double(x);
  sh.pointer_y = wl_fixed_to_double(y);
}

static void pointer_leave(void *data, struct wl_pointer *pointer, uint32_t serial,
                          struct wl_surface *surface) {
  (void)data; (void)pointer; (void)serial; (void)surface;
}

static void pointer_motion(void *data, struct wl_pointer *pointer, uint32_t time,
                           wl_fixed_t x, wl_fixed_t y) {
  (void)data; (void)pointer; (void)time;
  sh.pointer_x = wl_fixed_to_double(x);
  sh.pointer_y = wl_fixed_to_double(y);
}

static void pointer_button(void *data, struct wl_pointer *pointer, uint32_t serial,
                           uint32_t time, uint32_t button, uint32_t state) {
  (void)data; (void)pointer; (void)serial; (void)time;
  if (button != BTN_LEFT || state != WL_POINTER_BUTTON_STATE_PRESSED) return;
  if (inside_input(sh.pointer_x, sh.pointer_y)) {
    if (!sh.input_active) {
      sh.input_active = 1;
      deng_input_focused();
    }
  } else {
    sh.input_active = 0;
    deng_tap(sh.pointer_x, sh.pointer_y);
  }
}

static void pointer_axis(void *data, struct wl_pointer *pointer, uint32_t time,
                         uint32_t axis, wl_fixed_t value) {
  (void)data; (void)pointer; (void)time;
  if (axis == WL_POINTER_AXIS_VERTICAL_SCROLL) {
    deng_wheel(sh.pointer_x, sh.pointer_y, -wl_fixed_to_double(value));
  }
}


static void pointer_frame(void *data, struct wl_pointer *pointer) {
  (void)data; (void)pointer;
}

static void pointer_axis_source(void *data, struct wl_pointer *pointer, uint32_t axis_source) {
  (void)data; (void)pointer; (void)axis_source;
}

static void pointer_axis_stop(void *data, struct wl_pointer *pointer, uint32_t time, uint32_t axis) {
  (void)data; (void)pointer; (void)time; (void)axis;
}

static void pointer_axis_discrete(void *data, struct wl_pointer *pointer, uint32_t axis, int32_t discrete) {
  (void)data; (void)pointer; (void)axis; (void)discrete;
}

static const struct wl_pointer_listener pointer_listener = {
  .enter = pointer_enter,
  .leave = pointer_leave,
  .motion = pointer_motion,
  .button = pointer_button,
  .axis = pointer_axis,
  .frame = pointer_frame,
  .axis_source = pointer_axis_source,
  .axis_stop = pointer_axis_stop,
  .axis_discrete = pointer_axis_discrete,
};

static void keyboard_keymap(void *data, struct wl_keyboard *keyboard, uint32_t format,
                            int32_t fd, uint32_t size) {
  (void)data; (void)keyboard;
  if (format != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) {
    close(fd);
    return;
  }
  char *map = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
  if (map != MAP_FAILED) {
    if (sh.xkb_keymap) xkb_keymap_unref(sh.xkb_keymap);
    if (sh.xkb_state) xkb_state_unref(sh.xkb_state);
    sh.xkb_keymap = xkb_keymap_new_from_string(sh.xkb_context, map,
        XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (sh.xkb_keymap) sh.xkb_state = xkb_state_new(sh.xkb_keymap);
    munmap(map, size);
  }
  close(fd);
}

static void keyboard_enter(void *data, struct wl_keyboard *keyboard, uint32_t serial,
                           struct wl_surface *surface, struct wl_array *keys) {
  (void)data; (void)keyboard; (void)serial; (void)surface; (void)keys;
}

static void keyboard_leave(void *data, struct wl_keyboard *keyboard, uint32_t serial,
                           struct wl_surface *surface) {
  (void)data; (void)keyboard; (void)serial; (void)surface;
  sh.input_active = 0;
}

static void keyboard_key(void *data, struct wl_keyboard *keyboard, uint32_t serial,
                         uint32_t time, uint32_t key, uint32_t state) {
  (void)data; (void)keyboard; (void)serial; (void)time;
  if (!sh.xkb_state) return;
  xkb_keycode_t keycode = key + 8;
  xkb_keysym_t sym = xkb_state_key_get_one_sym(sh.xkb_state, keycode);
  if (state == WL_KEYBOARD_KEY_STATE_PRESSED) {
    if (sym == XKB_KEY_Escape) {
      send_mb_key("escape");
    } else if (sym == XKB_KEY_Return || sym == XKB_KEY_KP_Enter) {
      xkb_mod_mask_t shift = xkb_state_mod_name_is_active(sh.xkb_state, XKB_MOD_NAME_SHIFT, XKB_STATE_MODS_EFFECTIVE);
      xkb_mod_mask_t ctrl = xkb_state_mod_name_is_active(sh.xkb_state, XKB_MOD_NAME_CTRL, XKB_STATE_MODS_EFFECTIVE);
      if (shift) send_mb_key("shift+enter");
      else if (ctrl) send_mb_key("cmd+enter");
      else deng_submit();
    } else if (sym == XKB_KEY_BackSpace) {
      backspace_input();
    } else {
      char buf[32] = {0};
      int n = xkb_state_key_get_utf8(sh.xkb_state, keycode, buf, sizeof(buf) - 1);
      xkb_mod_mask_t ctrl = xkb_state_mod_name_is_active(sh.xkb_state, XKB_MOD_NAME_CTRL, XKB_STATE_MODS_EFFECTIVE);
      if (n > 0 && (unsigned char)buf[0] >= 32 && !ctrl) {
        if (!sh.input_active) {
          sh.input_active = 1;
          deng_input_focused();
        }
        append_input_bytes(buf, n);
      }
    }
  }
  xkb_state_update_key(sh.xkb_state, keycode,
      state == WL_KEYBOARD_KEY_STATE_PRESSED ? XKB_KEY_DOWN : XKB_KEY_UP);
}

static void keyboard_modifiers(void *data, struct wl_keyboard *keyboard, uint32_t serial,
                               uint32_t depressed, uint32_t latched, uint32_t locked,
                               uint32_t group) {
  (void)data; (void)keyboard; (void)serial;
  if (sh.xkb_state) xkb_state_update_mask(sh.xkb_state, depressed, latched, locked, 0, 0, group);
}

static void keyboard_repeat_info(void *data, struct wl_keyboard *keyboard, int32_t rate, int32_t delay) {
  (void)data; (void)keyboard; (void)rate; (void)delay;
}

static const struct wl_keyboard_listener keyboard_listener = {
  .keymap = keyboard_keymap,
  .enter = keyboard_enter,
  .leave = keyboard_leave,
  .key = keyboard_key,
  .modifiers = keyboard_modifiers,
  .repeat_info = keyboard_repeat_info,
};

static void seat_capabilities(void *data, struct wl_seat *seat, uint32_t capabilities) {
  (void)data;
  if ((capabilities & WL_SEAT_CAPABILITY_POINTER) && !sh.pointer) {
    sh.pointer = wl_seat_get_pointer(seat);
    wl_pointer_add_listener(sh.pointer, &pointer_listener, NULL);
  }
  if ((capabilities & WL_SEAT_CAPABILITY_KEYBOARD) && !sh.keyboard) {
    sh.keyboard = wl_seat_get_keyboard(seat);
    wl_keyboard_add_listener(sh.keyboard, &keyboard_listener, NULL);
  }
}

static void seat_name(void *data, struct wl_seat *seat, const char *name) {
  (void)data; (void)seat; (void)name;
}

static const struct wl_seat_listener seat_listener = {
  .capabilities = seat_capabilities,
  .name = seat_name,
};

int32_t wei_shell_init(void) {
  sh.width = 520;
  sh.height = 680;
  sh.open = 1;
  sh.xkb_context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
  sh.display = wl_display_connect(NULL);
  if (!sh.display) return 1;
  sh.registry = wl_display_get_registry(sh.display);
  wl_registry_add_listener(sh.registry, &registry_listener, NULL);
  wl_display_roundtrip(sh.display);
  if (!sh.compositor || !sh.shm || !sh.wm_base) return 1;
  xdg_wm_base_add_listener(sh.wm_base, &wm_listener, NULL);
  if (sh.seat) wl_seat_add_listener(sh.seat, &seat_listener, NULL);
  sh.surface = wl_compositor_create_surface(sh.compositor);
  sh.xdg_surface = xdg_wm_base_get_xdg_surface(sh.wm_base, sh.surface);
  xdg_surface_add_listener(sh.xdg_surface, &xdg_surface_listener, NULL);
  sh.toplevel = xdg_surface_get_toplevel(sh.xdg_surface);
  xdg_toplevel_add_listener(sh.toplevel, &toplevel_listener, NULL);
  xdg_toplevel_set_title(sh.toplevel, "Wei Wayland");
  wl_surface_commit(sh.surface);
  wl_display_roundtrip(sh.display);
  for (int i = 0; i < BUFFER_COUNT; i++) create_buffer(&sh.buffers[i]);
  wl_display_roundtrip(sh.display);
  return 0;
}

int32_t wei_shell_poll(int32_t timeout_ms) {
  if (!sh.open) return 1;
  int capped = timeout_ms >= 0 && timeout_ms < 20 ? timeout_ms : 20;
  long long deadline = monotonic_ms() + capped;
  int fd = wl_display_get_fd(sh.display);
  while (monotonic_ms() < deadline) {
    wl_display_dispatch_pending(sh.display);
    wl_display_flush(sh.display);
    if (!sh.open) return 1;
    long long remain = deadline - monotonic_ms();
    if (remain <= 0) break;
    fd_set rfds;
    FD_ZERO(&rfds);
    FD_SET(fd, &rfds);
    struct timeval tv;
    tv.tv_sec = 0;
    tv.tv_usec = remain > 2 ? 2000 : (suseconds_t)remain * 1000;
    int ready = select(fd + 1, &rfds, NULL, NULL, &tv);
    if (ready > 0) {
      if (wl_display_dispatch(sh.display) < 0) return 1;
    }
  }
  wl_display_dispatch_pending(sh.display);
  if (deng_dirty()) {
    pull_frame();
    draw_frame(1);
  }
  return 0;
}

void wei_shell_wakeup(void) {
  // Poll is capped at 20 ms, same as the X11 spike. Production should use
  // eventfd/pipe integration so streaming updates do not wait for the cap.
}

void wei_shell_terminate(void) {
  sh.open = 0;
}

int64_t deng_measure_text(uint16_t *text_value, double size, int bold, double max_w) {
  int len = mb_len(text_value);
  char *utf8 = utf16_to_utf8(text_value, len);
  if (!utf8) return 0;
  cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 1, 1);
  cairo_t *cr = cairo_create(surface);
  PangoLayout *layout = text_layout(cr, utf8, size, bold, max_w > 0 ? max_w : -1);
  int w = 0, h = 0;
  pango_layout_get_pixel_size(layout, &w, &h);
  if (len == 0) h = (int)(size * 1.4 + 0.5);
  g_object_unref(layout);
  cairo_destroy(cr);
  cairo_surface_destroy(surface);
  free(utf8);
  int64_t wi = (int64_t)(w * 64) & 0xffffffff;
  int64_t hi = (int64_t)(h * 64) & 0xffffffff;
  return (wi << 32) | hi;
}

int main(void) {
  moonbit_init();
  return wei_run();
}
