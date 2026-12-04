# wei v2 MoonBit 重写——续作指南

> 工作原则：生产级别，无临时/妥协方案。验证门禁：`moon test --target native`（不用 `moon build`，库包 exe 链接报错是工具链噪音）。framework 被 v2 拉着走，不超前。原 Swift v2 是行为参照，不改。

## 已定型的事实（不要重新推导）

**集成架构**：Swift 壳拥有进程 main()，启动后调 `wei_run()` 交出控制权且不返回。`run_async_main` 驱动主线程；AppKit 事件循环作为 `ExternalEventLoop` 接入（`wei/shellmain/main.mbt` 已实现 trait）。**所有 MoonBit 代码跑在主线程**（async 库只把 kqueue 等待放到专用线程），流式 delta → ConvEvent → TEA dispatch 是同线程直接调用，无任何跨线程编排。

**壳必须提供的 4 个符号**（weak stub 已在 shellmain/shell_stub.c）：
- `wei_shell_init() -> int32`：NSApp+窗口+DengView 就位，注册事件钩子
- `wei_shell_poll(timeout_ms) -> int32`：手动泵事件——`nextEventMatchingMask(NSEventMaskAny, untilDate, inMode: NSDefaultRunLoopMode, dequeue: true)` + `sendEvent` 循环到 deadline；**每次返回前检查 `deng_dirty()`，脏则 `deng_frame(w,h)` 拉帧重绘并同步 overlay**（流式刷新的唯一通道，零轮询浪费）
- `wei_shell_wakeup()`：async 等待线程调用唤醒主循环——`postEvent` 一个 dummy NSEvent（AppKit 少数线程安全操作）；**不得碰 MoonBit 对象**
- `wei_shell_terminate()`：清理

**壳的职责清单**（业务为零）：画 display list（rect/text/clip，**颜色是 ARGB 0xAARRGGBB**）、CoreText 测文本（`deng_measure_text`，宽高×64 定点打包——参照 deng/macshell/measure.swift）、NSTextField overlay（位置/值/placeholder/focused 全来自 frame JSON）、报坐标（tap/wheel）、键拦截（Escape/↩/⇧↩/⌘↩ → `deng_key` 语义名）、输入框 first responder → `deng_input_focused`。**命中测试永远在 MoonBit 侧**。

**FFI 字符串对象模型**（血泪教训，细节在 moonbit.h）：moonbit_string_t 有 8 字节头（rc+meta 长度）。传入用 `moonbit_make_string_raw`+用后 decref；读出从头读长度；返回帧字符串要 decref。参照 deng/macshell/main.swift 的正确实现。

**kernel 使用**：`@app.compose(root)` 是组装根（WEI_HOME 或 ~/.wei）。credentials.json 0600，env WEI_API_KEY/DEEPSEEK_API_KEY 优先。第一刀无设置 UI——没 key 时 conv=None，发送走不通（设置流程是后续 slice，先手动放 credentials.json: `{"apiKey": "..."}`）。

## 下一步（按序）

1. **wei/shell/macos/**：生产级 .app——Info.plist、bundle 布局、构建脚本（swiftc 直接编译或 SwiftPM，链 moon bit 产物 .o/.a）。参照 deng/macshell/build.sh 但升级为真 bundle。验证：窗口起来、composer 可输入、mask 开合、滚动、流式回复真实到达。
2. 端到端真 provider 一轮对话。
3. 之后的 slice：任务系统（⌘↩ 派任务、进程编排）、四视图骨架、设置 UI。参照 docs/product-architecture-v2.md 与原 v2 行为。

## 测试资产（改动必须先跑）

- `moon test --target native`：51/51 全绿基线（kernel 27 + app 6 + deng 18 左右）
- kernel 端到端测试是真实本地 SSE 服务器，不是 mock——传输改动后必须保持这个性质
