#!/bin/bash
# 打包 .app 并压成可分发 zip。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-2.0.0}"
CONFIG="${1:-release}"

bash "$ROOT/scripts/build-app.sh" "$CONFIG"
rm -f "$ROOT/dist/Wei-$VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$ROOT/dist/Wei.app" "$ROOT/dist/Wei-$VERSION.zip"
echo "已生成：$ROOT/dist/Wei-$VERSION.zip"
