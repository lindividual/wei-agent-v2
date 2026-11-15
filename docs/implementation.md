# 实现方案：单流、话题、版面、产出

一句话：**先把「一条流」和「一套纯数据协议」做出来，再换外壳。** 内核里真正要改的是存储、投影和新能力；SwiftUI 外壳是重写，但每个块都是普通视图。

> 并发与上下文模型以 [runtime-model.md](runtime-model.md) 为准：模型自己维护工作集，运行时给地板与预算；对话即时、任务并发。本文 §7 / §9 / §12 已按它调整。

配套：[设计文档](assistant-harness.md) · [现有内核复用表](harness-reuse.md)（file:line 与工作量）

---

## 0. 三条实现原则

1. **内核保持纯。** 数据类型与纯函数放 `WeiKernel`（有 `KernelBoundaryTests` 守着「不许碰 IO」）；所有文件、进程、锁都在 `AgentCore`；`WeiApp` 只画界面。
2. **不新增原语，只新增能力。** 对模型来说 `surface` / `output` / `topic` / `memory` 就是 `Toolkit.capabilities` 里的四条，和 `mcp` 同一种有条件追加。这样能力表仍然是唯一真源，注入面、tool schema、prompt 说明不可能漂移。
3. **旧路径可回退。** `EventLog` 与 `StreamWriter` 共同实现一个 `RecordSink` 协议，`TurnLoop` 只认协议。协议只有 `append(_:meta:)`；`load()` 不走它，由 `TurnContextProvider` 承担（见 §9）。`Observer.onEvent` 改成收 `SessionRecord`（补丁与元数据要能一起到达）。旧会话迁移只读旧文件、写新目录，失败就删掉新目录回到旧形态。

```
用户手势 ──→ IntentRouter ──┬─→ 本地写入（Topic / Memory）──┐
                            ├─→ effect（Journal + 审批）───┤
                            └─→ 前台 run ──→ Provider      │
                                              │             │
                                         Toolkit ──→ SurfaceStore / OutputStore
                                              │             │
屏幕 ←─ SurfaceRenderer ←─ SurfaceDocument ←──┘             │
所有路径 ──→ StreamWriter.append ──→ stream/segments/….jsonl ┘
```

---

## 1. 模块与文件

```
WeiKernel（纯数据 + 纯函数，无 IO）
  Stream/
    StreamRecord.swift        // RecordMeta、StreamCursor、Range
  Surface/
    SurfaceNode.swift         // 封闭词表 + 手写 Codable
    SurfacePatch.swift        // op 集合与校验常量
    SurfaceLimits.swift
  Topic/
    TopicDocument.swift
  Output/
    OutputDocument.swift
  SetupStage.swift            // 冷启动状态派生
  IntentRouter.swift          // 手势 → local/effect/turn（纯函数）

AgentCore（有 IO）
  Stream/
    StreamWriter.swift        // 单写者、seq、分片
    StreamReader.swift        // 游标、分页
    StreamMigrator.swift      // 旧 sessions → 段
  Documents/
    TopicStore.swift
    SurfaceStore.swift
    OutputStore.swift
    MemoryStore.swift
    OutputIndex.swift         // FTS5 / LIKE
  Topicizer.swift             // 归属规则
  PromptBuilder.swift         // system prompt 的段落装配
  ContextAssembler.swift      // 按话题取上下文
  RecordSink.swift            // EventLog / StreamWriter 的共同协议
  OnboardingFlow.swift        // 原地改：只留 provider 配置（不搬去 Shell）
  TaskBoard.swift             // 排队、并发上限、取消
  TaskRunner.swift            // 一个任务的模型/工具循环（包 TurnLoop）
  Desk.swift                  // 文件操作串行化、路径边界、配额
  ContextStore.swift          // 工作集、地板、预算
  TurnLoop.swift              // 改构造：RecordSink + 任务级 context

WeiApp（SwiftUI）
  AssistantModel.swift        // 一条流、一个前台 run、话题/产出
  SurfaceRenderer.swift       // node → View
  SurfaceHost.swift           // kind → 页面
  Views/
    StreamView.swift
    TopicView.swift
    OutputsView.swift
    OutputDetailView.swift
    ColdStartView.swift
  IntentRouter.swift          // 注入 onIntent 的胶水（纯路由在内核）
  PermissionCoordinator.swift
```

**依赖**：`AgentCore` 已经 `@_exported import WeiKernel`（`Sources/AgentCore/Exports.swift`），`WeiApp` 不直接 import 内核类型也能编；显式给 `WeiApp` 加 `WeiKernel` 依赖是**可选、推荐，不是编译前提**。`OnboardingFlow` 本来就在 `AgentCore`（`Sources/AgentCore/OnboardingFlow.swift`），原地改，不要搬到 Shell —— `AppSettings.applyOnboarding(_:)` 和 `OnboardingTests` 都挂在它身上。

**内核边界测试有个洞**：`KernelBoundaryTests` 只枚举顶层 `.swift`、不递归（`KernelBoundaryTests.swift:29-32`），第二个测试也只认固定文件名（:51-57）。新内核文件要么放平层，要么先把测试改成递归枚举 —— 否则子目录里的 IO 会绕过检查。

---

## 2. 数据模型

### 2.1 记录与元数据

现有 `SessionRecord` 只有 `seq / ts / event`。流需要「谁写的、属于哪些话题」：

```swift
public struct RecordMeta: Codable, Equatable, Sendable {
  public var runID: String?
  public var topics: [String]      // 0..n；一条消息可以同时属于多个话题
  public var origin: Origin        // user / assistant / background / system
}

public struct SessionRecord: Sendable {
  public let seq: Int
  public let timestampMillis: Int64
  public let event: SessionEvent
  public let meta: RecordMeta?     // 旧日志解码为 nil

  public init(seq: Int, timestampMillis: Int64,
              event: SessionEvent, meta: RecordMeta? = nil)
}
```

`meta` 给默认值，现有四个构造点（`EventLog.swift:140`、`ProviderTests.swift:31`、`ImageTests.swift:101`、`ProtocolTests.swift:189`）都不用改。`StoredLine`（`EventLog` 里现在是私有类型）增加一个可选 `meta` 键；旧行没有这个键照样解码。

