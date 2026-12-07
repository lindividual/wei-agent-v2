# Wei / Deng agent v2

MoonBit-native cross-platform agent UI. `deng` owns model/effects/semantics; thin platform shells mirror the semantic tree as native controls or rasterize it to canvas.

权威协议与平台优先级见 [deng/docs/protocol-v0.1.md](deng/docs/protocol-v0.1.md)。

## Bootstrap

```bash
curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash
export PATH="$HOME/.moon/bin:$PATH"
moon update
```

## Validate

```bash
moon fmt --check
moon test --target native
bash wei/shell/macos/build.sh
python3 scripts/dengtest.py --backend macos
```

iOS Simulator validation (real simulator cross-compile, pinned OpenSSL + Mozilla CA bundle, keyboard/safe-area/lifecycle smoke):

```bash
bash wei/shell/ios/build.sh
python3 scripts/dengtest.py --backend ios

# Xcode project path: generates the project, creates a fresh simulator,
# configures English + Pinyin keyboards, and runs native-editing XCUITests
# (typing, pasteboard, selection/cut/paste, and real Pinyin composition).
brew install xcodegen
bash wei/shell/ios/test-xcode.sh test
```

Device validation and signed archive/export path:

```bash
# Compile/link the Release device target without signing credentials.
IOS_DEVICE_COMPILE_ONLY=1 bash wei/shell/ios/build-device.sh

# Archive/export when an Apple development identity and provisioning exist.
APPLE_DEVELOPMENT_TEAM=<team-id> bash wei/shell/ios/build-device.sh
```

Android compile and deterministic runtime validation:

```bash
export ANDROID_HOME="$HOME/Android/Sdk"
ABI=arm64-v8a bash wei/shell/android/build.sh build
python3 scripts/dengtest.py --backend android
ABI=arm64-v8a bash wei/shell/android/build.sh release
```

The Android runtime smoke uses a booted emulator or an already connected device selected explicitly by serial. It creates/configures a deterministic low-resolution API 28 AVD when needed, disables the hardware keyboard/cameras, lowers emulator vsync, batches device setup, skips unchanged APK installation by hash, dismisses the keyguard, retries package installation while the emulator finishes booting, and restores the original font scale and input method. On macOS VMs without HVF (`kern.hv_support=0`) it falls back to slow TCG emulation and automatically reuses a quick-boot snapshot after the first boot; first boot can still take tens of minutes. CI runs the same runtime smoke on a KVM-backed x86_64 Linux emulator; Linux is only the emulator host here, not a product-platform priority. `WEI_ANDROID_SNAPSHOT=off` disables quick-boot snapshot use, `WEI_ANDROID_SNAPSHOT=save` refreshes it at shutdown, and `WEI_ANDROID_GPU=<mode>` overrides the emulator GPU backend for local performance debugging.

Unsigned release compilation is part of the build gate. Signed release APKs use environment-only credentials and are never committed:

```bash
export WEI_ANDROID_KEYSTORE=/path/to/upload.keystore
export WEI_ANDROID_KEYSTORE_PASSWORD=...
export WEI_ANDROID_KEY_ALIAS=...
export WEI_ANDROID_KEY_PASSWORD=...
ABI=arm64-v8a bash wei/shell/android/build.sh release
```

The debug APK includes a test-only input method (`dev.wei.android/.TestInputMethodService`) so the smoke can drive real IME composition without depending on a Chinese keyboard bundled in the emulator image. Compose semantic test tags are exposed as uiautomator resource IDs only for automation lookup; user-facing accessibility labels are unchanged.

The smoke launches the real semantic shell with isolated state, then drives it through loopback debug JSON using only semantic automation:

- `ui_tree`
- `ui_input` / `ui_tap` / `ui_submit` by `test_id`
- `wait_for` semantic conditions
- `settle` / `wait_settle`
- `trace_start` / `trace_stop` / `trace_replay`
- versioned `state`
- shell-owned `platform` diagnostics on iOS and Android: safe/system-bar insets, keyboard inset and visibility, scene lifecycle, font scaling

No coordinates or screenshots are required. The deterministic path needs no live model credentials; for iOS, setting `WEI_LIVE_API_KEY` additionally performs one real provider TLS roundtrip without logging or persisting the key.

## Agent debugging

Start the built macOS shell with a debug port. Port `0` asks the OS for a free port and prints `WEI_DEBUG_ACTUAL_PORT=<port>` to stderr:

```bash
WEI_HOME=/tmp/wei-home WEI_DEBUG_PORT=0 \
  wei/shell/macos/WeiShell/Wei.app/Contents/MacOS/Wei
```

Example:

```bash
printf '{"cmd":"ui_tree"}\n' | nc 127.0.0.1 9877
printf '{"cmd":"ui_input","test_id":"composer.input","text":"整理一下"}\n' | nc 127.0.0.1 9877
printf '{"cmd":"wait_for","test_id":"composer.input","text":"整理"}\n' | nc 127.0.0.1 9877
printf '{"cmd":"wait_settle"}\n' | nc 127.0.0.1 9877
```

Use stable `test_id` selectors first. Coordinates (`tap x/y`) remain only as a low-level fallback.

## Platform direction

Primary: macOS + iOS + Android. Linux/X11 remains a low-cost headless contract-test reference; Windows is secondary until the semantic protocol hardens.
