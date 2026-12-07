# wei v2 MoonBit 重写——续作指南

> 工作原则：生产级别，无临时/妥协方案。验证门禁：`moon test --target native`（不用 `moon build`，库包 exe 链接报错是工具链噪音）。framework 被 v2 拉着走，不超前。原 Swift v2 是行为参照，不改。

## 2026-12-06 更新：semantic protocol v0.1 与 agent automation v1

当前跨平台权威协议收敛到 `deng/docs/protocol-v0.1.md`：semantic tree 是唯一 UI authority；canvas/display-list 只是 raster backend，macOS/iOS/Android 是产品优先平台，Linux/X11 只保留为低成本 contract-test 参照，Windows 暂缓。

已落地的基础能力：

- `deng/core` 统一 op serialization，`ops` document 带 `version` 与单调 `seq`；op 集合新增 `move`。
- Reconciler 支持 keyed sibling reuse/reorder、remove 递归释放 handler、存活实例的 handler id 稳定复用，不再每帧泄漏 handler identity。
- 语义节点支持 `test_id`、semantic role、accessibility label/hint/state；composer 已有稳定 id：`composer.input`、`composer.send`、`composer.submit_task`。
- debug bridge 新增 `ui_tree`、`ui_tap`、`ui_input`、`ui_submit`、`settle`、`wait_settle`；`state` 改为 `version:1` introspection schema。
- macOS/iOS SwiftUI shell 与 Android Compose shell 都消费同一份 versioned semantic ops，支持 `move`、accessibility/test id 映射与 protocol version guard。iOS 构建已从对象重链 probe 替换为真实 iOS Simulator 交叉编译：`MOON_CC/MOON_AR` 使用 iphonesimulator clang/ar，构建脚本校验 `shellmain.o` 是 platform-7 Simulator object，不再 patch Mach-O load command。
- controlled input contract 已进入三端：backend 区分 in-flight echo acknowledgement 与 authoritative reset/transform，快速输入时不再用旧 op batch 覆盖用户后续 echo；selection、IME composition、clipboard 在 v0.1 明确归平台原生 text editor 拥有。
- 无凭证/无 runtime 的 send 现在会完成失败 turn 并恢复未发送 draft，不会把 `sending` 永远卡在 true 或静默丢用户输入；这是 deterministic settle 和可控输入正确性的前提。
- debug bridge 新增 `wait_for`（test_id + text/state/focused 条件）、deterministic `trace_start/trace_stop/trace_replay`；`WEI_DEBUG_PORT=0` 的实际端口通过 stderr/logcat 的 `WEI_DEBUG_ACTUAL_PORT` 暴露。
- iOS/Android shell 都上报 shell-owned `platform` diagnostics：safe/system-bar insets、screen scale/size、software keyboard visibility/inset、`scene_phase`、字体缩放事实；iOS 使用 Dynamic Type category，Android 使用 font scale。iOS SwiftUI 文本用系统 Dynamic Type 缩放，输入/按钮满足 44pt 最小触控高度。iOS TLS 使用按版本与 SHA256 pin 的 OpenSSL simulator build + Mozilla CA bundle；`WEI_LIVE_API_KEY` opt-in smoke 已完成真实 provider TLS roundtrip。
- `scripts/dengtest.py` 是统一 deterministic conformance 入口；macOS 与 iOS smoke 都在真实 semantic shell 中覆盖 ui_tree/test_id input/tap/submit/wait_for/settle/trace/missing-runtime draft restore。iOS smoke 还覆盖 platform diagnostics、真实软件键盘 inset、Dynamic Type、background/foreground resume。Android smoke 使用 deterministic serial-aware emulator/device harness；本 VM `kern.hv_support=0` 时自动退回慢速 TCG emulator（首次启动可能需要数十分钟）。
- iOS 现在有 XcodeGen 生成的 `WeiShell.xcodeproj` 路径：`wei/shell/ios/test-xcode.sh` 每次创建干净 simulator、预置英文与简体拼音键盘、禁用硬件键盘，并用 CoreSimulator 私有键盘配置接口激活输入模式。普通 native-editing XCUITest 先按英文运行，随后单独切换 Pinyin 运行 IME 测试，避免键盘顺序依赖。
- iOS native editor 是 custom `UITextField` representable：marked text 不进入 semantic `input` echo；XCUITest 通过 debug bridge 验证组合期间 `draft_len=0`，Space 提交候选后 `draft_len=2` 且字段为「你好」。同一 suite 还覆盖真实 typeText、系统 pasteboard paste、Select All/Cut/Paste roundtrip。
- iOS device 路径分为两层：`IOS_DEVICE_COMPILE_ONLY=1 bash wei/shell/ios/build-device.sh` 验证 unsigned Release iphoneos compile/link；有 Apple development identity/provisioning 后用 `APPLE_DEVELOPMENT_TEAM=<team-id> bash wei/shell/ios/build-device.sh` archive/export。当前 VM `security find-identity -v -p codesigning` 为 0，签名包和真机运行是凭证/设备阻塞，不是构建阻塞。

验证基线已提升为：`moon fmt --check`、`moon test --target native`、`bash wei/shell/macos/build.sh` + `python3 scripts/dengtest.py --backend macos`、`bash wei/shell/ios/build.sh` + `python3 scripts/dengtest.py --backend ios`、`bash wei/shell/ios/test-xcode.sh test`、`IOS_DEVICE_COMPILE_ONLY=1 bash wei/shell/ios/build-device.sh`、Android `ABI=arm64-v8a bash wei/shell/android/build.sh build`、`ABI=arm64-v8a bash wei/shell/android/build.sh release`；Android runtime 在加速 emulator 或设备上跑 `python3 scripts/dengtest.py --backend android`。

