# Wei MVP

一个能跑的最小版本：**一条对话 + 多个后台任务 + 模型自己整理的工作台与上下文**。

它不实现完整的设计（话题、简报、版面协议、记忆、审批），但把最关键的三件事做出来了：

1. **对话默认不派任务。** 输入框下面两个动作：`↩ 说一句` 是前台对话，`⌘↩ 派任务` 才创建任务。聊天不建文件夹、不占任务槽。
2. **任务并发**：最多 3 个同时跑，其余排队；可以取消、可以在 Finder 里看产物。
3. **模型自己整理**：每个任务一个文件夹，模型用工具维护工作集（Context）、写文件、建目录。

## 构建与打包

```bash
bash scripts/build-app.sh release
open dist/Wei.app
# 或直接打包 zip：bash scripts/package.sh release
```

产物：`dist/Wei.app`（bundle id `dev.wei.app`），可直接运行的压缩包是 `dist/Wei-0.1.0.zip`。第一次打开是设置页：填服务地址、模型、API key；也可以切「示例模式」，不需要 key。

> 产品名是 `Wei`，bundle 里的可执行文件也叫 `Wei`。开发 CLI 改名为 `wei-cli`，避免和 App target `Wei` 在大小写不敏感的文件系统上串台。

## 示例模式

不带参数启动是真实模型；带参数启动可以直接看效果：

```bash
open -n dist/Wei.app --args --demo --demo-chat   # 只走对话
open -n dist/Wei.app --args --demo --demo-task   # 一个示例任务
open -n dist/Wei.app --args --demo --demo-mixed  # 一条对话 + 一个任务
open -n dist/Wei.app --args --demo --demo-multi  # 三个任务并发
open -n dist/Wei.app --args --demo --demo-multi --demo-slow  # 放慢，方便看运行中
open -n dist/Wei.app --args --demo --demo-mixed --show-brief  # 打开简报页（JS cells）
```

示例模式不发网络请求，会真的创建任务文件夹、写 BRIEF/RESULT，并在数据库里写工作集版本。加 `--show-brief` 可以直接打开简报页。

## 界面

- 两栏：左栏（Wei 标志 + 视图 + 工作台）+ 右侧详述；没有中间会话栏。
- 四个视图：简报 / 话题 / 任务 / 产出；对话不在侧栏，是 composer 的底部展开面板。
- 布局参考旧版的 MainWindow / ConversationView / Composer：`NavigationSplitView`、透明工具栏、栏头标题、阅读列限宽。
- 输入区沿用旧 Composer 的骨架：浮在对话上的玻璃卡片、卡片下方状态行；`↩ 说一句`、`⇧↩ 换行`、`⌘↩ 派任务`。
- 简报页：由一组沙箱 JS cell 组织一屏；话题页：前台把对话整理成话题，可查看话题内消息；任务页：所有任务的状态与步骤；产出页：RESULT.md 预览与 Finder 打开。

## 工作集（Context）

- 每个任务一份，存在 `context_revision` 表里；模型用 `update_context` 写新版本。
- 任务卡点「工作集」：看当前版本、点「编辑」改、保存为新版本；需要文件时点「导出 Markdown」。
- **数据库是唯一权威，不再自动写 CONTEXT.md。** 文件只是按需导出的一种格式。
- 这样读、改、看都在同一个源上：版本可回溯，不会出现文件和数据库谁对的问题。

## 简报 cell（marimo 式的第一小步）

- 一屏由 1–4 个沙箱 JS cell 构造：`state.*` 只读，`ui.*` 产出 `UINode`；
- 跑在 QuickJS 里，没有环境级文件/网络/DOM；文件内容只能通过宿主能力读：`state.files()`、`state.readText(path, maxChars)`、`state.readTable(path)`；
- `readTable` 在宿主里解析 CSV / TSV / JSON / Markdown 表格，cell 拿到的是 `{columns, rows}` 对象，不是字节；路径限定在任务文件夹内，只读、有大小上限；超过 2000 行只给前 2000 行并标 `truncated`；
- `state.aggregate(path, { groupBy, metrics, limit })` 在 Swift 里做 groupBy / sum / avg / min / max / count / distinct，只把几十行结果交给 JS；大 CSV 不需要进 cell；默认 100 组，最多 500 组；
- **cell 只做展示和轻量变换**（过滤、排序、简单比例）；大数据统计、join、全量扫描交给宿主 aggregate 或任务先算成 summary；
- Excel / PDF 这类二进制不在这里解析；让任务工具先转成 CSV/JSON/Markdown，再读；
- 「编辑代码」管理一组 cell：新建、删除、改代码、改标题；「让 Wei 重写」让模型返回 1–4 个 cell；
- 每个 cell 自动记录依赖：用了 `state.tasks/status/outputs/files` 或读了某个文件，就记下对应的 selector / path；
- cell 之间可以接管道：前一个 cell 用 `cellExport(value)` 导出数据，后面的 cell 用 `cellData("id")` 读；依赖记成 `cell:<id>`，上游数据变了只重跑下游；只能引用前面的 cell；
- 任务状态变化时只重跑依赖受影响的 cell，其余保留上次结果；改代码则重跑整组；cell 之间不互相引用；
- 渲染器只认 `UINode`，和 typed blocks 共用原生视图；未知块降级成文字；
- 单个 cell 失败显示错误卡，其它 cell 照常显示；
- 结果缓存在 SQLite 的 `brief_cache`：打开时先看「代码 hash + 状态/文件指纹」，命中就直接显示，不跑 JS；文件 mtime/size 或任务状态变了就重跑；
- 还不是 marimo 的完整依赖图：缓存是全局指纹（一个变化会重跑整组），没有按 cell 的细粒度缓存，也没有补丁 diff；外部改文件不会自动触发，要等任务结束/刷新桌面。


