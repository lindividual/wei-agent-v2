// Minimal Linux X11 shell spike for Wei/Deng.
//
// Ownership mirrors the macOS shell: X11/Cairo/Pango own only the window,
// pixels, text and input; MoonBit owns semantics, layout and hit testing.
// This is intentionally narrow: no IME, no clipboard, no accessibility yet.

#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>
#include <cairo/cairo-xlib.h>
#include <pango/pangocairo.h>
#include <cjson/cJSON.h>
#include <moonbit.h>

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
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
  Display *dpy;
  int screen;
  Window win;
  Atom wm_delete;
  cairo_surface_t *surface;
  int width, height;
  int open;
  Cmd cmds[MAX_COMMANDS];
  int ncmds;
  int64_t frame_seq;
  InputSpec input;
  char input_text[INPUT_CAP];
  int input_active;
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

static void draw_frame(int ack) {
  if (!sh.surface) return;
  cairo_t *cr = cairo_create(sh.surface);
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
  XFlush(sh.dpy);
  if (ack && sh.frame_seq > 0) deng_draw_ack(sh.frame_seq);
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

static void process_event(XEvent *ev) {
  switch (ev->type) {
    case Expose:
      draw_frame(0);
      break;
    case ConfigureNotify:
      sh.width = ev->xconfigure.width;
      sh.height = ev->xconfigure.height;
      if (sh.surface) cairo_xlib_surface_set_size(sh.surface, sh.width, sh.height);
      break;
    case ButtonPress:
      if (ev->xbutton.button == Button4 || ev->xbutton.button == Button5) {
        double dy = ev->xbutton.button == Button4 ? 20.0 : -20.0;
        deng_wheel(ev->xbutton.x, ev->xbutton.y, dy);
      } else if (inside_input(ev->xbutton.x, ev->xbutton.y)) {
        if (!sh.input_active) {
          sh.input_active = 1;
          deng_input_focused();
        }
      } else {
        sh.input_active = 0;
        deng_tap(ev->xbutton.x, ev->xbutton.y);
      }
      break;
    case KeyPress: {
      char buf[32] = {0};
      KeySym ks = 0;
      int n = XLookupString(&ev->xkey, buf, sizeof(buf), &ks, NULL);
      if (ks == XK_Escape) {
        send_mb_key("escape");
      } else if (ks == XK_Return || ks == XK_KP_Enter) {
        if (ev->xkey.state & ShiftMask) send_mb_key("shift+enter");
        else if (ev->xkey.state & ControlMask) send_mb_key("cmd+enter");
        else deng_submit();
      } else if (ks == XK_BackSpace) {
        backspace_input();
      } else if (n > 0 && (unsigned char)buf[0] >= 32 && !(ev->xkey.state & ControlMask)) {
        if (!sh.input_active) {
          sh.input_active = 1;
          deng_input_focused();
        }
        append_input_bytes(buf, n);
      }
      break;
    }
    case ClientMessage:
      if ((Atom)ev->xclient.data.l[0] == sh.wm_delete) sh.open = 0;
      break;
    default:
      break;
  }
}

int32_t wei_shell_init(void) {
  sh.width = 520;
  sh.height = 680;
  sh.open = 1;
  sh.dpy = XOpenDisplay(NULL);
  if (!sh.dpy) return 1;
  sh.screen = DefaultScreen(sh.dpy);
  sh.win = XCreateSimpleWindow(sh.dpy, RootWindow(sh.dpy, sh.screen), 100, 100,
                               sh.width, sh.height, 0,
                               BlackPixel(sh.dpy, sh.screen), WhitePixel(sh.dpy, sh.screen));
  XStoreName(sh.dpy, sh.win, "Wei");
  XSelectInput(sh.dpy, sh.win, ExposureMask | KeyPressMask | ButtonPressMask |
               StructureNotifyMask | FocusChangeMask);
  sh.wm_delete = XInternAtom(sh.dpy, "WM_DELETE_WINDOW", False);
  XSetWMProtocols(sh.dpy, sh.win, &sh.wm_delete, 1);
  XMapWindow(sh.dpy, sh.win);
  sh.surface = cairo_xlib_surface_create(sh.dpy, sh.win, DefaultVisual(sh.dpy, sh.screen), sh.width, sh.height);
  XFlush(sh.dpy);
  return 0;
}

int32_t wei_shell_poll(int32_t timeout_ms) {
  if (!sh.open) return 1;
  int capped = timeout_ms >= 0 && timeout_ms < 20 ? timeout_ms : 20;
  long long deadline = monotonic_ms() + capped;
  int fd = ConnectionNumber(sh.dpy);
  while (monotonic_ms() < deadline) {
    while (XPending(sh.dpy)) {
      XEvent ev;
      XNextEvent(sh.dpy, &ev);
      process_event(&ev);
    }
    if (!sh.open) return 1;
    long long remain = deadline - monotonic_ms();
    if (remain <= 0) break;
    fd_set rfds;
    FD_ZERO(&rfds);
    FD_SET(fd, &rfds);
    struct timeval tv;
    tv.tv_sec = 0;
    tv.tv_usec = remain > 2 ? 2000 : (suseconds_t)remain * 1000;
    select(fd + 1, &rfds, NULL, NULL, &tv);
  }
  if (deng_dirty()) {
    pull_frame();
    draw_frame(1);
  }
  return 0;
}

void wei_shell_wakeup(void) {
  // Poll is capped at 20 ms, as on macOS. A pipe/runloop-source wakeup is the
  // production refinement; this spike keeps wakeup effect-free and nonblocking.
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
