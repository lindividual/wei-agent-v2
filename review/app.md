# Wei App 层代码评审（Model / Storage / Brief / Desk / App）

> 范围：`Sources/Wei/{Model,Storage,Brief,Desk,App}`，含未提交 WIP（话题归档 + compactedSummary）。
> 方法：静态审查；FTS5 行为用 `sqlite3` 实测；`swift build` 通过（WIP 已编译）；未运行 GUI。
> 文档基准：`docs/mvp.md`、`docs/product-architecture-v2.md`、`docs/runtime-model.md`、`docs/implementation.md`、`AGENTS.md`。

## 结论

能跑，但 WIP 把「话题 = 一条流的投影」做成了「话题 = 另一份可被后台自动覆盖的状态」，而这份状态的索引（数组下标）和写库路径（多步非原子 + 106 处 `try?`）都不安全。**4 个 P0 在默认操作下就会发生**：丢话题标注、错归属、静默丢写。

- **P0-1** 自动整理（离线分支、模型返回坏 JSON、每次启动后首次对话）会静默清空话题与归档，且「自动压缩」实际调的是「整理话题」。
- **P0-2** 话题区间存的是 `items` 数组下标，启动时过滤空 assistant 占位会让所有区间永久错位；精炼摘要会总结错的消息，任务会挂错话题。
- **P0-3** 多步写库不原子、写失败无声；DB 打不开时静默退到临时库，用户以为数据没了。
- **P0-4** 归档保留逻辑不 round-trip：每轮整理给归档话题再生同名活跃话题、把归档话题的任务清空；归档的消息因此同时属于两个话题。

## 1. 真实缺陷

### P0-1 自动整理会静默清空话题/归档（WIP 引入，默认路径触发）

位置：`WeiModel.swift:475`（`finishChat` 尾部）→ `WeiModel.swift:975-983`（`scheduleAutoCompactionIfNeeded` 实际调用 `organizeTopics(silent: true)`）→ `WeiModel.swift:747-892`。

三个叠加的问题：

1. **名字与行为不符，且自动触发**：`scheduleAutoCompactionIfNeeded` 从不调用 `compactTopic`，只调 `organizeTopics`。`lastOrganizedItemCount` 是内存变量、初始为 0（:975），所以**每次启动后**只要 `items.count >= 8`，第一次对话结束就会自动跑一次整理（`count - 0 >= 8`）。用户没有点任何按钮，话题被后台重算。
2. **坏 JSON = 静默清空**：整理调用后 `extractTopicDrafts` 在解析失败时返回 `[]`（:1021-1035；`TopicDraft` 里 `ranges` 是必填，模型漏一个字段整批失败）。`pairs` 为空时，:865 只保留 `isArchived` 的旧话题，其余全部丢弃；:879 写库；:880 的 `applyAgentTopicAssignments([])` 把**所有**任务 `topicID` 置 nil（:1004-1010），产出也一样。成功路径还会把 `lastOrganizedItemCount = itemCount`（:882），所以这不是错误、不会提示、也不会立刻重试。手动点「整理话题」同样不报错（`topicsError` 只在 catch 里设置，解析失败不进 catch）。
3. **离线分支直接删归档**：`WeiModel.swift:752-777`——`settings.offline` 时用 `topics.first` 合成一个话题，`self.topics = [defaultTopic]` + `replaceTopics([defaultTopic])`（:768-769），`replaceTopics` 会先 `DELETE FROM topic_range/topic`（`SQLiteStore.swift:473-502`）。`isArchived`、`compactedSummary`、其他话题与区间全部丢失，任务被全量改挂到这一个话题。触发场景：用户在设置里切到「示例模式」（`offline=true`）后随便说一句，或 `--demo` 启动后已有 ≥8 条记录——**真实库里已有的归档话题被演示模式抹掉**。

后果：话题标注、归档、精炼摘要、任务↔话题归属都是可丢的用户数据；而这一切在 UI 上表现为「话题突然没了/都变成未归档」，没有任何错误。

