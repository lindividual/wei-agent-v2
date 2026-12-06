#!/bin/bash
# Direct iOS Simulator build used by CI/smoke. Production app construction is
# wei/shell/ios/WeiShell.xcodeproj; both paths consume the same build-core.sh
# artifacts rather than maintaining two cross-compile implementations.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

MODE="${1:-build}"
IOS_MIN_VERSION="${IOS_MIN_VERSION:-17.0}"
TARGET="arm64-apple-ios${IOS_MIN_VERSION}-simulator"
OUT=wei/shell/ios/WeiShell-iOS.app
ARTIFACTS="_build/ios-core/iphonesimulator/debug"
rm -rf "$OUT"
mkdir -p "$OUT"

bash wei/shell/ios/build-core.sh iphonesimulator
cp "$ARTIFACTS/ssl" "$OUT/ssl"
cp "$ARTIFACTS/cacert.pem" "$OUT/cacert.pem"

echo "== swiftc link =="
xcrun -sdk iphonesimulator swiftc -O \
  -swift-version 6 \
  -target "$TARGET" \
  -parse-as-library wei/shell/ios/WeiApp.swift wei/shell/macos/measure.swift \
  -import-objc-header wei/shell/macos/bridge.h \
  "$ARTIFACTS/shellmain.a" "$ARTIFACTS/ios_compat.o" \
  -lm -lsqlite3 \
  -o "$OUT/Wei"
cp wei/shell/ios/Info.plist "$OUT/Info.plist"
/usr/libexec/PlistBuddy -c "Set :MinimumOSVersion $IOS_MIN_VERSION" "$OUT/Info.plist" >/dev/null
codesign -s - "$OUT" >/dev/null 2>&1 || true

echo "built: $OUT"
case "$MODE" in
  build) ;;
  install|launch)
    xcrun simctl install booted "$OUT"
    ;;
  *) echo "unknown mode: $MODE (expected build/install/launch)" >&2; exit 2 ;;
esac
if [ "$MODE" = launch ]; then
  xcrun simctl launch booted dev.wei.moonbit
fi