后续平台路径：不要再发明第二套语义协议。iOS 下一步只剩在有 Apple signing credentials 与实体设备的环境做 signed archive/export 和真机验证；Android 下一步是在有 HVF/KVM 或真机的环境重复 runtime smoke，并补触摸/滚动性能与分发签名供应链验证。

## 2026-12-05 更新：macOS 默认后端切换为 SwiftUI 语义壳

`wei/shell/macos/build.sh` 现在构建默认生产 macOS 后端：`wei/shell/macos/swiftui/main.swift`。这个后端不再把语义树 rasterize 成 display list，而是消费 `deng_ops` 的 widget-tree op batch，把 `column/row/overlay/scroll/text/button/text-input` 镜像为 SwiftUI 原生控件；`deng_ui_event` 通过 handler id 回到 `WeiApp.dispatch`，effects 仍归 MoonBit。

原 AppKit display-list 壳保留在 `wei/shell/macos/main.swift`，用 `wei/shell/macos/build-appkit.sh` 构建，作为性能基线和回退路径。四个 shell FFI 符号与 dirty/ack 时序契约不变；变化的只是 dirty 后拉取的是语义 ops 还是 canvas frame。 seeded 验证覆盖：启动渲染、⌘K 搜索、composer 输入与 submit 清空、流式回复增量、原生滚动、mask 空白点击关闭。

已知边界：SwiftUI 后端布局还不是 canvas 的 pixel-parity（尤其气泡宽度/对齐）；`drawAck` 在语义后端表示 op batch 已应用，不表示 compositor-visible vsync。下面早期 display-list 契约记录仍适用于 AppKit fallback 与跨平台 canvas 后端，不要误读为 SwiftUI 语义壳的实现方式。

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

## 2026-12-05 早晨：submit+连拍实证（用户气泡并未等回复）

### 实验资产与前提
- 新增 `wei/test/submit_burst.mbtx`：debug bridge 注入 input/submit（可选 `real-enter` 用 System Events 按真实 Return），并行 `screencapture -l<wid>` 连拍，输出统一毫秒时间轴。
- 修正 macOS 构建脚本：`set -o pipefail`，并取消 moon build 的 `|| true` 掩盖；此前 `swiftc ... | head` 会把 Swift 编译失败伪装成“built”，导致旧二进制继续被运行。`hasMarkedText` 编译修正后，当前二进制才确实包含 repaint/invalidate 修复。
- 截图权限是 TCC responsibility chain 问题，不是渲染问题；授权后的 shell 里 `screencapture -o -l<wid>` 稳定成功。

### 注入 submit 实验（`/tmp/wei-submit-burst-20261205-083316`）
- submit write `t=450ms`，ack `t=459ms`。
- state 首次 `items:2` `t=464ms`；display list 首次包含 `BURST12345` `t=466ms`。
- `items:1` 从未被采样到（用户 item 与 assistant placeholder 背靠背插入，符合现有架构）。
- `cap_005`（结束 `t=441ms`）仍是 composer 基线；`cap_006`（`447–516ms`）已经显示 **用户气泡 + assistant `...` placeholder + 输入框清空**。
- 回复正文在约 `cap_012`（`895–963ms`）才出现，远晚于用户气泡。

结论：注入 submit 路径下，用户气泡在 submit 后 **≤66ms** 内已上屏，且比回复正文早数百毫秒。

### 真实 Return 实验（`/tmp/wei-realenter-burst-20261205-083547`）
- 文本仍由 bridge 预填，Return 由 System Events 发出，隔离验证真实 key → NSTextField action → submit 路径。
- osascript 返回 `t=554ms`；state 首次 `items:2` `t=571ms`；display list 首次含文本 `t=584ms`。
- `cap_007`（结束 `t=573ms`）仍是基线；`cap_008`（`579–643ms`）已经显示用户气泡 + placeholder。
- 该轮直到 `t=1464ms` 仍是 `sending:true`，所以气泡显然不是“回复到达才出现”。

结论：真实 Return submit 路径同样即时；最迟在 state 后约 72ms 内上屏，且远早于回复完成。

### 当前判断
1. “用户气泡等到回复才出现”在当前真实构建中 **不能复现**；最可能解释是此前运行的确实是旧二进制——构建脚本曾静默吞掉 `hasMarkedText` 编译错误，导致“二进制确认含修复”的判断失真。
2. 仍可改进但非本次根因：submit 语义上依赖异步任务启动后才 append user item，`items:1` 外部不可观测；如要极致及时/语义清晰，可考虑 submit 同步乐观插入用户 item。
3. 输入/IME 吞字仍是独立问题。已做合理加固：`applyFrame` 只在 rect 变化时重设 `input.frame`，避免每帧扰动 field editor。System Events 快速键入在中文输入源下结果受 IME 组合态影响，不能据此单独定性；下一步需要专门做 IME 组合态事件级实验。
4. 测试基线：`moon test --target native` 53/53 绿；macOS shell build 现在编译失败会真实失败，不再假阳性。

## 2026-12-05 上午：跨平台 repaint 契约仪表（Linux 可测，像素证据分级）

### 契约分层

repaint 证据必须分级，不能把后一层 claim 建立在前一层上：

1. **L0 语义状态**：submit 已处理；model 已包含 user/assistant item。跨平台。
2. **L1 框架重绘契约**：事件进入 shell、dirty 标记、frame pull begin/end、frame seq。跨平台。
3. **L2 后端绘制执行**：真实后端执行完某一帧 display list 后回调 `deng_draw_ack(frame_seq)`。这层证明“后端绘制代码跑了”，跨平台契约相同，但每个后端必须真的接 hook。
4. **L3 合成器/屏幕像素**：操作系统 compositor 把窗口像素呈现给用户。平台相关；只能由 macOS 截图、Linux X11/Wayland 截图或等价像素证据验证。

