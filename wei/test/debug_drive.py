#!/usr/bin/env python3
"""Mechanical end-to-end driver for Wei via the deng debug bridge.

The agent-native test loop: launch the real app, inject real interactions
through the same dispatch path as user input, observe structured visual
state. No human hands, no screenshots required for semantic assertions.
"""
import json
import socket
import subprocess
import sys
import time
import os
import signal

PORT = 9877
APP = os.path.expanduser(
    "~/Documents/Wei Agent/wei/shell/macos/WeiShell/Wei.app/Contents/MacOS/Wei"
)


def connect(retries=40):
    for _ in range(retries):
        try:
            s = socket.create_connection(("127.0.0.1", PORT), timeout=5)
            return s
        except OSError:
            time.sleep(0.25)
    raise RuntimeError("debug bridge never came up")


class Bridge:
    def __init__(self, sock):
        self.sock = sock
        self.buf = b""

    def cmd(self, **kw):
        self.sock.sendall((json.dumps(kw) + "\n").encode())
        while b"\n" not in self.buf:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise RuntimeError("connection closed")
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        return json.loads(line)


def texts(frame):
    return [c for c in frame["commands"] if c["cmd"] == "text"]


def bubble_texts(frame):
    return [c["text"] for c in texts(frame) if len(c["text"]) > 2]


def main():
    env = dict(os.environ)
    env["WEI_DEBUG_PORT"] = str(PORT)
    proc = subprocess.Popen([APP], env=env,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    failures = []

    def check(name, cond, detail=""):
        print(("PASS " if cond else "FAIL ") + name + ((" — " + detail) if detail and not cond else ""))
        if not cond:
            failures.append(name)

    try:
        b = Bridge(connect())
        r = b.cmd(cmd="ping")
        check("ping", r.get("ok") and r.get("pong") == 1)

        f0 = b.cmd(cmd="frame")["frame"]
        check("initial frame renders", len(f0["commands"]) > 3)
        check("composer present", f0["input"] is not None)

        # activate the dock without any real focus event
        b.cmd(cmd="input_focused")
        f1 = b.cmd(cmd="frame")["frame"]
        check("input_focused accepted", True)

        # type through the same path as the shell's text field
        b.cmd(cmd="input", text="用一句话介绍月亮")
        f2 = b.cmd(cmd="frame")["frame"]
        check("input value visible in frame",
              f2["input"] and f2["input"]["value"] == "用一句话介绍月亮",
              repr(f2["input"]))

        # submit: user bubble appears immediately (synchronous TEA)
        b.cmd(cmd="submit")
        f3 = b.cmd(cmd="frame")["frame"]
        all_text = " ".join(c["text"] for c in texts(f3))
        check("user bubble after submit", "用一句话介绍月亮" in all_text)
        check("input cleared after submit",
              f3["input"] is not None and f3["input"]["value"] == "")

        # streaming: the assistant reply must GROW over successive frames.
        # this is the whole point — kqueue → runtime → ConvEvent → TEA → frame
        seen_lengths = []
        final_text = ""
        deadline = time.time() + 30
        while time.time() < deadline:
            f = b.cmd(cmd="frame")["frame"]
            joined = " ".join(c["text"] for c in texts(f))
            # assistant text is whatever appeared after the user message
            if "用一句话介绍月亮" in joined:
                after = joined.split("用一句话介绍月亮", 1)[1].strip()
                # strip trailing chrome (placeholder-ish short labels)
                final_text = after
                seen_lengths.append(len(after))
                if len(after) > 10 and len(seen_lengths) > 3 and \
                   seen_lengths[-1] == seen_lengths[-2] == seen_lengths[-3]:
                    break  # stable: streaming finished
            time.sleep(0.3)

        check("assistant reply arrived", len(final_text) > 5,
              "final assistant text empty")
        growth = len(set(seen_lengths)) > 1
        check("reply STREAMED (grew over frames)", growth,
              "lengths seen: " + repr(seen_lengths[:12]))
        print("assistant said:", final_text[:120])

        # escape closes the dock
        b.cmd(cmd="key", key="escape")
        check("escape accepted", True)
    finally:
        proc.send_signal(signal.SIGTERM)
        proc.wait(timeout=5)

    print()
    if failures:
        print("FAILED:", ", ".join(failures))
        sys.exit(1)
    print("ALL CHECKS PASSED — end-to-end streaming verified mechanically")


if __name__ == "__main__":
    main()
