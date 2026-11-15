# 现有内核复用表：新外壳的落点与挡路的假设

结论先说：内核不用重写，但三个新原语没有一个能只加在视图层。每一个都要动 `Sources/WeiKernel/Models.swift` 的事件枚举，并连带改投影、预算、外壳三处读法。真正的成本在「换工作单位」，不在「换一套界面」。

行号基于当前 HEAD 的文件内容。本文只读代码，没有改动任何文件。

---

## 1. 现状

### 1.1 架构（五行）

```
外壳    MainWindow 三栏（工作区│会话│对话/改动/步骤）─ ConversationView + Composer
        SessionModel(@MainActor @Observable)：每会话一个 Run；事件 → Item[]/Step[]；Observer 回调落主线程
内核    TurnLoop（上限/压缩/记录）─ Provider ─ Toolkit（能力表唯一真源）
        Toolkit → Workspace · Journal · JobManager · MCPHub · SkillLibrary · CodeRuntime(子进程)
存储    EventLog（JSONL 单写者）· Journal（SQLite）· Projection/Compaction/ContextBudget（模型可见视图与预算）
```

### 1.2 组件表

| 组件 | 文件 | 职责 | 必须守住的不变量（file:line） |
|---|---|---|---|
| TurnLoop | `Sources/AgentCore/TurnLoop.swift` | 持久化状态机：一轮 = 一次模型调用 + 执行它请求的动作；写日志与通知界面同一入口 | 模型写的代码永远拿不到循环本身（:5-6）；三条上限在每次模型调用**之前**判（:216-222）；`record()` 先落盘再通知（:386-390）；`stopNote` 与写进日志的那句逐字相同（:14-17, :307-310）；压缩在硬停之前（:237-253）；插话只在轮间生效（:136-141, :225） |
| Toolkit | `Sources/AgentCore/Toolkit.swift` | 能力面装配；同一张能力表同时喂注入面、工具 schema、`effect` 直调路径 | 能力表是 `static let` 单一真源（:4-7, :33-48）；所有能力调用都过 `invokeCapability`（:148-190）；幂等分级决定是否进 Journal（:59-68）；输出统一过预算闸（:284-288）；schema 由同一张表派生，MCP 网关只在有服务器时声明（:359-421, :419） |
| Workspace | `Sources/AgentCore/Workspace.swift` | code mode 里唯一被允许真实触碰的文件范围 | 绝对路径拒绝、越出 root 拒绝、软链祖先做 realpath 复查（:26-37, :45-56）；读有上限（:9, :68-72）；write/edit 由调用方先 claim（:114-136） |
| Journal | `Sources/AgentCore/Journal.swift` | SQLite 控制日志；内容寻址身份（kind\|identity）；恢复语义的唯一依据 | 五种判决（:66-98）：resolved→replay、denied 永久、running→uncertain 且**不自动重跑**（:85-97, :186-188）；存储故障不是人的拒绝（:22-24, :74-77）；failed 可重试、resolved 不可（:100-112） |
| EventLog | `Sources/AgentCore/EventLog.swift` | append-only JSONL；Context Log 的读写 | 单写者 `flock(LOCK_EX \| LOCK_NB)`（:184-192，:3-9）；append 立即落盘（:40-53）；增量读用**字节**游标，只容忍尾行损坏（:84-151）；读历史不抢锁（:166-170） |
| RuntimeProtocol / OutOfProcessRuntime | `Sources/AgentCore/RuntimeProtocol.swift` | 父子进程帧；能力面完整传给子进程 | 父子两侧能力面不可能不一致（:6-7）；取消走 `cancel` 帧而不是硬杀（:13-18）；按行 JSON，分隔符交给 JSON 转义（:3-4） |
| Projection | `Sources/WeiKernel/Projection.swift` | Context Log → 模型可见消息；上下文占用锚定 | 「可见即记录」（:24-28）；`summary` 覆盖区间但原事件永不删除（:33-39, :41-50）；approval/stopped 不投影（:80-85, :96-101）；占用 = 实报 prompt_tokens + 增量估算，锚过期退回估算（:140-166） |
| Models | `Sources/WeiKernel/Models.swift` | `SessionEvent` / `PrimitiveRequest` / `Primitive` / `Usage` 等纯数据 | 手写 Codable 保证旧日志永远能读（:66-72, :104-108）；`sessionStarted` 在最前且只写一次（:89-91；写入在 `TurnLoop.swift:161-166`）；未知工具名不丢弃（:280-285）；声明给模型的只有四个原语（:324-327） |
| ContextBudget | `Sources/WeiKernel/ContextBudget.swift` | 窗口 → 输入预算 → 压缩阈值/保留窗口/单次输出上限 | 压缩阈值必须低于硬停（:22-24）；保留最近 1/4（:26-27）；单次输出 1/8（:29-31）；未知模型按 64K（:33-35，解析在 `BudgetEnvironment.swift:10-21`） |
| MCPHub | `Sources/AgentCore/MCPHub.swift` | 按工作目录读配置、起停服务器、保留失败原因 | 每次运行起、运行收尾全部收掉（:5-10, :97-104；调用点 `SessionModel.swift:665, :1311`）；目录只写回答了的东西（:12-14, :35）；失败幂等，不在下一轮重试握手（:37-46） |
| SessionModel | `Sources/WeiApp/SessionModel.swift` | 把意图交给 TurnLoop；事件流 → Item/Step；每条会话一套运行态 | 事件按 id 落回它那条会话，不按「现在看着哪条」（:809-853, :1216-1220）；运行结束把读游标推到文件末尾（:1312-1316）；流式收尾认身份不认位置（:81-90, :1123-1154）；改 Run 一律走 `withRun` 的 inout（:161-172） |
| MainWindow | `Sources/WeiApp/MainWindow.swift` | 三栏容器 + 第三栏的 tab（对话/改动/步骤） | 分栏数量固定，运行中不增减面板（:41-42）；两栏的标题归属与工具栏透明（:58-91）；一条轴只用一个改尺寸修饰符（:43-45） |
| ConversationView | `Sources/WeiApp/ConversationView.swift` | 转录：分页、贴底、流式、输入区浮层 | 行闭包用 `session.items` 快照，避免过期索引（:179-190）；LazyVStack 按会话给身份（:203-210）；输入区作为 `safeAreaInset` 浮在内容上（:55-57） |
| Composer | `Sources/WeiApp/Composer.swift` | 输入、附图、截屏、改动范围、发送 | 一句话 = 文字 + 图同一条路（:59, :102-108；`SessionModel.swift:610-616`）；运行中只能插话且只带文字（:276-278；`SessionModel.swift:565-572`）；拼字中放行 Return（:203-214） |
| AppSettings | `Sources/WeiApp/AppSettings.swift` | UserDefaults 单一真源：工作区列表、草稿、Pin、模型、上限、单价 | 按会话存的东西会话没了就清（:214-226）；上限 0 = 没意见，不是关掉（:100-109, :350-352）；设置项只写「开启后会发生什么」（:20-27） |

