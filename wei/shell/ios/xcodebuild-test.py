#!/usr/bin/env python3
"""Terminate xcodebuild after final test results if Xcode's service hub hangs."""
import os
import queue
import re
import signal
import subprocess
import sys
import threading
import time

cmd = sys.argv[1:]
if not cmd:
    raise SystemExit("usage: xcodebuild-test.py <xcodebuild args...>")

proc = subprocess.Popen(
    cmd,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
    bufsize=1,
    start_new_session=True,
)
lines = queue.Queue()

def read_output():
    assert proc.stdout is not None
    for line in proc.stdout:
        lines.put(line)
    lines.put(None)

reader = threading.Thread(target=read_output, daemon=True)
reader.start()
final_re = re.compile(r"Test Suite '(?:Selected tests|All tests)' (passed|failed)")
final_state = None
final_at = None
terminated = False

while True:
    try:
        line = lines.get(timeout=0.2)
    except queue.Empty:
        line = "___NO_LINE___"
    if line is None:
        if proc.poll() is not None:
            break
    elif line != "___NO_LINE___":
        sys.stdout.write(line)
        sys.stdout.flush()
        match = final_re.search(line)
        if match:
            final_state = match.group(1)
            final_at = time.monotonic()

    rc = proc.poll()
    if rc is not None and lines.empty():
        break
    if final_at is not None and rc is None and time.monotonic() - final_at > 15:
        sys.stdout.write(
            "xcodebuild-test.py: final test results are complete but xcodebuild "
            "did not exit; terminating the Xcode 26 service session\n"
        )
        os.killpg(proc.pid, signal.SIGTERM)
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
        terminated = True
        break
    if rc is not None and lines.empty():
        break

# Drain any final buffered output.
while True:
    try:
        line = lines.get_nowait()
    except queue.Empty:
        break
    if line:
        sys.stdout.write(line)

rc = proc.poll()
if terminated:
    raise SystemExit(0 if final_state == "passed" else 1)
if rc is None:
    raise SystemExit(1)
if rc == 0:
    raise SystemExit(0)
raise SystemExit(rc)
