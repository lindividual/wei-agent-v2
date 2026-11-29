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

# 图标。不提交 .icns，也不在脚本里重画：从 WeiDesign 的标志路径生成，唯一真源见
# Sources/WeiDesign/Icon.swift。Info.plist 的 CFBundleIconFile 指的就是下面这个 AppIcon。
# 这里刻意不接管道、不吞退出码：set -e 会在图标生成失败时立刻停下，
# 而不是静默产出一个 Dock 里空白的 bundle。
if [ ! -x "$BIN_DIR/WeiIcon" ]; then
  echo "找不到 $BIN_DIR/WeiIcon：先跑 swift build -c $CONFIG（$ROOT）" >&2
  exit 1
fi
ICONSET="$(mktemp -d)/AppIcon.iconset"
"$BIN_DIR/WeiIcon" --iconset "$ICONSET"
iconutil -c icns "$ICONSET" -o "$BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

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
  <key>CFBundleIconFile</key><string>AppIcon</string>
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
