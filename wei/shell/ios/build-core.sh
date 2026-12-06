#!/bin/bash
# Build the SDK-specific MoonBit/runtime artifacts consumed by both the direct
# simulator build and the Xcode project. Output layout:
#   _build/ios-core/<iphonesimulator|iphoneos>/{shellmain.a,ios_compat.o,ssl,cacert.pem}
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

SDK="${1:-iphonesimulator}"
IOS_MIN_VERSION="${IOS_MIN_VERSION:-17.0}"
case "$SDK" in
  iphonesimulator)
    TARGET="arm64-apple-ios${IOS_MIN_VERSION}-simulator"
    OPENSSL_TARGET=iossimulator-arm64-xcrun
    OPENSSL_MIN_FLAG="-mios-simulator-version-min=$IOS_MIN_VERSION"
    EXPECTED_PLATFORM=7
    ;;
  iphoneos)
    TARGET="arm64-apple-ios${IOS_MIN_VERSION}"
    OPENSSL_TARGET=ios64-xcrun
    OPENSSL_MIN_FLAG="-miphoneos-version-min=$IOS_MIN_VERSION"
    EXPECTED_PLATFORM=2
    ;;
  *) echo "usage: $0 [iphonesimulator|iphoneos]" >&2; exit 2 ;;
esac

MODE="${MOON_BUILD_MODE:-debug}"
ARTIFACTS="_build/ios-core/$SDK/$MODE"
DERIVED="$ARTIFACTS/work"
MOON_OUT="$DERIVED/moon"
OBJ="$DERIVED/objects"
mkdir -p "$(dirname "$ARTIFACTS")"
LOCK="$ARTIFACTS.lock"
until shlock -f "$LOCK" -p $$ 2>/dev/null; do
  sleep 1
done
trap 'rm -f "$LOCK"' EXIT
STAMP="$DERIVED/config.stamp"
CONFIG="$SDK|$TARGET|$MODE"
if [ "$(cat "$STAMP" 2>/dev/null || true)" != "$CONFIG" ]; then
  rm -rf "$DERIVED"
fi
mkdir -p "$ARTIFACTS" "$MOON_OUT" "$OBJ"
printf '%s\n' "$CONFIG" > "$STAMP"

CCWRAP="$DERIVED/ios-clang"
cat > "$CCWRAP" <<EOF
#!/bin/sh
exec xcrun -sdk "$SDK" clang \
  -target "$TARGET" \
  -fPIC \
  -I"$ROOT/wei/shell/ios/compat/include" \
  -Dposix_spawn_file_actions_addchdir_np=wei_ios_posix_spawn_file_actions_addchdir_np \
  -Ddlopen=wei_ios_dlopen \
  "\$@"
EOF
chmod +x "$CCWRAP"
AR="$(xcrun -sdk "$SDK" --find ar 2>/dev/null || echo /usr/bin/ar)"
if [ "$MODE" = release ]; then
  MOON_RELEASE=--release
else
  MOON_RELEASE=
fi
PATH="$HOME/.moon/bin:$PATH" \
MOON_CC="$CCWRAP" \
MOON_AR="$AR" \
moon build -q $MOON_RELEASE --target native --target-dir "$MOON_OUT" wei/shellmain
SHELLMAIN_A="$MOON_OUT/native/$MODE/build/wei/agent/shellmain/shellmain.a"
if [ ! -f "$SHELLMAIN_A" ]; then
  echo "shellmain static library not found" >&2
  exit 1
fi

mkdir -p "$OBJ/archive-check"
(
  cd "$OBJ/archive-check"
  ar x "$ROOT/$SHELLMAIN_A" shellmain.o 2>/dev/null || ar x "$SHELLMAIN_A" shellmain.o
  otool -l shellmain.o | grep -A2 -m1 LC_BUILD_VERSION | grep -q "platform $EXPECTED_PLATFORM"
) || {
  echo "error: shellmain.o is not a $SDK object" >&2
  exit 1
}
cp "$SHELLMAIN_A" "$ARTIFACTS/shellmain.a"

xcrun -sdk "$SDK" clang -O2 \
  -target "$TARGET" \
  -c wei/shell/ios/compat/ios_compat.c \
  -o "$ARTIFACTS/ios_compat.o"

OPENSSL_VERSION=3.5.10
OPENSSL_SHA256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
OPENSSL_CACHE="_build/openssl-$OPENSSL_VERSION-$SDK-arm64-$IOS_MIN_VERSION"
OPENSSL_SRC="$OPENSSL_CACHE/src"
OPENSSL_BUILD="$OPENSSL_CACHE/build"
OPENSSL_TARBALL="$OPENSSL_CACHE/openssl-$OPENSSL_VERSION.tar.gz"
mkdir -p "$OPENSSL_CACHE"
if [ ! -f "$OPENSSL_BUILD/libssl.a" ] || [ ! -f "$OPENSSL_BUILD/libcrypto.a" ]; then
  if [ ! -f "$OPENSSL_TARBALL" ]; then
    curl -fsSL -o "$OPENSSL_TARBALL" \
      "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/openssl-$OPENSSL_VERSION.tar.gz"
  fi
  echo "$OPENSSL_SHA256  $OPENSSL_TARBALL" | shasum -a 256 -c - >/dev/null
  if [ ! -d "$OPENSSL_SRC" ]; then
    mkdir -p "$OPENSSL_SRC"
    tar xzf "$OPENSSL_TARBALL" -C "$OPENSSL_SRC" --strip-components=1
  fi
  rm -rf "$OPENSSL_BUILD"
  mkdir -p "$OPENSSL_BUILD"
  (
    cd "$OPENSSL_BUILD"
    "$ROOT/$OPENSSL_SRC/Configure" "$OPENSSL_TARGET" \
      no-shared no-tests no-apps -fPIC \
      "$OPENSSL_MIN_FLAG" \
      --prefix="$ROOT/$OPENSSL_CACHE/install" >/dev/null
    make -j"$(sysctl -n hw.ncpu)" build_libs >/dev/null
  )
fi
xcrun -sdk "$SDK" clang -dynamiclib \
  -target "$TARGET" \
  -install_name "@executable_path/ssl" \
  -o "$ARTIFACTS/ssl" \
  -all_load "$OPENSSL_BUILD/libssl.a" "$OPENSSL_BUILD/libcrypto.a"
codesign -s - "$ARTIFACTS/ssl" >/dev/null 2>&1 || true

CACERT_VERSION=2026-09-25
CACERT_SHA256=a41b5d356aea97a529fe27e0f7316d2f9d946d75927476cf9cf1b90637d00505
CACERT="$DERIVED/cacert-$CACERT_VERSION.pem"
if [ ! -f "$CACERT" ]; then
  curl -fsSL -o "$CACERT" "https://curl.se/ca/cacert-$CACERT_VERSION.pem"
fi
echo "$CACERT_SHA256  $CACERT" | shasum -a 256 -c - >/dev/null
cp "$CACERT" "$ARTIFACTS/cacert.pem"

echo "built iOS core artifacts: $ARTIFACTS"