`draw_ack` 不是 L3；`frame` debug 查询也不是重绘（它是 observation，不清 dirty）。

### 已实现

- `deng/shell/paint_probe.mbt`：单调事件序列、毫秒时间戳、frame seq、invalidation/dirty/frame/draw counters；`paint_report` / `reset_paint_probe` 经 debug bridge 暴露。
- `wei/app` 对 `ItemAppended` 打语义标记：`model_item_appended:user` / `assistant`。
- macOS shell 解析 frame `seq`，`draw(_:)` 末尾回调 `deng_draw_ack`。
- `submit_burst.mbtx` 输出统一 `PAINT_EVENT kind=... t=... frame=...` 时间轴。

### Linux/headless 验证结果

- `moon test --target native deng/shell`：1/1 通过。测试用 fake shell backend 验证顺序：`shell_enter → dirty → shell_exit → frame_pull_begin → frame_pull_end → draw_ack`，并验证重复 invalidate 只产生一次 dirty transition。
- `moon test --target native wei/app`：6/6 通过，包含 user/assistant semantic paint marks。
- `moon check --target native wei/shellmain`：0 errors。
- macOS `wei/shell/macos/build.sh`：构建通过。

### macOS 实证现场（部分有效）

`/tmp/wei-paintprobe-102158` 运行中 probe 本身工作：submit/dirty/frame pull 同在 `t=472ms`，frame pull end `t=473ms`，`draw_ack frame=1` `t=474ms`。这证明 AppKit 后端 hook 真实被调用。

该运行**不能**作为用户气泡语义/像素结论：`WEI_HOME` 是空隔离目录，state 一直 `items:0`；窗口级 `screencapture -l<wid>` 全部失败（全屏截图可成功，窗口在 CGWindowList 中也确实 onscreen）。因此它只证明 L1/L2 仪表链路，不证明 L3。

### Linux 真实像素缺口与正确方向

当前 v2 **没有 Linux 生产 shell 后端**；Linux/headless 契约通过不等于 Linux 用户可用。不要把 macOS 当唯一验证路径，也不要用浏览器 shell 偷换目标（仓库既有架构文档明确排斥浏览器 HTML 渲染作为产品前端）。

正确方向是 **Linux 原生 shell**：与 macOS 一样，shell 只拥有窗口、事件泵、文本/绘制和输入，MoonBit 继续拥有语义、hit testing 与 display-list/repaint 契约。Linux 没有单一“系统 toolkit”，具体可在 X11/Wayland + Cairo/Pango 或 GTK/Qt 之间评估，但不应把 BUI 当产品后端；旧 `wei-agent/bui` prototype 只能作为所有权分层参考。下一 slice 应先做 Linux native shell 技术选型与最小 spike、接 `draw_ack`，再用 X11/Wayland 截图做 L3 验证。

## 2026-12-05 中午：Linux GTK vs X11/Cairo/Pango spike 对比

### 新增 X11 spike

`wei/shell/linux/x11_shell.c` + `build-x11.sh`：X11 拥有窗口与事件泵，Cairo/Pango 拥有像素、文本绘制与测量，MoonBit 继续拥有语义、hit testing 与 display list。与 GTK spike 的关键差别是，X11 spike 已经通过静态链接构成 **in-process shell**：C 侧提供强符号 `wei_shell_init/poll/wakeup/terminate` 与 `deng_measure_text`，直接覆盖 headless weak stubs；不再经 loopback debug bridge 驱动 core。

### 同一验证协议的结果

验证均使用 dummy key + local mock SSE provider，并用 xdotool 走真实 X11 键盘输入。

- X11：输入 `X11NATIVE456` 后 submit；截图 `/tmp/wei-x11-native-submit.png` 显示用户气泡和 `Linux 回复` 真实像素。counters：`framePulls:16 / frameSeq:16 / drawAcks:16 / dirty:false`，每个 pulled frame 都被立即绘制并 ack。
- GTK：输入 `GTKNATIVE789` 后 submit；截图 `/tmp/wei-gtk-native-submit.png` 同样显示真实像素。counters：`framePulls:18 / frameSeq:18 / drawAcks:3 / dirty:false`；GTK draw 会被 compositor/toolkit 合并，draw_ack 不与 frame pull 一一对应。这不等于丢帧，但意味着 GTK 的 ack 粒度是 toolkit paint，不是 MoonBit frame。
- `moon test --target native deng/shell`：1/1；`moon test --target native wei/app`：6/6。

### 工程判断

| 维度 | GTK spike | X11/Cairo/Pango spike |
| --- | --- | --- |
| 架构贴合 | Python GTK shell + 独立 core + debug bridge；只算 development spike | 单一可执行文件，in-process，结构最接近生产 shell |
| display-list 阻抗 | 低，Cairo/Pango 可直接画 | 低，Cairo/Pango 直接画 |
| 输入语义 | GTK Entry 很强，但拥有自己的编辑/焦点/IME 语义，边界容易渗漏 | shell 手写 ASCII 编辑，语义薄；IME/选择/剪贴板成本高 |
| 重绘模型 | toolkit 合并 redraw；ack 表示 GTK paint | shell 每帧主动 draw；ack 与 frame pull 对齐，最适合验证契约 |
| 文本 shaping | Pango，中文可显示 | 同一套 Pango，测量与绘制一致性更可控 |
| 部署 | GTK 依赖重，但系统集成多 | 依赖较薄，但 Wayland/IME/a11y 需自己补 |