`TurnLoop.Observer.onEvent` 从 `(SessionEvent) -> Void` 改成 `(SessionRecord) -> Void`，调用点 `SessionModel.swift:842`、`MCPTests.swift:496` 同步改。

### 2.2 事件

不新建一套 `StreamEvent`，直接扩展 `SessionEvent` —— 旧日志与投影都能继续用。新增：

```swift
case surfacePatch(surfaceID: String, baseRev: Int, nodes: String)
case intent(surface: String, node: String, action: String, value: String)
case topicAssign(from: Int, to: Int, topicID: String)
case topicEdit(topicID: String, title: String?, status: String?)
case outputSave(outputID: String, rev: Int, title: String, kind: String, status: String)
case memoryEdit(key: String, value: String?)
case runStarted(runID: String, kind: String)
case runFinished(runID: String, status: String)
case streamStarted(cwd: String?)   // 单流第一条，只写一次
```

手写 Codable 的 `Name` 枚举照现状加九项；`Projection.project(event:)` 对这九项明确 `return []` —— 它们不是模型说的话（surface 当前版本由 system prompt 提供，见 §7）。

### 2.3 话题

```swift
public struct TopicDocument: Codable, Sendable {
  public var id: String                 // "tp_" + 短哈希
  public var title: String
  public var status: TopicStatus        // active / waiting / done
  public var ranges: [SeqRange]         // 闭区间；有序、不重叠
  public var summary: String            // 滚动摘要，模型可见
  public var pinned: Bool
  public var workspace: String?         // 可选附件，不是分组键
  public var outputIDs: [String]
  public var aliases: [String]          // 合并后保留旧名
  public var revision: Int
  public var createdAt: Int64
  public var updatedAt: Int64
}
public struct SeqRange: Codable, Hashable, Sendable { public var from: Int; public var to: Int }
```

**不复制消息**：话题只存区间引用。合并 = 并集 + 旧标题进 aliases；拆分 = 在某个 seq 切成两个区间。历史不搬家。

### 2.4 版面

```swift
public struct SurfaceDocument: Codable, Sendable {
  public var id: String                 // "brief" / "topic:tp_x" / "outputs" / "conversation"
  public var kind: SurfaceKind
  public var rev: Int
  public var updatedAt: Int64
  public var root: SurfaceNode
}

public indirect enum SurfaceNode: Codable, Sendable {
  case stack(id: String, children: [SurfaceNode])
  case section(id: String, title: String, collapsed: Bool, children: [SurfaceNode])
  case text(id: String, role: TextRole, text: String)       // role: lede / body / caption
  case callout(id: String, tone: Tone, text: String)
  case list(id: String, rows: [ListRow])
  case table(id: String, columns: [String], rows: [[String]])
  case timeline(id: String, items: [TimelineItem])
  case calendar(id: String, days: [CalendarDay])
  case decision(id: String, title: String, options: [DecisionOption], evidence: [String])
  case checklist(id: String, items: [ChecklistItem])
  case progress(id: String, jobID: String, title: String, percent: Int, eta: String?)
  case file(id: String, name: String, path: String?)
  case diff(id: String, files: [String], summary: String)
  case memory(id: String, key: String, text: String)
  case output(id: String, outputID: String, title: String, kind: String, status: String)
  case transcript(id: String, fromSeq: Int, toSeq: Int)
  case divider(id: String, label: String?)
  case unsupported(id: String, type: String)                 // 未知块降级
}
```

手写 Codable：`type` 字符串 + 字段；未知 `type` 解成 `.unsupported`，渲染器画成一段文字，不崩。

```swift
public enum SurfaceLimits {
  public static let maxTopLevel = 16
  public static let maxDepth = 3
  public static let maxNodes = 80
  public static let maxText = 2_000
  public static let maxOptions = 6
}
```

### 2.5 产出

```swift
public struct OutputDocument: Codable, Sendable {
  public var id: String
  public var title: String
  public var kind: OutputKind            // letter / table / report / agenda / image / code
  public var status: OutputStatus        // draft / pending / sent / archived
  public var topicID: String?
  public var format: String              // md / docx / xlsx / pdf / png
  public var versions: [OutputVersion]   // rev, file, bytes, sha256, createdAt
  public var evidence: [Int]             // 来自哪些 seq
  public var createdAt: Int64
  public var updatedAt: Int64
  public var rev: Int
}
```

文件：`runtimeRoot/outputs/<id>/r<rev>.<ext>`，每版一个文件、不覆盖。

---

## 3. 单流存储

### 3.1 目录

```
<runtimeRoot>/
  stream/
    manifest.json
    manifest.lock
    segments/0001.jsonl, 0002.jsonl, ...
  documents/
    topics/*.json
    surfaces/*.json
    outputs/*.json
    memory/*.md
  outputs/<id>/r<rev>.<ext>
  index.sqlite
```

### 3.2 manifest

```json
{
  "version": 1,
  "lastSeq": 1234,
  "segments": [{"name":"0001.jsonl","baseSeq":0,"count":1000,"bytes":123456}],
  "migratedFrom": ["sess-a", "sess-b"]
}
```

### 3.3 写者

```swift
public protocol RecordSink: AnyObject {
  func append(_ event: SessionEvent, meta: RecordMeta) throws -> Int
}

public final class StreamWriter: RecordSink, @unchecked Sendable {
  public init(root: URL) throws          // 取 manifest.lock 的 flock；进程内 NSLock
  @discardableResult
  public func append(_ event: SessionEvent, meta: RecordMeta) throws -> Int
  public func flush() throws
  public var onAppend: ((SessionRecord) -> Void)?   // 主线程不在这里，订阅方自己切
}
```

- **一个写者**：进程内 `NSLock` 串行；跨进程用 `flock` 只防第二个 Wei。锁不再绑在一次运行上。
- **seq**：从 manifest 的 `lastSeq` 起算，内存递增；每 64 次 append 或 `flush()` 回写 manifest。
- **崩溃恢复**：打开时读最后一段的尾部，取 `max(manifest.lastSeq, 最后一行 seq)`，跳过半行。
- **分片**：段到 32 MB 滚动；段名四位递增；manifest 原子替换（写临时文件 + rename）。
- **耐久**：用户可见事件（消息、决定、产出、补丁）`fsync`；推理增量可以攒 16 ms 批量刷（推理不进上下文，丢了不伤正确性）。