修法：把「自动整理」和「自动精炼」拆成两个独立触发；`extractTopicDrafts` 返回空时视为失败、不写库、保留原话题；离线分支不要走 `replaceTopics`；`lastOrganizedItemCount` 持久化（或改用「整理过的 item id 水位」）。

### P0-2 话题区间是 `items` 数组下标，启动一次就永久错位

位置：区间类型 `WeiModel.swift:37-40`；写入 `SQLiteStore.swift:91-94, 438-448, 489-495`（`start_index/end_index`）；使用 `WeiModel.swift:789-791, 851-856, 907-914, 986-992`、`TopicsView.swift:197-205`。

`loadState` 在启动时做了这个过滤：

```swift
items = loaded.items.filter { !($0.kind == .assistant && $0.text.isEmpty) }   // WeiModel.swift:1315
```

但 `dispatchChat` 在发请求**之前**就写入了空的 assistant 占位（`WeiModel.swift:296-305`）。窗口关闭即退出（`WeiApp.swift:25`），没有任何「等请求结束再退出」逻辑，所以「回复中途退出/强退」是常规操作，空行必然落库。下次启动被过滤掉后，`items` 数组里它后面的所有元素下标 -1；而 `topic_range` 里存的还是旧下标，**永远不会重算**。

具体后果链：

- 话题详情显示错的消息（`TopicsView.swift:197-205` 按下标取 `model.items`，越界才跳过，不会报错）；
- `compactTopic` 用错位区间拼输入（`WeiModel.swift:907-918`）→ 精炼摘要把别的话题内容写进去 → `chatHistory` 再把它当长期记忆注入（见 P1-1）；
- `topicIDForLatestConversation`（:986-992）按错位区间给新任务挂话题 → 任务挂错话题；
- `SearchHit.itemIndex`（:1060）跳转到错误的消息。

文档 `product-architecture-v2.md` §6 写的是 `topic_ranges(start_item_id, end_item_id)`，`implementation.md:480` 的方案也是 seq 区间；**这里文档是对的，代码是缺陷**。只做一次性的下标迁移不够——只要 `items` 还会被过滤/删除，下标就会再次失效。应改存 item id（或持久 `position`/seq），读取时再解析成数组下标；最低限度也要在删除 item 时同步重映射所有区间。

### P0-3 写路径多步非原子 + 106 处 `try?`：内存与 DB 静默分叉

位置：`WeiModel.swift` 55 处 `try?`、`SQLiteStore.swift` 19、`BriefEngine.swift` 16、`BriefData.swift` 8、`Desk.swift` 6、`BriefCache.swift` 2；整个 `Sources/Wei` 没有一处 `os_log`/Logger（已 grep 确认）。

单语句写是原子的（SQLite 每条 `UPDATE/INSERT` 自带事务），问题在**逻辑写**：

- 发一条消息 = 两条 item 的两次 INSERT（:303-304）；任务创建 = BRIEF.md 文件 + task 行 + 卡片 item 行（:330-337）；任务结束 = task 更新 + step 追加 + output 插入（:1191-1219）；整理话题 = `replaceTopics` + 逐条 task 更新 + 逐条 output 更新（:879-881, 996-1019）。
- 具体失败场景：`replaceTopics` 提交成功、进程在 `applyAgentTopicAssignments` 之前退出（或某条 `updateTask` 抛错被 `try?` 吞掉）→ 任务 `topic_id` 指向已被删除的旧话题 id。DB 没有外键约束（`SQLiteStore.swift:85-100`），重启后这些任务在界面上「未归档」，且要等下一次整理才会被重新赋值。
- `updateTopic` 只检查 `SQLITE_DONE`，不检查 `sqlite3_changes`（`SQLiteStore.swift:504-513` vs `runLocked` 的检查 :659-666），更新不存在的行会「成功」。配合上一条：`compactTopic` 的摘要写进不存在的 topic 行，UI 显示「已精炼」，重启后消失。
- 启动降级更严重：`WeiModel.swift:181-187` 打开正式库失败时静默改用临时库（注释说「至少让 App 能起来」），`try!` 兜底（:186/:195）。用户看到的是空数据；接下来所有写入落在临时库，退出即丢。错误原因没有日志、没有 UI 提示。

