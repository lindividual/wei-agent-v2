#!/bin/bash
# 把 WeiApp 打成一个真正的 .app bundle。
# 裸可执行文件的问题：不出现在 LaunchServices / Dock 里，无法被辅助功能识别，
# UserDefaults 与 Keychain 也没有稳定的 bundle id 归属。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
BUNDLE="$ROOT/dist/Wei Agent.app"
BINARY_NAME="WeiApp"
BUNDLE_ID="dev.wei.agent"

cd "$ROOT"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BIN_DIR/$BINARY_NAME" "$BUNDLE/Contents/MacOS/$BINARY_NAME"

# helper 必须与主二进制同目录：运行时按「与自己同目录」查找它。
# 漏掉它不会报错，只会静默降级成进程内执行 —— 所以这一步不能少。
cp "$BIN_DIR/wei-runtime" "$BUNDLE/Contents/MacOS/wei-runtime"

cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Wei Agent</string>
  <key>CFBundleDisplayName</key><string>Wei Agent</string>
  <key>CFBundleExecutable</key><string>$BINARY_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
</dict>
</plist>
PLIST

# 本地签名（ad-hoc）：没有它 Keychain 条目每次启动都会重新询问，公证也需要签名链路
codesign --force --deep --sign - "$BUNDLE" 2>&1 | tail -2 || true
echo "已生成：$BUNDLE"
