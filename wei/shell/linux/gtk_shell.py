#!/usr/bin/env python3
"""Linux GTK shell spike for Wei/Deng.

GTK owns the native window, text input, input events and pixels. MoonBit owns
semantics and the display list. This first spike uses the loopback debug
bridge, so it is a development shell, not the final in-process production link.
"""
import json
import os
import socket
import subprocess
import sys
import time

import gi
gi.require_version("Gtk", "3.0")
gi.require_version("PangoCairo", "1.0")
from gi.repository import Gtk, Gdk, GLib, Pango, PangoCairo
import cairo

PORT = int(os.environ.get("WEI_DEBUG_PORT", "9877"))
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../.."))
CORE = os.path.join(ROOT, "wei/shell/linux/bin/wei-core")


class Bridge:
    def __init__(self, port):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=5)
        self.buf = b""

    def cmd(self, **kw):
        self.sock.sendall((json.dumps(kw, ensure_ascii=False) + "\n").encode())
        while b"\n" not in self.buf:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise RuntimeError("core closed debug bridge")
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        return json.loads(line)


def argb(color):
    u = int(color) & 0xffffffff
    return ((u >> 16 & 255) / 255, (u >> 8 & 255) / 255, (u & 255) / 255,
            (u >> 24 & 255) / 255)


class WeiGtk(Gtk.Window):
    def __init__(self, bridge):
        super().__init__(title="Wei")
        self.bridge = bridge
        self.commands = []
        self.frame_seq = 0
        self.acked_seq = 0
        self.need_frame = True
        self.updating_input = False
        self.set_default_size(520, 680)
        self.fixed = Gtk.Fixed()
        self.area = Gtk.DrawingArea()
        self.area.set_size_request(520, 680)
        self.area.set_events(Gdk.EventMask.BUTTON_PRESS_MASK |
                             Gdk.EventMask.SCROLL_MASK)
        self.entry = Gtk.Entry()
        self.fixed.put(self.area, 0, 0)
        self.fixed.put(self.entry, 0, 0)
        self.add(self.fixed)
        self.area.connect("draw", self.on_draw)
        self.area.connect("button-press-event", self.on_click)
        self.area.connect("scroll-event", self.on_scroll)
        self.entry.connect("changed", self.on_input)
        self.entry.connect("activate", lambda *_: self.bridge.cmd(cmd="submit"))
        self.entry.connect("focus-in-event", lambda *_: self.bridge.cmd(cmd="input_focused"))
        self.connect("key-press-event", self.on_key)
        self.connect("size-allocate", self.on_resize)
        self.connect("destroy", Gtk.main_quit)
        self.show_all()
        GLib.timeout_add(10, self.pump)

    def on_resize(self, _w, alloc):
        self.area.set_size_request(alloc.width, alloc.height)
        self.need_frame = True

    def pump(self):
        try:
            dirty = self.bridge.cmd(cmd="dirty").get("dirty", 0)
            if dirty or self.need_frame:
                size = self.get_size()
                r = self.bridge.cmd(cmd="frame_pull", width=float(size[0]), height=float(size[1]))
                frame = r.get("frame", {})
                self.frame_seq = int(frame.get("seq", 0))
                self.commands = frame.get("commands", [])
                self.sync_input(frame.get("input"))
                self.need_frame = False
                self.area.queue_draw()
        except Exception as e:
            print("shell pump error:", repr(e), file=sys.stderr)
            return False
        return True

    def sync_input(self, spec):
        if not spec:
            self.entry.hide()
            return
        self.entry.show()
        x, y, w, h = [int(spec.get(k, 0)) for k in ("x", "y", "w", "h")]
        self.fixed.move(self.entry, x, y)
        self.entry.set_size_request(max(w, 20), max(h, 20))
        if spec.get("placeholder"):
            self.entry.set_placeholder_text(spec.get("placeholder"))
        value = spec.get("value", "")
        if self.entry.get_text() != value and not self.entry.has_focus():
            self.updating_input = True
            self.entry.set_text(value)
            self.updating_input = False
        elif self.entry.get_text() != value and value == "":
            self.updating_input = True
            self.entry.set_text("")
            self.updating_input = False
        if spec.get("focused") and not self.entry.has_focus():
            self.entry.grab_focus()

    def on_input(self, entry):
        if not self.updating_input:
            self.bridge.cmd(cmd="input", text=entry.get_text())

    def on_click(self, _w, ev):
        self.bridge.cmd(cmd="tap", x=float(ev.x), y=float(ev.y))

    def on_scroll(self, _w, ev):
        self.bridge.cmd(cmd="wheel", x=float(ev.x), y=float(ev.y), dy=float(-ev.delta_y * 20))

    def on_key(self, _w, ev):
        if ev.keyval == Gdk.KEY_Escape:
            self.bridge.cmd(cmd="key", key="escape")
            return True
        return False

    def on_draw(self, widget, cr):
        alloc = widget.get_allocation()
        cr.set_source_rgb(1, 1, 1)
        cr.rectangle(0, 0, alloc.width, alloc.height)
        cr.fill()
        for c in self.commands:
            kind = c.get("cmd")
            if kind == "clipPush":
                cr.save()
                cr.rectangle(c.get("x", 0), c.get("y", 0), c.get("w", 0), c.get("h", 0))
                cr.clip()
                continue
            if kind == "clipPop":
                cr.restore()
                continue
            color = argb(c.get("color", 0))
            if kind == "rect":
                cr.set_source_rgba(*color)
                x, y, w, h = c.get("x", 0), c.get("y", 0), c.get("w", 0), c.get("h", 0)
                radius = c.get("radius", 0)
                if radius > 0:
                    r = min(radius, w / 2, h / 2)
                    cr.new_sub_path()
                    cr.arc(x + w - r, y + r, r, -1.5708, 0)
                    cr.arc(x + w - r, y + h - r, r, 0, 1.5708)
                    cr.arc(x + r, y + h - r, r, 1.5708, 3.1416)
                    cr.arc(x + r, y + r, r, 3.1416, 4.7124)
                    cr.close_path()
                else:
                    cr.rectangle(x, y, w, h)
                cr.fill()
            elif kind == "text":
                layout = PangoCairo.create_layout(cr)
                font = Pango.FontDescription()
                font.set_size(int(c.get("size", 13) * Pango.SCALE))
                if c.get("bold"):
                    font.set_weight(Pango.Weight.SEMIBOLD)
                layout.set_font_description(font)
                layout.set_width(int(max(c.get("maxW", 1), 1) * Pango.SCALE))
                layout.set_wrap(Pango.WrapMode.WORD_CHAR)
                layout.set_text(c.get("text", ""), -1)
                cr.set_source_rgba(*color)
                cr.move_to(c.get("x", 0), c.get("y", 0))
                PangoCairo.show_layout(cr, layout)
        if self.frame_seq > self.acked_seq:
            self.acked_seq = self.frame_seq
            self.bridge.cmd(cmd="draw_ack", seq=self.frame_seq)


def main():
    env = dict(os.environ)
    env["WEI_DEBUG_PORT"] = str(PORT)
    proc = subprocess.Popen([CORE], env=env)
    bridge = None
    for _ in range(80):
        try:
            bridge = Bridge(PORT)
            break
        except OSError:
            if proc.poll() is not None:
                raise RuntimeError("wei core exited before debug bridge came up")
            time.sleep(0.1)
    if bridge is None:
        raise RuntimeError("debug bridge never came up")
    try:
        WeiGtk(bridge)
        Gtk.main()
    finally:
        proc.terminate()


if __name__ == "__main__":
    main()