修法：`SQLiteStore` 提供按业务操作的原子方法（`appendExchange`、`createTask`、`replaceTopicsAndAssignments`），返回 `Result`/抛错；`WeiModel` 在 UI 层至少显示「未保存」；打开数据库失败必须显式报错而不是换库；加 `os_log`。

### P0-4 归档保留逻辑不 round-trip：同名重复 + 归档话题任务被清空

位置：`WeiModel.swift:863-884`；`applyAgentTopicAssignments` :996-1019；加载排序 `SQLiteStore.swift:450-451`。

`merged` 先把已归档旧话题整条放入（:865），再对每个新 draft 按 `id/title` 找旧话题，命中后**仍然把 `newRecord`（全新 UUID）`append` 一次**（:867-873）。结果不是主键冲突，而是：

- 同一个标题出现**两条**话题：旧归档（旧 id、旧区间）+ 新活跃（新 id、新区间）。归档话题的消息同时属于两个话题，列表「全部」、搜索、`chatHistory` 记忆锚点都会重复出现；
- 每次自动整理都可能再生成一条同名活跃话题，话题表随使用时长无上限增长；
- 归档话题不在 `pairs` 里 → :1004-1010 把它的任务全部 `topicID = nil`，归档话题越发「空」，丢失任务↔话题归属。

另外 `merged` 的顺序是「归档在前」，而 DB 加载顺序是 `ORDER BY is_archived ASC`（活跃在前）（`SQLiteStore.swift:451`）。`topicIDForLatestConversation` 取第一个命中的话题（`WeiModel.swift:986-992`），所以在「整理完成到下次重启」之间，新任务可能挂到归档话题上；重启后行为又反过来。同一份数据，重启前后语义不一致。

修法：`merged` 按 id 去重、归档命中时复用旧 id（或用「更新」而不是「另加一条」）；整理时把归档话题的区间/任务从新结果里排除；统一排序来源。

### P1-1 长期记忆锚点（WIP）过滤过宽 + 跨话题注入，违背文档约束

位置：`WeiModel.swift:345-383`。

- 注释写「已归档或已精炼沉淀的历史话题」，实际条件是 `isArchived || compactedSummary 非空 || summary 非空`（:349）。整理器几乎总会写 `summary`，所以**当前正在聊的话题也会被当作「前期已沉淀背景」注入**；再叠加 `items.suffix(12)`（:367），同一段内容在上下文里出现两次。
- 注入形态是伪造的 user 轮 + assistant 轮（:361-363），assistant 轮直接宣称「已掌握……」。模型没有理由怀疑这段内容，摘要一旦过时/写错，就会被当成事实继续用；归档话题也会被永久注入（归档在 UI 上是「收纳」，不是「忘记」），没有删除通道。
- 顺序依赖 `topics` 数组：整理后是归档在前，重载后是活跃在前（见 P0-4），所以每次启动后记忆锚点内容可能变化。
- 与 `implementation.md:462`「摘要只在整段区间落在 scope 内时注入；跨话题的摘要宁可不注入」直接冲突。**文档赢，代码要改**。

判断：风险中等偏高。短期危害是上下文重复/过时；长期是模型把模型自己写的摘要当作用户事实，错误会被反复放大。修法：只取 `isArchived || compactedSummary 非空`、且区间不与最近 N 条重叠的话题；放进 system prompt 并标注「可能过时，以当前对话为准」；给用户「从记忆移除/编辑」的路径；加 token 预算。

### P1-2 TaskRunner 出错时丢掉已流出的正文；RESULT.md 写失败仍算完成

位置：`TaskRunner.swift:150-158`、`WeiModel.swift:1175-1200, 1205-1219`、`Desk.swift:239-244`。