### 3.4 读者与游标

```swift
public struct StreamCursor: Codable, Sendable { public var segment: Int; public var offset: Int64 }

public final class StreamReader {
  public func tail(_ cursor: StreamCursor, limit: Int = 200) throws -> (records: [SessionRecord], next: StreamCursor)
  public func page(before seq: Int, bytes: Int) throws -> [SessionRecord]
  public func all() throws -> [SessionRecord]        // 迁移/搜索/测试用
}
```

字节游标沿用 `EventLog.readTail` 的思路；`lineOffsets` 仍是「窗口内每行的字节位置」，供分页与「更早」使用。

### 3.5 工作区变成可选（冷启动的前提）

现在 `Toolkit.workspace` 非可选（`Toolkit.swift:9,70`），`TurnLoop.systemPrompt` 直接拼 `workspace.root`（`TurnLoop.swift:73`），`sessionStarted` 也取它（:165）；`SessionModel.start` 有 guard（`SessionModel.swift:617-621`），`makeToolkit` 里 `Workspace(root:)` 会抛（:787-789）。第一条消息在 `firstTalk` 阶段没有文件夹，这条链必须先拆：

- `Toolkit.workspace: Workspace?`；`read/list/grep/write/edit` 五条能力按「有没有工作区」条件追加（同 `mcp` 的 `Toolkit.swift:54-56`）。
- `SystemPrompt.text(workspace: URL?)`：为空时写「现在没有挂文件夹；碰到文件先申请」，不拼一个空路径。
- `performRaw` 的五个 workspace 分支（`Toolkit.swift:256-265`）补「未挂文件夹」的可行动错误。
- `SessionModel.start` 的 guard 只在「这件事确实要落盘」时保留。
- 离线示例的 `demoScript`（`SessionModel.swift:1588-1623`）写 `SUMMARY.md`，要给它一个临时目录，否则示例路线同样跑不了。

这是**第 1 步**就要做完的事，不是外壳细节。

---

## 4. 迁移

`StreamMigrator` 只在「`sessions/` 非空且 `stream/manifest.json` 不存在」时跑一次。

1. 用现有 `SessionIndex.list()` 拿旧会话与标题。
2. 逐文件按时间排序，为每条会话分配一段 `baseSeq`；把旧行**原样复制**成新段，只换 `seq` 与 `ts`（保持原值）。
3. **重写 summary 区间**：旧 `summary(fromSeq,toSeq)` 是会话内序号，必须映射成全局序号。这是唯一会静默出错的地方。
4. 每条旧会话建一个话题（标题取会话标题，状态按最后活动时间给 active/done），把区间写进 `TopicDocument`。
5. 先写 `stream.migrating/`，`fsync`，再 rename 成 `stream/`；manifest 里记 `migratedFrom`。
6. **对账**：每个旧 summary 映射后的区间长度 == 原区间长度，覆盖的事件数一致；不一致就删 staging，整体回滚。
7. 旧文件不动。回滚 = 删 `stream/`（和迁移出来的 documents），App 回到旧路径。

迁移入口：`SessionModel.init` 选会话之前；失败不阻塞启动，首屏显示「旧会话还没迁过来 · 重试」。

---

## 5. 话题

### 5.1 存储

`TopicStore` 用串行队列 + 内存缓存；写 = 临时文件 + `rename`（0600）。不变量在 `upsert` 里检查：区间有序、不重叠、落在 `[0, lastSeq]`。

### 5.2 归属

三处写入：

| 来源 | 行为 |
|---|---|
| 前台模型 | 收尾时 `surface` 能力里带 `topic: {id?, title?, from_seq, to_seq}`，或单独调 `topic(assign)` |
| 用户 | `intent.assignTopic / renameTopic / mergeTopic`，本地档，不叫模型 |
| 后台反思（二期） | 合并、收尾、改名，产出提案 |

默认规则是纯函数 `Topicizer.defaultAssignment(events:topics:)`：归到最后一个 active 话题；没有话题就新建。规则可测。

### 5.3 压缩切点

`Compaction` 在 `WeiKernel`，不能碰 `TopicStore`（`KernelBoundaryTests` 守着）。所以不改它的依赖，改它的参数：

```swift
Compaction.plan(records: [SessionRecord], budget: ContextBudget, topicStarts: [Int]) -> Plan
```

`TurnLoop` 从 `toolkit.topics` 取每个话题的第一个 seq（同为 AgentCore，无循环），把纯 `[Int]` 交给内核。`cutIndex` 两件事一起做：**把 `start` 抬到当前话题起点之后**，再保证 `cut` 停在下一个起点之前。只限制 `cut` 一边不够 —— 起点可能落在保留窗口里，也可能早于最后一条摘要，两种情况都要有测试。

---

## 6. 版面

### 6.1 能力

`Toolkit.capabilities` 追加（和 `mcp` 一样有条件）：

```swift
.init("surface", ["op", "surface", "base_rev", "nodes"],
      summary: "提交一次版面补丁；base_rev 与当前版本不符时丢弃并返回当前版本")
```

`Toolkit` 在 **init** 时注入四个 store（`surface`、`topics`、`outputs`、`memory`）；为 nil 时能力不出现（CLI、测试、旧外壳都不付这份 token）。**不能事后 `var` 注入**：`capabilities` 是计算属性、`toolSchemaTokens` 是 lazy 缓存（`Toolkit.swift:97`），而 provider 的 `tools:` 在 `SessionModel.swift:827` 只取一次，事后改会让 schema 与缓存漂。

装配顺序：`StreamWriter` → 四个 store（各自拿 root 与索引/日志依赖，不持有 writer）→ `Toolkit`（注入 store + 一条 `emit: (SessionEvent, RecordMeta) -> Void` 回调）→ `TurnLoop`。store 不自己写流，只返回事件；`Toolkit` 用 `emit` 交给 TurnLoop `record()` 落盘（见 §9）。回调由 AssistantModel 在装配时接上，不要在 store 里持有 TurnLoop。

