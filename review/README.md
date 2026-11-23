# 代码评审结论与下一步（2026-11-23）

> 三份详细报告：[review/app.md](app.md)（Model/Storage/Brief/Desk）、[review/ui-docs.md](ui-docs.md)（UI/设计规范/文档漂移）、[review/core.md](core.md)（AgentCore/WeiKernel）。
> 本文件只做裁决与排序，不重复证据。

## 基线（实测）

- `swift build` 通过；`swift test` = **269 通过 / 1 跳过**（约 5 秒）。
- 工作区有未提交 WIP：话题归档 `isArchived` + 长期记忆 `compactedSummary`（3 文件，+406/−58，能编译，无测试）。
- 代码量：`Sources/Wei` 6.3k 行（产品），`Sources/AgentCore` 5.5k 行，`WeiKernel` 1.1k，`Legacy/WeiApp` 6.2k（旧三栏外壳，不打包）。

## 一句话结论

产品是能跑的；但这份 WIP 正好落在数据完整性最薄的地方，而"269 个测试全绿"保护的是另一套已经不在产品路径上的运行时——**下一步不是加功能，而是先把「用户数据不会静默丢」和「产品能被测试」这两件事补上，然后拍板两套运行时归谁。**

## 必须先承认的三个事实

### 1. 数据完整性有 4 个 P0，默认操作就会触发

