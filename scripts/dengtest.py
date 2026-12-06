#!/usr/bin/env python3
"""Unified deterministic semantic-shell conformance entrypoint."""
import argparse
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BACKENDS = {
    "macos": "scripts/smoke-macos-automation.py",
    "ios": "scripts/smoke-ios-automation.py",
    "android": "scripts/smoke-android-automation.py",
}


def main():
    parser = argparse.ArgumentParser(description="run deterministic Deng semantic automation smoke tests")
    parser.add_argument("--backend", choices=list(BACKENDS) + ["all"], default="macos")
    args = parser.parse_args()
    selected = list(BACKENDS) if args.backend == "all" else [args.backend]
    failed = []
    for backend in selected:
        print(f"== dengtest {backend} ==", flush=True)
        result = subprocess.run([sys.executable, os.path.join(ROOT, BACKENDS[backend])], cwd=ROOT)
        if result.returncode != 0:
            failed.append(backend)
    if failed:
        print("dengtest failed: " + ", ".join(failed))
        return 1
    print("dengtest passed: " + ", ".join(selected))
    return 0


if __name__ == "__main__":
    sys.exit(main())
