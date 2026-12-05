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
#include <fcntl.h>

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
  MotionSpec motions[MAX_MOTIONS];
  int nmotions;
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
  int wake_pipe[2];
} Shell;

static Shell sh = { .wake_pipe = {-1, -1} };

#include "linux_shell_common_impl.h"

static void ensure_back_buffer(void) {
  if (sh.back) cairo_surface_destroy(sh.back);
  sh.back = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, sh.width, sh.height);
}

static int cmd_may_intersect(cairo_t *cr, Cmd *c, double x, double y, double w, double h) {
  if (c->kind == CMD_RECT) {
    return c->x < x + w && c->x + c->w > x && c->y < y + h && c->y + c->h > y;
  }
  if (c->kind != CMD_TEXT) return 1;
  PangoLayout *layout = text_layout(cr, c->text ? c->text : "", c->size > 0 ? c->size : 13, c->bold, c->max_w);
  int tw = 0, th = 0;
  pango_layout_get_pixel_size(layout, &tw, &th);
  if (th <= 0) th = (int)((c->size > 0 ? c->size : 13) * 1.5);
  return c->x < x + w && c->x + tw > x && c->y < y + h && c->y + th > y;
}

static int cmd_in_damage(cairo_t *cr, Cmd *c,
                         double x1, double y1, double w1, double h1,
                         double x2, double y2, double w2, double h2) {
  return cmd_may_intersect(cr, c, x1, y1, w1, h1) ||
         (w2 > 0 && h2 > 0 && cmd_may_intersect(cr, c, x2, y2, w2, h2));
}

static void draw_commands(cairo_t *cr,
                          double damage_x, double damage_y, double damage_w, double damage_h,
                          double damage2_x, double damage2_y, double damage2_w, double damage2_h) {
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
      if (!cmd_in_damage(cr, c, damage_x, damage_y, damage_w, damage_h,
                         damage2_x, damage2_y, damage2_w, damage2_h)) continue;
      rgba_from_argb(cr, c->color);
      if (c->radius > 0) rounded_rect(cr, c->x, c->y, c->w, c->h, c->radius);
      else cairo_rectangle(cr, c->x, c->y, c->w, c->h);
      cairo_fill(cr);
    } else if (c->kind == CMD_TEXT) {
      if (!cmd_in_damage(cr, c, damage_x, damage_y, damage_w, damage_h,
                         damage2_x, damage2_y, damage2_w, damage2_h)) continue;
      rgba_from_argb(cr, c->color);
      PangoLayout *layout = text_layout(cr, c->text ? c->text : "", c->size > 0 ? c->size : 13, c->bold, c->max_w);
      cairo_move_to(cr, c->x, c->y);
      pango_cairo_show_layout(cr, layout);
    }
  }
  while (clip_depth-- > 0) cairo_restore(cr);
}

static int integral_double(double value) {
  long long as_int = (long long)value;
  return (double)as_int == value;
}

static int usable_motion(MotionSpec *m) {
  if (sh.nmotions != 1) return 0;
  if (m->w <= 0 || m->h <= 0 || m->dy == 0) return 0;
  if (!integral_double(m->x) || !integral_double(m->y) ||
      !integral_double(m->w) || !integral_double(m->h) ||
      !integral_double(m->dy)) return 0;
  if (m->dy >= m->h || m->dy <= -m->h) return 0;
  if (m->x < 0 || m->y < 0 || m->x + m->w > sh.width || m->y + m->h > sh.height) return 0;
  // The HUD is painted after the scrolling content; copying the backing store
  // would otherwise move the HUD pixels as if they were list content.
  return !perf.hud;
}

static void present_region(double x, double y, double w, double h) {
  cairo_t *out = cairo_create(sh.surface);
  cairo_rectangle(out, x, y, w, h);
  cairo_clip(out);
  cairo_set_source_surface(out, sh.back, 0, 0);
  cairo_paint(out);
  cairo_destroy(out);
}