结论：GTK 是验证 display-list 与像素链路最快的参照物；X11/Cairo/Pango 更符合 PocketJS 式“共享核心 + 薄 host”架构，应作为 Linux 原生 shell 的继续方向。这个 spike 验证的是 thin-host 可行性，不是“只支持 X11”的最终承诺；Wayland 后端可以复用同一 display-list、输入语义和 Cairo/Pango 文本层。

当前未完成项：IME/中文组合输入、完整 UTF-8 编辑（grapheme 光标/选择）、剪贴板、wake pipe/eventfd（现在 poll cap 20ms）、accessibility、Wayland 后端、cJSON 依赖是否保留。

### Wayland native client spike（同日补验）

新增 `wayland_shell.c` + `build-wayland.sh`：不经过 GTK/XWayland，直接使用 `xdg-shell + wl_shm`，双 buffer 共享内存像素，Cairo/Pango 绘制与测量，仍是 in-process MoonBit shell。构建时用 `wayland-scanner` 生成 xdg-shell binding，生成物不进仓库。

验证环境是 nested Weston（X11 backend）+ dummy key/local mock SSE provider。真实键盘输入 `WAYLAND789` 后 submit，state 为 `items:2`；counters：`framePulls:14 / frameSeq:14 / drawAcks:14 / dirty:false`。截图 `/tmp/wei-wayland-native-submit.png` 是 Weston compositor 输出中的真实像素，用户气泡和 `Linux 回复` 可见。

实现中暴露了两个典型 Wayland 成本，已修正：

1. 协议版本必须按 compositor advertised version 绑定；Weston 9 只给 `xdg_wm_base` v1，请求 v2 会直接协议错误。
2. seat/pointer 高版本 listener 必须补齐 frame/axis 相关 opcode；漏掉 v5 的 optional opcode 会在第一次 pointer enter 时断开 client。

工程判断：Wayland 比 X11 更冗长——shm 双 buffer、surface commit、xdg configure/ack、seat/xkb、pointer frame/axis 都要自己处理；但它更符合现代 Linux compositor 模型，也没有 X11 的全局坐标/旧输入栈包袱。X11 与 Wayland 两个 spike 证明真正应该抽象的是 **Linux shell common core**（frame JSON、display-list 绘制、输入 overlay、measure、repaint ack），display backend 只保留窗口系统 glue。下一步应先抽这层共用代码，再补 IME/wakeup；不要继续在两个 backend 里复制粘贴。

### Linux shell common core 与压力测试（同日中午）

已将 X11/Wayland 共享部分抽到 `linux_shell_common.h/.impl.h`：frame JSON、display-list 遍历、Cairo/Pango 文本、输入 overlay、UTF-16/UTF-8 转换和 measure 现在只有一份；backend 文件只保留窗口系统 glue。`x11_shell.c` 从约 530 行降到 188 行，`wayland_shell.c` 为 473 行（主要是协议 listener/shm buffer）。

 resize 测试暴露并修复一个契约缺口：backend 尺寸变化不会自动 invalidate，导致不会按新宽高重新排版。新增 `deng_resize(width,height)` export；X11 `ConfigureNotify` 与 Wayland `xdg_toplevel.configure` 都调用它。X11 实测 520×680 → 850×900 后 counters 为 `framePulls/frameSeq/drawAcks = 1/1/1`，证明重排与绘制执行。

X11 压力结果（debug bridge 注入，850×900）：

- 超长混合中英文消息（75 行重复 + 结尾标记）：submit 到 `items:2/sending:false` 约 91ms；counters 4/4/4。截图 `/tmp/wei-x11-stress-huge.png`。
- 再连续 16 轮短消息形成长列表：每轮约 83–107ms；最终 counters 64/64/64。截图 `/tmp/wei-x11-stress-list.png`。
- 像素暴露一个上层布局问题：长列表滚动位置下，固定标题「对话」会叠在顶部气泡文字上；这不是 backend 绘制失败，而是 MoonBit 布局/clip/scroll z-order 需要单独修。

Wayland 压力结果：普通输入/提交已验证，但同样超长消息在非 ASAN binary 中触发 `malloc(): unsorted double linked list corrupted`；ASAN binary 能完成 `items:2`，说明存在内存破坏或生命周期 bug 且被 allocator/layout 掩盖。初步排除输入截断（已将 INPUT_CAP 升到 65536），也补了 resize 后 stale wl_buffer 尺寸不匹配防护，但根因尚未定位。不能把 Wayland spike 当稳定后端；下一步应用 ASAN/valgrind 对 huge-frame 路径做最小复现，重点查 shm buffer 生命周期、MoonBit string 转换、cJSON 拷贝和 Cairo/Pango 所有权。

追加排障：Wayland huge-frame 崩溃不是 shell pixel buffer 导致的。valgrind 明确显示 `daqing/sqlite` native opaque pointer ownership bug：`sqlite3_finalize` 释放 statement 后，MoonBit drop wrapper 时把 sqlite allocation 当 MoonBit object 做 RC 读写。临时修复是在 `wei/kernel/storage.mbt` 中显式 finalize 后 retain wrapper，避免 drop；这不是上游依赖的正确终态，后续应 vendor/patch sqlite FFI 或改用整数 handle。修复后 Wayland 超长消息+16 轮长列表不再崩溃，34 items 完成；但暴露另一问题：双 buffer 忙时 frame 被跳过，65 pulls 只有 33 draw ack，且嵌套 Weston 截图可能变黑。滚动验证必须先修 Wayland frame callback/redraw 调度。

Wayland frame scheduling follow-up：压力测试暴露双 buffer 都被 compositor 占用时 `draw_frame` 直接跳过，缺 redraw 补齐；已加 `redraw_needed`，buffer release 后在 poll 中补画并延迟对应 ack。该修复已编译，但 nested Weston 滚动像素验证尚未完成，不能 claim scroll 通过。