- `catch` 里 `onUpdate(.finished(text: "", error: ...))`，`apply` 无条件把 `tasks[index].text = text`（:1178）。任务已经跑了 9 步、界面上流出了大段正文，最后一次调用失败 → 正文被清空、RESULT.md 不写，用户看到空白 + 失败。
- `try? desk.writeResult`（:152）吞掉写失败；`writeResult` 走 `writeFile` 的 512KB 上限（`Desk.swift:51, 239-244`），长结果会抛 `writeTooLarge` 被吞 → 任务仍标 `.done`，但 `promoteResult` 找不到文件（:1208）→ 没有产出、没有错误提示。
- 取消路径反而保留了 `fullText`（:144-147），错误路径不一致。

修法：错误时保留 partial 文本（并且写 `ERROR.md`/RESULT 里标注失败）；RESULT.md 写失败必须让任务失败或至少写进 `error`；`writeResult` 超限要么分块要么显式报错。

### P1-3 插话（steering）有丢话窗口、错目标兜底、取消无超时

位置：`TaskRunner.swift:99-130`、`WeiModel.swift:478-490, 529-547, 426-476`。

- 丢话：runner 只在每轮开头 `drain()`（:103-107）。若插话落在 `hasSteers` 检查（:126）之后、`break` 之前，或 `run()` 返回（:154-155）到主线程 `apply(.finished)` 移除 `runners`（`WeiModel.swift:1181`）之间，这条插话永远不会进模型——但 `WeiModel.steer` 已经写了「插话：…」步骤并落库（:534-538），前台回复也已经对用户说「已转达」（:457-461）。UI 回执是假的。
- 错目标：`findTaskToCancel` 在 `taskID` 不匹配时兜底 `active.last`（:489），而 `steer_task` 复用它（:457）；tool schema 明确允许 `task_id` 为空（`Tools.swift:205-210, 222-224`）。三个任务同时跑时，「顺便把日期改成周四」可能插到任意一个（最后一个）任务。
- 取消：provider 超时 300s、最多 3 次重试（`Provider.swift:47, 188, 237`），runner 只在调用返回后看 `cancellation`（:99, 144）。用户点「停」后任务可能继续跑 15 分钟，卡片停在「正在取消…」（`WeiModel.swift:524`）；`organizeTopics`/`compactTopic` 甚至没有取消通道。

修法：`run()` 结束时把剩余 steer 回收并在 UI 标「未送达」；`steer/cancel` 前校验 `runners[id] != nil && status == .running`，不确定就失败而不是猜；`TaskUpdate` 增加 `cancelled`（别用字符串 "已取消" 当哨兵，`WeiModel.swift:1176`）；给取消加真正的中断（URLSession cancel）或至少 UI 超时。

### P1-4 `topicsBusy` / `briefBusy` 不是状态机，并发操作互相覆盖

位置：`WeiModel.swift:678-691, 747-750, 884, 901-905, 958-965`。

- `compactTopic` 不检查 `topicsBusy`（:901-905），只无脑置 true；两个操作都无条件置 false（:884, :964）。所以「整理进行中时点精炼」会并行；先完成的那个把 `topicsBusy` 清掉，UI 提前解锁，可以再发起第二次整理。
- 更具体的数据丢失：整理成功后 `self.topics` 换成全新 id，正在跑的 `compactTopic` 完成时按旧 id 找不到话题（:959-962 直接跳过），摘要静默丢弃，用户等了十几秒没有任何反馈。
- 简报：`scheduleBriefRefresh` 只取消 1.5s 的 sleep（:680-685）；`generateBrief` 里 `!briefBusy` 直接 return（:689），生成过程中（一次模型调用，最长可能到重试上限）到来的刷新会被永久丢弃，简报停在旧状态，直到下一次任务完成/整理。

修法：用「当前操作」枚举 + 次数/队列，或把整理/精炼/简报各自序列化（actor 或 per-op task handle）；简报用 dirty flag，当前生成结束后补跑一次。

### P1-5 搜索：FTS5 对中文无效，且每次按键都在主线程全量重建索引

位置：`WeiModel.swift:1050-1078`、`SQLiteStore.swift:108-113, 328-380`、`SearchPalette.swift:21-23`。