| # | 缺陷 | 触发场景 | 位置 |
|---|---|---|---|
| P0-1 | 自动整理会静默清空话题/归档/归属：坏 JSON 时 `pairs` 为空仍写库；offline 分支直接 `replaceTopics` 成单话题；水位不持久 → 每次启动后首次对话就重算 | 切示例模式、模型返回非 JSON、每次冷启动后聊 8 句 | [WeiModel.swift:747-892](Sources/Wei/Model/WeiModel.swift#L747-L892)、[975-983](Sources/Wei/Model/WeiModel.swift#L975-L983) |
| P0-2 | 话题区间存的是 `items` 数组下标，而启动时过滤空 assistant 占位 → 其后区间永久错位 | 回复途中退出（常态），重启后话题详情/精炼摘要/任务归属全部错位 | [WeiModel.swift:1312-1320](Sources/Wei/Model/WeiModel.swift#L1312-L1320)、[SQLiteStore.swift:447-476](Sources/Wei/Storage/SQLiteStore.swift#L447-L476) |
| P0-3 | 逻辑写多步非原子 + 106 处 `try?` + 全 target 无日志；DB 打不开静默换临时库 | 整理中途退出 → 任务 topicID 悬空；库损坏时表现为"数据全没了" | [SQLiteStore.swift:473-513](Sources/Wei/Storage/SQLiteStore.swift#L473-L513)、[WeiModel.swift:181-197](Sources/Wei/Model/WeiModel.swift#L181-L197) |
| P0-4 | 归档保留不 round-trip：每轮整理可能给归档话题再生一条同名活跃话题，并把归档话题的任务归属清空 | 归档一个带任务的话题，继续聊到自动整理 | [WeiModel.swift:863-884](Sources/Wei/Model/WeiModel.swift#L863-L884)、[996-1019](Sources/Wei/Model/WeiModel.swift#L996-L1019) |

文档在这两处是对的、代码是错的：`product-architecture-v2.md` §6 写的是 `start_item_id/end_item_id`，`implementation.md:462` 写的是「跨话题摘要宁可不注入」——后者正被 WIP 的 `chatHistory` 记忆锚点违反（[WeiModel.swift:345-383](Sources/Wei/Model/WeiModel.swift#L345-L383)）。

### 2. 产品 target 零测试，绿的是另一条路

`Package.swift` 的 testTarget 依赖 `AgentCore / WeiDesign / WeiMarkdown / WeiClassic`，**不含 `Wei`**。SQLiteStore、WeiModel、TaskRunner、WeiTools、Desk、BriefEngine 全部裸奔；最容易咬人的正是"区间在过滤/重启后还指不指同一批消息""归档合并去重""RESULT.md 写失败"这类。

### 3. 仓库里有两套运行时，测试守着没人用的那套

`Sources/Wei` 只用到 AgentCore 的 **Provider / CodeRuntime / CredentialStore**；TurnLoop、Toolkit、Journal、EventLog、SessionIndex、MCP*、Skill*、Sandbox、Workspace、JobManager、Screenshot 在产品里 0 引用，只被 `Legacy/WeiApp`、`Legacy/wei-cli` 和测试使用（[review/core.md §0](core.md)）。

后果：同一件事两份实现、缺陷修两次漏两次；AgentCore 里真实存在的 P0（EventLog 崩溃半行导致会话永久不可读、Journal 重试不回到 running 导致非幂等操作被自动重跑）没有任何产品用户会碰到，却是那份 269 测试的主要保护对象。反过来，产品唯一的模型路径（`Provider.stream`）把 200 错误体/SSE error 当空成功、不请求 `stream_options` 导致花费上限静默失效——这些是真会伤到产品的。

## 建议的下一步（按顺序，不要并行跳）

### Step 0 — 给 WIP 定性（今天，S）

**不要直接 commit 现在的 WIP。** 方向（长期记忆）和文档一致，但四个 P0 里有三个由它引入或放大。两条路：

- **推荐：修到文档口径再提交**（约 1–2 天，见 Step 2 的 P0-1/P0-2/P0-4）；提交时一起补 3 个测试。
- 或者：`git stash` 掉 WIP，先把 Step 1/2 的地基打好再回来做。

判断依据：这个功能没有真实用户依赖，晚一周上线没有成本；带着区间下标漂移上线，用户丢的是话题标注和任务归属。

### Step 1 — 让产品可测（0.5–1 天，S/M）

把 `Sources/Wei` 拆成 `WeiCore`（library：Model/Storage/Brief/Desk，不 import SwiftUI）+ `Wei`（executable：App/UI），testTarget 依赖 `WeiCore`。这是后面所有修复的入场券，不做这一步，P0 只能靠肉眼回归。

第一组测试（够用就停）：

1. `SQLiteStore` topic / range / archive / compactedSummary 往返；`replaceTopics` 失败回滚；`updateTopic` 更新不存在行要报错。
2. **区间不变量**：插入空 assistant 占位 → 重载 → 区间仍指向同一批消息（当前必红）。
3. `organizeTopics` 的合并抽成纯函数：归档保留、无重复 id/标题、坏 JSON 不写库、归档话题任务不被清空。

### Step 2 — 数据完整性（2–4 天，M）

按性价比排序，每项独立可提交：

1. **止血四件事**（S）：拆开 auto-organize / auto-compact；坏 JSON 视为失败不写库；offline 不走 `replaceTopics`；整理水位持久化。
2. **归档合并**（S）：按 id 去重/复用旧 id；只改模型点名的任务；`topics` 排序单一来源。
3. **区间迁移**（M/L）：`topic_range` 改存 item id（或 item 上持久 seq）+ schema 版本迁移；读取时解析成下标；`loadState` 过滤不再破坏区间。
4. **写路径与错误可见**（M）：store 按业务操作事务化、返回错误、update 校验 `changes`；DB 打不开显式报错而不是换临时库；加 `os_log`。

### Step 3 — 运行时归属（需要拍板，L）

三个选项，我推荐 A：

- **A（推荐）：产品自持运行时，AgentCore 降级为"模型 IO 库"。** 把 TurnLoop/Toolkit/Journal/EventLog/SessionIndex/MCP*/Skill* 移出默认构建（整体挪进 `Legacy/` 或独立 target），只留 Provider/CodeRuntime/CredentialStore/ImageSupport；把那几个真会伤产品的修复搬到产品路径（stream 错误识别、`stream_options`、SIGPIPE 不适用于产品、edit 语义、取消能打断请求）。理由：产品的并发模型（任务板 + 前台不阻塞）和 harness 的 TurnLoop（单线程同步循环 + journal 重放）本来就不同族，硬接回的迁移成本大于收益，而 v2 架构文档要的是前者。
- **B：产品接回 TurnLoop。** 只有当明天就要 journal/审批/recall 语义时才值得；先修 core.md 的 P0/P1，再迁 TaskRunner，成本 M/L 且会重写任务板。
- **C：维持现状。** 我明确不建议：两套运行时各自演化，修一次漏一次，测试永远不保护产品。

无论选哪个，先把文档改成事实：`implementation.md` 的 StreamWriter/EventLog 构建顺序、`runtime-model.md` §7 的 actor 清单、`product-architecture-v2.md` §7 的"现在"一列都已失效。

### Step 4 — 用户可见的 P1（3–5 天，M）

按用户感知强度排：BriefView 并发丢 cell（抽 `BriefRunner`，[BriefView.swift:249-316](Sources/Wei/UI/BriefView.swift#L249-L316)）→ 错误文案去 `String(describing:)`、空/错状态给下一步 → 状态胶囊/简报 badge 对比度（实测浅色 2.0–3.6:1，需 4.5）→ 搜索中文失效 + 每次按键全量重建索引 → 流式时只在底部跟随 → 话题卡 `Menu` 移出 `Button` label（需真机复验）。

## 现在不要做

- 不给 AgentCore 加新功能（MCP/Skill/Screenshot 已经是产品用不到的代码），除非 Step 3 选 B。
- 不拆 `WeiModel` 的 1439 行（那是止血之后的活；先可测，再拆）。
- 不为了"架构好看"重写任务循环；它的状态机能用，问题是写库不原子和区间下标。

## 需要你拍板的三件事

1. WIP 走"修完再提交"还是"先 stash"？
2. Step 3 选 A / B / C？
3. 是否接受把"测试口径"从 harness 迁到产品（Step 1 会动 `Package.swift` 和测试 target）？

## 附：文档漂移（摘要）

- `docs/mvp.md` 已过期：插话、自动派活、产出提升、简报防抖都已实现（标"还没"）；"失败重试"从未实现（标"已有"）；代码地图停在 v1；简报源码键已是 `wei.mvp.brief.cells`。
- `docs/product-architecture-v2.md` §7 "现在"一列全部不成立；第 146 行说 3–4 条"接着做"，其实已落地；§1 的 view context 只存了展示字符串、模型拿不到；§5 的搜索定位未实现。
- `docs/implementation.md` / `docs/runtime-model.md` 描述的是 harness 与 actor 化目标，与产品代码不符，需要标"设计稿/未实现"或重写。

## 进展（2026-11-23 落地记录）

- **Step 1 完成**：产品 target 拆成 `WeiCore`（library，可测）+ `Wei`（main.swift 壳）；
  `Tests/WeiTests` 从 0 涨到 36 条（话题合并/归属/记忆、区间迁移、任务失败语义、
  存储事务、搜索中文）。
- **Step 0 完成**：话题归档/长期记忆 WIP 修完后提交 —— 区间存 item id + 老库迁移、
  整理合并纯函数（归档保留、坏 JSON 不写库、空数组不删）、自动整理持久化水位、
  记忆锚点改 system prompt、精炼失败保留原记忆。
- **Step 2 完成**：40 处 `try?` 改成 os_log + 顶部提示；数据库打不开明确告知；
  对话/任务/话题快照各自原子提交；任务失败保留已流出正文，RESULT.md 写失败判失败；
  取消/插话不再猜目标。
- **Step 3 完成**：AgentCore 只留 Provider / CodeRuntime / CredentialStore / ImageSupport；
  旧 harness（TurnLoop、Journal、MCP、Skill、Sandbox 等 21 个文件）移到 `AgentHarness`，
  只被 CLI、旧外壳和测试使用。Provider 的流式错误识别 / include_usage 已在产品路径生效。
- **额外完成**（评审里的 P1）：搜索改成 trigram + 增量索引 + 防抖（中文子串能搜到，
  查询不再每次重建全表）；AgentCore 的 EventLog / Journal / SIGPIPE / edit 语义已修。

仍待做（Step 4 及以后）：异步 bootstrap（启动同步 IO）、BriefView 状态机抽 `BriefRunner`、
状态胶囊/徽标对比度、空/错状态与文案、VoiceOver 与搜索键盘导航、删除 Legacy 视图、
旧 harness 的 MCP/Skill 若不再接回产品则不要继续加功能。