### Shell 性能指标与长列表滚动（同日中午后续）

新增跨 X11/Wayland 共用的 shell 性能层，默认不写日志；`WEI_PERF_HUD=1` 在窗口右上角显示即时指标，`WEI_PERF_LOG=/path/perf.jsonl` 或未设置时按 `$WEI_HOME/perf.jsonl` 记录 JSONL。debug bridge 新增 `{"cmd":"perf"}`，字段包括 `fps`、`pullMs`、`drawMs`、`ackLatencyMs`、last/EMA、`framesStarted/drawn/skipped`、`redrawRetries/waits`、尺寸与 command count。这里的 FPS 是 shell frame commit 速率，不是 compositor vsync 采样；X11 无 vsync 节流时会显著高于真实刷新率。

Wayland frame scheduling 进一步修正为：挂起帧未成功补画前不再拉取更新 frame，避免新 frame 覆盖尚未 ack 的旧 frame；shm buffer 从 2 个增加到 3 个。12 轮长列表（24 items）每轮 submit→完成约 46–54ms；最终 `framePulls/frameSeq/drawAcks = 49/49/49`，不再丢 ack。初始 buffer busy 仍有 12 次首绘 skip、12 次 retry、24 次 wait，但都被显式记录并最终补画。EMA 约 `pull 1.1ms / draw 0.74ms / ack 7.2ms`。证据：`/tmp/wei-wayland-perf2.jsonl`、`/tmp/wayland-perf2-bottom.png`。

滚动语义用 debug wheel 验证：`dy=-240` 从底部 `WQ07..WQ11` 上移到 `WQ05..WQ09`，`dy=+240` 回到底部；每次 wheel 各产生 1 个 frame pull 与 1 个 draw ack。证据：`/tmp/wayland-perf2-up.png`。同时修正 backend wheel sign：X11 Button4/up 为负、Button5/down 为正；Wayland 直接传 positive-is-down 的 axis 值。限制：nested Weston 所在的 X server 随后停止响应，无法完成 XTest 原生 wheel 的像素验证；因此原生输入路径 sign 是按协议语义修正，尚需在正常 Wayland compositor 上复验。

长列表标题叠字也已缓解：dock close/header row 固定为 56px，长列表截图中「对话」不再压在第一条消息正文上。更完整的视觉设计仍应单独评审标题栏高度、滚动 clip 与 HUD 覆盖关系。

X11 性能 smoke 曾记录到 `pull 0.7–0.9ms / draw 0.3ms / ack 1.0–1.2ms`，但测试用 X server 后续挂起，未能完成同一轮最终二进制的长列表复测；该结果只作量级参考，不作为最终验收。

### 2026-12-05 X11 Unicode key input

- `x11_shell.c` now decodes Unicode keysyms (`0x01000000 | codepoint`) to UTF-8 when `XLookupString` cannot produce text. This covers direct Unicode key input and `xdotool type` CJK synthesis without pretending that full XIM/IME support exists.
- Verified on Xvfb: synthetic key input `中文输入测试` entered six characters into the real X11 shell; two BackSpace key events removed exactly two UTF-8 characters, then ASCII `OK` appended correctly (`中文输入OK`).
- Remaining input gap: real IME lifecycle/preedit, XIM/XIC negotiation, clipboard paste, and composition windows are not implemented.

### 2026-12-05 live X11 tool-use eval

- `scripts/eval-x11-live.py` launches the real X11 shell with isolated `WEI_HOME`, injects exact text through the debug bridge (until IME exists), submits live-model scenarios, and verifies SQLite/task/output truth rather than screenshots alone.
- Initial live matrix: explicit dispatch, self-contained forced dispatch, ordinary chat. After tightening the foreground prompt, all three passed once with real DeepSeek: ordinary chat created no task; both dispatch prompts created, completed, and wrote RESULT.md.
- Baseline checks live in `eval/x11-live-baseline`; full traces stay in ignored `eval/x11-live-last` because model text and timing are inherently variable. Treat one-off live failures as model variance, repeated failures as product regression.

### 2026-12-05 output detail view

- Outputs rows now have an explicit 「打开」 action. The detail view reads the promoted workspace file asynchronously, caps display at 50000 characters, and returns without mutating SQLite truth.
- Model test covers open/load/close state transitions; this is still plain-text rendering, not a Markdown renderer.

### 2026-12-05 cancel/steer checkpoint verification

- Deterministic task-runner tests now cover the two important mid-run semantics: a user steer written before the next model round is included in that round's request body, and cancellation during an in-flight HTTP round prevents completion/output promotion even if the model later returns `finish`.
- This validates checkpoint semantics honestly; it does not claim instant cancellation of the in-flight request itself.

### 2026-12-05 X11 clipboard paste

- `wei-x11` now handles Ctrl+V and Shift+Insert through the X11 `CLIPBOARD` selection using `UTF8_STRING`; pasted text enters the same composer editing path as typed text, including CJK.
- `scripts/test-x11-paste.sh` is a real X11 regression test: it starts Xvfb, a synthetic clipboard selection owner, presses Ctrl+V through xdotool, and verifies the debug state receives the pasted Unicode text. This is clipboard paste validation, not IME validation.

### 2026-12-05 X11 input-method context

- `wei-x11` now opens an XIM input-method context when an input method server is available and uses `Xutf8LookupString`, falling back to direct `XLookupString`/Unicode keysyms otherwise. Direct synthetic Unicode input and clipboard paste still pass on Xvfb.
- This is foundational XIM support only. It has not yet been validated against a real IBus/Fcitx session, and there is no in-app preedit window; preedit/status rendering and real IME end-to-end validation remain open.