幂等：`surface` 记 `.pure`，重复应用由 `base_rev` 挡住。

### 6.2 校验与补丁

```swift
public enum SurfaceOp: Codable, Sendable {
  case add(parent: String, index: Int, node: SurfaceNode)
  case replace(id: String, node: SurfaceNode)
  case remove(id: String)
  case move(id: String, parent: String, index: Int)
  case setRoot(node: SurfaceNode)
}

public final class SurfaceStore {
  public func apply(_ patch: SurfacePatch) throws -> (document: SurfaceDocument, event: SessionEvent)
  public func current(_ id: String) -> SurfaceDocument?
}
```

顺序固定：`base_rev` 对账 → 解码（未知块 → `.unsupported`）→ 校验（id 唯一、深度、数量、文字上限、`approval` 不允许模型生成）→ 应用 → 原子落盘 → **返回 `surfacePatch` 事件**。**事件不在这里写**：由 TurnLoop `record()` 统一落盘，否则一次补丁会有两条到达路径。任何一步失败：保留上一版，返回可读原因，TurnLoop 记一条 `notice`，不白屏。

### 6.3 渲染

```swift
struct SurfaceRenderer: View {
  let document: SurfaceDocument
  let onIntent: (SurfaceIntent) -> Void
  var body: some View { node(document.root) }

  @ViewBuilder private func node(_ n: SurfaceNode) -> some View {
    switch n {
    case let .stack(_, children): VStack(alignment: .leading, spacing: 16) { ForEach(...) { node($0) } }
    case let .decision(_, title, options, evidence): DecisionCard(...)
    case let .unsupported(_, type): Text("这一块需要更新 Wei 才能显示（\(type)）")
    // …
    }
  }
}
```

- 全部用系统 Text Style、语义色、`.padding()`，**不引入字号/间距标尺**（AGENTS §4）。
- `approval` 永远不由模型节点渲染：`SurfaceStore` 把它降级成 `callout`；真正的确认框从 `ApprovalRequest` 生成。
- 可交互节点注入 `onIntent`；`decision` 的每个选项是带后果说明的按钮，不是单选控件。
- Accessibility：每个块给出意图标签（「来自林一的未读消息」式的），不是外观描述；版面补丁到达后对变化区域发一条 `UIAccessibility` 播报。

### 6.4 预算

`SurfaceLimits` 在 store 里执行；超了就折叠成 `collapse`「还有 N 项」，不缩字号。补丁输出目标 300–800 token；`ContextBudget.surfaceTokens` 从 `outputReserveTokens` 里划一块。

---

## 7. 上下文与提示词

**存储形态：MVP 把工作集存 SQLite 的 context_revision（按版本），界面可查看/编辑/导出；不自动写文件。**

**谁组织：模型整理，运行时给地板和预算。** 每个任务有一个工作集（见 [runtime-model.md](runtime-model.md)），模型自己决定这次带什么：读进来的文件、钉住的来源、自己的假设与待办。运行时不做「全权装配」，只做三件事：

1. **地板**：系统提示、关于你、任务目标、最近 N 条对话、任务文件夹清单；
2. **预算**：按模型窗口算输入预算；超过就截断工作集，并提示「请整理」；
3. **审计**：把「这次带了哪些来源」写进账本，事后能查。

**地板 + 模型整理的内容**：

| 层 | 内容 | 谁写 | 变化 |
|---|---|---|---|
| 固定前缀 | 角色、能力表、版面词表、规则 | 运行时 | 极少 |
| 关于你 | 长期记忆摘要 | 模型提议、用户可改 | 少 |
| 任务目标 | BRIEF.md 的一段 | 用户 / 运行时 | 任务内不变 |
| 最近对话 | 最近 N 条，按轮次对齐 | 运行时 | 每轮 |
| 任务清单 | 任务文件夹里有什么 | 运行时 | 阶段变化 |
| 工作集 | 模型维护的：知道什么、假设什么、缺什么 | **模型** | 模型决定 |
| 本轮工具结果 | 读到的文件 / 搜索结果 | 工具 | 轮内 |

**一次任务里的上下文循环**：

```swift
// 任务开始：地板 + 已有的工作集
let floor = Floor(brief: desk.read(briefPath),
                  memory: memory.digest(),
                  recent: conversation.recent(n),
                  files: desk.list(taskFolder))
// 每轮
let working = contextStore.load(taskID: task.id)        // 工作集（可能为空）
let prompt = promptBuilder.build(floor: floor, working: working)
let reply = await provider.complete(prompt)
for call in reply.toolCalls { try await tools.run(call) }
contextStore.save(taskID: task.id, markdown: reply.updatedContext)  // 模型决定改不改
```

模型用 context.write / context.add / context.drop 维护工作集，也可以直接读写任务文件夹。运行时只校验：路径在 desk 内、预算、工作集长度；超出就截断并给提示。

**前缀缓存**：地板里稳定的部分（固定前缀、关于你、BRIEF）放最前；工作集与工具结果放后面。模型改工作集不影响前缀缓存。

**最近对话仍按 scope 取**：这一层仍按任务 / 话题切切片，三条硬约束不变（下面）。

`Projection` 的 `scope` 不是一个可选过滤器，它有三条硬约束：

- **摘要只在整段区间落在 scope 内时注入**；跨话题的摘要宁可不注入，也不能把别的话题的事塞进当前上下文。
- **`pressure` 必须用同一个 scope 重算 before**。现在 `Projection.pressure` 内部用未加 scope 的 `messages(records[0..<anchor-1])`（`Projection.swift:162`）算 before；调用方传 topic 作用域的 messages 后，锚会失效，`usage.promptTokens + max(0, full - beforeTokens)` 退化成上一个 prompt 大小，压缩阈值从此不动。让 `pressure` 显式收 scope，或由调用方传同 scope 的 `beforeMessages`；锚找不到就按 `measured = false`（现有分支已能处理，:149）。
- **scope 过滤必须对齐 turn 起点**（`.userPrompt` / `turnStarts`），并在 `Repair.plan` 之前断言第一条不是 tool 结果；否则 `Repair` 会把孤儿结果静默降级成 user 消息，不报错但语义变了。