---

## 2. 复用判定

判定只有四种：复用（不动或只加分支）、改造、新增、退役。

### 2.1 现有组件

| 组件 | 判定 | 理由 |
|---|---|---|
| TurnLoop | 改造（小） | `perform()` 的 switch（:405-460）加 `surface` / `memory` 两个 case；循环、上限、压缩、记录顺序一行不动。它已经是「一次运行 = 若干次模型调用」，版面补丁只是收尾动作，不需要第二个循环。 |
| EventLog | 改造（中） | 文件格式与只追加语义不变；变的是**谁持有写锁、持多久**：从「一次运行持锁」缩到「一次 append 持锁」，否则外壳写不进 intent（见 4.1）。 |
| Journal | 复用 | 决定卡的「选择带 effect」与现有 `invokeCapability` 是同一道门（`Toolkit.swift:148-190`），不需要新机制；幂等由内容寻址承担，正好挡住重复点击。 |
| Workspace | 改造 | 越界检查原样保留；变的是依赖形态 —— 从 `Toolkit` 的构造必需项（`Toolkit.swift:9`）变成可选能力（见 4.2）。 |
| Toolkit | 改造 | 能力表追加 `surface` / `memory`（与 MCP 网关同一种条件追加，:54-56, :419）；`idempotency`（:59-68）里 `surface` 记 `.pure` —— 它的幂等由 `base_rev` 对账承担，不是内容哈希。 |
| Models | 改造 | `SessionEvent` 加 `surfacePatch` / `intent` / `memoryEdit` / `backgroundRun` 四个 case；`Primitive` 加 `surface`、`memory`。手写 Codable（:110-262）必须同步加四段，这是加字段唯一的正确姿势。 |
| Projection | 改造 | 四个新事件里只有 surface 需要模型看见，而且**不是作为消息**：走 system prompt 的「当前版面摘要」（见 4.5）。`project(event:)` 其余三个 case 明确 `return []`（:61-102 现有形状照抄）。 |
| ContextBudget | 改造（小） | 加一项 surface 预算，从 `outputReserveTokens` 里划（:14-18）；其余阈值、保留、单次输出三个派生值不动（:20-31）。 |
| Compaction | 复用 | `isSafeCut` 只认 userPrompt/steer/modelTurn（:34-39），surface 补丁天然落在安全切点之外；唯一要改的是 `appendText`（:109-125）跳过补丁正文，别把版面 JSON 算进摘要素材。 |
| SessionIndex | 改造 | `isRunning` 现在靠写锁（:211-216, :271-277），锁粒度一变这个判据就得换；另外要加「话题」索引，现有 `Project` 只按 cwd 分桶（:125-140）。 |
| SessionModel | 改造（大） | `Run` 保留，`Item[]` 保留为 transcript 通道；新增版面树、intent 入口、memory 读写。工作量集中在这里。 |
| MainWindow | 改造（大） | 三栏骨架保留（`NavigationSplitView`），第三栏从 tab 换成 SurfaceHost；`WorkspaceTab` 退役（:9-29, :129-139）。 |
| ConversationView | 改造（中） | 从主视图降级为 transcript 块；分页/贴底/流式那套原样搬（:179-258），`TranscriptRow` 变成 surface 的 `transcript` 块渲染器。 |
| Composer | 改造（小） | 卡片、附图、截屏全部保留；`send()` 改调 `.freeform`（:304-322 只动一处）。 |
| AppSettings | 复用 | 工作区列表、草稿、Pin、上限、单价继续用；用户模型**不**放这里（见 3.3）。 |
| SkillLibrary / MCPConfig / CredentialStore | 复用 | 它们是「文件不是数据库」的三份现成范本，memory 直接照抄其发现、边界、0600 与原子写做法（`SkillLibrary.swift:42-58, :60-95`；`MCPConfig.swift:71-77`；`CredentialStore.swift:63-76`）。 |
| SessionLimits / ModelPricing / TokenEstimate / TranscriptPage | 复用 | 与外壳形状无关。 |
| OnboardingView / OnboardingFlow | 改造 | 「选文件夹」从必经步骤变成可跳过；接口在 `SessionModel.swift:617-621` 那一处 guard，改那里就够，页面跟着改。 |
| ChangesView / StepsView | 改造（降级） | 数据源（journal entries / Step）继续用，渲染成 surface 的 `diff` / 审计块，不再是第三栏的独立页签。 |
| `Sources/wei`（CLI） | 复用 | 第二个消费者；新枚举 case 会让它编译失败的地方补上分支即可，行为不变。 |

### 2.2 新增与退役

| 项 | 判定 | 位置 / 理由 |
|---|---|---|
| SurfaceDocument / SurfacePatch / SurfaceStore | 新增 | 建议 `Sources/WeiKernel/Surface.swift`：版面树、版本、校验、未知块降级。纯数据 + 纯函数，与 `Models.swift` 同一个模块，才能被 Projection 与压缩读到。 |
| SurfaceRenderer / SurfaceHost | 新增 | `Sources/WeiApp/SurfaceHost.swift`：块词表 → 原生视图；所有字号、对比度、Dynamic Type、VoiceOver 由它保证，模型碰不到。 |
| IntentRouter | 新增 | `Sources/WeiApp/IntentRouter.swift`：三档分流的纯函数（理由同 `TranscriptPage` 的 :3-10，能测）。 |
| DocumentStore | 新增 | 话题、人、决定、承诺；`runtimeRoot/documents/`，带版本。它必须是「可直接编辑」的落点，所以不能只是日志的投影。产出另开 OutputStore（见 6.3）。 |
| MemoryLibrary / MemoryStore | 新增 | `~/.wei/memory/` + `.wei/memory/`；发现逻辑照 `SkillLibrary`（见 3.3）。 |
| Scheduler（后台循环） | 新增（二期） | 独立于 UI 线程；产出提案进文档库，不直接动界面。 |
| `WorkspaceTab` 与工具栏分段控件 | 退役 | 三栏的第三栏被版面取代（`MainWindow.swift:9-29, :149-158`）。 |
| 「新建会话」作为主入口 | 退役 | 列表第一行（`MainWindow.swift:580-594`）与 ⌘N（`WeiAgentApp.swift:29-35`）降级为「新建话题」或收进菜单。 |
| WorkspaceSidebar 的产品入口地位 | 退役（保留为导航） | `MainWindow.swift:250-320`；文件夹从第一屏退到「话题的附件」。 |
| ConversationView 的主视图地位 | 退役（保留为块） | 对话记录还在，收在话题底部。 |