## 已经有的

- 一条主对话线程：用户消息、普通对话回复、任务卡；四个视图都从这条流派生。
- 四视图：简报 / 话题 / 任务 / 产出；对话是 composer 的底部展开面版。
- 话题：`topic` + `topic_range`；区间按 **item id** 存（不是数组下标），启动时旧库的
  下标会按当前消息算成 id 并写回，回复途中退出不再让话题详情永久错位。
- 长期记忆：话题可归档、可精炼成一份长期摘要（`topic.compacted_summary`）。它只在
  system prompt 里作为「可能已过时」的背景出现，不伪造 user/assistant 轮；与最近对话
  重叠的话题不注入；精炼失败保留原记忆。
- 任务板：并发上限 3、排队、取消、运行中插话（steer）；失败时保留已经流出的正文，
  RESULT.md 写不进去会判失败而不是假装完成。
- 前台自动派活与轻量联网：`dispatch_task` / `cancel_task` / `steer_task` 三个工具，模型可以自己
  建任务、取消或插话；目标不明确时拒绝并告诉用户，不再兜底猜「最后一个任务」。
  单点最新事实可用 `web_search` / `fetch_url` 直接核实；多来源整理、批量抓取和产出仍派任务。
- 产出：`output` 表 + 原生预览；任务可有多个产出，产出可归属话题。
- 搜索：⌘K 全局搜索消息、话题、任务、产出。
- 每个任务自己的工作文件夹：`BRIEF.md`、`RESULT.md` 和模型写的其它文件；工作集在数据库里，可按版本查看/编辑/导出。
- 模型工具：`update_context` / `read_file` / `write_file` / `list_files` / `make_folder` / `move_file` / `publish_output`。
- 话题归属由整理 agent 决定；整理有持久化水位（攒够 8 条才自动跑），跳过或失败都不会
  在同一批内容上反复重试；任务完成/话题变化后会防抖触发一次简报 agent 刷新，也可以手动重写。
- 界面：左侧导航「简报 / 话题 / 任务 / 产出 / 设置」，中间一条阅读列，底部悬浮输入条；composer 右上「展开对话」拉起底部 drawer；任务卡有状态、话题与步骤。
- 简报：一组沙箱 JS cell，`state.*` + `ui.*`，模型可以自己写布局；依赖自动记录，只重跑受影响的 cell；渲染仍是原生 UINode。
- 存储：对话、任务、步骤、工作集、话题都在本地 SQLite；工作台文件仍在 `~/Documents/Wei`。写库失败会在界面顶部提示（不再静默）；数据库打不开时退回临时库保证能启动，但会明确告诉用户这次的数据不会保存。
- 设置：服务地址、模型、key、示例模式；key 存 0600 文件，不进钥匙串。
- 测试：`Tests/WeiTests` 覆盖产品层（话题合并、区间迁移、任务失败语义、存储事务），
  `Tests/AgentCoreTests` 覆盖内核。产品 target 拆成可测试的 `WeiCore` library + `Wei` 可执行壳。



- 完整版面协议：已有多 cell、依赖和 cell 间管道，但还没有 typed blocks 词表、base_rev 补丁、按 cell 的细粒度缓存。
- 审批与危险操作确认：文件工具限制在任务文件夹内，但没有交互式审批。
- 后台定时任务、MCP、shell / code mode、附件。
- 上下文预算与压缩：工作集与对话历史仍按字数截断，没有 token 预算，也没有自动压缩。
- `ask_user` / `compose_brief` 工具，以及子任务（`parent_id` / `depth`）。
- 任务失败后的重试：现在失败只能重新派一个任务，没有原地重试。
- 搜索的规模：中文子串已能搜到、索引随写入增量维护，但还没有分词质量评估与分页。
- 简报 agent 有防抖队列，但还不是独立进程/可暂停的后台 job。
- 启动仍是同步 IO（开库 + 全量载入 + desk tree），数据多时会白屏；需要在下一步挪到异步 bootstrap。