- `search` 每次都先 `rebuildSearch`（:1055）：`BEGIN IMMEDIATE` + `DELETE FROM search_doc` + 全量 INSERT item/topic/task/output + `INSERT INTO search_fts VALUES('rebuild')`（`SQLiteStore.swift:328-360`）。`SearchPalette.results` 是计算属性，SwiftUI 每次 body 求值都会调一次（可能不止一次/按键），全部发生在 MainActor 上。
- 默认 `fts5` 的 `unicode61` 分词把整段连续中文当一个 token。实测（sqlite3）：
  - body = `这是一段关于对比合同报价的对话内容`，`MATCH '"合同对比"'` → 1 行；
  - 同一 body，`MATCH '"合同"'` → **0 行**。
  中文查询的子串命中率接近 0，于是稳定的路径是「重建索引 → 查不到 → 退回内存全表扫描」（:1055 的 `!rows.isEmpty`）。索引只有成本没有收益。
- `docs/mvp.md` 说「SQLite FTS5 索引，FTS 不可用时退回内存扫描」——对中文来说等于一直退回。

修法：用 FTS5 trigram tokenizer（或中文分词）；索引改为写时增量 + dirty 标记，读路径不重建；搜索防抖并移出 MainActor。

### P1-6 精炼摘要：用错层的指令、无输入预算、离线编造内容

位置：`WeiModel.swift:901-973`；`Sources/WeiKernel/Compaction.swift:24-29, 77-107`；`Package.swift:66-71`。

- 直接复用 `Compaction.instruction`（:946），那是「在同一个任务上继续工作」的摘要指令（原文「把上面的对话…同一个任务…」），而这里输入是 `[system, user(prompt)]`，没有「上面的对话」；语义错位。
- 没有用 `Compaction.assemble`/`extractFacts`（kernel 里明确说路径/错误要逐字保留、是验收口径），自己重写离线拼接，丢掉了确定性事实抽取。
- `contentToCompact` 是整段话题消息 + 任务全文（:907-918），**无截断**；长话题点击「精炼总结」会直接构造一个超大请求，可能超上下文/高成本，失败只显示 `topicsError`。
- 离线分支写死「已完成主要讨论与执行」，并把绝对路径 `task.folderPath` 塞进用户可见摘要（:920-930），既编造状态也泄漏工程路径（违反 AGENTS.md 文案规则）。
- `WeiModel` 新 import 了 `WeiKernel`（`WeiModel.swift:4, 946`），但 `Package.swift:67` 的 Wei target 依赖只有 `AgentCore, WeiDesign`——靠传递可见性编译通过，依赖声明缺失。

修法：在 kernel 里加「话题级」摘要指令 + 复用 `assemble`/`facts`；对输入按 token 预算截断；离线摘要只陈述可验证事实；补 `WeiKernel` 依赖（或把 helper 放 AgentCore）。

### P1-7 启动与主线程同步 IO

位置：`WeiModel.swift:175-247, 207-208, 1312-1334, 570-573, 1198`；`WeiApp.swift:8`。

`WeiModel.init` 在主线程同步做：打开 SQLite、`markUnfinishedFailed`、`loadState`（全量 item/task/topic/output）、`syncOutputs`（对每个 done 任务 `fileExists`）、demo 参数下的发送。任务结束时 `apply(.finished)` 里又同步 `refreshDesk()`（`desk.tree()` 最多 240 个 `resourceValues`）。任务/消息多时启动白屏、结束卡顿。`implementation.md:606` 明确写过「不要放 `@MainActor` init 里做同步 IO」，**文档赢**。修法：启动 bootstrap 移到异步 Task，首屏先出壳；`tree()` 放后台/节流。

## 2. 架构债与文档漂移

### WeiModel 是 1439 行的上帝对象

`WeiModel.swift` 同时承担（每项都有独立状态和失败模式）：

1. 启动/bootstrap 与示例脚本（:175-247）
2. 设置、凭据、UserDefaults（:251-275）
3. 对话队列、流式渲染、前台工具执行（:280-509）
4. 任务板、并发泵、取消、插话、状态回写（:511-552, 1119-1201）
5. 工作集门面（:590-602）
6. 简报：cell 持久化、防抖、生成、快照（:604-724）
7. 话题：提示词、模型调用、JSON 解析、合并、归属、归档、精炼、自动触发（:728-1035）
8. 搜索：全量重建 + 内存回退（:1038-1115）
9. 工作台门面与产出提升（:554-588, 1204-1230）
10. 示例 provider 与远程 provider 工厂（:1232-1405）
11. 持久化装载（:1310-1334）