```swift
Projection.messages(from: records, systemPrompt: prompt, scope: .topic(id) | .recent(n))
Projection.pressure(messages: msgs, records: records, scope: .topic(id))
```

---

## 8. 意图

```swift
public enum SurfaceIntent: Codable, Sendable {
  case choose(surface: String, node: String, value: String, atRev: Int)
  case toggle(surface: String, node: String, item: String, on: Bool)
  case editMemory(key: String, text: String?)
  case assignTopic(from: Int, to: Int, topicID: String)
  case mergeTopics([String], title: String)
  case openOutput(id: String)
  case freeform(text: String)
}
public enum IntentRoute: Sendable { case local, effect, turn }
public enum IntentRouter { public static func route(_ i: SurfaceIntent) -> IntentRoute }
```

`AssistantModel.perform(intent)`：

- `.local`：写 TopicStore / MemoryStore，追加 `.intent` 事件，刷新版面。**不叫模型。**
- `.effect`：`Toolkit.invokeCapability` 同一道门 + Journal；成功后再刷版面。
- `.turn`：追加 `userPrompt`，起一轮前台 run。

渲染器只注入 `onIntent`；框架控件（权限弹窗、窗口控制、导出面板）仍然直接调外壳方法 —— 这就是「模型不能拥有系统控件」在代码里的样子。

---

## 9. TurnLoop 的改动

`RecordSink` 只有 append：

```swift
public protocol RecordSink: AnyObject {
  func append(_ event: SessionEvent, meta: RecordMeta) throws -> Int
}
```

`EventLog` 补一个忽略 `meta` 的 `append(_:meta:)` 就能 conform（文件格式加可选键，旧行照读）。`load()` 不进协议。

**但 `load()` 不能照搬。** 今天有两处：启动时 `isEmpty` 决定写不写 `sessionStarted`；每轮为压缩与压力估算读**全量**记录。单流下「每轮读全量」会随年数线性变慢。把这两处收进 `TurnContextProvider`：

```swift
public struct TurnContext {
  public var systemPrompt: String
  public var messages: [ChatMessage]
  public var planningRecords: [SessionRecord]   // 有界窗口：最近 + 命中摘要 + 最后一条 usage
  public var isEmpty: Bool
}
public protocol TurnContextProvider {
  func context(goal: String) throws -> TurnContext
}
```

- `EventLogContextProvider`：把今天的行为原样包起来（旧外壳继续用）。
- `StreamContextProvider`：按话题取切片 + 摘要 + 最近窗口；`isEmpty` 读 `manifest.lastSeq`。**`planningRecords` 不是整条流**；`pressure` 的锚找不到就 `measured = false`。
- `TurnLoop` 只调 provider，不再知道日志是文件还是流。

```swift
public init(provider: Provider, toolkit: Toolkit,
            log: RecordSink, context: TurnContextProvider)
```

- `record(_ event:, meta:)` 写 `log.append`，再 `observer.onEvent(record)` —— 观察者收 `SessionRecord`，不是裸 `SessionEvent`。
- 版面补丁：`Toolkit` 调 `SurfaceStore.apply`，拿回 `(document, event)`，TurnLoop `record(event)`。**不新增观察通道** —— 否则同一次补丁有两条到达路径，重放顺序对不上。
- **`sessionStarted` 的语义要改**：单流只写一次 `streamStarted`（或 manifest 里一个标记）；`sessionStarted(cwd:)` 只保留解码兼容。system prompt 里的工作区事实从当前 run 的 `workspace` 取，不再从首条事件取。
- **不要预写 `userPrompt`**：`TurnLoop.run(goal:)` 自己会记 `.userPrompt`（`TurnLoop.swift:187`）。`AssistantModel` 只把 goal 交给它；要预写就加 `recordsOwnPrompt` 参数，别两边都写。
- **对话即时 + 任务并发**：`ConversationStore.append` 不 await 模型；`TaskBoard` 最多同时跑 N 个 `TaskRunner`，其余排队；取消一个任务不影响其它任务。主线程只订阅事件（见 [runtime-model.md](runtime-model.md) §2）。

---

## 10. 产出

### 10.1 保存

```swift
public struct OutputDraft: Sendable {
  public var id: String?        // 有就续版；没有就用 title+kind 派生
  public var title: String
  public var kind: OutputKind
  public var format: String
  public var content: Data
  public var topicID: String?
  public var evidence: [Int]
}

public final class OutputStore {
  public func save(_ draft: OutputDraft, meta: RecordMeta) throws -> OutputDocument
  public func export(_ id: String, rev: Int, to url: URL) throws
  public func trash(_ id: String) throws
  public func search(_ q: String, filter: OutputFilter) throws -> [OutputHit]
}
```

**只在一层过门。** `Toolkit.invokeCapability` 已经统一 claim（`Toolkit.swift:166`）；`output` 也走同一条门，identity 里带内容哈希：`"<id>|<kind>|<sha256>"`，记 `.needsKey`。`OutputStore.save` **不再 claim** —— 否则一条操作两条 journal，而且两个身份不同（Toolkit 用参数哈希、store 用内容哈希），恢复语义会打架。

保存顺序：算 `sha256` → Toolkit claim（命中返回旧版）→ 临时文件 + `fsync` + rename → 更新 `OutputDocument` → 更新索引 → 返回 `outputSave` 事件，由 TurnLoop `record()`。

**模型要能读回自己的产出**：现有 `read/list/grep` 只走 `Workspace`（`Workspace.swift:26-37`），到不了 `outputs/`。加一条 `output(read)` 能力，或让 `output.save` 的回执带上摘要与路径。

### 10.2 索引

新开 `runtimeRoot/index.sqlite`，`outputs_fts`（title、正文纯文本、话题标题、类型）。先 `sqlite3_compileoption_used("ENABLE_FTS5")`，不可用退化 `LIKE`。查询函数封在一个接口后面，UI 不依赖表形状。索引更新走同一条队列，失败只记日志、不阻塞保存。

### 10.3 文件与权限