---

## 3. 三个新原语的落点

### 3.1 surface（版面协议）

**落点 A：`Toolkit.capabilities`。** `Toolkit.swift:33-48` 的 `static let` 增加一条，实例能力表（:54-56）像 MCP 网关那样**有条件**追加：

```swift
.init("surface", ["op", "surface", "base_rev", "nodes"],
      summary: "提交一次版面补丁。op 取 patch；base_rev 与当前版本不符时丢弃并返回当前版本")
```

有条件的理由与 mcp 逐字相同（:50-56, :417-420）：外壳声明支持时才出现，不支持的客户端发出去的请求与今天逐字节一样。一旦加进能力表，它自动同时出现在三处：注入给脚本的 surface 文档（`CodeRuntime.swift:80-85`）、`run_code` 的工具说明（:360-368）、`effect` 的 kind 枚举（:385）。模型因此既能单独调，也能在脚本里拼补丁 —— 这是能力表单一真源的既定收益。

**落点 B：`SessionEvent`。** `Models.swift:73-101` 增加：

```swift
case surfacePatch(surface: String, baseRev: Int, nodes: String)
```

`nodes` 存 JSON 文本而不是解好的结构，理由与 `MCPProtocol.Tool.inputSchema` 一样（`MCPProtocol.swift:167-171`）：它是线上格式，解一层再拼回去只多一处漂移；校验放在 SurfaceStore。手写 Codable（:110-262）加一段 encode/decode，旧日志不受影响。

**落点 C：`TurnLoop.Observer`。** 结论是**不加** `onSurfacePatch`。补丁必须落盘（"model-visible means logged"，`TurnLoop.swift:386-390`），而 `record()` 已经调 `onEvent`；再开一个通道会让同一次补丁有两条到达路径，重放时顺序对不上。只有当「模型边写边改版面」需要低延迟预览时，才按 `onTextDelta` 的形状（:36, :273）加一个 `onSurfaceDelta`，并且遵守同一条规矩：只喂界面、不进日志。

**落点 D：`SessionModel`。** `apply(_:at:to:)`（:1222-1291）增加 `case let .surfacePatch(...)`；`Run`（:66-152）加 `var surfaces: [String: SurfaceDocument]`。补丁**不进 `items`**：`items` 是线性转录（见 4.3），版面是另一棵树。外壳侧在 `MainWindow.workspace`（:129-139）把 detail 换成交给 `SurfaceHost`，`WorkspaceTab` 退役。

渲染器自己的两条硬规则写在 SurfaceStore（校验层，不是视图层）：未知块降级为 `text`；`approval` 类型不由模型节点生成（见 4.7）。

### 3.2 intent（手势 → 意图）

现在没有任何统一的动作入口，每个控件写死一个 `SessionModel` 方法：

| 手势 | 现在调什么 | file:line |
|---|---|---|
| 发送按钮 / Return / ⌘↩ | `session.send()` | `Composer.swift:304-322, :203-214, :216` → `SessionModel.swift:563-584` |
| 空状态的两个建议 | `session.composer = goal; session.send()` | `ConversationView.swift:317-335` |
| 改动范围 / 允许联网 | `session.setAccess(_:) / setNetwork(_:)` | `Composer.swift:281-302, :471-477` → `SessionModel.swift:671-684` |
| 会话菜单（新建 / Fork / Pin / 删除） | `session.newSession() / fork() / togglePin() / delete()` | `MainWindow.swift:162-191` |
| 菜单栏 ⌘N / ⌘⇧R / ⌘. | `newSession() / start(lastGoal) / cancel()` | `WeiAgentApp.swift:29-45` |

共同点：没有参数化的动作类型；也**没有一条「本地动作不叫模型」的路径** —— 所有东西最终都汇到 `start(goal:)`（:610-656）或直接改 State。

新入口放在 `SessionModel`，与 `send()` 并列：

```swift
enum SurfaceIntent: Sendable, Equatable {
  case choose(surface: String, node: String, value: String, atRev: Int)
  case toggleChecklist(surface: String, node: String, item: String, done: Bool)
  case editMemory(id: String, text: String?)          // nil = 删除
  case runEffect(kind: String, arguments: [String], atRev: Int)
  case freeform(text: String)
}

enum IntentRoute { case local, effect, turn }

func perform(_ intent: SurfaceIntent) {
  switch IntentRouter.route(intent) {
  case .local:  applyLocally(intent)     // 文档库 / 记忆库写入 + 记 .intent 事件
  case .effect: runEffect(intent)        // 走 Toolkit.invokeCapability 同一道门，不叫模型
  case .turn:   start(goal: textOf(intent)) // 现有路径，一行不改
  }
}
```

具体落点：

- `Sources/WeiApp/IntentRouter.swift`：`static func route(_:) -> IntentRoute` 是纯函数，不碰 SessionModel —— 与 `TranscriptPage` 同一条理由，规则能测。
- `SessionModel.perform`：`.turn` 分支直接复用 `start(goal:)`（:610-656），不改；`.effect` 分支调用 `run.toolkit?.invokeCapability(kind:arguments:)`（`Toolkit.swift:155-190`），决定卡的「选一个带副作用的选项」因此不花一次模型往返；`.local` 分支只写文档库并记事件。
- 事件：`Models.swift` 加 `case intent(surface: String, node: String, action: String, value: String, route: String)`。`Projection.project`（:61-102）必须显式 `return []`：用户的一次点击不是模型说的话，投成 user 消息就是伪造对话。
- UI 侧：`SurfaceHost` 渲染每个可交互节点时注入 `onIntent: (SurfaceIntent) -> Void`，接到 `SessionModel.perform`；`Composer.sendButton`（`Composer.swift:304-322`）改成 `.freeform`。**框架控件不走 intent**：改动范围菜单、授权弹窗、窗口控制仍直接调现有方法 —— 这条区分就是「模型不能拥有系统控件」在代码里的样子。

