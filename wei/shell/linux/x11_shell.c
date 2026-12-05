// Minimal Linux X11 shell spike for Wei/Deng.
// X11 owns only the window/event pump; shared code owns display-list parsing,
// Cairo/Pango drawing and text measurement.

#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>
#include <cairo/cairo-xlib.h>
#include <time.h>
#include <unistd.h>
#include <sys/select.h>
#include <locale.h>

#include "linux_shell_common.h"

typedef struct {
  Display *dpy;
  int screen;
  Window win;
  Atom wm_delete;
  cairo_surface_t *surface;
  cairo_surface_t *back;
  int width, height;
  int open;
  Cmd cmds[MAX_COMMANDS];
  int ncmds;
  int64_t frame_seq;
  InputSpec input;
  char input_text[INPUT_CAP];
  int input_active;
  Atom clipboard;
  Atom utf8_string;
  Atom paste_prop;
  int paste_pending;
  XIM im;
  XIC ic;
} Shell;

static Shell sh = {0};

#include "linux_shell_common_impl.h"

static void ensure_back_buffer(void) {
  if (sh.back) cairo_surface_destroy(sh.back);
  sh.back = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, sh.width, sh.height);
}

static int draw_frame(int ack) {
  if (!sh.surface || !sh.back) return 0;
  cairo_t *cr = cairo_create(sh.back);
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
  draw_perf_hud(cr);
  cairo_destroy(cr);
  // Present one complete frame. Clear/text drawing must never be visible
  // piecemeal on the window; scrolling otherwise flashes white between frames.
  cairo_t *out = cairo_create(sh.surface);
  cairo_set_source_surface(out, sh.back, 0, 0);
  cairo_paint(out);
  cairo_destroy(out);
  XFlush(sh.dpy);
  if (ack && sh.frame_seq > 0) deng_draw_ack(sh.frame_seq);
  return 1;
}


static int utf8_from_keysym(KeySym ks, char *out) {
  // X11 represents Unicode as keysym 0x01000000 | codepoint. XLookupString
  // often drops those without an input method, but the keysym itself is still
  // faithful evidence for direct Unicode key input (including synthetic keys).
  unsigned long cp = 0;
  if ((ks & 0xff000000UL) == 0x01000000UL) cp = ks & 0x00ffffffUL;
  else if (ks >= 0x20 && ks <= 0x7e) cp = ks;
  else if (ks >= 0xa0 && ks <= 0xff) cp = ks;
  if (cp == 0 || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) return 0;
  if (cp < 0x80) {
    out[0] = (char)cp;
    return 1;
  }
  if (cp < 0x800) {
    out[0] = (char)(0xc0 | (cp >> 6));
    out[1] = (char)(0x80 | (cp & 0x3f));
    return 2;
  }
  if (cp < 0x10000) {
    out[0] = (char)(0xe0 | (cp >> 12));
    out[1] = (char)(0x80 | ((cp >> 6) & 0x3f));
    out[2] = (char)(0x80 | (cp & 0x3f));
    return 3;
  }
  out[0] = (char)(0xf0 | (cp >> 18));
  out[1] = (char)(0x80 | ((cp >> 12) & 0x3f));
  out[2] = (char)(0x80 | ((cp >> 6) & 0x3f));
  out[3] = (char)(0x80 | (cp & 0x3f));
  return 4;
}


static void request_paste(void) {
  if (sh.paste_pending) return;
  sh.paste_pending = 1;
  XConvertSelection(sh.dpy, sh.clipboard, sh.utf8_string, sh.paste_prop,
                    sh.win, CurrentTime);
  XFlush(sh.dpy);
}

static void receive_paste(XSelectionEvent *ev) {
  sh.paste_pending = 0;
  if (ev->property == None) return;
  Atom actual_type = None;
  int actual_format = 0;
  unsigned long nitems = 0, bytes_after = 0;
  unsigned char *data = NULL;
  if (XGetWindowProperty(sh.dpy, sh.win, sh.paste_prop, 0, INPUT_CAP - 1,
                         True, AnyPropertyType, &actual_type, &actual_format,
                         &nitems, &bytes_after, &data) == Success && data) {
    if (actual_format == 8 && nitems > 0) {
      if (!sh.input_active) {
        sh.input_active = 1;
        deng_input_focused();
      }
      append_input_bytes((const char *)data, (int)nitems);
    }
    XFree(data);
  }
}