static int draw_frame(int ack) {
  if (!sh.surface || !sh.back) return 0;
  MotionSpec *motion = sh.nmotions ? &sh.motions[0] : NULL;
  int use_motion = motion && usable_motion(motion);
  cairo_t *cr = cairo_create(sh.back);
  if (use_motion) {
    // Move retained pixels directly in the image back buffer. Cairo surface
    // copies allocate and rasterize a temporary viewport; this integer scroll
    // translation is exactly the retained-pixels move the damage metadata
    // describes, so row-wise memmove is both simpler and much cheaper.
    cairo_surface_flush(sh.back);
    unsigned char *pixels = cairo_image_surface_get_data(sh.back);
    int stride = cairo_image_surface_get_stride(sh.back);
    int mx = (int)motion->x;
    int my = (int)motion->y;
    int mw = (int)motion->w;
    int mh = (int)motion->h;
    int dy = (int)motion->dy;
    int rows = mh - (dy < 0 ? -dy : dy);
    size_t row_bytes = (size_t)mw * 4;
    if (dy > 0) {
      for (int row = rows - 1; row >= 0; row--) {
        memmove(pixels + (my + row + dy) * stride + mx * 4,
                pixels + (my + row) * stride + mx * 4,
                row_bytes);
      }
    } else {
      // Moving up: destination row N comes from source row N - dy.
      // (dy is negative, so the source is lower in the old viewport.)
      for (int row = 0; row < rows; row++) {
        memmove(pixels + (my + row) * stride + mx * 4,
                pixels + (my + row - dy) * stride + mx * 4,
                row_bytes);
      }
    }
    cairo_surface_mark_dirty(sh.back);

    // The exposed strip is replayed from the complete current display list,
    // preserving painter order without repainting unchanged content.
    double exposed_y = motion->dy < 0 ? motion->y + motion->h + motion->dy : motion->y;
    double exposed_h = motion->dy < 0 ? -motion->dy : motion->dy;
    cairo_save(cr);
    double edge_w = motion->w < 12 ? motion->w : 12;
    double edge_x = motion->x + motion->w - edge_w;
    cairo_rectangle(cr, motion->x, exposed_y, motion->w, exposed_h);
    // The scroll indicator is fixed in viewport coordinates rather than
    // translated with the content. Repaint that narrow strip as damage too.
    cairo_rectangle(cr, edge_x, motion->y, edge_w, motion->h);
    cairo_clip(cr);
    cairo_set_source_rgb(cr, 1, 1, 1);
    cairo_paint(cr);
    draw_commands(cr,
                  motion->x, exposed_y, motion->w, exposed_h,
                  edge_x, motion->y, edge_w, motion->h);
    cairo_restore(cr);
  } else {
    cairo_set_source_rgb(cr, 1, 1, 1);
    cairo_paint(cr);
    draw_commands(cr, 0, 0, sh.width, sh.height, 0, 0, 0, 0);
  }
  draw_input_overlay(cr);
  draw_perf_hud(cr);
  cairo_destroy(cr);
  double raster_end_ms = monotonic_ms_f();
  perf.last_raster_ms = raster_end_ms - perf.draw_start_ms;
  // Present one complete frame region. Clear/text drawing must never be
  // visible piecemeal on the window; scrolling otherwise flashes white.
  if (use_motion) {
    perf.motion_frames++;
    sh.nmotions = 0;
    present_region(motion->x, motion->y, motion->w, motion->h);
  } else {
    sh.nmotions = 0;
    present_region(0, 0, sh.width, sh.height);
  }
  XFlush(sh.dpy);
  perf.last_present_ms = monotonic_ms_f() - raster_end_ms;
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
  if (pipe(sh.wake_pipe) == 0) {
    fcntl(sh.wake_pipe[0], F_SETFL, O_NONBLOCK);
    fcntl(sh.wake_pipe[1], F_SETFL, O_NONBLOCK);
  }
  sh.surface = cairo_xlib_surface_create(sh.dpy, sh.win, DefaultVisual(sh.dpy, sh.screen), sh.width, sh.height);
  ensure_back_buffer();
  XFlush(sh.dpy);
  return 0;
}

static void draw_if_dirty(void) {
  if (!deng_dirty()) return;
  perf_pull_begin();
  pull_frame();
  perf_pull_end(sh.width, sh.height, sh.ncmds);
  perf_draw_begin();
  if (draw_frame(1)) perf_draw_success(0);
  else perf_draw_skip();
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
    // Draw inside the event-loop slice rather than only after poll returns.
    // Checking only at the end imposed the 20ms poll cap on every frame and
    // made even a sub-millisecond renderer commit at roughly 50fps.
    draw_if_dirty();
    long long remain = deadline - monotonic_ms();
    if (remain <= 0) break;
    fd_set rfds;
    FD_ZERO(&rfds);
    FD_SET(fd, &rfds);
    int maxfd = fd;
    if (sh.wake_pipe[0] >= 0) {
      FD_SET(sh.wake_pipe[0], &rfds);
      if (sh.wake_pipe[0] > maxfd) maxfd = sh.wake_pipe[0];
    }
    struct timeval tv;
    tv.tv_sec = 0;
    tv.tv_usec = remain > 2 ? 2000 : (suseconds_t)remain * 1000;
    select(maxfd + 1, &rfds, NULL, NULL, &tv);
    if (sh.wake_pipe[0] >= 0 && FD_ISSET(sh.wake_pipe[0], &rfds)) {
      char wake_buf[64];
      while (read(sh.wake_pipe[0], wake_buf, sizeof(wake_buf)) > 0) {}
      // Return control to the async runtime so it can run the socket/timer
      // work that requested the wakeup. Merely waking Xlib's select and then
      // continuing to the original deadline still leaves input queued for up
      // to 20ms because the runtime never gets a chance to execute it.
      break;
    }
  }
  draw_if_dirty();
  return 0;
}

void wei_shell_wakeup(void) {
  // The async runtime calls this from its waiting thread when non-X11 work
  // (timers, streaming sockets, debug bridge input) becomes runnable. Wake
  // the select immediately; otherwise input can wait for the 20ms poll cap.
  if (sh.wake_pipe[1] >= 0) {
    char byte = 1;
    ssize_t ignored = write(sh.wake_pipe[1], &byte, 1);
    (void)ignored;
  }
}

void wei_shell_terminate(void) {
  sh.open = 0;
}

int main(void) {
  moonbit_init();
  return wei_run();
}