- 只允许 `outputs/` 根：拒绝绝对路径、对已存在祖先做 realpath 复查（照 `Workspace.assertRealPathInsideWorkspace`），写入 `.atomic`。
- `runtimeRoot` 只在**非 fullAccess** 的 seatbelt profile 里被 deny（`Sandbox.swift:35`：`fullAccess` 返回 nil profile）。所以不能把「脚本读不到」当安全边界；真正的边界是能力面：`read/list/grep` 走 `Workspace`，本来就到不了 `outputs/`。模型要读回自己的产出，必须走显式的 `output(read)`。
- 导出用 `NSSavePanel`（用户手势），再 `NSWorkspace.activateFileViewerSelecting`；删除 `FileManager.trashItem`，文档留墓碑。

---

## 11. 冷启动

```swift
public enum SetupStage: Equatable, Sendable { case needsProvider, firstTalk, active }

public enum Setup {
  public static func stage(hasProvider: Bool, offlineDemo: Bool,
                           topicCount: Int, outputCount: Int) -> SetupStage {
    if !hasProvider && !offlineDemo { return .needsProvider }
    if topicCount == 0 { return .firstTalk }
    return .active
  }
}
```

`offlineDemo` 不是可选项：离线示例默认开（`AppSettings.swift:142`），这时 `isModelConfigured` 为 false（:382-384），只看 `hasProvider` 会把示例用户永远关在向导里。

- `RootView` 按 `SetupStage` 切：`needsProvider` → `ProviderSetupView`；`firstTalk` → 空壳 + `ColdStartView`（全应用唯一允许写死布局的一屏）；`active` → `MainWindow`。
- **简报渲染条件**：`topicCount == 0 && outputCount == 0` 时渲染 `ColdStartView`，不画空壳简报；`topicCount > 0` 才让 `SurfaceStore` 生成 `brief` 版面。
- 第一条用户消息：`Topicizer` 默认建话题 → 刷新侧栏 → 前台 run 产出第一份 `output`。**不要先写 userPrompt**，见 §9。
- `OnboardingFlow` 留在 `AgentCore` 原地改：`Step` 只留 `welcome, model, ready`；`folder` 与 `isWorkspaceUsable` 退役。搬到 Shell 会破 `AppSettings.applyOnboarding(_:)`（`AppSettings.swift:429`）和 `OnboardingTests`。
- **会话参数要一起换**：`RootView` 与 `SettingsView` 现在都绑着 `SessionModel`（`WeiAgentApp.swift:8-16, :58-72`；`SettingsView.swift:16`）。要么给 `AssistantModel` 留一个 `SessionModel` 兼容 shim，要么两步走：先让 AssistantModel 包着 SessionModel，再逐步搬视图。
- 权限由 `PermissionCoordinator` 在需要时问：文件夹 `NSOpenPanel` + security-scoped bookmark、通知在第一个待决定出现后、日历二期。
- **老用户迁移放在 App 级异步 bootstrap**（`WeiAgentApp` / `RootView` 的 `.task`，或 `AssistantModel.bootstrap`），不要放 `SessionModel.init` —— 那是 `@MainActor` 且有同步 IO（`SessionModel.swift:243-268`），大迁移会卡启动，而 `SessionModel` 正是要被替换掉的类。迁移失败不阻塞启动，首屏显示「旧会话还没迁过来 · 重试」；设置里「数据」页显示迁了多少、可重跑。

---

## 12. 外壳

`AssistantModel`（`@MainActor @Observable`）：

```swift
var setup: SetupStage
var topics: [TopicDocument]
var outputs: [OutputDocument]
var surface: SurfaceDocument?        // 当前页面
var streamTail: [SessionRecord]      // 当前视图窗口
var foreground: RunState?            // 前台 run
```

- 打开：读 `StreamReader` 尾部 → `TopicStore.all()` → `OutputStore.recent()` → `SurfaceStore.current()`。
- 追加：`StreamWriter.onAppend` 回调切回主线程，按 `meta` 更新话题区/产出角标/版面。
- 发送：`ConversationStore.append(userMessage)` 立即返回；`TaskBoard.submit` 生成任务卡并排队；前台不等待任务。若这句话是对某个任务的插话，附上 `taskID`。
- 视图：`StreamView`（一条连续流，消息带话题 chip）、`TopicView`（状态卡 + 区间对话 + 产出）、`OutputsView`（搜索/筛选/详情）、`BriefView`（surface）。
- 通知：本地通知只在「决定 / 失败 / 被撤销」时发；当前窗口可见该会话时不发。

---

## 13. CLI 与兼容

CLI 的触点比一行多：`makeStack` 返回 `(TurnLoop, Toolkit, EventLog, Journal)`（`Sources/wei/main.swift:92,123`），`show` 直接读 sessions 目录（:165-167），Journal 按 `journals/<sessionID>.sqlite`（:95,171）。换 `StreamWriter` 要一起改返回类型、`show`（走 `StreamReader` + 话题别名）与 Journal 路径（建议 `journals/stream.sqlite`，按 topic 建索引列）。

另外：`wei run` 不能默认写进生产流。加 `--stream <path>` 或固定一个 headless 根；`--session` 映射成话题（旧值当别名）。没有渲染器时 `surface` 能力不出现，CLI 只打印文字与工具结果 —— 与今天逐字节一致。

`AppSettings` 里按会话 id 的草稿、Pin、最近会话需要迁移：草稿 → 按话题 id；`pinnedSessions` → `TopicDocument.pinned`；旧键保留一版用于迁移，之后删。

---

## 14. 测试与验收

**单元**