### 2026-12-05 topic organization first slice

- Added `TopicBoard`: validated contiguous stream ranges, one-main-topic overlap rejection, explicit and recent-suffix annotation, rename/status transitions, and search indexing.
- Foreground tools now include `create_topic`, `rename_topic`, `archive_topic`, and `add_messages_to_topic`; tool context exposes exact topic ids and recent stream item ids so the model does not have to invent references.
- The Topics view now renders the durable topic projection and is refreshed with task/output snapshots. Merge, topic detail browsing, and richer topic-scoped context compression remain open.

### 2026-12-05 workspace and output search indexing

- Workspace `workspace_write` now indexes UTF-8 task files as `workspace` search documents scoped by task/topic; rewrites replace the prior index row.
- Promoted `RESULT.md` output indexing now uses the result body rather than only its path, and search groups display task files as `任务文件`.

### 2026-12-05 global search shortcut

- X11 Ctrl+K now reaches the app as the semantic `cmd+k` key and opens the global search surface; debug state exposes `search_active` for regression evidence.
- Verified on Xvfb with xdotool: Ctrl+K leaves the composer dock closed and sets `search_active=true`.

### 2026-12-05 durable history restore

- App startup now loads the authoritative SQLite conversation stream into the visible history projection. Previously a restart preserved the database but the UI only showed newly streamed items.

### 2026-12-05 durable task restart recovery

- Startup now requeues persisted Running tasks (clearing stale started/finished timestamps) and immediately pumps the task board. This matches checkpoint execution semantics: an interrupted task gets a new execution attempt rather than pretending the old process or HTTP round survived.

### 2026-12-05 SQLite native FFI ownership fix

- Root-caused the intermittent native memory corruption: `daqing/sqlite` declared raw `sqlite3`/`sqlite3_stmt` pointers as abstract MoonBit types instead of `#external` foreign handles. MoonBit therefore treated C allocations as MoonBit-managed objects; slow/large live responses merely made the corrupted heap visible.
- Vendored `daqing/sqlite` 0.4.0 into `vendor/daqing-sqlite`, added `#external`, and removed the statement/database retention workaround. Three consecutive full kernel runs with a real DeepSeek brief-agent smoke passed 66/66.
- The live smoke is opt-in through `WEI_LIVE_API_KEY` and never stores or prints the key.

### 2026-12-05 v2 projection completion pass

- Search hits now navigate into owning projections; message hits focus keyed chat bubbles, and workspace hits open a capped UTF-8 file detail while keeping task context.
- Task detail exposes goal/status/outputs/steps plus cancel/steer controls. Topic detail exposes annotated stream items and now has an explicit archive action.
- Topic merge is transactional in SQLite: ranges, tasks, outputs, and search rows move together; range position decoding was fixed. Composer metadata now records view plus exact topic/task/output ids and the composer shows a context chip.
- Task agents can explicitly `workspace_promote` auxiliary deliverables, so one task may have multiple durable outputs; `RESULT.md` remains runtime-promoted. Output/workspace detail renders a conservative Markdown subset (headings, bullets, fenced code, paragraphs).
- Foreground web verification tools exist: `web_search` (DuckDuckGo instant-answer JSON) and `fetch_url` (public HTTP(S), no credentials/local names/IP literals, streaming cap). They are single-fact tools, not batch crawling; DNS-layer SSRF resistance is not claimed.
- Brief cards now expose validated A2UI open actions for task/topic/output navigation, and the Brief view has manual refresh through the same deterministic surface → validated store → optional agent patch pipeline.

Validation at this point: kernel 76/76, app 27/27, `wei/shellmain` native check, `moon info && moon fmt`, `git diff --check`.

Remaining major gaps: richer topic rename/merge UI, real IBus/Fcitx validation and preedit, immediate in-flight HTTP cancellation, deeper A2UI templates/conditions, web-search quality evaluation, and Wayland product hardening after X11 contracts stabilize.

### 2026-12-05 topic refinement and scoped context compression

- `refine_topic` is now a foreground tool and a Topic detail action. It sends only the annotated topic transcript plus the prior summary to the provider, requires strict `{title,summary}` JSON, and writes through `TopicBoard::refine` only after validation; failures preserve the old summary. Runtime wiring passes the provider config explicitly rather than relying on global state.
- Composer topic context now annotates each completed turn as a contiguous topic range after the user/assistant items are durable. This is projection metadata over the same append-only stream, not a history fork.
- Prompt assembly is topic-scoped: current-topic detail is retained, other annotated topics are reduced to title/summary indexes and their exact recent-message previews are excluded from tool context, and untopiced traffic is limited to a recent global suffix. The exact stream remains available through SQLite/search.
- Long-context compression is summary-gated and pressure-gated: after 8000 characters, summarized topic ranges older than the recent 12-item suffix are replaced by durable summary lines. Empty summaries never cause compression.
- Validation: kernel 81/81, app 29/29, `wei/shellmain` native check, `moon info && moon fmt`, `git diff --check`.

### 2026-12-05 native click effect routing regression fix

- Root-caused the acceptance failure where output/topic details stayed at 「正在读取…」 and refine appeared dead: `CanvasApp::tap` applied click messages directly to the canvas model, bypassing `WeiApp.dispatch`; pure state changed, but every click-owned effect was skipped. Keyboard submit/streaming worked because those paths already used `WeiApp.dispatch`.
- `CanvasApp::tap_hit` now exposes hit resolution without mutation, and `WeiShellApp.tap` routes the hit message through effect-aware dispatch. The original `CanvasApp::tap` remains for simple framework consumers/tests.
- Operational notices now render globally above the composer instead of only inside the chat scroll, so long-running actions such as topic refinement show immediate progress on every view.
- Real X11 regression at `48274a3` passed: output detail rendered `RESULT.md`, topic detail loaded annotated messages, refine showed 「正在精炼话题…」 then persisted the refined title/summary, search input stayed in `global-search` with `draft_len=0`, and rename input stayed in `rename-topic`.
- Validation: deng/core 16/16, app 31/31, kernel 81/81, `wei/shellmain` native check, `moon info && moon fmt`, `git diff --check`.

