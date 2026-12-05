// Shared implementation. The including backend must define Shell and `static Shell sh`.
// Required Shell fields: width,height,open,cmds,ncmds,frame_seq,input,input_text,input_active.

static long long monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static double monotonic_ms_f(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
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
  sh.nmotions = 0;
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
  cJSON *motions = cJSON_GetObjectItem(root, "motions");
  cJSON *motion = NULL;
  cJSON_ArrayForEach(motion, motions) {
    if (sh.nmotions >= MAX_MOTIONS) break;
    MotionSpec *m = &sh.motions[sh.nmotions++];
    m->x = num(motion, "x");
    m->y = num(motion, "y");
    m->w = num(motion, "w");
    m->h = num(motion, "h");
    m->dy = num(motion, "dy");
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

static PangoLayout *new_text_layout(cairo_t *cr, const char *text_value, double size, int bold, double max_w) {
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

#define TEXT_LAYOUT_CACHE_SIZE 256

typedef struct {
  char *text;
  double size;
  double max_w;
  int bold;
  PangoLayout *layout;
} TextLayoutCacheEntry;

static TextLayoutCacheEntry text_layout_cache[TEXT_LAYOUT_CACHE_SIZE];
static int text_layout_cache_next = 0;

// Drawing reuses the shaped/wrapped Pango object, not only its measured size.
// The cache owns the layout; callers must not unref it. This assumes the
// shell's raster targets share font options; a scaled or non-image text target
// must become part of the cache key before reuse.
static PangoLayout *text_layout(cairo_t *cr, const char *text_value, double size, int bold, double max_w) {
  for (int i = 0; i < TEXT_LAYOUT_CACHE_SIZE; i++) {
    TextLayoutCacheEntry *entry = &text_layout_cache[i];
    if (entry->text && entry->size == size && entry->max_w == max_w &&
        entry->bold == bold && strcmp(entry->text, text_value) == 0) {
      // All Linux-shell drawing targets use identical raster-image font
      // options. Calling update_layout on every hit forces Pango to
      // revalidate/reshape the cached object and defeats this cache.
      (void)cr;
      return entry->layout;
    }
  }
  TextLayoutCacheEntry *slot = &text_layout_cache[text_layout_cache_next];
  text_layout_cache_next = (text_layout_cache_next + 1) % TEXT_LAYOUT_CACHE_SIZE;
  if (slot->layout) g_object_unref(slot->layout);
  free(slot->text);
  slot->layout = new_text_layout(cr, text_value, size, bold, max_w);
  slot->text = strdup(text_value);
  slot->size = size;
  slot->max_w = max_w;
  slot->bold = bold;
  return slot->layout;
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
  if ((sh.input_active || sh.input.focused) && !placeholder) {
    int tw = 0, th = 0;
    layout = text_layout(cr, sh.input_text, 15, 0, w - 12);
    pango_layout_get_pixel_size(layout, &tw, &th);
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


typedef struct {
  int initialized;
  int hud;
  FILE *log;
  uint64_t frames_started;
  uint64_t frames_drawn;
  uint64_t frames_skipped;
  uint64_t redraw_retries;
  uint64_t redraw_waits;
  double pull_start_ms;
  double draw_start_ms;
  double last_pull_ms;
  double last_draw_ms;
  double last_raster_ms;
  double last_present_ms;
  double last_ack_latency_ms;
  double ema_pull_ms;
  double ema_draw_ms;
  double ema_ack_latency_ms;
  double fps;
  double last_commit_ms;
  int last_width;
  int last_height;
  int last_commands;
  uint64_t measure_hits;
  uint64_t measure_misses;
  uint64_t motion_frames;
} ShellPerf;

static ShellPerf perf = {0};

static double ema(double old, double value) {
  return old == 0.0 ? value : old * 0.85 + value * 0.15;
}

static void perf_init(void) {
  if (perf.initialized) return;
  perf.initialized = 1;
  const char *hud = getenv("WEI_PERF_HUD");
  perf.hud = hud && strcmp(hud, "0") != 0;
  const char *path = getenv("WEI_PERF_LOG");
  char default_path[4096];
  if (!path) {
    const char *home = getenv("WEI_HOME");
    if (home && home[0]) {
      snprintf(default_path, sizeof(default_path), "%s/perf.jsonl", home);
      path = default_path;
    }
  }
  if (path && path[0]) perf.log = fopen(path, "a");
}

static void perf_pull_begin(void) {
  perf_init();
  perf.pull_start_ms = monotonic_ms_f();
  perf.frames_started++;
}

static void perf_pull_end(int width, int height, int commands) {
  double now = monotonic_ms_f();
  perf.last_pull_ms = now - perf.pull_start_ms;
  perf.ema_pull_ms = ema(perf.ema_pull_ms, perf.last_pull_ms);
  perf.last_width = width;
  perf.last_height = height;
  perf.last_commands = commands;
}

static void perf_draw_begin(void) {
  perf.draw_start_ms = monotonic_ms_f();
}

static void perf_draw_success(int retry) {
  double now = monotonic_ms_f();
  perf.frames_drawn++;
  if (retry) perf.redraw_retries++;
  perf.last_draw_ms = now - perf.draw_start_ms;
  perf.last_ack_latency_ms = now - perf.pull_start_ms;
  perf.ema_draw_ms = ema(perf.ema_draw_ms, perf.last_draw_ms);
  perf.ema_ack_latency_ms = ema(perf.ema_ack_latency_ms, perf.last_ack_latency_ms);
  if (perf.last_commit_ms > 0) {
    double dt = now - perf.last_commit_ms;
    if (dt > 0) perf.fps = ema(perf.fps, 1000.0 / dt);
  }
  perf.last_commit_ms = now;
  if (perf.log) {
    fprintf(perf.log,
      "{\"t\":%.3f,\"seq\":%lld,\"width\":%d,\"height\":%d,\"commands\":%d,"
      "\"pull_ms\":%.3f,\"draw_ms\":%.3f,\"ack_latency_ms\":%.3f,"
      "\"fps\":%.2f,\"retry\":%d,\"skipped\":%llu,\"waits\":%llu}\n",
      now, (long long)sh.frame_seq, perf.last_width, perf.last_height,
      perf.last_commands, perf.last_pull_ms, perf.last_draw_ms,
      perf.last_ack_latency_ms, perf.fps, retry,
      (unsigned long long)perf.frames_skipped,
      (unsigned long long)perf.redraw_waits);
    fflush(perf.log);
  }
}

static void perf_draw_skip(void) {
  perf.frames_skipped++;
}

static void draw_perf_hud(cairo_t *cr) {
  perf_init();
  if (!perf.hud) return;
  char line1[160], line2[160];
  snprintf(line1, sizeof(line1), "FPS %.1f  pull %.2fms  draw %.2fms  ack %.2fms",
           perf.fps, perf.ema_pull_ms, perf.ema_draw_ms, perf.ema_ack_latency_ms);
  snprintf(line2, sizeof(line2), "seq %lld  cmd %d  skip %llu  wait %llu",
           (long long)sh.frame_seq, perf.last_commands,
           (unsigned long long)perf.frames_skipped,
           (unsigned long long)perf.redraw_waits);
  double w = 322.0, h = 34.0;
  double x = sh.width - w - 6.0;
  if (x < 4.0) x = 4.0;
  cairo_set_source_rgba(cr, 0, 0, 0, 0.68);
  rounded_rect(cr, x, 6, w, h, 4);
  cairo_fill(cr);
  cairo_set_source_rgba(cr, 1, 1, 1, 1);
  PangoLayout *layout = text_layout(cr, line1, 9, 0, w - 8);
  cairo_move_to(cr, x + 5, 8);
  pango_cairo_show_layout(cr, layout);
  layout = text_layout(cr, line2, 9, 0, w - 8);
  cairo_move_to(cr, x + 5, 21);
  pango_cairo_show_layout(cr, layout);
}

uint16_t *wei_shell_perf_json(void) {
  perf_init();
  char buf[1400];
  snprintf(buf, sizeof(buf),
    "{\"fps\":%.3f,\"pullMs\":%.3f,\"drawMs\":%.3f,\"ackLatencyMs\":%.3f,"
    "\"lastPullMs\":%.3f,\"lastDrawMs\":%.3f,\"rasterMs\":%.3f,\"presentMs\":%.3f,\"lastAckLatencyMs\":%.3f,"
    "\"framesStarted\":%llu,\"framesDrawn\":%llu,\"framesSkipped\":%llu,"
    "\"redrawRetries\":%llu,\"redrawWaits\":%llu,\"measureHits\":%llu,\"measureMisses\":%llu,\"motionFrames\":%llu,\"width\":%d,\"height\":%d,\"commands\":%d,"
    "\"seq\":%lld,\"hud\":%s,\"logging\":%s}",
    perf.fps, perf.ema_pull_ms, perf.ema_draw_ms, perf.ema_ack_latency_ms,
    perf.last_pull_ms, perf.last_draw_ms, perf.last_raster_ms,
    perf.last_present_ms, perf.last_ack_latency_ms,
    (unsigned long long)perf.frames_started,
    (unsigned long long)perf.frames_drawn,
    (unsigned long long)perf.frames_skipped,
    (unsigned long long)perf.redraw_retries,
    (unsigned long long)perf.redraw_waits,
    (unsigned long long)perf.measure_hits,
    (unsigned long long)perf.measure_misses,
    (unsigned long long)perf.motion_frames,
    perf.last_width, perf.last_height, perf.last_commands,
    (long long)sh.frame_seq,
    perf.hud ? "true" : "false",
    perf.log ? "true" : "false");
  return mb_string_from_utf8(buf);
}

#define MEASURE_CACHE_SIZE 256

typedef struct {
  char *text;
  double size;
  double max_w;
  int bold;
  int64_t packed;
} MeasureCacheEntry;

static MeasureCacheEntry measure_cache[MEASURE_CACHE_SIZE];
static int measure_cache_next = 0;

int64_t deng_measure_text(uint16_t *text_value, double size, int bold, double max_w) {
  int len = mb_len(text_value);
  char *utf8 = utf16_to_utf8(text_value, len);
  if (!utf8) return 0;
  for (int i = 0; i < MEASURE_CACHE_SIZE; i++) {
    MeasureCacheEntry *entry = &measure_cache[i];
    if (entry->text && entry->size == size && entry->max_w == max_w &&
        entry->bold == bold && strcmp(entry->text, utf8) == 0) {
      perf.measure_hits++;
      free(utf8);
      return entry->packed;
    }
  }
  perf.measure_misses++;
  cairo_surface_t *surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 1, 1);
  cairo_t *cr = cairo_create(surface);
  PangoLayout *layout = text_layout(cr, utf8, size, bold, max_w > 0 ? max_w : -1);
  int w = 0, h = 0;
  pango_layout_get_pixel_size(layout, &w, &h);
  if (len == 0) h = (int)(size * 1.4 + 0.5);
  cairo_destroy(cr);
  cairo_surface_destroy(surface);
  int64_t wi = (int64_t)(w * 64) & 0xffffffff;
  int64_t hi = (int64_t)(h * 64) & 0xffffffff;
  int64_t packed = (wi << 32) | hi;
  MeasureCacheEntry *slot = &measure_cache[measure_cache_next];
  measure_cache_next = (measure_cache_next + 1) % MEASURE_CACHE_SIZE;
  free(slot->text);
  slot->text = utf8;
  slot->size = size;
  slot->max_w = max_w;
  slot->bold = bold;
  slot->packed = packed;
  return packed;
}