纠缠的直接后果：任何功能都要同时碰「内存数组 + SQLite + 视图刷新 + 并发 flag」，所以 P0-1/3/4 这类 bug 无法被局部定位；`organizeTopics` 一个函数同时改 topics、tasks、outputs、search、brief 五个对象。建议按 runtime-model 的目标拆：`ConversationStore`（append/读）、`TaskBoard`（队列/runner 句柄/取消）、`TopicStore`（区间/归档/精炼，纯函数 + 存储）、`BriefService`（防抖/dirty）、`Desk` 保持值类型；`WeiModel` 只做 UI 状态与订阅。

### 重复状态与写入口不唯一

- `items/tasks/topics/outputs` 内存镜像 + SQLite，两套事实；没有单一写入口，任何 `try?` 都能让二者分叉（P0-3）。
- `queue`（内存）与 task.status=.queued 是两份排队状态；退出后 queued 被 `markUnfinishedFailed` 改成 failed（`SQLiteStore.swift:303-314`），不能续跑（MVP 已知）。
- `runners` 与 `tasks[].status == .running` 是两份运行状态；steer 先查 runners、cancel 先查 status，二者在 `.finished` 回主线程前会不一致（P1-3）。
- 简报 cell 源码在 UserDefaults（`wei.mvp.brief.cells`），渲染缓存在 SQLite `brief_cache`；两个存储、两套失效规则（`resetBriefCells` 死了，见下）。
- `pendingContext` 由 UI 写入（`Layout.swift:530-532`），view 状态穿进 model，跨视图发送时依赖调用顺序。

### 分层/并发模型与 docs 不一致

`runtime-model.md:259-266` 的目标是 `actor ConversationStore / TaskBoard / TaskRunner / Desk / ContextStore`，UI 只订阅 AsyncStream。现状是 `@MainActor WeiModel` + `Task.detached` + `@unchecked Sendable` + 几个 Bool flag；`Wei` target 还是 Swift 5 language mode（`Package.swift:69`），所以非 Sendable 捕获、跨线程共享都靠人工保证。**以文档为意图、代码为现状**：这条是债务，不是文档错。目标不必一次拆完，先把「写库 + 话题/任务状态」收进 actor/串行队列即可消掉 P0/P1 的大半。

### 死代码 / 未用 API（已 grep 确认无调用方）

- `SQLiteStore.deleteOutputs`（`SQLiteStore.swift:427-432`）
- `WeiModel.resetBriefCells`（`WeiModel.swift:622-624`）
- `WeiModel.readDeskFile`（`WeiModel.swift:582-588`）、`revealDeskEntry`（:575-578）
- `WeiError.setupIncomplete`（`WeiModel.swift:111`）
- `TaskRunner.maxSteps` 参数从未传入（`TaskRunner.swift:65, 70`）

另：`publish_output` 每次生成新 output id（`Tools.swift:127-131`），同一文件发布会累积多条重复产出；`promoteResult` 有按 path 去重（`WeiModel.swift:1209-1219`），两条路径不一致。

### 文档 vs 代码对照（谁赢）