### 2026-12-05 search scrolling, task truthfulness, and real XIM input

- Main page content now lives in a keyed scroll container, while the global search input remains fixed outside it. Scroll keys are page-identity-specific (`search`, topic/task/output/workspace detail), so deep search results can be reached without detail pages inheriting a negative offset.
- Task execution snapshots refresh immediately after `start_ready` persists Running. Runner completion notices now inspect the final durable task row: cancelled tasks report 「任务已取消」 rather than a false 「任务完成」.
- Focused X11 regression passed on `3d358bc`: long search results scrolled with real wheel input, a workspace hit opened with its detail top visible, running status appeared promptly, steer wrote only `task_steps`, and cancellation stayed truthful in UI/SQLite/notice.
- X11 XIM attachment was fixed by initializing locale modifiers (`setlocale` + `XSetLocaleModifiers`) and calling `XFilterEvent` before application key handling. Without those two pieces XIM could appear configured while every key bypassed the input method.
- Real IBus/libpinyin validation passed on `bbb1695`: `nihao` was consumed by IBus, the IBus candidate window appeared, and Space committed 「你好」 into the composer through real X11 keystrokes. This is not debug-bridge injection.
- Remaining input gap: in-app preedit/candidate UI (`XIMPreeditNothing|XIMStatusNothing` currently delegates presentation to IBus), Fcitx validation, and end-to-end submit-after-IME coverage.

### 2026-12-05 X11 scroll flicker fix

- Scroll flicker was a presentation artifact, not a layout defect: the X11 shell cleared the live window surface to white and then drew every rect/text incrementally. Each wheel notch triggered a full frame pull/redraw, exposing half-painted frames.
- `wei-x11` now draws the complete frame into a Cairo image back buffer and presents it to the X11 window in one copy. Focused visual regression on `dcd5ca3` found no white flashes or partially drawn frames; frame analysis had zero near-blank frames and `framesStarted=framesDrawn`.
- Remaining performance caveat: long search scrolling was around 10fps in the stress run (`pull ~36ms`, `draw ~12ms`), so scrolling may feel low-fps even though it no longer flashes. Separately, missing `WEI_API_KEY` currently leaves the app visibly underconfigured without a clear product error; that should become an explicit setup state.

### 2026-12-05 unified scroll performance first round

- Linux text measurement is now cached in the shared native shell by exact `(text,size,bold,maxWidth)` with a 256-entry ring. In the long-search regression this reduced repeated Pango measurement to 74 misses; the cache is shared by X11 and Wayland because both use the common shell implementation.
- `CanvasApp` now retains the base layout keyed by model revision and window size. Wheel scrolling mutates only ephemeral scroll offsets, clones the retained box tree, and applies those offsets; it no longer recreates the view tree or performs layout/measurement for unchanged content. Model dispatches and resize still invalidate conservatively. `deng/core` has a regression test proving scrolling reuses measurement until a model dispatch.
- Same-machine long-search fast-scroll evidence: pre-optimization baseline was about 10.4fps with `pullMs≈35.9`, `drawMs≈12.5`, `ackLatencyMs≈48.4`; after measurement+layout caching, a rapid 18-notch burst reached `fps≈130`, `pullMs≈0.52`, `drawMs≈6.71`, `ackLatencyMs≈7.23`, `framesStarted=framesDrawn=200`, `framesSkipped=0`. During ffmpeg capture the compositor-visible rate dropped to about 36fps due recording overhead, but pull stayed `≈0.6ms` and no skipped frames were reported.
- The recording contact sheet showed continuous scrolled content rather than white/half-drawn frames. Remaining cost is now dominated by full display-list generation/serialization and Cairo drawing, not measurement/layout; virtualization and dirty-region/cached drawing are later optimizations.

### 2026-12-05 damage/motion-aware X11 rendering

- Following PocketJS's damage/motion lesson, the Deng frame now carries conservative `ScrollMotion` presentation metadata when a pure scroll reuses an unchanged layout. This is not model truth and is emitted only when layout was not invalidated.
- `wei-x11` consumes one integral in-window vertical motion by moving retained back-buffer rows with direction-aware `memmove`, then repainting only the exposed strip plus the narrow fixed scroll-indicator strip. It falls back to full-frame redraw for resize/model changes, multiple/fractional/too-large motions, or the perf HUD.
- Text drawing now reuses cached Pango layout objects. The important discovery was that calling `pango_cairo_update_layout` on every cache hit revalidated/reshaped text and defeated the cache; current Linux raster targets share font options, so hits reuse the layout directly. Backend damage replay also culls commands outside the damaged rectangles.
- Perf metrics now split raster versus present and expose `motionFrames`. Same-machine long-search workload (150 wheel events over about 6.9s): `198/198` frames drawn, 0 skipped, 153 motion frames, `pullMs≈0.545`, `drawMs≈0.407` (`raster≈0.186`, `present≈0.074` in the final frame), `ackLatencyMs≈0.952`; the prior post-layout-cache baseline was `drawMs≈8.37`, `ackLatencyMs≈8.91` for the comparable workload.
- Pixel validation compared an integer-scroll motion frame with a fractional-scroll forced-full-redraw frame at the same final offset; the X11 window images were pixel-identical after fixing the upward-copy direction and repainting the fixed scrollbar strip.
- Wayland parses the new field through shared code but still ignores motion/damage and performs full redraws; porting the optimization there is a separate backend task.