一个必须一并处理的依赖：本地档要在**没有 TurnLoop 在跑**时写日志，而日志的写锁一直由 TurnLoop 持有（见 4.1）。

### 3.3 memory（用户模型）

现有持久化是三档，用户模型属于第三档，不属于第一档：

| 机制 | 现状用途 | file:line | 特征 |
|---|---|---|---|
| UserDefaults | 草稿、Pin、当前会话、工作区列表、上限、单价 | `AppSettings.swift:165-187, :191-226, :228-248` | 按 id 的小值；App 私有；不适合要被外部编辑的内容 |
| runtimeRoot 文件 | `credentials.json`、`sessions/*.jsonl`、`journals/*.sqlite` | `CredentialStore.swift:12-18`、`SessionIndex.swift:47-50` | 0600 / 原子写 / 单写者 |
| 用户手写文件 | `~/.wei/skills/**`、`.wei/skills/**`、`~/.wei/mcp.json`、`.mcp.json` | `SkillLibrary.swift:42-58`、`MCPConfig.swift:71-77` | 可外部编辑、按目录发现、扫描有界 |

草稿那套（`AppSettings.swift:191-226`）只适合「按会话 id 的一句话」；用户模型是**内容**：要能 diff、备份、用一个编辑器改、删掉就是删掉。所以按技能的方式放：

- 全局：`~/.wei/memory/*.md`（与 `~/.wei/skills` 平级，`SkillLibrary.swift:43`）
- 工作区局部：`.wei/memory/*.md`（与 `.wei/skills` 平级，:54）；话题挂上文件夹时才找这一层

frontmatter 借 `SkillFile.header` 那一套（`SkillLibrary.swift:88-89`），不要另造格式。读取器写 `MemoryLibrary`，照 `SkillLibrary.discover`（:60-95）抄：同样的 `scanLimit` / `headerBytes` / `bodyBytes` 界（:19-26），同样的「根不存在就跳过」（:69-71）。

注入落点：`SystemPrompt.text(...)` 增加一个参数（`Toolkit.swift:433-435`）：

```swift
public static func text(workspace: URL, surfaceDoc: String, policy: SandboxPolicy,
                        skills: [Skill] = [], mcpServers: [MCPProtocol.Server] = [],
                        memory: String = "") -> String
```

非空才追加一节，与技能、MCP 同一条规矩（:461-465）—— 没有记忆的机器，发出去的提示词与今天逐字节相同。调用点 `TurnLoop.systemPrompt`（:68-78）从 `toolkit.memoryDoc` 取。800 token 上限在 MemoryLibrary 的 assembler 里做，不交给模型。

写入落点：`SessionEvent.memoryEdit(id:textBefore:textAfter:source:)` + `MemoryStore.apply`。**不能复用 Workspace**：用户模型在 `~/.wei/`，不在工作区，`Workspace.resolve` 会直接拒绝（:26-37）。新 store 自带越界规则（只允许 memory 根）与原子写（照 `Workspace.write` 的 `.atomic`，:119）。模型侧入口是能力表里的 `memory`（与 surface 同一种条件声明），用户侧入口是 `.editMemory`，两条路落同一个 store、同一类事件。

---

## 4. 会挡路的现有假设

### 4.1 「一个会话同一时刻只有一个写者，且这个写者是一次运行」

现状：`EventLog` 在 init 里取 `flock(LOCK_EX \| LOCK_NB)`（`EventLog.swift:184-192`），`TurnLoop` 持有它（`TurnLoop.swift:66`）；`SessionModel` 只在运行中造 `EventLog`（`SessionModel.swift:830-831`），收尾时连 loop 一起放掉（:1306-1308）；而 `SessionIndex.isRunning` 正是拿这把锁判「运行中」（`SessionIndex.swift:211-216, :271-277`）。

为什么挡路：intent 的本地档、记忆编辑、后台提案都要在「没有 TurnLoop 在跑」时写同一条日志。为写一次而新建 `EventLog` 有两个后果：一是 init 会 `load()` 整个文件拿 nextSeq（`EventLog.swift:31`），长会话上每次点击都付一次全量解析；二是只要外壳持锁，这条会话在侧边栏里就一直显示「运行中」。

怎么处理：锁粒度从「一次运行」缩到「一次 append」。新增外壳持有的 `SessionLogWriter`：进程内串行，每次 append 短暂取锁，nextSeq 用 `readTail` 的 offset 缓存推（:88-92），写完释放。`TurnLoop` 改为接收外壳给的 log 实例（构造签名 `init(provider:toolkit:log:)` 不用改，:89-90，改的是谁 new 它）。同时 `SessionIndex.isRunning` 必须换判据（写锁不再代表运行中），改用会话目录里的 run 标记或 journal 里的 run 记录。这是最小、也最容易被漏掉的一处。按第 6 节的单流方案，这一条不需要再缩短 flock 的粒度：改成一个进程一个 `StreamWriter`，写锁与「在不在跑」彻底分开（见 6.1）。

### 4.2 「工作区是启动必选，而且是 Toolkit 的硬依赖」

现状：`Workspace.init` 目录不存在就抛（`Workspace.swift:12-22`）；`Toolkit` 的 `let workspace: Workspace` 不可为空（`Toolkit.swift:9`）；system prompt 直接拼 `workspace.path`（:433, :443）；`SessionModel.start` 前置 guard（:617-621）；缺工作区的警告行（`ConversationView.swift:51-53, :157-175`）；空状态文案直接写「Wei 需要一个文件夹才能干活」（`MainWindow.swift:432-447`）。

为什么挡路：新第一屏不该先问一个安全配置问题；「话题」在挂上文件之前就应该存在，权限是事后按需申请的。

怎么处理：`Toolkit.workspace` 改成 `Workspace?`，能力表按「有没有工作区」条件追加 read/write/edit/grep/list（同 mcp 的条件追加，:54-56）；`SystemPrompt.text` 接受 `workspace: URL?`，为空时写「现在没有挂文件夹，碰到文件先申请」（:433）；`performRaw` 里所有 workspace 分支（:256-265）补一条可行动的错误；`start` 的 guard（:617-621）只在这件事确实要落盘时保留。代价：`WorkspaceError` 的全部文案（:139-157）与各调用点要过一遍，是三个原语之外最重的一块。

