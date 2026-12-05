#!/bin/bash
# Build the Swift product as an iOS Simulator app bundle. SwiftPM can compile
# the executable for iphonesimulator but does not emit an .app, so this script
# adds the minimal bundle metadata. Usage:
#   ./scripts/build-ios-sim.sh          build dist/Wei-iOS.app
#   ./scripts/build-ios-sim.sh install  build and install on the booted simulator
#   ./scripts/build-ios-sim.sh launch   build, install and launch
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="${1:-build}"
CONFIG="${CONFIG:-debug}"
DESTINATION="${DESTINATION:-generic/platform=iOS Simulator}"
DERIVED="$ROOT/dist/ios-derived"
APP="$ROOT/dist/Wei-iOS.app"
PRODUCT_NAME="Wei"
BUNDLE_ID="dev.wei.app"
APP_VERSION="${VERSION:-2.0.0}"

cd "$ROOT"
xcodebuild -derivedDataPath "$DERIVED" -scheme "$PRODUCT_NAME" \
  -destination "$DESTINATION" -configuration "$CONFIG" build

case "$CONFIG" in
  debug) CONFIG_DIR=Debug ;;
  release) CONFIG_DIR=Release ;;
  *) CONFIG_DIR="$CONFIG" ;;
esac
PRODUCT_DIR="$DERIVED/Build/Products/$CONFIG_DIR-iphonesimulator"
if [ ! -d "$PRODUCT_DIR" ]; then
  PRODUCT_DIR="$DERIVED/Build/Products/$CONFIG-iphonesimulator"
fi
if [ ! -x "$PRODUCT_DIR/$PRODUCT_NAME" ]; then
  echo "iOS executable not found under $DERIVED/Build/Products" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP"
cp "$PRODUCT_DIR/$PRODUCT_NAME" "$APP/$PRODUCT_NAME"
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>${PRODUCT_NAME}</string>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
<key>CFBundleName</key><string>Wei</string>
<key>CFBundleDisplayName</key><string>Wei</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
<key>CFBundleVersion</key><string>2</string>
<key>MinimumOSVersion</key><string>26.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
<key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST

echo "已生成：$APP"
case "$MODE" in
  build) ;;
  install|launch)
    xcrun simctl install booted "$APP"
    ;;
  *) echo "unknown mode: $MODE (expected build/install/launch)" >&2; exit 2 ;;
esac
if [ "$MODE" = launch ]; then
  xcrun simctl launch booted "$BUNDLE_ID"
fi
