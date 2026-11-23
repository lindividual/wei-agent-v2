# 核心运行时评审：AgentCore / WeiKernel

范围：`Sources/AgentCore`（26 文件，约 5.5k 行）、`Sources/WeiKernel`（10 文件，约 1.1k 行），并粗查 `Tests/AgentCoreTests`。
基线：`swift build` 通过；本次实跑 `swift test` = **269 个用例通过、1 跳过**。所以下面每一条都不是现有测试抓到的。

## 0. 先决事实：被评审的这套运行时不在产品路径上

产品 App `Wei` 有自己的一套循环与存储：[TaskRunner.swift](Sources/Wei/Model/TaskRunner.swift)（216 行、同步 while、内存 messages）+ [Tools.swift](Sources/Wei/Model/Tools.swift) + [SQLiteStore.swift](Sources/Wei/Storage/SQLiteStore.swift)。按符号在全产品 target 里 grep：

| AgentCore 组件 | 产品 `Sources/Wei` 引用 |
|---|---|
| TurnLoop / Toolkit / Journal / EventLog / SessionIndex / MCP* / Skill* / Screenshot / SandboxPolicy / Workspace | 0 |
| CredentialStore | 1（[WeiModel.swift:140](Sources/Wei/Model/WeiModel.swift#L140)）|
| CodeRuntime | 1（[BriefEngine.swift:274](Sources/Wei/Brief/BriefEngine.swift#L274)，进程内跑 cell）|
| Provider / OpenAICompatProvider / ImageSupport | 生产路径（[WeiModel.swift:1285](Sources/Wei/Model/WeiModel.swift#L1285)）|
| WeiKernel | 仅 `Compaction.instruction` 一个常量（[WeiModel.swift:946](Sources/Wei/Model/WeiModel.swift#L946)）|

TurnLoop/Toolkit/Journal/MCP 等只被 `Legacy/WeiApp`（WeiClassic）和 `Legacy/wei-cli` 使用；测试 target 也不含产品 App（[Package.swift:78-83](Package.swift#L78-L83)）。

因此严重度分两种读法：**真正影响当前产品的是 Provider / CredentialStore / CodeRuntime 三块**（D4–D7 的流式错误、usage 缺失、取消、流式正文丢失，产品同样面对；D8 只属于 harness）；其余缺陷是"若把 harness 重新接到产品上"必须先修的。D1/D2 的修复成本很小，建议无论如何先做。

## 1. 真实缺陷

### P0

**D1 崩溃留下的半行会让整条会话永久不可读。**
- [EventLog.swift:21-32](Sources/AgentCore/EventLog.swift#L21-L32) 打开时只把 `ignoredTrailingLine` 置位，**不截断文件**；[EventLog.swift:39-52](Sources/AgentCore/EventLog.swift#L39-L52) 每次 append 都 `seekToEndOfFile()` 后写。
- 场景：某次 append 在"写正文"和"写换行"两次 write 之间被杀（:46-48）→ 下次启动 `load()` 容忍尾行（:132-137）→ 任何一次新 append 把半行和新行拼成**一个中间坏行** → 再 `load()` 在 :138 抛 `EventLogError.corrupt`。而 TurnLoop 每轮都 `log.load()`（[TurnLoop.swift:227](Sources/AgentCore/TurnLoop.swift#L227)），于是这条会话从此打不开、跑不了；界面表现是"会话突然空了/报错"。
- 现有测试只覆盖"读时忽略尾行"（[DurabilityTests.swift:112](Tests/AgentCoreTests/DurabilityTests.swift#L112)、[SessionOpenTests.swift:116](Tests/AgentCoreTests/SessionOpenTests.swift#L116)），没有"重开后继续 append"这一条。
- 修：init 里用 `readTail(...).offset`（已存在，[EventLog.swift:88-151](Sources/AgentCore/EventLog.swift#L88-L151)）把文件截到最后一个完整行；append 前若 `ignoredTrailingLine` 也先截断。S。

**D2 重试失败的 effect 不会回到 running：崩溃后自动重跑非幂等操作。**
- [Journal.swift:94-96](Sources/AgentCore/Journal.swift#L94-L96) 对 `failed` 行直接返回 `.execute`，但同一事务里**没有把 status 改回 running**；只有 INSERT 新建的行才是 running（:81-84）。而 `markFailed` 只写 status='failed'（:108-112）。
- 场景：`exec`（needsKey，[Toolkit.swift:63](Sources/AgentCore/Toolkit.swift#L63)）第一次失败 → 模型重试 → claim 返回 execute、行仍是 failed → 执行中进程崩溃 → 下次 claim 又看到 failed → **自动重跑**。这正好破坏文件自己承诺的"停在 running = 结果未知，绝不自动重跑"（:20-24、:92-93）。
- 现有测试 `testCrashMidEffectSurfacesAsUncertain`（[DurabilityTests.swift:52](Tests/AgentCoreTests/DurabilityTests.swift#L52)）只测首次 insert；`testFailureStaysRetryable`（:66）只测"能重试"，没测重试期间崩溃。
- 修：failed 分支同一事务内 `UPDATE journal_entry SET status='running', started_at=?`；补一条"重试中崩溃 → uncertain"的测试。S。

### P1

**D3 父进程往 helper 的 stdin 写时没关 SIGPIPE：helper 一死，宿主进程被杀。**
- [RuntimeProtocol.swift:35-46](Sources/AgentCore/RuntimeProtocol.swift#L35-L46) 直接 `write(2)`，没有 `F_SETNOSIGPIPE`。[MCPClient.swift:85-89](Sources/AgentCore/MCPClient.swift#L85-L89) 已经因为踩过这个坑专门补了同一行——同一个进程里的 helper stdin（[OutOfProcessRuntime.swift:64-75](Sources/AgentCore/OutOfProcessRuntime.swift#L64-L75)）没有。
- 场景：helper 在 `.run` 帧之后死掉（sandbox-exec 应用 profile 失败、系统 OOM、QuickJS 崩溃）→ 父进程下一次写 `.invokeResult`/`.cancel` 收到 SIGPIPE → **App/CLI 当场结束**。这直接否定"最坏情况只是子进程死掉"（[OutOfProcessRuntime.swift:3-9](Sources/AgentCore/OutOfProcessRuntime.swift#L3-L9)）。
- 现有 `testHelperDeathIsContainedAndReported`（[OutOfProcessTests.swift:69](Tests/AgentCoreTests/OutOfProcessTests.swift#L69)）里 helper 是撞内存上限自己收尾，没有死。
- 修：`LineChannel.init` 对 writeFD 做 `fcntl(F_SETNOSIGPIPE)`（或进程级忽略 SIGPIPE），补"helper 被杀后继续写"的测试。S。

**D4 流式 provider 把服务端错误当空成功。**
- [Provider.swift:280-313](Sources/AgentCore/Provider.swift#L280-L313)：200 响应体不是 SSE，或 SSE 事件是 `{"error":{...}}` / 没有 `choices`（网关报错、内容过滤、限流用 200 回错误体），都被 `guard ... else { continue }` 吞掉 → 返回 `ModelReply(text:"", requests:[])`。
- [TurnLoop.swift:299](Sources/AgentCore/TurnLoop.swift#L299) 看到 `requests.isEmpty` 就 `ended = true` → `report.finished == true`，状态栏写"完成"，用户什么都没看到，日志里只有一条空 `modelTurn`。非流式路径有 `parse` 的 malformed 兜底（[Provider.swift:382-386](Sources/AgentCore/Provider.swift#L382-L386)），流式没有。
- 修：`root["error"] != nil`、或整条流没有任何 delta 时抛 `ProviderError`。S。

**D5 流式请求不要 usage：花费上限与上下文锚在非 DeepSeek 端点上静默失效。**
- [Provider.swift:239-242](Sources/AgentCore/Provider.swift#L239-L242) 只设 `stream=true`，没有 `stream_options: {"include_usage": true}`；:288 只在服务端主动带回 usage 时才有值。端点可由用户填任意 OpenAI 兼容服务（[Provider.swift:129-181](Sources/AgentCore/Provider.swift#L129-L181)），OpenAI/vLLM 这类没有 include_usage 就不回 usage。
- 后果：TurnLoop 的 `spentUSD` 恒为 0（[TurnLoop.swift:294-297](Sources/AgentCore/TurnLoop.swift#L294-L297)），费用上限（[SessionLimits.swift:47-52](Sources/WeiKernel/SessionLimits.swift#L47-L52)）永不触发；`Projection.pressure` 永远退回估算（[Projection.swift:140-166](Sources/WeiKernel/Projection.swift#L140-L166)），压缩时机按估算走；`Report.measured` 恒 false。
- 修：请求体加 `stream_options`；拿不到 usage 时把"这次运行费用不可测"说出来（与 :210-212 缺单价同一种诚实）。S。

**D6 取消与上限打不断正在跑的一次同步能力调用。**
- 取消只是 flag（[TurnLoop.swift:145-153](Sources/AgentCore/TurnLoop.swift#L145-L153)）；provider 一次最长 300 s（[Provider.swift:237](Sources/AgentCore/Provider.swift#L237)、:319 阻塞在 semaphore）；`exec` 最长 30 s（[Sandbox.swift:141](Sources/AgentCore/Sandbox.swift#L141)）；MCP 工具调用 300 s（[MCPClient.swift:43](Sources/AgentCore/MCPClient.swift#L43)、:143）；`grep` 没有超时也没有取消检查（[Workspace.swift:87-112](Sources/AgentCore/Workspace.swift#L87-L112)）。三条上限只在每次模型调用前判（[TurnLoop.swift:216-221](Sources/AgentCore/TurnLoop.swift#L216-L221)）。
- 场景：任务卡点"停"、或 20 分钟上限已到，若此刻正在一次 provider 流（或 grep 一棵大目录），最长等 5 分钟；期间界面只能停在"正在取消"。
- Legacy shell 额外补了 `jobs.stopAll()` 和 `mcp.dispose()`（[SessionModel.swift:665-667](Legacy/WeiApp/SessionModel.swift#L665-L667)），但 TurnLoop 自己的取消契约里没有这两件事，直接调 `loop.cancel()` 的调用方（CLI）会漏。
- 修：provider 请求保存 Task 并取消；MCP `request` 的 semaphore 用轮询 + `shouldCancel`；grep/exec 定期检查；`TurnLoop.cancel` 内同时 `jobs.stopAll()` + `mcp.dispose()`。M。

**D7 流式正文与"没跑完的那一轮"不进日志。**
- 正文边流边显示（[TurnLoop.swift:270-275](Sources/AgentCore/TurnLoop.swift#L270-L275)），但整条 reply 返回后才 `record(.modelTurn)`（:291）。provider 抛错（:276-286）或取消发生在中途时，界面已经显示的文字没有任何日志记录；重开这条会话就消失。违反同一文件写的"model-visible means logged"（:386-390）。
- 场景：90 秒的回复在第 60 秒断网 → 用户看到半截答案；重开会话后那半截没了，只剩"provider 错误"。
- 修：出错/取消时把已流出的正文落成一条事件（新 `.partialModelTurn` 或带标记的 modelTurn），投影与 UI 读同一份事实。M。

**D8 `edit` 的契约和实现相反：契约说"首次"，实现替换全部。**
- [Toolkit.swift:39](Sources/AgentCore/Toolkit.swift#L39) 的 summary 是"首次出现的文本替换"；[Workspace.swift:130-135](Sources/AgentCore/Workspace.swift#L130-L135) 用 `replacingOccurrences` → 全部替换。
- 场景：改 `main.swift` 里第一处 `clamp(`，整文件同名调用全被改掉；对配置/测试文件是静默批量破坏。测试里没有一条覆盖 edit 语义。
- 修：只替换第一处（`range(of:)` + 拼接），或把 summary 改成"全部替换"并加测试。S。

### P2

- **Journal 吞掉落盘失败**：[Toolkit.swift:169-175](Sources/AgentCore/Toolkit.swift#L169-L175) 用 `try? journal.settle`/`markFailed`。执行成功但 settle 失败 → 下次 claim 报"结果未知"，模型会重复确认甚至重做。至少把失败写进 Context Log。
- **codeRun 事件把完整参数当"effect 身份"存**：[CodeRuntime.swift:265](Sources/AgentCore/CodeRuntime.swift#L265) 记录 `name|完整参数 JSON`，经 `RunOutcome.effects`（[CodeRuntime.swift:49-63](Sources/AgentCore/CodeRuntime.swift#L49-L63)）落进 `.codeRun`（[TurnLoop.swift:414](Sources/AgentCore/TurnLoop.swift#L414)）。于是 run_code 里 read 到的文件内容、write 的内容都进了日志（结果本身也进），日志双倍膨胀且 invocations 无上限。应存 `Toolkit.identity` 那种哈希。
- **每轮全量读日志 + 全量投影**：[TurnLoop.swift:227](Sources/AgentCore/TurnLoop.swift#L227) 每轮 `log.load()` 读整个文件、:232 全量投影，[Projection.swift:162](Sources/WeiKernel/Projection.swift#L162) 为算 pressure 再投影一次。带图会话日志可到几十 MB（base64 存在事件里，[Models.swift:23-33](Sources/WeiKernel/Models.swift#L23-L33)），每轮 O(文件大小)；`readTail` 的字节游标在这里完全没用上。M。
- **`TurnLoop.run` 抛错时不调用 onFinished**：[TurnLoop.swift:311-318](Sources/AgentCore/TurnLoop.swift#L311-L318) 只有正常路径回调；`record()`（:387-390）抛错时 run 直接抛出，调用点用 `try?` 吞掉（[SessionModel.swift:648](Legacy/WeiApp/SessionModel.swift#L648)）→ 会话卡在"运行中"，EventLog 写锁不释放，再开同一会话直接 `.alreadyOpen`。修：用 `defer`/do-catch 保证 `onFinished`。
- **SessionIndex 静默失败**：[SessionIndex.swift:219-231](Sources/AgentCore/SessionIndex.swift#L219-L231) 删除全部 `try?`；[SessionIndex.swift:242-260](Sources/AgentCore/SessionIndex.swift#L242-L260) fork 复制 journal 也 `try?`。删除报成功但文件还在（列表里复活）；fork 的 journal 复制失败但会话照建，之后"已做过的改动"会被重做。
- **fork 继承授权**：fork 复制 journal（上一条），其中 `request_access` 的 resolved=approved 会在新会话里被 replay 成 `grant`（[Toolkit.swift:217-219](Sources/AgentCore/Toolkit.swift#L217-L219)），且不产生 `.approval` 审计事件。"本会话有效"（[Toolkit.swift:43](Sources/AgentCore/Toolkit.swift#L43)）与 fork 行为冲突——一个复制出来的会话静默拿到 fullAccess。
- **JobManager 并发与内存**：[JobManager.swift:16-46](Sources/AgentCore/JobManager.swift#L16-L46) `stopped` 无锁跨线程读写（:22 `running`、:103-107 `stop`）；输出只在 `drain` 时裁剪（:36-45），一个从不 `job_output` 的常驻 dev server 会无界吃内存；完成的 job 永不从 `jobs` 移除。
- **MCP 进程收尾**：[MCPClient.swift:61-121](Sources/AgentCore/MCPClient.swift#L61-L121) 握手/tools-list 失败路径没有显式 `close()`（成功路径有，:178）；:178-194 只 `SIGTERM` 直接子进程，会 fork 的服务器（npx、browser 类）可能留下子树。建议复用 `GroupedProcess` 的整组收尾。
- **MCPHub 启动竞态**：[MCPHub.swift:40-71](Sources/AgentCore/MCPHub.swift#L40-L71) 先置 `started` 再连接；第二个调用者（设置页 statuses、另一条会话）会立刻拿到空 `connections`，而 `capabilities` 已按 `hasConfiguredServers` 声明了 mcp 网关 → 模型调用得到"这个会话没有配置任何 MCP 服务器"的错误文案。设置页在主线程调 `startIfNeeded` 还会阻塞 12 s × 服务器数。
- **CredentialStore.save 非原子**：[CredentialStore.swift:63-76](Sources/AgentCore/CredentialStore.swift#L63-L76) 用 `createFile` 原地覆盖；写一半死掉 → 半截 JSON → `load` 报 malformed（可恢复但要用户删文件）；"建文件就 0600"只在新建时生效，覆盖已存在的宽权限文件时到 :75 之前有个窗口。这是产品路径。
- **SessionLimits 的"类型保证"不成立**：[SessionLimits.swift:60-76](Sources/WeiKernel/SessionLimits.swift#L60-L76) 注释称"绕过归一化造一个 0 在整个包里都不存在"，但 init 写在 extension 里**不抑制**逐成员 init。已用 swift 验证 `SessionLimits(maxTurns: 0, maxCostUSD: -5, maxSeconds: 0)` 可编译。要真保证，init 必须写在类型声明里或设为 private。
- **OutOfProcessRuntime 的 stderr 运行期间不读**：[OutOfProcessRuntime.swift:64-91](Sources/AgentCore/OutOfProcessRuntime.swift#L64-L91)，helper 往 stderr 写超过管道缓冲会阻塞 → 被误判超时。helper profile 不允许 fork，所以风险低。

### 已核对、不是问题（避免误报）
- 取消发生在多 tool_call 中间：未执行的那几条不会造成 provider 400——`Projection.messages` 末尾统一走 `Repair.plan`（[Repair.swift:28-33](Sources/WeiKernel/Repair.swift#L28-L33)）合成"结果缺失"。
- `grep` 不会经工作区内软链读到外面：实测 enumerator 对软链文件 `isRegularFile == false`、也不进入软链目录，[Workspace.swift:93](Sources/AgentCore/Workspace.swift#L93) 的 guard 会跳过。
- 流式重试不会重复文本：`EmittedFlag` 保证已吐过增量就不再重发（[Provider.swift:205-213](Sources/AgentCore/Provider.swift#L205-L213)）。

## 2. 架构债务与文档偏差

- **两套运行时并存，文档描述的三层结构没有落地。** [implementation.md:13](docs/implementation.md#L13) 说"所有文件、进程、锁都在 AgentCore；WeiApp 只画界面"，[production-layout.md:20](docs/production-layout.md#L20) 的目标图是 WeiAssistant→AgentCore；实际上产品有独立的 TaskRunner/Tools/SQLiteStore，AgentCore 只被 Legacy 使用（见 §0）。[harness-reuse.md:34](docs/harness-reuse.md#L34) 的 MCP 调用点写的还是 `SessionModel.swift:665/1311`（Legacy 文件）。**代码赢**：产品运行时不具备 journal、三条上限、事件日志与流式落盘（D5/D6/D7 在产品里同样存在或更弱），而 harness 缺少产品需要的并发/排队。二选一必须明确，否则两边各修各的，一份缺陷修两次、漏两次。
- **BriefEngine 把模型写的 JS 放回主进程跑。** [BriefEngine.swift:225-282](Sources/Wei/Brief/BriefEngine.swift#L225-L282) 直接用 `CodeRuntime`，没有 `OutOfProcessRuntime`/seatbelt。AgentCore 的注释（[OutOfProcessRuntime.swift:3-9](Sources/AgentCore/OutOfProcessRuntime.swift#L3-L9)）明确说 QuickJS 的隔离不是内存安全沙箱，引擎漏洞 = 主进程任意代码。简报 cell 支持"让 Wei 重写"，也就是模型可以改这段代码。这条不修也算接受风险，但应在文档里明说，不能只在 AgentCore 里写"进程隔离"。
- **WeiKernel 的无 IO 边界成立，但收益只兑现给 AgentCore。** 我按符号复核：内核里没有 FileManager/FileHandle/URLSession/Process/sqlite3/DispatchQueue，`KernelBoundaryTests` 也通过。问题在守卫方式与消费者：守卫是文本黑名单（[KernelBoundaryTests.swift:13-17](Tests/AgentCoreTests/KernelBoundaryTests.swift#L13-L17)），`Data(contentsOf:)`、`String(contentsOf:)`、`import Darwin`、`open(` 都不在名单里（:36 的失败信息还把 `\(` 写成了 `(`，断言失败时只会打印字面量）；而产品只用了 `Compaction.instruction` 一个常量，`Projection`/`Repair`/`Compaction.plan` 都没有产品消费者。边界守住了，但守的是一套没在保护产品的代码。
- **文档与代码的三处硬冲突（代码赢）**：
  1. [runtime-model.md:218](docs/runtime-model.md#L218)、:288 说"所有路径限制在三个根之内、读外面要申请"；实际 [Sandbox.swift:40](Sources/AgentCore/Sandbox.swift#L40) 是 `(allow file-read*)` + 凭据 denylist（:63-89）——**写**有 seatbelt 边界，**读**没有，exec 可以读工作区外除凭据外的一切。文档要改口径，或把读也收进白名单（后者被现实证明很难，注释 :63-74 写了原因）。
  2. [runtime-model.md:255-266](docs/runtime-model.md#L255-L266) "落到代码：几个 actor + 两个循环"：AgentCore 里没有 actor，是 NSLock + 同步循环 + Thread（原因是 QuickJS 同步回调，[CodeRuntime.swift:9-11](Sources/AgentCore/CodeRuntime.swift#L9-L11)）。文档描述的是不存在的代码。
  3. [mvp.md](docs/mvp.md) 描述的是产品 App（和 Sources/Wei 对得上），不是被评审这套 harness。两份文档混用会一直误导后来的人。
- **重复实现清单（同一件事两处代码）**：循环（TurnLoop vs TaskRunner）、工具面（Toolkit.capabilities vs WeiTools.schemas）、路径安全（Workspace vs Desk）、压缩（Compaction vs WeiModel 里的话题压缩）、持久化（EventLog/Journal vs SQLiteStore）、取消（TurnLoop.cancel/jobs vs Cancellation）。没有一处共享。

## 3. 测试覆盖缺口（会咬人的）

1. **产品 target 零测试**：`Tests/` 里 0 处 `@testable import Wei`，[Package.swift:78-83](Package.swift#L78-L83) 的 testTarget 依赖里没有 Wei。TaskRunner、WeiTools、Desk、SQLiteStore、BriefEngine 全部裸奔；269 个绿测试保护的是 Legacy 路径。这是当前最大的一条。
2. **`OpenAICompatProvider.stream`/`send` 没有端到端测试**：[ProviderTests.swift:78-116](Tests/AgentCoreTests/ProviderTests.swift#L78-L116) 把 SSE 解帧逻辑在测试里**抄了一遍**再断言，生产实现没有被调用，两边会漂移。需要 URLProtocol 注入测：错误体、`data: {"error"}`、半途断流、usage 在最后一帧、无 delta。
3. **崩溃尾行只测了读**（D1），没有"重开后继续 append"。
4. **Journal 只测首次 insert 后崩溃**（D2），没有"failed 重试中崩溃"。
5. **`TurnLoop.steer` 零测试**：插话落盘、下一轮可见、`wait` 被插话打断，全没测。这是刚上的 mid-flight steering 语义。
6. **helper 中途死亡后的写入路径没测**（D3）：现有测试的 helper 没有真死。
7. **JobManager 没测并发**：`stop` 与 `output` 并发、从不 drain 的内存上限、jobs 回收。
8. **其他**：`edit` 语义、MCP 连接失败后的清理、fork 继承授权、SessionIndex delete/fork 的错误路径、KernelBoundary 黑名单漏洞，都没有测试。

## 4. 优先级建议

| 级别 | 做什么 | 为什么现在 | 规模 | 文件 |
|---|---|---|---|---|
| P0 | 打开/append 前截断崩溃尾行，补"崩溃后继续写"测试 | 一次崩溃就让整条会话永久不可读，修复两行 | S | [EventLog.swift](Sources/AgentCore/EventLog.swift)、DurabilityTests |
| P0 | Journal 对 failed 行重置 running（同一事务），补"重试中崩溃"测试 | 非幂等 exec 会被自动重跑，破坏核心恢复承诺 | S | [Journal.swift](Sources/AgentCore/Journal.swift) |
| P1 | helper stdin 关 SIGPIPE（或进程级忽略），补"helper 死亡后继续写"测试 | 子进程死亡会带走宿主，直接否定进程隔离的意义 | S | [RuntimeProtocol.swift](Sources/AgentCore/RuntimeProtocol.swift)、[OutOfProcessRuntime.swift](Sources/AgentCore/OutOfProcessRuntime.swift) |
| P1 | 流式错误识别（error / 空 choices / 零 delta 抛错）；`stream_options.include_usage`；拿不到 usage 时明说不可测 | 这是产品唯一的模型路径；当前错误被当"完成"，花费上限静默失效 | S | [Provider.swift](Sources/AgentCore/Provider.swift) + 新 stream 测试 |
| P1 | 把"流式中途失败/取消"的正文落成事件 | UI 演过、日志没有；重开消失，违反 model-visible means logged | M | TurnLoop、Models、Projection/Repair |
| P1 | 取消能打断 provider / MCP / grep / exec；`cancel` 同时收 jobs 与 MCP | "停"是用户可见承诺，现在最长等 5 分钟 | M | Provider、MCPClient、Workspace、Sandbox、TurnLoop |
| P1 | `edit` 语义二选一并钉测试 | 契约与实现相反，静默批量改文件 | S | Workspace、Toolkit |
| P1 | 决定 AgentCore 归属：产品接回 TurnLoop，或明确它只属于 CLI/旧壳；同步 implementation/harness-reuse/production-layout | 两套运行时是当前最大的架构成本；不决定，下面所有修复都只修在没人跑的代码上 | L | docs、Package.swift、Wei 或 AgentCore |
| P2 | 每轮全量 load/投影改增量（用 readTail 游标）；codeRun.effects 存哈希 | 带图长会话 O(n²)；日志双倍膨胀 | M | TurnLoop、Projection、CodeRuntime |
| P2 | JobManager 加锁与裁剪、fork 不继承授权、MCP 收尾/GroupedProcess、SessionIndex 错误上抛、TurnLoop 的 onFinished 兜底、SessionLimits init 收口、KernelBoundary 黑名单补洞 | 都是小修，但拖久了会被"测试是绿的"掩盖 | S–M | 各自文件 |

最后一条判断，供裁决：**如果这套 harness 不打算接回产品，就不要继续为它加功能（MCP/Skill/Screenshot 已经是产品用不到的新代码），把 docs 改成事实并把缺陷里与产品无关的部分降级；如果打算接回，先修 P0 与 D3–D8，再迁移 TaskRunner，而不是反过来。**