### 4.3 「转录是一维数组，界面按行画」

现状：`enum Item` 九个 case，全是「一行、按时间追加」（`SessionModel.swift:14-43`）；`Run.items: [Item]`（:80）；`ConversationView` 用 `ForEach(Array(items.enumerated()))` 加时间分隔与轮次判据（`ConversationView.swift:190-199, :302-312`）；`TranscriptRow` 对整个 Item switch（`TranscriptRow.swift:28-193`）；分页按「轮的开头」切（`TranscriptPage.swift:31-68`），轮的开头由 `.userPrompt` 记（`SessionModel.swift:932, :141`）。

为什么挡路：版面是树，不是流。把版面塞成 Item 的一个 case，`ForEach` 身份、分页边界、贴底、行回收全部失效；另存一棵树又会出现两套 id 命名，重放时对不上。

怎么处理：不共用形状。`items` 保留为 transcript 通道（surface 的 `transcript` 块直接渲染它），版面另开 `SurfaceDocument` 树放进 `Run`。两者唯一的连接点是 `transcript` 块引用的 node id。

### 4.4 「窗口固定三栏，第三栏用 tab 切换」

现状：注释写死「分栏数量固定，不在运行中增减面板」（`MainWindow.swift:41-42`）；`NavigationSplitView` 三栏（:66-83）；第三栏由 `WorkspaceTab` 切换（:9-29, :129-139）；宽度按三栏算（`frame(minWidth: 420)` :82，`readingMeasure 800` `Components.swift:23`）。

为什么挡路：新第一屏是「一栏版面 + 底部说一句」，三栏骨架会把版面压进第三栏的窄栏；而「窗口标题由中栏赢得」这条设计（:65, :88-91）随三栏一起失效。

怎么处理：保留 `NavigationSplitView` 当导航骨架（左栏话题），detail 整栏交给 `SurfaceHost`；`WorkspaceTab` 与工具栏分段控件（:149-158）退役；:43-45 的布局硬规矩（一条轴只用一个改尺寸修饰符）继续守。

### 4.5 「发给模型的只有聊天消息，投影只认那四种形状」

现状：`ChatMessage` 只有 system/user/assistant/tool（`Projection.swift:5-22`）；`project(event:)` 对 summary/usage/reasoning/sessionStarted/approval/stopped 明确返回空（:80-85, :93-101）；`messages(from:systemPrompt:)` 是唯一组装入口（:30-53）。

为什么挡路：模型下一轮看不到自己上一版版面，就会每轮重排；而「当前版面摘要」既不是 user 也不是 assistant，硬塞成任何一个是错的（会被模型当成有人说话）。

怎么处理：走 system prompt。`TurnLoop.systemPrompt` 本来就每轮重算（:68-78），把「当前版面摘要 + 关于你摘要 + 话题标题」拼进去，非空才出现（与技能/MCP 同一规矩）。`Projection.messages` 不用动，`pressure` 也自动把这段算进去（system 已经在 messages 里，:178-181）。

### 4.6 「上下文预算按聊天估算」

现状：`pressure = estimatedTokens(messages) + toolSchemaTokens`（`Projection.swift:140-175`）；预算从窗口推（`ContextBudget.swift:20-31`）；`perCallOutputTokens` 只给一次能力输出（:29-31）。

为什么挡路：版面补丁本身是模型输出（目标 300-800 token），一屏版面也要有输入预算。不把这两块算在一处，会出现「聊天没满、整个请求超窗」；而超窗是 provider 直接拒，不是可降级的错误。

怎么处理：加 `ContextBudget.surfaceTokens`（从 `outputReserveTokens` 里划，:14-18），补丁超预算时在校验层降级成 `text`；system prompt 里的版面摘要按 4.5 计入，不另算。

### 4.7 「审批与通知不可被模型绘制」

现状：approval 事件不投影给模型（`Projection.swift:80-85`）；裁决只有 `Toolkit.approver` 一条同步路径（`Toolkit.swift:192-230`；类型在 `Models.swift:349-361`）；弹窗是外壳硬编码的 `NSAlert`（`SessionModel.swift:1551-1565`）；通知路径目前不存在，只有状态行和这个弹窗。

为什么挡路：版面词表里有 `approval` / `decision` 块时，模型可以伪造一个「允许完全磁盘访问」的确认框 —— 这是产品级安全漏洞，不是渲染 bug。

怎么处理：`approval` 块不由模型节点生成。SurfaceStore 校验时把模型提交的 `approval` 一律降级为 `text` + 框架生成的申请入口；真正的裁决仍走 `Toolkit.approver`，块里只显示 `ApprovalRequest` 的事实（scope/reason/decision）。「未知块降级成文字」这条硬约束因此落在**校验层**，不落在渲染层。

### 4.8 「一条会话 = 一个 Run = 一个工作区一套 toolkit」

现状：`runs: [String: Run]`（`SessionModel.swift:154-159`）；`workspacePath(for:)` 按会话自己的 cwd（:781-785）；`makeToolkit` 每会话一套（:787-805）；项目索引只按 cwd 分桶（`SessionIndex.swift:125-140`）。

为什么挡路：按第 6 节的方向，会话这个单位本身要消失，「跨会话聚合」的问题变成「按话题取上下文」；但 `Run` 仍然被 `sessionID` 索引、每套 toolkit 仍绑一个工作区，这条依赖不拆，单流就落不下去。

怎么处理：新增文档库（`runtimeRoot/documents/`），话题是文档、只存对流区间的引用；`Run` 改成按 streamID 索引（单流下只有一个键），工作区从 Run 上移到话题的可选附件。`Run` **不升格**为工作单位 —— 它仍然只是「一次运行的运行态」，这条边界别动；具体落点见 6.1 与 6.2。

---

## 5. 结论（第一版估算，重估见 6.5）

这是**重写产品**，不是重写外壳：外壳（三栏、转录、输入框）只占工作量约四分之一，另外四分之三在协议（Models/Projection/Toolkit）、版面引擎（校验/版本/降级/渲染）、文档库与话题迁移；内核里真正要改的只有 `TurnLoop.perform` 两个分支、`Models` 四个事件、`EventLog` 的锁粒度，循环边界、只追加、内容寻址、越界检查、能力表单一真源一条都不用重写。

