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
python3 scripts/smoke-macos-automation.py
```

The smoke launches the real macOS SwiftUI semantic shell with isolated `WEI_HOME`, then drives it through loopback debug JSON using only semantic automation:

- `ui_tree`
- `ui_input` by `test_id`
- `ui_tap` by `test_id`
- `wait_settle`
- versioned `state`

No coordinates, screenshots, or live model credentials are required.

## Agent debugging

Start the built macOS shell with a debug port:

```bash
WEI_HOME=/tmp/wei-home WEI_DEBUG_PORT=9877 \
  wei/shell/macos/WeiShell/Wei.app/Contents/MacOS/Wei
```

Example:

```bash
printf '{"cmd":"ui_tree"}\n' | nc 127.0.0.1 9877
printf '{"cmd":"ui_input","test_id":"composer.input","text":"整理一下"}\n' | nc 127.0.0.1 9877
printf '{"cmd":"wait_settle"}\n' | nc 127.0.0.1 9877
```

Use stable `test_id` selectors first. Coordinates (`tap x/y`) remain only as a low-level fallback.

## Platform direction

Primary: macOS + iOS + Android. Linux/X11 remains a low-cost headless contract-test reference; Windows is secondary until the semantic protocol hardens.