- `StreamWriter`：seq 连续、分片滚动、半行恢复、并发 append、flock 拒绝第二个写者。
- `SurfaceStore`：补丁校验、`base_rev` 过期、未知块降级、预算折叠、`approval` 拒绝、失败保留上一版。
- `TopicStore`：区间有序/不重叠、合并、拆分、别名。
- `Compaction`：切点不跨话题起点；`summary` 区间在迁移后仍覆盖正确条数。
- `OutputStore`：幂等命中、版本递增、路径穿越拒绝、废纸篓、索引更新。
- `IntentRouter` / `SetupStage`：路由表与状态矩阵。
- `StreamMigrator`：真实旧日志 fixture、summary 重映射、失败回滚；bootstrap 幂等（跑两次结果一样）。
- **兼容**：`EventLog` 的 `append(_:meta:)` 写出的新行能被旧读法读；旧行无 `meta` 能解码；`Observer.onEvent(SessionRecord)` 改动后 `SessionModel` 与 `MCPTests` 仍绿。
- **上下文**：`TurnContextProvider` 返回的 `planningRecords` 有界；`pressure` 的锚缺失时 `measured = false`；scope 摘要越界不注入；scope 切在 turn 中间不会产生孤儿 tool 结果。
- **工作区可选**：`workspace == nil` 时 read/list/grep/write/edit 各自返回可行动的错误，不崩、不静默。
- **单层事件**：一次版面补丁只产生一条 `surfacePatch`；一次产出只产生一条 journal entry。

**集成**

- 假 provider：用户消息 → 模型返回 `surface` 补丁 + `topic` → 点决定 → effect 过 Journal → 产出保存 → 简报渲染。整条链在一份临时 runtimeRoot 上跑。
- 重放：同一段流 + 同一组补丁 → 版面文档逐字节一致。
- 性能：append < 2 ms、冷启动读尾 < 100 ms、搜索 p95 < 150 ms（几千条产出）。

**评估**

- 版面：一屏能否回答「现在什么状态」、主决定是否唯一、依据是否可点开；同一份数据重复生成的块集合相似度。
- 话题：同一批事件重放，归属与人工标注的重合率。
- 冷启动：首次有用产出的时间；第一个话题的成型率。

---

## 15. 构建顺序

| 步 | 内容 | 验收 | 估时 |
|---|---|---|---|
| 0 | **并发骨架**：ConversationStore + TaskBoard + TaskRunner（假 provider） | 任务 A 跑着时对话仍即时；并发上限与取消可用 | 3–4d |
| 1 | Kernel 类型 + **工作区可选链** + `RecordSink`/`Observer.onEvent` 适配（旧外壳仍用 EventLog） | 纯类型测试绿；旧外壳照常跑；`workspace == nil` 的每条能力都报可行动错误 | 4–5d |
| 2 | `StreamWriter/Reader` + 分片/恢复 | 并发与崩溃测试；与 EventLog 的 seq 语义对照 | 3–4d |
| 3 | `StreamMigrator` + 对账 + **App 级异步 bootstrap** | 真实 fixture、回滚、幂等、启动不阻塞 | 3–4d |
| 4 | **Store 装配与事件归属定案** + `SurfaceStore` + 渲染器（先 8 个块） | 一次补丁一条事件、一次产出一条 journal；未知块/预算/`approval` | 6–8d |
| 5 | `AssistantModel` + 外壳（简报/对话/话题） | 一条流能从头跑到尾；切页面不打断 run | 5–7d |
| 6 | 话题归属 + `ContextAssembler` + 压缩边界 | 预算、压力锚、切点、归属评估 | 4–6d |
| 7 | `OutputStore` + 索引 + 导出/删除 + `output(read)` | 幂等、版本、搜索、废纸篓、读回 | 4–6d |
| 8 | 冷启动 + 权限 + 迁移入口 | 七步模拟跑通；空状态无假内容；离线示例可用 | 3–4d |
| 9 | 后台循环 + 记忆（二期） | 提案队列、预算、安静时间 | 8–12d |

前八步约 32–44 人日；加上回归、无障碍与迁移演练，与 [复用表](harness-reuse.md) 的 46–62 人日一致。**顺序上有三处是硬约束**：工作区可选与 `RecordSink` 适配必须在第 1 步（否则「旧外壳照常跑」不成立）；Store 的事件归属必须在第 4 步前定案（否则 surface/output 会双写）；迁移入口必须挪到 App 级 bootstrap（否则会卡启动，而 `SessionModel` 正是要退役的类）。

---

## 16. 风险与 spike

**风险**

1. **迁移的 seq 映射**：摘要按区间覆盖原文，错一次就静默丢内容。缓解：只读旧文件、staging 目录、区间对账、整体回滚。
2. **版面渲染器无边界**：块一多就变成第二套设计系统。缓解：v1 只做 8 个块，其余降级文字；新增块要过预算与无障碍清单。
3. **SwiftUI 性能**：80 个节点 + 流式补丁。缓解：稳定 id、`LazyVStack`、补丁最小 diff、Instruments 门限。
4. **话题归属质量**：归错没有可见成本，上下文就会取错。缓解：归属可见可改、评估集、默认保守（宁可留空不硬分）。
5. **单流增长**：分片、索引、备份、删除粒度变粗。缓解：三条性能指标 + 归档策略。
6. **横切改动集中在第 1 步**：`RecordSink` / `Observer.onEvent` / 工作区可选三条链一起改，旧外壳必须保持绿。缓解：先把「EventLog 适配 + Optional workspace」做进主干，再动 `StreamWriter`；编译绿与现有测试绿是这两步的出场条件。
7. **Projection scope 的预算锚**：scope 过滤会让 pressure 的 before 失真，压缩阈值从此不动。缓解：`pressure` 显式收 scope；锚缺失走 `measured = false`；加一条「scope 切在 turn 中间」的回归。

**先做的 spike（每个 1–2 天）**

1. `StreamWriter` 的 fsync 成本与崩溃恢复：10 万次 append 的 p95、kill -9 后 seq 是否连续。
2. `SurfaceRenderer` 八个块在 Dynamic Type 最大档、VoiceOver、深色下的截图验收。
3. `StreamMigrator` 在真实 `sessions/` 副本上跑一遍，summary 对账。
4. 话题归属提示词在 20 条合成话题上的人工重合率。
5. FTS5 可用性与 `LIKE` 退化路径。

---

## 17. 明确不做

- 不新增「编排 API」：模型写的代码仍然只在一步内部，循环仍在 kernel。
- 不做插件总线：所有界面块都是封闭词表里的数据。
- 不做多用户 / 云同步：流是本机的，导出是复制一份。
- 不承诺外部副作用 exactly-once：仍然是「幂等等级 + journal + 人工裁决」。


---

## 18. 可选演进：单元格图（参考 marimo）