这些是下一阶段接 [runtime-model.md](runtime-model.md) 里 TaskBoard / StreamWriter / Brief 的位置。


## 代码地图

| 文件 | 作用 |
|---|---|
| `Sources/Wei/main.swift` | 可执行壳：只调 `WeiAppMain.run()` |
| `Sources/WeiCore/App/WeiApp.swift` | SwiftUI App、窗口、Dock 图标 |
| `Sources/WeiCore/App/SettingsMigration.swift` | 从旧 bundle id 搬 UserDefaults |
| `Sources/WeiCore/Model/WeiModel.swift` | 对话、任务板、话题、设置、示例模式；读写 SQLite |
| `Sources/WeiCore/Model/TopicMemory.swift` | 话题合并 / 归属 / 长期记忆锚点的纯逻辑（可测） |
| `Sources/WeiCore/Model/TaskTargeting.swift` | 取消/插话作用到哪个任务：不明确就返回 nil |
| `Sources/WeiCore/Storage/SQLiteStore.swift` | SQLite：item / task / task_step / context_revision / topic / output / brief_cache / search |
| `Sources/WeiCore/Model/TaskRunner.swift` | 一个任务的模型/工具循环、系统提示、取消、插话 |
| `Sources/WeiCore/Model/Tools.swift` | 任务工具与前台工具 schema / 执行 |
| `Sources/WeiCore/Desk/Desk.swift` | 工作台目录、路径安全、任务文件夹 |
| `Sources/WeiCore/UI/Layout.swift` | 侧栏、主窗、详述页、底部输入条与对话面板 |
| `Sources/WeiCore/UI/Views.swift` | 任务卡、产出页、设置页（含已不再引用的 Legacy* 视图） |
| `Sources/WeiCore/UI/TopicsView.swift` | 话题列表、筛选、归档、精炼、话题详情 |
| `Sources/WeiCore/UI/SearchPalette.swift` | ⌘K 全局搜索 |
| `Sources/WeiCore/Brief/BriefEngine.swift` | 简报 cell：QuickJS、state/ui 预置、UINode |
| `Sources/WeiCore/Brief/BriefData.swift` | 文件/表格读取、宿主 aggregate |
| `Sources/WeiCore/UI/BriefView.swift` | 简报页、原生 UINode 渲染、代码编辑 |
| `Sources/WeiCore/Storage/BriefCache.swift` | 简报缓存 key：代码 hash + 状态/文件指纹 |
| `Sources/WeiDesign/` | 品牌色与标志（对比度有测试守着） |
| `Sources/AgentCore/` | 模型 Provider、QuickJS 运行时、凭据（产品用）；其余是旧 harness |
| `Tests/WeiTests/` | 产品层测试 |
| `Tests/AgentCoreTests/` | 内核与旧外壳测试 |
| `scripts/build-app.sh` | 打包成 `dist/Wei.app` |
| `scripts/package.sh` | 打包并压成 `dist/Wei-0.1.0.zip` |

## 数据放在哪

- 对话、任务、步骤、上下文版本：`~/Library/Application Support/Wei/wei.sqlite3`（SQLite，WAL）
- 工作集：`wei.sqlite3` 里的 `context_revision`，按版本保存。任务卡「工作集」面板可查看、编辑、导出为 `CONTEXT.md`；数据库是唯一权威，不自动写文件
- 简报缓存：`wei.sqlite3` 里的 `brief_cache`（cell_id / code_hash / fingerprint / deps / node / data / updated_at）
- 简报 cell 源码：`UserDefaults` 的 `wei.mvp.brief.cells`（JSON 数组；旧键 `wei.mvp.brief.code` 只在迁移时读）
- key：`~/Library/Application Support/Wei/credentials.json`（0600）
- 工作台：`~/Documents/Wei/`
  - `desk/tasks/<id>/`
  - `inbox/`（留给下一阶段）
  - `outputs/`（留给下一阶段）


## 已知边界

- 模型调用是同步阻塞的，取消只能在一次调用返回后生效（不打断网络请求）。
- 任务正文的流式增量只在内存里，任务结束/取消时才写库；中途强退会丢当前正文，任务标成失败
  （正常失败路径会保留已流出的正文）。
- 对话/任务/上下文在 SQLite；产物（RESULT.md 等）仍然是文件，数据库只存元数据与上下文版本。
- 示例模式的脚本是固定的，不会真的理解任务。
- 简报 cell 是整 cell 重跑；没有 diff 补丁；代码失败只显示错误卡，不会自动退回 typed blocks。
- 没有上下文预算：工作集超过 8000 字会截断，但不会自动压缩。