static void process_event(XEvent *ev) {
  // Input methods own the key stream before the application does. Without
  // filtering here XIM connects but every key bypasses the composer.
  if (XFilterEvent(ev, None)) return;
  switch (ev->type) {
    case Expose:
      (void)draw_frame(0);
      break;
    case ConfigureNotify:
      if (sh.width != ev->xconfigure.width || sh.height != ev->xconfigure.height) {
        sh.width = ev->xconfigure.width;
        sh.height = ev->xconfigure.height;
        if (sh.surface) cairo_xlib_surface_set_size(sh.surface, sh.width, sh.height);
        ensure_back_buffer();
        deng_resize(sh.width, sh.height);
      }
      break;
    case ButtonPress:
      if (ev->xbutton.button == Button4 || ev->xbutton.button == Button5) {
        double dy = ev->xbutton.button == Button4 ? -20.0 : 20.0;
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
      int n = 0;
      if (sh.ic) {
        Status lookup_status = 0;
        n = Xutf8LookupString(sh.ic, &ev->xkey, buf, sizeof(buf) - 1, &ks,
                              &lookup_status);
        if (lookup_status == XLookupKeySym) n = 0;
      } else {
        n = XLookupString(&ev->xkey, buf, sizeof(buf), &ks, NULL);
      }
      if ((ev->xkey.state & ControlMask) && (ks == XK_k || ks == XK_K)) {
        send_mb_key("cmd+k");
      } else if ((ev->xkey.state & ControlMask) && (ks == XK_v || ks == XK_V)) {
        request_paste();
      } else if ((ev->xkey.state & ShiftMask) && ks == XK_Insert) {
        request_paste();
      } else if (ks == XK_Escape) {
        send_mb_key("escape");
      } else if (ks == XK_Return || ks == XK_KP_Enter) {
        if (ev->xkey.state & ShiftMask) send_mb_key("shift+enter");
        else if (ev->xkey.state & ControlMask) send_mb_key("cmd+enter");
        else deng_submit();
      } else if (ks == XK_BackSpace) {
        backspace_input();
      } else if (!(ev->xkey.state & ControlMask)) {
        char utf8[8] = {0};
        int len = 0;
        if (n > 0 && (unsigned char)buf[0] >= 32) {
          memcpy(utf8, buf, n < (int)sizeof(utf8) - 1 ? n : (int)sizeof(utf8) - 1);
          len = strlen(utf8);
        } else {
          len = utf8_from_keysym(ks, utf8);
        }
        if (len > 0) {
          if (!sh.input_active) {
            sh.input_active = 1;
            deng_input_focused();
          }
          append_input_bytes(utf8, len);
        }
      }
      break;
    }
    case SelectionNotify:
      if (ev->xselection.selection == sh.clipboard &&
          ev->xselection.requestor == sh.win) {
        receive_paste(&ev->xselection);
      }
      break;
    case FocusIn:
      if (sh.ic) XSetICFocus(sh.ic);
      break;
    case FocusOut:
      if (sh.ic) XUnsetICFocus(sh.ic);
      break;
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
  sh.clipboard = XInternAtom(sh.dpy, "CLIPBOARD", False);
  sh.utf8_string = XInternAtom(sh.dpy, "UTF8_STRING", False);
  sh.paste_prop = XInternAtom(sh.dpy, "WEI_PASTE", False);
  sh.wm_delete = XInternAtom(sh.dpy, "WM_DELETE_WINDOW", False);
  XSetWMProtocols(sh.dpy, sh.win, &sh.wm_delete, 1);
  // XIM discovery is locale-dependent. Without these two calls XOpenIM
  // ignores XMODIFIERS on a stock Xlib client and input methods never attach.
  setlocale(LC_ALL, "");
  XSetLocaleModifiers("");
  sh.im = XOpenIM(sh.dpy, NULL, NULL, NULL);
  if (sh.im) {
    sh.ic = XCreateIC(sh.im, XNInputStyle,
                      XIMPreeditNothing | XIMStatusNothing, XNClientWindow,
                      sh.win, XNFocusWindow, sh.win, NULL);
  }
  if (getenv("WEI_DEBUG_INPUT")) {
    fprintf(stderr, "input-method im=%p ic=%p\n", (void *)sh.im, (void *)sh.ic);
  }
  XMapWindow(sh.dpy, sh.win);
  sh.surface = cairo_xlib_surface_create(sh.dpy, sh.win, DefaultVisual(sh.dpy, sh.screen), sh.width, sh.height);
  ensure_back_buffer();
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
    perf_pull_begin();
    pull_frame();
    perf_pull_end(sh.width, sh.height, sh.ncmds);
    perf_draw_begin();
    if (draw_frame(1)) perf_draw_success(0);
    else perf_draw_skip();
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

int main(void) {
  moonbit_init();
  return wei_run();
}