粗估 30-40 人日（一人）：协议与内核接线 5-7，版面引擎与渲染器 8-12，外壳重排 6-9，文档库与话题迁移 4-6，回归与无障碍 3-5；后台循环与主动性另算 8-12。这一估算的前提是「多会话 + 事项」（现改为话题）；单流 + 话题 + 产出 + 冷启动的重估见 6.5。


---

## 6. 增补：单流、话题、产出、冷启动

两处前提修正：**没有多会话** —— 跟一个人合作只有一条连续的对话流，消息、动作、结果、产出都追加进这条流；**「事项」改为「话题」** —— 话题是助理从流里整理出来的视角，不是容器。第 1–4 节的现状描述仍然成立（它写的是代码今天的样子）；第 2.2、3.3、4.1、4.8、5 节里与这两个前提冲突的句子已按此修正。

### 6.1 单流：一个用户一条流

现状四条：日志按会话分文件、单写者、索引按 cwd 分桶、运行态按会话 id。改成单流后各自的落点：

| 现有假设 | 代码位置 | 怎么改 |
|---|---|---|
| 一条会话一个 JSONL + 一把锁 | `EventLog.init(directory:sessionID:)` 拼 `<sessionID>.jsonl` / `<sessionID>.lock`（`EventLog.swift:21-32`） | 换成 `StreamLog`：`stream/manifest.json` + `stream/segments/NNNN.jsonl`。段号、`baseSeq`、字节长度写进 manifest；全局 seq = baseSeq + 段内序号。读路径按 `(segment, offset)` 游标走（沿用 `readTail` 的字节游标思路，`EventLog.swift:84-151`）。 |
| 单写者 = 一次运行持锁 | `flock` 在 init 取、deinit 放（`EventLog.swift:184-192`）；`TurnLoop` 持有 log（`TurnLoop.swift:66, 89-93`）；`SessionModel.makeStack` 每次运行 new 一个（`SessionModel.swift:830-831`），收尾释放（:1306-1308） | 一个进程一个 `StreamWriter`（`final class` + `NSLock`，**不用 actor**：QuickJS 宿主回调是同步的，`Journal.swift:9-12` 已经为同一原因选了锁，TurnLoop 的 `record` 也是同步路径）。writer 在进程生命周期内持有 flock，只防第二个 Wei 进程；进程内的所有 append 由 NSLock 串行。 |
| seq 每次从整个文件重算 | init 里 `load()` 之后取 last.seq + 1（`EventLog.swift:31`）；append 用内存 nextSeq（:40-53） | nextSeq 归 writer 所有，从 manifest 的 `lastSeq` 起算；每次 append 分配一个全局 seq 并回写 manifest（或定期刷）。summary 覆盖区间（`Projection.swift:33-39`）与 `Compaction.Plan.fromSeq/toSeq`（`Compaction.swift:49-51`）因此跨段连续，协议不用改。 |
| 会话列表按 cwd 分桶 | `SessionIndex.projects/groups`（`SessionIndex.swift:125-187`）、按锁判运行中（:211-216） | `SessionIndex` 整体退役（运行期不再需要一个「会话」单位；list/header 只在迁移期用一次）；运行判据改成流里的 run 标记（新增 `runStarted/runFinished` 事件，或一条状态文档），不再看锁。 |
| 运行态按会话 id | `runs: [String: Run]`（`SessionModel.swift:154-159`）；`sessionID`（:184-195）；`open/select/newSession`（:457-491, 868-961） | `runs` 改成按 streamID 的单键（保留字典形状便于测试）；`sessionID` 改 `streamID`；`select/newSession` 退役，`open` 只读流尾。 |
| 字节游标是单文件偏移 | `Run.readOffset: Int64`（:118-128）、`lineOffsets`（:137）、`eventLogDirectory`（`SessionIndex.swift:44-45`） | 换 `StreamCursor { segment: Int, offset: Int64 }`；`lineOffsets` 仍是「已读窗口」的字节位置，够 `loadEarlier` 用（:971-993）。 |
| 旧会话日志 | `sessions/<id>.jsonl`（`SessionIndex.swift:47-50`）；CLI 也读它（`Sources/wei/main.swift:94, 166`） | `StreamMigrator`：按 `SessionIndex.list()`（:190-209）与 header（:283-295）给每条旧会话建一个话题，把旧文件**复制**成段（一个字节不改），manifest 里按时间顺序分配 `baseSeq` 与 `migratedFrom`。可回滚：删掉 stream 目录即可回到旧形态。 |

**分片。** 段大小按字节滚（例如 32 MB），不按事件数：读路径和分页已经按字节算（`TranscriptPage.bytesPerPage`，`TranscriptPage.swift:18-22`），按字节滚段就能让一页不跨太多段。压缩不删文件（`Projection.swift:24-27`），所以流只会增长；段的另一个用途是备份与导出（一个话题的区间通常落在少数几段里）。

**单写者能不能解掉 4.1。** 能，而且是消解不是打补丁。4.1 的根因是「写锁绑在这一次运行上」：没有运行时谁都不能写，有运行时别人也不能写。单流把写者上移成进程级之后，写锁只表示「这台机器上有另一个 Wei 在写同一条流」，跟「在不在跑」无关；UI 的 intent、记忆编辑、后台提案、前台 TurnLoop 全都走同一个 `StreamWriter.append`，不存在「没有运行就没有写入口」这个状态。两件事必须一起做：运行判据换成 run 标记（否则界面无法表达「正在跑」，因为锁已经常驻）；CLI 的 `makeStack`（`Sources/wei/main.swift:92-124`）也要改用 `StreamWriter`，否则命令行与 App 两个进程会抢同一条流的 flock。

### 6.2 话题：流上的区间引用

**存什么。** 话题文档（`TopicDocument`，`runtimeRoot/documents/topics/<id>.json`）：`id`、`title`、`status`（active / waiting / done）、`ranges: [(fromSeq, toSeq)]`、`pinned`、`workspace: String?`、`createdAt/updatedAt`、`rev`。不复制消息：消息只存在于流里，话题只是「哪几段属于这件事」的视角。这是单流与「话题不是容器」两条前提在数据结构上的唯一正确形状。

**谁写。** 三处：

- 前台模型收尾时：随 `surfacePatch`（3.1）带一个 `topic` 字段（`id` / `from_seq` / `to_seq`），落一条 `topicAssign` 事件，同时更新文档。
- 用户手动调整：intent 新增 `.assignTopic` / `.renameTopic` / `.mergeTopic`（3.2 的 `SurfaceIntent`），走本地档，不叫模型。
- 后台反思循环：改名、合并、收尾（把 `waiting` 转 `done`），产出 `topicEdit` 事件。

