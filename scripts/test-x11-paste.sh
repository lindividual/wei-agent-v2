#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/wei/shell/linux/bin/wei-x11"
[ -x "$BIN" ] || { echo "missing wei-x11; run ./wei/shell/linux/build-x11.sh" >&2; exit 1; }
for tool in Xvfb xdotool gcc python3; do command -v "$tool" >/dev/null || { echo "missing $tool" >&2; exit 1; }; done
DISPLAY_NUM=$((100 + RANDOM % 80))
DISPLAY=":$DISPLAY_NUM"
TMP="$(mktemp -d /tmp/wei-x11-paste-test.XXXXXX)"
Xvfb "$DISPLAY" -screen 0 900x900x24 >/dev/null 2>&1 & XVFB_PID=$!
cleanup() {
  [ -n "${APP_PID:-}" ] && kill "$APP_PID" 2>/dev/null || true
  [ -n "${CLIP_PID:-}" ] && kill "$CLIP_PID" 2>/dev/null || true
  kill "$XVFB_PID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT
sleep 0.4
cat > "$TMP/clipboard_owner.c" <<'C'
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
  if (argc < 2) return 2;
  const char *text = argv[1];
  Display *d = XOpenDisplay(NULL);
  if (!d) return 1;
  Window w = XCreateSimpleWindow(d, RootWindow(d, DefaultScreen(d)), 0, 0, 1, 1, 0, 0, 0);
  Atom clip = XInternAtom(d, "CLIPBOARD", False);
  Atom utf8 = XInternAtom(d, "UTF8_STRING", False);
  Atom targets = XInternAtom(d, "TARGETS", False);
  XSetSelectionOwner(d, clip, w, CurrentTime);
  XFlush(d);
  for (;;) {
    XEvent ev;
    XNextEvent(d, &ev);
    if (ev.type != SelectionRequest) continue;
    XSelectionRequestEvent *req = &ev.xselectionrequest;
    XSelectionEvent out = {0};
    out.type = SelectionNotify; out.display = req->display; out.requestor = req->requestor;
    out.selection = req->selection; out.target = req->target; out.time = req->time; out.property = None;
    if (req->target == targets) {
      Atom vals[2] = { targets, utf8 };
      XChangeProperty(d, req->requestor, req->property, XA_ATOM, 32, PropModeReplace, (unsigned char *)vals, 2);
      out.property = req->property;
    } else if (req->target == utf8 || req->target == XA_STRING) {
      XChangeProperty(d, req->requestor, req->property, req->target, 8, PropModeReplace, (unsigned char *)text, strlen(text));
      out.property = req->property;
    }
    XSendEvent(d, req->requestor, True, 0, (XEvent *)&out);
    XFlush(d);
  }
}
C
gcc -O2 -o "$TMP/clipboard_owner" "$TMP/clipboard_owner.c" -lX11
mkdir "$TMP/home"
PORT=$((18000 + RANDOM % 2000))
DISPLAY="$DISPLAY" WEI_HOME="$TMP/home" WEI_DEBUG_PORT="$PORT" "$BIN" >"$TMP/app.log" 2>&1 & APP_PID=$!
DISPLAY="$DISPLAY" "$TMP/clipboard_owner" '粘贴中文ABC123' >"$TMP/clip.log" 2>&1 & CLIP_PID=$!
python3 - "$PORT" <<'PY'
import socket,sys,time
port=int(sys.argv[1])
end=time.time()+4
while time.time()<end:
  try:
    s=socket.create_connection(('127.0.0.1',port),timeout=.2)
    s.sendall(b'{"cmd":"ping"}\n')
    if b'"ok":true' in s.recv(200): break
  except OSError: time.sleep(.1)
else: raise SystemExit('debug bridge did not start')
PY
DISPLAY="$DISPLAY" xdotool key ctrl+v
python3 - "$PORT" <<'PY'
import json,socket,sys,time
port=int(sys.argv[1])
end=time.time()+3
last={}
while time.time()<end:
  s=socket.create_connection(('127.0.0.1',port),timeout=.5)
  s.sendall(b'{"cmd":"state"}\n')
  data=b''
  while b'\n' not in data:
    chunk=s.recv(4096)
    if not chunk: break
    data+=chunk
  s.close()
  last=json.loads(data)
  if last.get('state',{}).get('draft_len') == 10:
    print('x11 paste ok: draft_len=10')
    raise SystemExit(0)
  time.sleep(.1)
raise SystemExit('paste did not reach composer: '+json.dumps(last,ensure_ascii=False))
PY