### 2026-12-05 X11 60fps event-loop wakeup fix

- The remaining fps ceiling was not rendering: the X11 shell checked `deng_dirty` only after a poll slice capped at 20ms, so even sub-millisecond rasterization committed at roughly 50fps. The no-op wakeup path also left non-X11 async work (debug bridge, sockets, timers) queued until that cap.
- `wei-x11` now draws dirty frames inside the poll loop and uses a nonblocking wakeup pipe. When the async runtime signals readiness, the shell returns control immediately so the runtime can execute that work before the next frame pull.
- Focused validation: 180 persistent-debug-bridge wheel events at 59.998Hz produced 180/180 drawn frames, 0 skipped, 180 motion frames. Frame timestamp deltas over the run were mean 16.666ms, p50 16.692ms, p90 16.910ms, max 17.697ms; final-frame costs were `pullMs≈0.528`, `drawMs≈0.241`, `raster≈0.177`, `present≈0.063`, `ackLatency≈0.769`. The internal fps EMA was 59.825.

### 2026-12-05 Wayland event-loop wakeup parity

- `wei-wayland` now has the same nonblocking wakeup-pipe scheduling shape as X11 and draws dirty/retry frames inside the poll loop rather than only after the 20ms cap. This is build-validated only; Wayland motion-aware partial rendering remains unimplemented because its rotating wl_buffers do not preserve the previous frame in a single reusable back buffer.

### 2026-12-05 cross-backend display-list viewport culling

- `render_frame` now intersects scroll clips while emitting paint commands and omits rects/text outside the active viewport. This is cross-backend virtualization of the display list: layout remains retained, but backends no longer receive, parse, or iterate paint commands for scrolled-off content.
- Focused 60Hz X11 regression after culling: 180/180 frames drawn, 0 skipped, 180 motion frames, fps≈60.0; command count in the long-search frame dropped 113→38, `pullMs` improved ≈0.52→0.20, `ackLatencyMs` improved ≈0.77→0.42. This optimization is in shared MoonBit rendering and therefore benefits X11, Wayland, and future macOS shells without backend-specific code.

### 2026-12-05 macOS 60fps event-loop scheduling

- The macOS shell had the same scheduling shape as the pre-fix X11 backend: after receiving input it kept waiting for the rest of the 20ms poll slice, then called `updateWindows` before pulling the dirty frame. Real CGEvent scroll input at 60Hz was therefore coalesced to 67/90 frames (about 44fps) even though frame pull cost was already sub-millisecond.
- `wei_shell_poll` now blocks only for the first event in a poll slice, drains already queued events nonblocking, pulls the dirty frame before `updateWindows`, and repaints immediately. The 20ms cap remains only an idle wakeup backstop.
- Same-machine macOS validation used a seeded 120-message long conversation and real `CGEventCreateScrollWheelEvent` input at 60/120Hz against the bundled app. After the fix: 60Hz down 90/90 frames drawn (ack mean ≈59.8fps), 60Hz up 89/90 (ack mean ≈60.2fps), 120Hz down 99/100 (ack mean ≈119.9fps); wheel-to-draw-ack p50 was 2ms and pull cost stayed ≤1ms at integer-ms probe resolution. These are backend draw acknowledgements, not compositor-visible vsync proof.
- The macOS build script now links the current `shellmain.a` whole static library plus `libbacktrace.a`, matching the Linux shell; the previous object/list layout no longer exists in the current MoonBit toolchain. Validation: `moon test --target native` 187/187, `moon fmt --check`, `git diff --check`, and `./wei/shell/macos/build.sh`.

### 2026-12-06 Android semantic-shell productionization

- Android now publishes shell-owned platform diagnostics into MoonBit through the existing native event channel: screen metrics/scale, system-bar insets, IME visibility/bottom inset, scene lifecycle, and font scale. Activity configuration handles font scale/density/orientation changes without process recreation.
- The deterministic smoke is serial-aware and uses an explicitly created/configured low-resolution API 28 AVD or `ANDROID_SERIAL` device: hardware keyboard/cameras disabled, emulator vsync reduced, device setup batched, keyguard dismissed, boot/package-manager readiness required, unchanged APK installation skipped by hash, install retried during slow boot, and original font scale/input method restored. Harness-owned TCG emulators disable nonessential SystemUI recovery noise and automatically persist a quick-boot snapshot after first boot; caller-supplied devices are never mutated that way.
- Compose controlled input now uses `TextFieldValue` composition state. IME composing text remains native-editor transient state and is not posted across the semantic bridge until commit; committed text still flows through the controlled-input echo contract. Compose semantic test tags are exposed as uiautomator resource IDs for automation.
- Android smoke now validates native software-key typing, selection/cut/paste, real IME composition commit/no-leak through a debug-only test input method, software-keyboard diagnostics, font-scale propagation, and background/foreground lifecycle diagnostics.
- Android release builds compile the MoonBit core in release mode. `bash wei/shell/android/build.sh release` validates unsigned release compilation; setting `WEI_ANDROID_KEYSTORE`, `WEI_ANDROID_KEYSTORE_PASSWORD`, `WEI_ANDROID_KEY_ALIAS`, and `WEI_ANDROID_KEY_PASSWORD` enables signed release output without committing credentials.
- Validation boundary: local TCG emulation is extremely slow because this VM has `kern.hv_support=0`; the Linux CI runtime job is only a KVM-backed Android emulator host and does not change the product-platform priority. Signed release compilation remains environment-credential based, while physical-device/farm validation is still the production distribution gate.