模型没有归属时的默认规则：归到最近的 active 话题；一条话题都没有时，以第一条用户消息开一个默认话题（冷启动的「第一个话题」）。规则是纯函数，能测。

**Projection / Compaction 切点。** `Projection.messages` 现在是全量历史（`Projection.swift:30-53`）。改成按 scope 取：`messages(from:records, scope: .topic(id) | .recent(n))`，内部仍然走 `project(event:)` 与 `summary` 覆盖（:41-50）。`Compaction.cutIndex`（`Compaction.swift:57-74`）要加一条硬边界：**切点不跨越话题区间的起点**。否则一次压缩会把两个话题的事实写成同一份摘要，而摘要按 seq 区间覆盖原文（`Projection.swift:33-39`），话题的细节就再也读不回来。`isSafeCut`（:34-39）不用改。

**上下文怎么按话题取。** 顺序固定：当前话题的区间记录 → 当前话题的摘要（若有）→ system prompt 里的「其他话题一行一条」→ 最近 N 条全局事件（保证「你刚才说的」还在）。预算加 `ContextBudget.topicTokens`（与 `surfaceTokens` 同级，参考 `ContextBudget.swift:14-18` 的划分方式）；超了先裁「其他话题」，再裁当前话题的旧段，最后才压缩 —— 压缩是唯一花钱的动作（`Compaction.swift:3-12` 的四条理由）。

**SessionIndex 的项目分桶换成什么。** 退役。侧栏从「工作区 → 会话」改成「话题」：按 status 分组（需要你 / 在做 / 已收），`pinned` 置顶；搜索从「只搜会话标题」（`SessionIndex.swift:142-147`）改成搜话题标题 + 产出索引（6.3）。工作区不再是分组键，只作为话题的一个可选字段（附件）；`AppSettings.recentWorkspaces / projectAliases / hiddenProjects`（`AppSettings.swift:58-65`）保留为「最近挂过的文件夹」的选择器数据，不再驱动导航。

**Fork / Pin。** 两个都退役，但退役方式不同：

- **Fork 退役。** 它现在是「复制整条会话日志 + journal」（`SessionIndex.swift:242-260`，入口 `SessionModel.fork` :536-548）。单流下复制一段流没有意义。替代是「从这条重来」：在新提问上记 `branchFrom: seq`，投影时从该 seq 之后接新消息，旧分支留在流里。副作用不会重复，因为 Journal 的内容寻址重放（`Journal.swift:66-98`）在同一个 key 上仍然命中 —— 这是不用改 Journal 的原因。
- **Pin 改义。** 现在是 `AppSettings.pinnedSessions: Set<String>`（`AppSettings.swift:85, 228-248`），并由列表分组抬到最前（`SessionIndex.swift:158-161`）。会话没了，这个集合没有可钉的东西。改成「钉住话题」（`TopicDocument.pinned`，随文档走），或者二期做「钉住简报里的一块」。旧键保留一版用于迁移，之后删。

### 6.3 产出：可拿走的文件

**实体与文件。** `OutputDocument`（`runtimeRoot/documents/outputs/<id>.json`）：`id`、`kind`（letter / table / report / agenda / …）、`title`、`status`（draft / final / exported / sent / discarded）、`rev`、`versions: [(rev, file, bytes, createdAt)]`、`topicID`、`evidence: [seq]`、`format`（扩展名）。文件放 `runtimeRoot/outputs/<id>/r<rev>.<ext>`，每版一个文件、不覆盖：回滚与「这份是谁改的」都靠它。

**为什么不放工作区。** 工作区在 6.1 之后是话题的可选附件（4.2 已经改成可选），产出不能依赖它存在。而 `runtimeRoot` 在 `SandboxPolicy.readDeniedPaths` 里（`AppSettings.swift:392-396`），exec / 脚本读不到它 —— 模型只能通过能力写产出，不能绕到 shell 里改，这正好是想要的边界。

**走不走 Journal。** 创建 / 新增一版走 Journal 的 `.idempotent` 档（与 `write` / `edit` 同级，`Toolkit.swift:59-68`）：`claim(kind: "output", identity: "<id>|<kind>|<contentHash>")`，重放时直接返回已存在的那一版，不重写文件。状态迁移（draft→final→exported→sent）不是对世界的副作用，走文档事件（`outputEdit`），不进 Journal。对外发送（邮件 / 消息）是另一档：`.once` 或 `.needsKey` + `Toolkit.approver`（:192-230），因为发出去收不回来。

**Journal 的会话列也要改。** `journal_entry.session_id`（`Journal.swift:50-59`）在单流下要么写 streamID、要么写 topicID；`entries(sessionID:)`（:125-136）与 `SessionModel.refreshActions`（:1083-1093）、`ChangesView` 跟着改。建议存 topicID：改动记录按话题看才有意义。

**搜索。** 没有 FTS 先例：全仓只有 Journal 一处 SQLite（`Journal.swift:37-61`，一张表），`Package.swift:42` 链接系统 sqlite3。建议新开 `runtimeRoot/index.sqlite`，`outputs_fts`（title、正文纯文本、话题标题、类型）用 FTS5；先实测 `sqlite3_compileoption_used("ENABLE_FTS5")`，不可用就退化成 `LIKE` —— 产出是几百到几千条的量级，LIKE 够用，但接口要一开始就按「查询函数」封住，别让 UI 依赖 FTS 的表形状。

**导出与 Finder。** 现只有导入没有导出：`.fileImporter` 三处（`MainWindow.swift:93-103, 287-297`；`Composer.swift:55-60`），`NSWorkspace` 只用来打开系统设置（`Composer.swift:379-383`）。新增 `NSSavePanel`（或 SwiftUI `.fileExporter`）把当前版复制到用户选的位置，再 `NSWorkspace.shared.activateFileViewerSelecting([url])` 在 Finder 里选中。导出必须是用户手势；写出目录由用户选，不经过模型能力。

**删除进废纸篓。** `FileManager.trashItem(at:resultingItemURL:)`（仓里无先例）。文档留墓碑（`status = discarded`），文件进废纸篓，恢复靠系统废纸篓 + 文档状态。理由：AGENTS 的破坏性动作要可撤销，而「删掉一个拿得走的文件」正是那种动作。