| 文档说法 | 代码事实 | 判定 |
|---|---|---|
| `mvp.md:7` 对话默认不派任务；`mvp.md:93` 还没有自动判断 | `WeiModel.swift:499-508` 系统提示已要求模型自行 `dispatch_task`，工具也已接入（:432-443） | **代码赢**（自动派活已实现），文档过期；但这是产品决策，需确认是否要把「说一句」也允许建任务 |
| `mvp.md:75` 任务板支持失败重试 | `Sources/Wei` 无 retry 实现（只有 `BriefView.swift:125` 的 cell 重试） | **文档错**，应删或标为未做 |
| `mvp.md:92-94` 还没有插话 / dispatch_task | `78a112e`、`4d71dd3` 已实现 steer + dispatch_task（`TaskRunner.swift:83-85, 99-130`；`Tools.swift:174-236`） | **代码赢**，文档过期 |
| `product-architecture-v2.md:146` 产出提升/简报触发「接着做」 | outputs 表 + `publish_output`（`Tools.swift:122-132`）+ `scheduleBriefRefresh`（`WeiModel.swift:678-686`）已实现 | **文档过期** |
| `product-architecture-v2.md` §6 `start_item_id/end_item_id` | `start_index/end_index` 数组下标（`SQLiteStore.swift:91-94`） | **文档赢**，代码是 P0-2 |
| `implementation.md:462` 跨话题摘要不注入 | `chatHistory` 无条件注入最多 4 个话题摘要（`WeiModel.swift:349-365`） | **文档赢**，代码是 P1-1 |
| `implementation.md:606` 不要在 @MainActor init 做同步 IO | `WeiModel.init` 同步开库 + load + syncOutputs（:175-247, 1312-1334） | **文档赢**，代码是 P1-7 |
| `runtime-model.md:259-266` actor 化 | MainActor 巨类 + detached + flag | 文档是目标架构，代码是现状/债务 |

## 3. 测试缺口（下一轮最会咬人的）

现状：`Package.swift:74-80` 的测试 target 依赖 `AgentCore, WeiDesign, WeiMarkdown, WeiClassic`，**不包含 `Wei`**。所以本次评审的 4.5k 行 app 层 0 测试；`swift test` 只守着 kernel/AgentCore 边界。最近两个 WIP 提交也没给 app 层加测试（`78a112e` 只加了 provider 解析）。

建议先加（按性价比）：

1. **`SQLiteStore` 往返 + 事务**（临时目录建库）：topic 归档/精炼列 round-trip；`replaceTopics` 写一半失败时 ROLLBACK 且内存不变；`updateTopic` 更新不存在行应报错。
2. **区间不变量**：插入空 assistant、重载、断言区间仍指向同一批 item（当前 P0-2 会直接红）；item 删除/过滤时区间重映射。
3. **纯函数化的整理合并**：归档保留、无重复 id/标题、归档话题任务不被清空、空 drafts 不写库（P0-1/P0-4）。这需要先把 `organizeTopics` 里的 merge 抽成纯函数。
4. **chatHistory 记忆锚点**：只取归档/精炼、与最近 N 条去重、system 角色、token 上限、可移除（P1-1）。
5. **`Desk.resolve` 路径安全**：`../`、绝对路径、软链指向任务夹外、任务 id 非法——安全边界目前没有测试。
6. **`BriefData` 解析/聚合**：CSV（引号/换行/CRLF）、Markdown 表、JSON 三种形态、2000 行截断、`aggregate` 的 avg/min/distinct/limit。
7. **`BriefFingerprint`/缓存失效**：代码 hash、状态变化、文件 size/mtime 变化各命中/不命中。
8. **TaskRunner**：假 provider 下取消、插话、出错时 partial 文本、RESULT.md 写失败。

前置重构：把 `Sources/Wei` 拆成 `WeiCore`（library：Model/Storage/Brief/Desk，不 import SwiftUI） + `Wei`（executable：App/UI），测试 target 依赖 `WeiCore`。否则这些测试无法编译。

## 4. 优先级行动清单

