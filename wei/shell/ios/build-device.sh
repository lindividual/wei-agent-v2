#!/bin/bash
# Build and export a signed iOS device archive through the Xcode project.
# Required:
#   APPLE_DEVELOPMENT_TEAM=<Apple Developer Team ID>
# Optional:
#   IOS_EXPORT_METHOD=development|ad-hoc|enterprise|app-store (default development)
#   IOS_MIN_VERSION=17.0
# Compile/link validation without signing credentials:
#   IOS_DEVICE_COMPILE_ONLY=1 bash wei/shell/ios/build-device.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is required: brew install xcodegen" >&2
  exit 1
fi

(
  cd wei/shell/ios
  bash generate-xcode.sh
)

if [ "${IOS_DEVICE_COMPILE_ONLY:-0}" = 1 ]; then
  xcodebuild \
    -project wei/shell/ios/WeiShell.xcodeproj \
    -scheme Wei \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    CODE_SIGNING_ALLOWED=NO \
    build
  echo "unsigned iOS device compile passed"
  exit 0
fi

TEAM="${APPLE_DEVELOPMENT_TEAM:?set APPLE_DEVELOPMENT_TEAM to the Apple Developer Team ID}"
if ! security find-identity -v -p codesigning | grep -Eq '^[[:space:]]*[0-9]+\)'; then
  echo "no valid codesigning identity found in the current keychain" >&2
  echo "install an Apple development/distribution certificate before archive/export" >&2
  exit 1
fi
METHOD="${IOS_EXPORT_METHOD:-development}"
case "$METHOD" in
  development|ad-hoc|enterprise|app-store) ;;
  *) echo "unsupported IOS_EXPORT_METHOD: $METHOD" >&2; exit 2 ;;
esac

OUT="_build/ios-device"
rm -rf "$OUT"
mkdir -p "$OUT"
ARCHIVE="$OUT/Wei.xcarchive"
EXPORT="$OUT/export"
PLIST="$OUT/exportOptions.plist"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>$METHOD</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
EOF

xcodebuild \
  -project wei/shell/ios/WeiShell.xcodeproj \
  -scheme Wei \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  DEVELOPMENT_TEAM="$TEAM" \
  CODE_SIGN_STYLE=Automatic \
  archive

xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath "$EXPORT" \
  -exportOptionsPlist "$PLIST"

echo "exported: $EXPORT"
