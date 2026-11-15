#!/bin/bash
# 把产品 App 打成 Wei.app。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
BUNDLE="$ROOT/dist/Wei.app"
PRODUCT_NAME="Wei"
APP_EXECUTABLE="Wei"
BUNDLE_ID="dev.wei.app"
APP_VERSION="${VERSION:-2.0.0}"

cd "$ROOT"
swift build -c "$CONFIG" --product "$PRODUCT_NAME"
swift build -c "$CONFIG" --product WeiIcon
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BIN_DIR/$PRODUCT_NAME" "$BUNDLE/Contents/MacOS/$APP_EXECUTABLE"

ICONSET="$(mktemp -d)/AppIcon.iconset"
"$BIN_DIR/WeiIcon" --iconset "$ICONSET"
iconutil -c icns "$ICONSET" -o "$BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Wei</string>
  <key>CFBundleDisplayName</key><string>Wei</string>
  <key>CFBundleExecutable</key><string>${APP_EXECUTABLE}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$BUNDLE" 2>&1 | tail -2 || true
echo "已生成：$BUNDLE"