| 优先级 | 事项 | 为什么现在 | 规模 | 主要文件 |
|---|---|---|---|---|
| **P0** | 修自动整理数据丢失：拆开 auto-organize/auto-compact、坏 JSON 视为失败不写库、offline 不走 `replaceTopics`、整理水位持久化 | 默认路径 + 每次启动都会触发，丢的是用户已整理的话题/归档 | S/M | `WeiModel.swift:475, 747-892, 975-983` |
| **P0** | 话题区间从数组下标改成 item id/seq；`loadState` 过滤不再破坏区间（或同步重映射） | 错位会同时污染任务归属和精炼记忆 | M/L | `SQLiteStore.swift:91-94, 438-448, 489-495`；`WeiModel.swift:37-40, 851-856, 907-914, 986-992, 1315`；`TopicsView.swift:197-205` |
| **P0** | 写路径事务化 + 错误可见：store 按操作原子、返回错误、更新校验 changes；DB 打不开显式报错不换临时库；加 os_log | 内存/DB 静默分叉是「数据莫名消失」的根因 | M | `SQLiteStore.swift:473-513`；`WeiModel.swift:181-197` 及其余全部写点 |
| **P0** | 归档合并去重/复用旧 id；归档话题任务归属保留；统一 `topics` 排序 | WIP 的核心承诺（replaceTopics 保留归档）目前不成立 | S | `WeiModel.swift:863-884, 996-1019`；`SQLiteStore.swift:451` |
| **P1** | 记忆锚点收窄 + 标注「可能过时」+ 去重 + 预算 + 可移除 | 违背 implementation.md 的 scope 硬约束，长期会放大错误 | S | `WeiModel.swift:345-383` |
| **P1** | TaskRunner 错误保留 partial；RESULT.md 写失败可见；steer 未送达不写假回执；cancel/steer 不做 `active.last` 兜底 | 用户可感知的「文字消失/说已转达其实没转达」 | S | `TaskRunner.swift:87-159`；`WeiModel.swift:426-490, 529-547` |
| **P1** | `topicsBusy/briefBusy` 改状态机；简报 dirty flag 补跑 | 并发整理/精炼会互吞结果，简报会停旧状态 | S/M | `WeiModel.swift:678-724, 747-905` |
| **P1** | 搜索：中文 tokenizer（trigram/分词）、增量索引、移出 MainActor、防抖 | 当前每次按键全量重建 + 全表扫描，中文索引无效 | M | `SQLiteStore.swift:108-113, 328-380`；`WeiModel.swift:1050-1078`；`SearchPalette.swift:21-23` |
| **P1** | 精炼摘要：话题级指令 + kernel `assemble/facts` + 输入预算；补 `WeiKernel` 依赖；离线不编造/不写绝对路径 | 现在产出的「长期记忆」质量不可控，且依赖声明缺失 | S | `WeiModel.swift:901-973`；`Package.swift:66-71`；`WeiKernel/Compaction.swift` |
| **P1** | 启动/主线程 IO 移出：bootstrap 异步、`desk.tree` 后台/节流 | 数据一多启动白屏、任务结束卡顿 | M | `WeiModel.swift:175-247, 570-573, 1198, 1312-1334`；`WeiApp.swift:8` |
| **P2** | 清死代码（`deleteOutputs/resetBriefCells/readDeskFile/revealDeskEntry/setupIncomplete`）；`publish_output` 去重 | 减少误读，避免重复产出 | S | 见 §2 |
| **P2** | `Desk.move` 原子化（不先删目标）；`tree/list` 错误上报；`tree` 与 `readDeskFile` 深度口径统一 | 模型一次误移动可删掉自己目录内容；错误被吞 | S | `Desk.swift:104-206, 171-181` |
| **P2** | `BriefEngine.extractCells` 区分「解析失败」与「空 cell」，失败要显示 `briefError` 而不是静默重置默认页；缓存 fingerprint 与运行快照对齐 | 模型输出坏 payload 时用户看到默认页，以为被重置 | S | `BriefEngine.swift:365-405`；`WeiModel.swift:606-620, 688-724` |
| **P2** | schema 加版本化迁移：WIP 新列只写在 `ensureColumn`、`CREATE TABLE topic` 没同步 | 下个迁移容易踩「新库/老库列不一致」 | S | `SQLiteStore.swift:85-106` |
| **P2** | 数据增长：items/tasks 全量载入、无分页；`state.files()` 只到 depth 2/240 条 | 单流增长是文档已列的风险，越晚改越贵 | M | `SQLiteStore.swift:131-196`；`Desk.swift:185-206`；`BriefData.swift:126-132` |

**建议顺序**：先 P0-1 + P0-4（S，马上止血）→ P0-3 事务/错误（M）→ P0-2 区间迁移（M/L，需要 schema 版本）→ P1-1/P1-2/P1-3（S）→ P1-5/P1-6/P1-7 → P2。