> 已落：MVP 的「简报」页支持 1–4 个 sandboxed JS cell、自动记录 `state.*` / 文件路径 / `cell:<id>` 依赖、只重跑受影响的 cell；有 cellExport/cellData 管道；结果按「代码 hash + 状态/文件指纹」缓存在 SQLite 的 `brief_cache`；仍是整 cell 重跑，没有 diff 补丁和按 cell 的细粒度缓存。

marimo 的模型值得借，但不是整套搬过来。

### 借什么

- **UI 是值**：界面元素是代码里构造出来的对象，不是拼 HTML 字符串；
- **单元格是纯函数**：一个 cell 由输入决定输出，没有隐式可变状态；
- **依赖图**：改了哪个输入，只重跑依赖它的 cell；其余用缓存；
- **可复现**：源码 + 状态快照就是那一屏，能重放、能对比。

### 不借什么

- Python kernel / 任意 import：对本地 App 太重，也把信任边界放得太松；
- 浏览器 HTML 渲染：我们要的是原生 SwiftUI 的 Dynamic Type、VoiceOver、材质和系统控件；
- 用户手写 notebook：这里代码是模型写的，用户看到的是结果，失败必须能降级。

### 在 Wei 里的形状

~~~text
BriefDocument
  cells: [Cell]
    Cell { id, code, inputs: [Selector], output: UINode }
  Selector = tasks.active | outputs.recent | memory.aboutYou | ...
~~~

cell 在 QuickJS（仓库里已有的 CodeRuntime）里跑，注入两个库：

- state.*：只读选择器，返回 JSON；runtime 记录这次用到了哪些 selector；
- ui.*：构造 UINode 的组件库（lede / section / table / decision / chart…），返回的是 AST，不是 HTML。

渲染器只认 UINode —— 和 typed blocks 共用同一套组件与原生视图。cell 的依赖从 state.* 调用里自动推出来；状态事件到了，只重跑受影响的 cell，再生成补丁。

**cell 管道。** 前面的 cell 用 `cellExport(value)` 导出数据，后面的 cell 用 `cellData("id")` 读；依赖记成 `cell:<id>`。上游导出值变化时，下游自动加入待重跑队列；只允许引用前面的 cell（不做环检测之外的图调度）。当前管道只传 JSON 值，不传 UINode。

**结果缓存。** 每个 cell 跑完把 `node` / `data` / `deps` / `code_hash` / `fingerprint` 写进 SQLite 的 `brief_cache`。fingerprint 由简报快照（任务/产出/状态）和文件清单（path + size + mtime）算出来。打开简报时先读缓存：代码 hash 和 fingerprint 都匹配就直接显示；否则重跑，重跑后覆盖。当前 fingerprint 是全局的——一个文件变了会重跑整组；按 cell 的细粒度失效是下一步。

~~~js
const active = state.tasks({ status: "active" });
return ui.stack([
  ui.lede(active.length + " 件在跑"),
  ui.table({ columns: ["任务", "状态"], rows: active.map(t => [t.title, t.status]) }),
]);
~~~

### 文件与数据

cell 没有环境级文件系统，但不是不能读文件：读文件是一个**宿主能力**，不是 `open()`。

- `state.files()`：工作台任务文件夹里的文件清单（path / name / size）；
- `state.readText(path, maxChars)`：只读文本，路径走 Desk.resolve（任务文件夹内、拒绝绝对路径/越界/软链），有大小上限；
- `state.readTable(path)`：宿主解析 CSV / TSV / JSON / Markdown 表格，返回 `{columns, rows}` 对象；cell 只拿到对象，不拿文件描述符；
- `state.aggregate(path, spec)`：宿主做 groupBy / sum / avg / min / max / count / distinct，只返回聚合后的几十行；大 CSV 不必进 JS；
- Excel / PDF 这类二进制不在 cell 里解析：任务 agent 先用工具把它归一化成 CSV/JSON/Markdown，cell 再读。

所以「先 read，然后作为对象存起来」是对的，但要分两层：**读取/解析在宿主**，**对象给 cell**；不要把整份文件塞进模型 prompt，也不要给 cell 环境级 fs。当前解析缓存只在单次运行内；跨运行的物化数据集（path + mtime/hash）应进 SQLite。

**计算放哪。** cell 的 JS 是展示层，不是数据引擎：过滤、排序、取 top N、简单比例可以做；超过 2000 行、join、全量扫描、复杂统计应该由任务 agent 先算成一个小的 summary（JSON/CSV），cell 再读 summary。原因不是 JS 不会算，而是数据量一大，cell 的 6 秒/32MB 上限、整页重跑和 token 成本都不划算；重计算应该发生在任务里，可缓存、可审计。

### 安全与失败

- QuickJS 已经默认没有 fs / network / timer；只注入 state 和 ui；
- 禁止 HTML / CSS / 脚本字符串；ui.* 只接受结构化参数；
- 每个 cell 有时间、内存、输出节点数上限；
- 单个 cell 失败：显示一张错误卡 + 退回该段的 typed blocks 或纯文字，其它 cell 照常渲染；
- 交互不回到代码里：节点带 intent id，点击走 SurfaceIntent，和现在的渲染器一致。

### 分阶段

1. **先 typed blocks**：常见简报用封闭词表，稳、快、可达性有保证；
2. **加一个 code cell**：复杂段落（动态表格、分组、计算后的比较）用一段沙箱 JS 返回 UINode，仍然一次性渲染，不做反应式；
3. **再上反应式**：cell 依赖图、增量重跑、缓存与补丁；
4. **最后的逃生口**：独立预览里的 HTML artifact，沙箱、无脚本、无应用数据，只用于确需自定义可视化的产出。

### 怎么判断值不值得

- cell 的失败率、首次渲染延迟、每次生成的 token 成本；
- 同一状态重复生成的 UINode 相似度（防抖）；
- Drop 到 typed blocks 的比例：如果 code cell 经常失败，说明表达力不是瓶颈，可靠性才是。

一句话：**借 marimo 的「UI 是值 + 依赖图」，不借它的「任意代码 + 浏览器渲染」；代码只进一个受控的 cell，渲染永远走原生 UINode。**

