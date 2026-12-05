// Minimal native Wayland shell spike for Wei/Deng.
// Wayland owns only the window/event pump; shared code owns display-list parsing,
// Cairo/Pango drawing and text measurement.

#define _GNU_SOURCE
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include <linux/input-event-codes.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/select.h>

#include "linux_shell_common.h"
#include "xdg-shell-client-protocol.h"

#define BUFFER_COUNT 3

typedef struct {
  int busy;
  int width;
  int height;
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
  int redraw_needed;
  Cmd cmds[MAX_COMMANDS];
  int ncmds;
  MotionSpec motions[MAX_MOTIONS];
  int nmotions;
  int64_t frame_seq;
  InputSpec input;
  char input_text[INPUT_CAP];
  int input_active;
  double pointer_x, pointer_y;
  int wake_pipe[2];
} Shell;

static Shell sh = { .wake_pipe = {-1, -1} };

#include "linux_shell_common_impl.h"

static void destroy_buffer(Buffer *b);

static void buffer_release(void *data, struct wl_buffer *wl_buffer) {
  (void)wl_buffer;
  Buffer *b = (Buffer *)data;
  b->busy = 0;
  if (b->width != sh.width || b->height != sh.height) destroy_buffer(b);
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
  b->width = sh.width;
  b->height = sh.height;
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
    Buffer *b = &sh.buffers[i];
    if (!b->busy && b->wlbuf && b->width == sh.width && b->height == sh.height) return b;
  }
  recreate_buffers();
  for (int i = 0; i < BUFFER_COUNT; i++) {
    Buffer *b = &sh.buffers[i];
    if (!b->busy && b->wlbuf && b->width == sh.width && b->height == sh.height) return b;
  }
  return NULL;
}

static int draw_frame(int ack) {
  Buffer *b = pick_buffer();
  if (!b || !sh.surface) return 0;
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
    }
  }
  while (clip_depth-- > 0) cairo_restore(cr);
  draw_input_overlay(cr);
  draw_perf_hud(cr);
  cairo_destroy(cr);
  cairo_surface_flush(b->cairo_surface);

  wl_surface_attach(sh.surface, b->wlbuf, 0, 0);
  wl_surface_damage_buffer(sh.surface, 0, 0, sh.width, sh.height);
  wl_surface_commit(sh.surface);
  wl_display_flush(sh.display);
  b->busy = 1;
  if (ack && sh.frame_seq > 0) deng_draw_ack(sh.frame_seq);
  return 1;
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
    deng_resize(sh.width, sh.height);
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
    deng_wheel(sh.pointer_x, sh.pointer_y, wl_fixed_to_double(value));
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
  if (pipe(sh.wake_pipe) == 0) {
    fcntl(sh.wake_pipe[0], F_SETFL, O_NONBLOCK);
    fcntl(sh.wake_pipe[1], F_SETFL, O_NONBLOCK);
  }
  for (int i = 0; i < BUFFER_COUNT; i++) create_buffer(&sh.buffers[i]);
  wl_display_roundtrip(sh.display);
  return 0;
}

static void draw_if_ready(void) {
  if (sh.redraw_needed) {
    perf_draw_begin();
    if (draw_frame(1)) {
      perf_draw_success(1);
      sh.redraw_needed = 0;
    } else {
      perf.redraw_waits++;
      return;
    }
  }
  if (deng_dirty()) {
    perf_pull_begin();
    pull_frame();
    perf_pull_end(sh.width, sh.height, sh.ncmds);
    perf_draw_begin();
    if (!draw_frame(1)) {
      perf_draw_skip();
      sh.redraw_needed = 1;
    } else {
      perf_draw_success(0);
    }
  }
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
    draw_if_ready();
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
    int ready = select(maxfd + 1, &rfds, NULL, NULL, &tv);
    if (ready > 0) {
      if (sh.wake_pipe[0] >= 0 && FD_ISSET(sh.wake_pipe[0], &rfds)) {
        char wake_buf[64];
        while (read(sh.wake_pipe[0], wake_buf, sizeof(wake_buf)) > 0) {}
        // Let the async runtime execute the work that requested the wakeup;
        // otherwise non-Wayland input can sit behind the 20ms poll cap.
        break;
      }
      if (FD_ISSET(fd, &rfds) && wl_display_dispatch(sh.display) < 0) return 1;
    }
  }
  wl_display_dispatch_pending(sh.display);
  draw_if_ready();
  return 0;
}

void wei_shell_wakeup(void) {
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
