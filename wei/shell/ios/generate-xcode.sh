#!/bin/bash
# Generate WeiShell.xcodeproj. Runtime placeholders exist only so XcodeGen emits
# file references; the Xcode prebuild phase replaces them with real artifacts.
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is required: brew install xcodegen" >&2
  exit 1
fi

mkdir -p runtime
for file in shellmain.a ios_compat.o ssl cacert.pem; do
  if [ ! -e "runtime/$file" ]; then
    : > "runtime/$file"
  fi
done

xcodegen generate