**与 Workspace 越界检查的关系。** 不复用 `Workspace` 类：它的语义是「模型可触碰的工作区」，root 也不同。`OutputStore` 自己写一套同形状的检查：只允许 outputs 根、拒绝绝对路径、对已存在祖先做 realpath 复查（照 `Workspace.assertRealPathInsideWorkspace`，`Workspace.swift:45-56`），写入用 `.atomic`（:115-121）。导出的目标是用户选的任意路径，由外壳写，与模型的路径规则无关。

### 6.4 冷启动：第一次对话 → 第一个话题 → 第一份产出

**现状。** `OnboardingFlow.Step` 五步，含 `folder`（`OnboardingFlow.swift:18-22`）；`welcome` 与 `folder` 的放行条件都要 workspace（:49-56）；示例路线跳过 `model`（:98-107）；`visibleSteps`（:120-122）。出口是 `OnboardingView` 的 `settings.applyOnboarding(flow); onFinish()`（`OnboardingView.swift:254-255`）→ `AppSettings.applyOnboarding`（`AppSettings.swift:429-442`）/ `completeOnboarding`（:444-447）；`RootView` 用 `hasCompletedOnboarding` 切向导与主窗（`WeiAgentApp.swift:63-72`）。另外 `SessionModel.start` 有 workspace 前置 guard（:617-621），`makeToolkit` 里 `Workspace(root:)` 会抛（:787-789）。

**向导只留配置。** `Step` 改成 `welcome, model, permissions, ready`：`folder` 与 `isWorkspaceUsable`（:70-75）退役，`canAdvance` 的 `welcome` 分支（:51）改成只看 destination。示例路线仍然跳过 model。

**冷启动状态由文档派生，不靠持久枚举。** 纯函数 `SetupStage.of(hasCompletedOnboarding:topicCount:outputCount:)`：

| 条件 | 第一屏 |
|---|---|
| 配置未完成 | 向导（现在这条路径不变） |
| 0 话题 | 冷启动版面：一句输入 + 2–3 个起手式（照 `ConversationView.emptyState` 的「给可点的下一步」，`ConversationView.swift:317-335`），没有任何「简报」空壳 |
| ≥1 话题、0 产出 | 简报 + 一行「让它做一份能拿走的」；第一份产出出现后不再提示 |
| ≥1 产出 | 正常简报 |

「第一次对话已发生」不用另一个布尔：它就是「话题数 > 0」。持久化只留 `hasCompletedOnboarding`（配置完成）与两个新键（放 `AppSettings.Key`，`AppSettings.swift:165-187`）：`streamMigrated`、`firstOutputID`（给冷启动收尾用，可以没有）。

**状态机怎么落。** `OnboardingFlow` 继续只管配置（它现在就是纯结构、可测，`OnboardingFlow.swift:3-7`）；冷启动引导不进它 —— 否则「第一个话题」「第一份产出」这种必须由真实对话产生的东西，会变成向导里的假演示。`SetupStage` 是另一个纯函数，视图只读它。

**无话题时简报怎么降级。** `SurfaceHost` 没有 surface 可渲染时不画空壳，改画 `ColdStartSurface`（人类固定布局，全应用唯一允许写死的一屏）。第一条消息发出后，前台模型收尾时按 6.2 的默认规则建第一个话题；第一份产出走 6.3 的 OutputStore。两个「第一次」都由事件驱动，不靠页面状态。

**老用户迁移入口。** `StreamMigrator` 在启动时判断「`sessions/` 非空且 `stream/manifest.json` 不存在」就自动跑一次（放在 `SessionModel.init` 选会话之前，`SessionModel.swift:243-268`）；失败不阻塞启动，第一屏显示「旧会话还没迁过来 · 重试」。设置里加一页「数据」（`SettingsView.Pane` 加 `case data`，`SettingsView.swift:40-69`；高级页已有运行数据位置与重跑向导的入口，:506-523），显示迁移了多少条会话 / 话题、可手动重跑。幂等靠 manifest 的 `migratedFrom`，不靠 UI 标记。

### 6.5 结论：重估

相对上一版的 30–40 人日：单流把「会话外壳」这块砍掉一部分，但把存储层从「沿用」变成了「重写 + 迁移」，产出又是全新的一个子系统，净增。

| 变化 | 人日 |
|---|---|
| 减：多会话外壳（会话列表、切换、分页、多 Run） | −3 ~ −4 |
| 减：Fork / Pin 的会话机制 | −1 |
| 增：StreamLog / StreamWriter / 分片 / seq / 游标 | +6 ~ +8 |
| 增：旧会话 → 流的迁移与回滚 | +2 ~ +3 |
| 增：话题归属、上下文按话题取、压缩切点 | +4 ~ +6 |
| 增：产出（实体、版本、检索、导出、废纸篓） | +6 ~ +9 |
| 增：冷启动、向导重做、SetupStage | +3 ~ +4 |
| 增：CLI / 设置 / 迁移入口的适配 | +1 ~ +2 |

重估 **约 46–62 人日（一人）**，仍不含后台循环与主动性（另算 8–12）。存储层是新增的大头，也是唯一不可逆的一步；其余增量都能在旧结构上并行。

**最大风险三条。**

1. **迁移的 seq 映射不可逆。** 旧会话日志是每文件从 0 开始的 seq，压缩摘要按 seq 区间覆盖原文（`Projection.swift:33-39`）。迁移时 `baseSeq` 分配错一次，摘要就会覆盖到别的会话的原文，而且静默。做法：迁移只读旧文件、只写 manifest 与新段；迁移后跑一遍「每个旧摘要的区间长度与覆盖事件数」的对账，不一致就整体回滚到旧形态。
2. **话题归属质量。** 话题只是区间视角，模型归错没有可见成本，上下文就会取错 —— 按话题取上下文可能比整段历史更差。必须让归属在简报里可见、可改（用户把一条消息拖进另一个话题，走 `.assignTopic`）；上线前用「同一批事件重放，归属与人工标注的重合率」做验收。
3. **单流无限增长。** 所有读写走一条流，分片、索引、备份、删除的粒度都变粗；没有保留策略与索引之前，启动、迁移、搜索的时间随年数线性上升。先定三条硬指标：单次 append < 2ms、冷启动读尾 < 100ms、搜索 p95 < 150ms（几千条产出）；过了就先做索引，别加缓存。

一句话：方向从「重写外壳 + 文档库」变成「重写外壳 + 存储层 + 内容单元」，约 46–62 人日；存储层是唯一必须先做、也唯一不能出错的。

