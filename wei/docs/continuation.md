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


## 2026-12-04 更新：debug bridge + 流式端到端打通

### 里程碑
- **M2-C2 通过**：真 provider（DeepSeek）流式对话端到端验证，全程机械驱动无人工（wei/test/debug_drive.py）
- **debug bridge**（deng/shell/debug.mbt）：loopback TCP JSON 协议，命令镜像 FFI 表面 + frame 查询。`WEI_DEBUG_PORT` 环境变量启用。这是 agent-native 框架的基石——agent 可自测交互
- Exact（expo/exact）调研完成：agent 契约十操作。差距与路线图：语义树+testId 寻址（P0）、state 内省（TEA 免费）、settle/确定性时钟（分层）、tools/intents。debug bridge 是其地基

### 关键根因（血泪级别，勿再踩）
1. **`NSApp.postEvent` 唤不醒安静应用的 mach_msg 等待**——posted event 只进内存队列不 signal mach port 集合。waiter 线程已检测到事件、调了 wakeup、主线程永远不醒。临时方案：poll 超时上限 20ms（契约允许提前返回）。正解待做：CFRunLoopWakeUp 已加但不足以唤醒 DPS 等待，可能需要 mach port 或 runloop source 方案
2. **async 生态**: bind 走线程池（非阻塞 IO 也走），完成通知链：worker→event bus→waiter 线程→wakeup callback→主循环 poll 返回→get_events→reschedule
3. **moonbit 字符串是 UTF-16**——`strings(1)` 验证二进制内容会误报，用 utf-16-le 编码搜索
4. spawn_bg 闭包内 async fn 直接写即可；allow_failure=true 会静默吞错——调试期间先裸跑
5. 测试里 serve_debug 用固定端口会泄漏 listener（结构化并发取消在 accept 上似乎不生效）；正确做法是 port 0 + 回读实际端口，待做。debug_wbtest 因此删除，debug_drive.py 是唯一回归

### 状态
- 53/53 测试绿。Wei.app 功能：窗口渲染、composer、AskDock 激活、IME、流式对话全通
- 应用启动：WEI_DEBUG_PORT=9877 wei/shell/macos/WeiShell/Wei.app/Contents/MacOS/Wei
- 验证：python3 wei/test/debug_drive.py

### 下一步（优先级序）
1. 语义树 + testId + 按名 tap + 结构化回报（Exact 对齐，最大 agent 效能杠杆）
2. state 内省（TEA model dump 进 debug bridge）
3. poll 20ms cap 的正解（mach port 唤醒）
4. serve_debug port 0 支持
5. settle 命令（静止态查询）


## 2026-12-04 深夜：真实路径排障进展（未完成，精确现场）

### 已确认的事实（全部有证据）
1. **渲染管线完全正确**：窗口级截图（screencapture -l<wid>，比桌面截图清晰得多）证明气泡/标题/✕/发送按钮全部正确渲染，文字颜色 alpha 全部 ff 无问题
2. **模型/kernel/流式全部正确**：state 命令读到的 items/draft/sending 与帧内容一致
3. 已修复并验证 compile：becomeFirstResponder 确定性激活、on_conv_event 调 @shell.invalidate()（此前异步路径从不触发重绘——机械测试测不到因为 bridge frame 查询绕过脏标记）、applyFrame 不再清空 IME 组合态（hasMarkedText 守卫）

### 用户报告仍未解决的两个症状（二进制确认含修复，进程唯一）
1. 用户气泡在回复到达时才出现，而非 submit 后立即出现
2. 首次聚焦中文输入吞字

### 强烈怀疑方向（按优先级）
- **重绘时序的实证缺口**：需要「注入 submit + screencapture -l 连拍」确定气泡可见的精确时刻。bridge 无法观测重绘（测试缺口），但连拍截图可以补上
- kernel conv.say() 里用户 item 的 append 时机——是否真在 task 启动后立即写？还是等什么
- IME 吞字：激活时机修复后布局不再跳动，但`input.frame = ...` 每帧重设是否仍会重置 field editor——若还会，需要只在 rect 变化时才赋值
- **20ms poll cap 的连锁效应**：repaint 检查在 poll 尾部，但 sendEvent 内联的 FFI 调用与 frame pull 的次序值得复查

### 关键工具用法（下次直接用）
- 窗口截图：`WID=$(swift /tmp/winid.swift)` 然后 `screencapture -o -l$WID out.png`（winid.swift 在 /tmp，重建：CGWindowList 按 owner==Wei 取 kCGWindowNumber）
- state 查询：`printf '{"cmd":"state"}\n' | nc -w2 127.0.0.1 9877`
- frame 全文：`{"cmd":"frame"}` 同上

### 教训
- 「机械测试全绿」覆盖不了重绘路径——bridge frame 查询绕过脏标记。agent-native 契约需要把 repaint 计数/脏标记状态纳入可观测面（对接 Exact 的 perf/frames 思路）
