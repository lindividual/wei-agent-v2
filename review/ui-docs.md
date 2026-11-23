# UI 层 + 文档漂移审查（task-3）

审查对象：`Sources/Wei/UI/{Views,Layout,TopicsView,BriefView,SearchPalette}.swift`、`Sources/WeiDesign/*.swift`、`Sources/WeiMarkdown/Markdown.swift`，外加 `docs/mvp.md`、`docs/product-architecture-v2.md` 与代码对账。
代码状态：main `78a112e`；工作区有 3 个未提交文件（WeiModel / SQLiteStore / TopicsView，话题归档 + `compactedSummary`）。
方法：静态阅读 + 实测对比度（macOS SDK 的 `NSColor.system*` 转 sRGB，按 WCAG 公式分别解析浅色/深色），没有改任何源文件；`swift build` 由 lead 确认通过，本审查未重跑；`swift test` 的 target 不包含产品 target `Wei`（见 §4）。

结论先说：

1. 最重的三件事都不在"好看"层面：话题区间存的是 `items` 数组下标，而启动时 `loadState` 会过滤空 assistant 占位（丢标签后所有话题详情错位）；归档话题会在下一次自动整理里被清空任务归属；`BriefView` 的并发 cell 运行会丢掉先完成那批结果，页面上直接少一块。
2. AGENTS.md 被违反得最硬的是对比度：状态胶囊 / 简报 badge / 错误文字在浅色外观下只有 2.0–3.6:1（目标 4.5:1）。起因是"同色系文字压在同色系 12% 洗色上"，而视图自己拌洗色，绕过了 `WeiDesign` 里已经测过的那套 token。
3. `docs/mvp.md` 的"还没有的"清单落后两轮提交（插话、自动派活都已实现），代码地图还停在 v1；`docs/product-architecture-v2.md` §7 的"现在"一列今天已全部不成立。

---

## 1. 真实缺陷

### 1.1 数据 / 状态（P0–P1，带失败场景）

**1）话题区间用下标存，和 `items` 的过滤逻辑对不上（数据完整性）**
- `item` 表与 `topic_range(start_index,end_index)`：SQLiteStore `createSchema`（`Sources/Wei/Storage/SQLiteStore.swift:56-95`）、`loadTopics`（`SQLiteStore.swift:447-476`）。
- 发消息时先把空文本的 assistant 占位写库（`Sources/Wei/Model/WeiModel.swift:296-304`）；流式增量只在内存，回复完成才落库（`WeiModel.swift:1166-1167, 1175-1191`）。中途退出 → 库里留下 `text=""` 的 assistant 行。
- 下次启动 `loadState` 把它过滤掉（`WeiModel.swift:1312-1320`），其后每条消息下标前移 1；`topic_range` 不会迁移。
- 失败场景：用户回消息途中 ⌘Q → 重启后打开任一话题，详情里消息错位/漏一条（`TopicsView.swift:195-204` 用存下的下标取 `model.items`）；`topicIDForLatestConversation`（`WeiModel.swift:986-992`）也按旧下标找话题，新任务挂错/不挂。归档话题永不重算（`WeiModel.swift:865` 只保留旧记录），错位是永久的。
- 修法：`topic_range` 改存稳定 id（`start_item_id/end_item_id`，或 item 的 `seq`），或在 `loadState` 后按 item id 重映射全部区间。

**2）归档话题在下一次自动整理里被清空任务归属**
- `scheduleAutoCompactionIfNeeded` 在每次 chat 结束后触发整理（`WeiModel.swift:977-983`，被 `:475` 调用）；合并时保留归档话题（`:865-877`），但 `applyAgentTopicAssignments` 遍历**所有**任务，把没出现在新 pairs 里的 `topicID` 置 nil（`:996-1010`）。归档话题不在 pairs 里 → 它下面的任务必然被清空。
- 失败场景：归档"Q4 合同"（带 3 个任务），继续聊 8 条触发自动整理 → 那 3 个任务变未归档，归档话题的"3 个任务"归零。
- 修法：只增量更新模型明确提到的任务；归档话题的 tasks 跳过。

**3）`TopicDetailSheet` 的 `currentTopic` 只修了"显示刷新"，没修"topic 已不存在"**
- `currentTopic` 从 `model.topics` 取新值、取不到就回退到快照（`Sources/Wei/UI/TopicsView.swift:183-185`）。这确实能跟住归档/标题变化（`@Bindable` + body 读 `model.topics`），但整理会**换掉非归档话题的 id**（每次 `"tp_"+UUID`，`WeiModel.swift:858-861`；按 title 命中后仍用新 id，`:867-873`）。
- 失败场景：话题 sheet 开着时后台完成一次自动整理 → 页面回退显示旧快照；点"精炼总结/归档话题"（`TopicsView.swift:228-241`）用已不存在的 id 调 `compactTopic/toggleTopicArchive`，被 `guard let index = ... else { return }` 静默吞掉（`WeiModel.swift:895, 902`）→ 无反应、无 loading、无错误。
- 修法：sheet 以 id 绑定；模型侧动作返回 `Bool/throws` 并在 UI 给"话题已被重新整理"状态；整理时保留旧 id（按 title/range 合并）。

**4）`BriefView` 并发运行丢结果 → cell 直接空白**
- 状态机：`runToken` + `runningCells` + `rendered/errors`（`Sources/Wei/UI/BriefView.swift:8-13, 249-316`）；渲染分支只有 error / rendered / running 三种，全不命中就是空（`:101-113`）。
- 失败场景：打开简报页时 bootstrap 正在顺序跑全部 cell（单 cell 上限 6s，`Sources/Wei/Brief/BriefEngine.swift:274-279`），期间任务状态变化触发 `invalidate`（`BriefView.swift:43-45, 237-247`）→ `runCells(子集)`：`runningCells = ids` 整体覆盖、`runToken` 换新；旧任务完成时 `guard runToken == token` 失败，整批结果被丢弃（`:301-302`）。于是旧批次的 cell 既没有 rendered、也不在 running → 屏幕上少一块，直到下一次全量重跑。
- 附带：`errors` 不为已删除的 cell 清理；`saveCache` 用当次 fingerprint 给"本轮没重跑"的 cell 也写一条（`:218-235`），缓存键与内容新鲜度不是一一对应。
- 修法：每个 cell 一个 generation（或串行队列），完成时按 id 合并、只移除自己负责的 running id；把这段状态机从 View 抽成 `@Observable BriefRunner`（见 §3.2）。

**5）二次"精炼总结"可能把长期摘要降级**
- `compactTopic` 在模型返回空时回退成 `target.summary`（`WeiModel.swift:957-961`）。对已精炼话题再点一次，只要模型返回空白（上下文被截断、拒答、只回了换行），原 `compactedSummary` 就被一行 summary 覆盖——而 `chatHistory` 正把它当长期记忆注入（`:349-363`）。无提示、无撤销。（网络错误会走 catch、不覆盖，这一点已核对。）
- 修法：空结果保留旧值并报错；存版本可回退；sheet 内给进度。

**6）话题卡里的 `Menu` 被 `Button` 包住**
- 整张卡是 `Button`（打开详情），`Menu`（归档/精炼）在它的 label 里（`TopicsView.swift:93-134`）。SwiftUI 的 Button 会吞掉 label 内交互控件的点击；macOS 上表现为点 ⋯ 同时打开详情、或菜单弹不出来。该菜单也没有 `disabled(model.topicsBusy)`，可对同一组话题并发发起精炼。
- 修法：卡片内容 Button + 右侧 Menu 作为 sibling（`overlay`/`HStack` 外层），不要嵌套。

**7）搜索在每次按键做全量 FTS 重建（主线程）**
- `SearchPalette` 在 body 里算 `model.search(query)`（`Sources/Wei/UI/SearchPalette.swift:21-23`），`search` 先 `store.rebuildSearch`（DELETE 全表 + 重插 + FTS rebuild，全程持锁，`WeiModel.swift:1050-1057`、`SQLiteStore.swift:328-360`），FTS 无命中再回退内存全扫（`WeiModel.swift:1058-1117`）。
- 失败场景：2k 消息时每输入一个字符做一遍 O(N) 写事务 + 一次全表扫描，输入卡顿、WAL 持续增长。mvp.md:95 只承认"每次搜索前 rebuild"，UI 把它放大成了"每次按键"。
- 修法：写入时增量索引（文档目标），查询只读；查询 debounce；绝不在 body 里做 IO。

**8）流式时自动滚底抢用户位置**
- `onChange(items.count)`、`onChange(items.map(\\.text))`、`onChange(tasks.status)` 都直接 `scrollTo bottom`，没有"用户是否在底部"判断（`Sources/Wei/UI/Layout.swift:296-310`）。每个 token 还做一次 O(n) map。
- 失败场景：回复流式输出时用户向上翻历史，每个 token 被拽回底部，读不了。
- 修法：记录 isAtBottom（`scrollPosition`/GeometryReader），只在底部时跟随；delta 合并节流。

### 1.2 SwiftUI 状态 / 并发（补充）

- `@State` 当异步编排状态（`BriefView` 的 `rendered/errors/runningCells/runToken`）是 1.1-4 的根因；`Task.detached` 不随视图消失取消（`BriefView.swift:262-315`），离开简报页后最多 N×6s 的 QuickJS 仍在跑并回写 @State。
- ForEach 身份：`TopicsView.swift:306` 用 `ForEach(messages, id: \\.0)`——身份是 `model.items` 的下标而不是 `TimelineItem.id`，与 1.1-1 同源；`Views.swift:533` 步骤用 `suffix(10).enumerated()` 的 offset，窗口滑动时同一身份对应不同行。
- `.sheet(item:)` 保存的是值快照：`TopicsView.swift:79-81`（见 1.1-3）、`Views.swift:563-565` + `623-705`。`ContextSheet` 只在 `.onAppear` 载入（`:694, 701-705`）：任务运行中 `update_context` 写了新版本（`Tools.swift:116-120`），已打开的 sheet 仍显示旧文本，用户点"保存为新版本"会基于旧内容覆盖（内容回退）。
- Composer 同时有 `onSubmit` 与自定义 `.onKeyPress(.return)`（`Layout.swift:466-474`）。发送有 `draft` 清空兜底、不会重复，但 Shift+Return 与中文输入法上屏的交互需要在真机验证（本文标为**待验证**，不是结论）。
- 产品 target 用 `.swiftLanguageMode(.v5)`（`Package.swift:69`），detached 闭包捕获 View / 写 @State 的隔离问题被语言模式盖住；上 Swift 6 会成批报错。抽 runner 类时顺手解决。

### 1.3 简报渲染器的未知节点降级

- 未知 `type` 有 children → 只渲染 children，静默丢掉该块的语义（`BriefView.swift:374-380`）；无 children → 把机器 token 当正文显示，`Text(node.text ?? node.type)`（`:382`），用户会看到 "chart" / "sparkline"。
- `table` 行比列多时，多出的格被静默丢弃（`:421-431` 只按 `columns.indices` 取），数据少显示而没有任何提示。
- 结构性非法的 UINode 会让整个 cell 进错误卡并给"重试/编辑代码"（`BriefEngine.swift:283-289`）——这条是好的，应当保留。
- `docs/mvp.md:65` 说"未知块降级成文字"，只对了一半：降级成什么、是否可见、表格超列怎么办都没定义。

---

## 2. AGENTS.md 违反（只列能指到行的）

### 2.1 对比度（硬失败，实测）

目标：≤17pt 文本 4.5:1（AGENTS §6）。测量：macOS `NSColor` 转 sRGB + WCAG；浅色按白/卡片底，深色按 #1E1E1E 底；洗色按对应字色的 12%（错误卡 8%）叠加。

| 位置 | 组合 | 浅色 | 深色 | 判定 |
|---|---|---|---|---|
| `Views.swift:581-588` + `statusColor` `:600-607` | 完成胶囊：systemGreen 文字 / 同色 12% 洗色（10pt） | **2.01:1** | 6.61:1 | ✗ |
| 同上 | 失败胶囊：systemRed / 同色 12% 洗色 | **3.04:1** | 4.28:1 | ✗ 两套都不过 |
| `BriefView.swift:355-362, 396-404` | 简报 badge：green / orange / red 文字 / 同色 12% 洗色（10pt） | **2.01 / 2.09 / 3.04** | 6.61 / 6.05 / 4.28 | ✗ |
| `BriefView.swift:119, 135` | 简报错误标题 systemOrange / 橙 8% 底（13pt 粗，需 3:1） | **≈2.2:1** | ≈6:1 | ✗ |
| `Views.swift:546, 672, 870, 953`、`TopicsView.swift:56` | 错误正文 systemRed / 卡片白底（10–12pt） | **3.57:1** | ≈4.7:1 | ✗ 浅色 |

原因不是"选错了颜色"，是结构：把语义色同时当 10–12pt 正文和同色系洗色背景。修法：状态改用 `label` 文字 + 图标/形状（颜色只做辅助），或像品牌色那样给"成功/危险"定义四外观墨水色并进 `DesignTests`；同时把 pill/badge 收成一个组件，别在每个视图里重组颜色。

### 2.2 颜色语义复用与设计 token

- `Wei.Palette.selection` 的定义是"被选中那一行的底"（`Sources/WeiDesign/Design.swift:139-147`），却被拿去当用户消息气泡底（`Views.swift:367`、`TopicsView.swift:318`）——选中态与"谁说的"共用一个颜色。
- 品牌 accent 同时承担：交互 tint（`Views.swift:46`）、运行中状态（`:602`）、装饰（"已精炼"badge `TopicsView.swift:111-115`、sparkles 图标 `:256`、卡片描边 `:271`、产出图标 `Views.swift:784`）。AGENTS §4 明确禁止"品牌色既表示可点又装饰正文"。
- 视图自己拌洗色（`.opacity(0.12/0.08)`）绕过了 WeiDesign：`Ink.highlightWash` / `onHighlight` / `onAccent` / `highlight` 在 UI 层 **0 调用点**（全仓只有 Design.swift 的声明）。后果是 Increase Contrast 下洗色不会按设计变实——设计系统里那套 high* 值没人用。
- 品牌色四外观本身合格（`Design.swift:60-81, 258-269`，`DesignTests` 钉着）✓。

### 2.3 字号 / 标尺 / 命中区 / 截断

- 没有再引入 `TypeScale`/`Space`/`Radius`（grep 无）✓；正文都用 Text Style ✓。残留写死字号只有图标 glyph：`Layout.swift:496` `.system(size: 23)`（发送箭头）、`Views.swift:201, 381`（legacy）、`SearchPalette.swift:62`——不是正文，但不随字号档缩放。
- 命中区按 AGENTS 写死的绝对下限 28×28 衡量：⋯ 菜单 `.frame(width: 18)`（`Views.swift:479`、`TopicsView.swift:134`）、简报 +/−（`BriefView.swift:474-488`）、`.buttonStyle(.link)` 的"插话/停/工作集/在 Finder 中显示"（10pt caption 文字）都偏小。
- Dynamic Type：macOS 没有用户可调字号档，这条规则实际落在"别用固定行高/截断"。问题是截断没有出路：任务标题 `lineLimit(1)` 无 `.help`（`Views.swift:436`）、产出标题同（`:789`）、话题内任务标题（`TopicsView.swift:282`）；TaskCard 头部把标题+pill+话题+3 个按钮塞一行，detail 最小宽 520 时必截断；`TopicDetailSheet` 头部同理。

### 2.4 VoiceOver / 键盘 / 动效

- 整个 UI 只有 3 处 `accessibilityLabel`（`Layout.swift:97, 113, 501`）。图标按钮都没标签：简报刷新（`BriefView.swift:80-85`）、+/−（`:474-488`）、⋯ 菜单（`Views.swift:474-479`、`TopicsView.swift:129-134`）；`.help` 不等于可朗读标签。流式回复/任务状态变化没有 announcement，VoiceOver 用户听不到"在想…"之后的新内容。
- 搜索只有鼠标/Tab：结果列表没有 ↑/↓/Return 选择（`SearchPalette.swift:55-76`），⌘K 打开后键盘用户无法完成一次搜索。
- Reduce Motion 只覆盖了对话面板与滚动（`Layout.swift:177-180, 297-303`）；任务卡"插话/补充要求"的 spring 没有门控（`Views.swift:448, 463, 496, 614`）。

### 2.5 空 / 错状态没有下一步

- 任务页空态教用户"在对话里点「派任务」"（`Views.swift:737-758`），但新 UI 侧栏已经没有"对话"入口（见 §3.1）——应指下方输入条的"派任务"。
- 产出页空态（`Views.swift:770-775`）、简报空态（`BriefView.swift:22-24`）、搜索无结果（`SearchPalette.swift:44-53`）都只有说明、没有可点动作；任务失败只有一行错误、没有重试（`Views.swift:545-547`），而 `docs/mvp.md:75` 宣称有"失败重试"。
- 原始错误直出：`String(describing: error)`（`Views.swift:714, 879, 961`）；会话错误直接拼进 assistant 气泡 `"出错了：" + error`（`WeiModel.swift:429`），会把 `ProviderError`/HTTP 状态/枚举名抛给用户。违反 AGENTS §2"不给错误码 + 给可执行方案"。

### 2.6 信息只靠颜色

- 简报 badge 的 tone 只用颜色区分 green/orange/red（`BriefView.swift:355-362, 396-404`），没有图标/形状/文字差异。其余状态点（TaskCard 7×7 圆点、TopicDetailSheet 6×6 圆点）旁边都有文字标签，不算单色承载 ✓。

### 2.7 文案

- "我们"在 `Sources` 里 0 处 ✓（这条没破）。
- 工程术语出现在用户可见文案：简报页副标题"模型用一段沙箱 JS 组织这一屏"（`Layout.swift:218`）；默认简报正文"这一屏由一段沙箱 JS 画出来"（`BriefEngine.swift:170`）；编辑器"简报 cells / 重新运行所有 cell / 每个 cell 独立；只能通过 state.* 读、ui.* 产出；最后一行 return JSON.stringify(...)"（`BriefView.swift:463, 85, 510, 527`）；工作集面板"导出才生成 CONTEXT.md"（`Views.swift:687`）。AGENTS §3 明确禁止。
- "在想…" 8 处（live UI 5 处：`Layout.swift:379, 490`、`Views.swift:519`、`BriefView.swift:92`、`TopicsView.swift:52`）都用同一句，用户分不清是在回消息、整理话题还是画简报；§2 要求说清发生什么（"正在回复…/正在整理话题…"）。
- 术语不统一：同一件事叫"精炼总结 / 已精炼 / 精炼事实与长期摘要 / 压缩 / 沉淀"（`TopicsView.swift:108, 126, 229, 257`、`WeiModel.swift:944-948`）；"工作台"（UI：`Layout.swift:34, 77`、`Views.swift:883`）vs glossary 采用"工作区" vs runtime-model 的"桌面"。
- 按钮标签本身基本合格（整理话题、派任务、让 Wei 重写、归档话题都是动词）✓。

---

## 3. 架构债

### 3.1 988 行 Views.swift 的拆分（建议，不是重写）

| 行段 | 内容 | 处置 |
|---|---|---|
| 6-54 | `SidebarSection` + `RootView` | 留在原处或移到 `RootView.swift` |
| 58-419 | `LegacyMainView` / `LegacySidebar` / `LegacyConversationPage` / `LegacyComposer` | **全仓 0 引用**（grep 只命中定义），与新实现分叉（legacy 无 reduceMotion、状态行文案不同）→ 删，省 ~360 行 |
| 423-618 | `TaskCard` | `TaskCard.swift` |
| 623-726 | `ContextSheet` | 同上 |
| 731-759 | `TasksPage` | `TasksPage.swift` |
| 763-843 | `OutputsPage` / `OutputPreview` | `OutputsPage.swift` |
| 847-988 | `SettingsPage` / `SetupView` | `SettingsViews.swift` |

重复实现：`rendered(_:)`（AttributedString 解析）3 份（`Views.swift:350-358, 590-598`、`TopicsView.swift:328-336`）；`field(_:)` 2 份（`Views.swift:907-912, 982-987`）；Sidebar/ConversationPage/Composer 各 2 份；`contextLabel` switch 2 份。`SidebarSection.conversation` 在新 UI 不可达（侧栏只列 4 个视图；`--show-chat` 只开面板）→ 死分支（`Layout.swift:166, 192, 221`）。

### 3.2 BriefView 是 view + 状态机 + 缓存 + 编辑器

317 行里混了 UI、缓存读写（`BriefView.swift:196-235`）、依赖失效（`:237-247`）、JS 运行编排（`:249-316`）、错误展示、截图演示数据（`:140-187`）和代码编辑器 sheet（`:452-573`）。抽一个 `@Observable BriefRunner`（cells/renders/errors/generations/saveCache）能让 §1.1-4 可测、可修。

### 3.3 演示/截图参数散在 view 里

15 处 `ProcessInfo.processInfo.arguments`，其中 5 处在 `.onAppear` 产生副作用：`--brief-two-cells`/`--brief-pipeline` 直接改写用户已保存的 brief cell（UserDefaults，`BriefView.swift:33-38`）、`--brief-generate` 发起模型调用（`:41`）、`--organize-topics` 发起整理（`TopicsView.swift:83-85`）、`--show-context` 让每张任务卡都尝试弹 sheet（`Views.swift:567`）。集中成 `LaunchOptions`，别让 debug flag 有生产副作用。

### 3.4 设计 token 与 Markdown 层

- 4 个"洗色/反色"token 无调用点（§2.2）：要么用起来，要么删掉，别让设计系统只被用了一个 accent。
- `WeiMarkdown` 产品 target 不 import（`Sources/Wei` 无引用），只有 `Legacy/WeiApp` 和测试用；产品聊天用 3 份 `AttributedString(markdown:inlineOnly…)`，块级结构（列表/表格/标题）不渲染。要么接入（一个 `MarkdownText` 组件），要么从文档/依赖里删掉，别维持两套解析。

### 3.5 文档 vs 代码的判断

跨层冲突一律以代码为准：docs 是产品意图，不是事实。下文每条 stale 都标了"代码现状"。

---

## 4. 测试缺口（会先咬到的地方）

- 唯一测试 target `AgentCoreTests` 依赖 `AgentCore/WeiDesign/WeiMarkdown/WeiClassic`，**不含 `Wei`**（`Package.swift:78-82`）：SQLiteStore、WeiModel、BriefEngine（UINode 渲染/依赖/缓存）、TaskRunner（steer/cancel）、WeiTools、Desk 全部 0 测试。269 个测试守的是另一条（已不在产品里的）路径。
- `DesignTests` 只测品牌色对（`Tests/AgentCoreTests/DesignTests.swift:23-55`），没测 UI 组合——§2.1 的失败正好在测试之外。
- 先补 5 个（现有 target 就能跑）：
  1. SQLiteStore：topic/range 持久化 + `loadState` 过滤后的区间一致性（§1.1-1）；
  2. WeiModel：organize/archive/compact 状态迁移（§1.1-2/3/5，含"空结果不覆盖"）；
  3. BriefEngine + 抽出的 runner：代码 hash/指纹/依赖失效/管线顺序/部分失败/并发 generation（§1.1-4、§1.3）；
  4. TaskRunner：steer 在 step 边界注入、cancel、超步数；
  5. 颜色：把 §2.1 那张表变成浅/深两组断言。
- 无 UI 自动化：§1.1-6（Menu 嵌 Button）、§1.2 双 composer、§2.4 键盘导航需要真机或后续加 XCUITest target。

---

## 5. 优先级

**P0（正确性 / 数据丢失，先做）**

| # | 做什么 / 为什么现在 | 规模 | 文件 |
|---|---|---|---|
| P0-1 | 话题区间改稳定 id（或在 load 后重映射），并补迁移。现在"回消息时退出"就会让话题详情永久错位 | M | `WeiModel.swift`、`SQLiteStore.swift`、`TopicsView.swift` |
| P0-2 | 自动整理不再清空归档话题的任务归属（只改模型点名的任务） | S | `WeiModel.swift` |
| P0-3 | 话题 sheet 用 id 绑定；整理替换 id 后给明确状态、动作返回失败；整理时保留旧 id | S/M | `TopicsView.swift`、`WeiModel.swift` |
| P0-4 | BriefView 并发运行改为 per-cell generation / 串行合并，抽 `BriefRunner` | M | `BriefView.swift`（+新文件） |
| P0-5 | 二次精炼空结果不覆盖旧记忆，给进度与撤销 | S | `WeiModel.swift`、`TopicsView.swift` |

**P1（用户可见）**

| # | 做什么 / 为什么现在 | 规模 | 文件 |
|---|---|---|---|
| P1-1 | 搜索改为写入时增量索引 + 查询 debounce，移出 body | M | `SQLiteStore.swift`、`WeiModel.swift`、`SearchPalette.swift` |
| P1-2 | 统一 `StatusPill/Badge`，修 §2.1 全部对比度；补 DesignTests 组合断言 | S | `Views.swift`、`BriefView.swift`、`Design.swift`、`DesignTests.swift` |
| P1-3 | 话题卡 Menu 移出 Button label；菜单随 `topicsBusy` 禁用 | S | `TopicsView.swift` |
| P1-4 | 空/错状态给下一步；错误文案去掉 `String(describing:)`/HTTP 码；工程术语换成用户语言 | M | `Views`、`TopicsView`、`Layout`、`BriefView`、`BriefEngine`、`WeiModel` |
| P1-5 | 流式滚动只在底部跟随，delta 合并节流 | S | `Layout.swift` |
| P1-6 | VoiceOver 标签 + 流式内容 announcement；搜索面板 ↑/↓/Return 选择 | M | `Layout`、`BriefView`、`Views`、`TopicsView`、`SearchPalette` |
| P1-7 | `ContextSheet` 监听新版本，冲突时提示；OutputPreview 改 `.task` 载入 + 可重试 | S | `Views.swift` |

**P2（打磨 / 债）**

| # | 做什么 | 规模 | 文件 |
|---|---|---|---|
| P2-1 | 删 Legacy*（~360 行）、拆 Views.swift、抽 Composer、统一 `rendered()`/badge | M | `Views.swift`、`Layout.swift` |
| P2-2 | `LaunchOptions` 集中 15 处 debug 参数，去掉 onAppear 副作用 | M | `Views`、`Layout`、`TopicsView`、`BriefView`、`WeiModel` |
| P2-3 | 用回 Palette token；`selection`/accent 语义拆开；去掉手写洗色 | S | `Views`、`TopicsView`、`Layout`、`BriefView` |
| P2-4 | 未知 UINode 降级成统一占位块；表格超列不静默丢；cells 上限 1–4 在 UI 也生效 | S | `BriefView`、`BriefEngine` |
| P2-5 | 命中区提到 ≥28×28；发送图标改 Text Style；截断处补 `.help`；steer 动画接 Reduce Motion | S | `Layout`、`Views`、`TopicsView`、`BriefView` |
| P2-6 | `WeiMarkdown` 接入产品或删除；4 个未用 token 处理 | M | `WeiMarkdown`、`WeiDesign`、UI |
| P2-7 | 双 Composer / 焦点收敛；`SidebarSection.conversation` 死分支处理 | S | `Layout.swift`、`Views.swift` |

---

## 6. 文档漂移

### 6.1 `docs/mvp.md` 已 STALE 的具体条目

| 行 | 原文（摘要） | 代码现状 | 判定 |
|---|---|---|---|
| 75 | "任务板：…**失败重试**" | 产品里没有任何 retry（grep 只命中简报 cell 的"重试"按钮）；失败只有一行错误 | **STALE（不存在的功能）** |
| 68 | "缓存是全局指纹（**一个变化会重跑整组**）" | 重跑按 cell deps 子集（`BriefView.swift:237-247, 283-291`）；全局指纹只决定缓存命中 | 半错（与 64/82 自相矛盾） |
| 140 | "没有 … **跨运行结果缓存**" | 与 67 矛盾；`brief_cache` 就是跨运行缓存（`SQLiteStore.swift:81-85, 519-580`） | **STALE** |
| 90 | "还没有：**长期记忆**、…" | WIP 已有 `topic.compactedSummary` + `chatHistory` 记忆锚点（`WeiModel.swift:349-363, 901-973`；`SQLiteStore.swift:105-106` 迁移） | **STALE（随未提交 WIP）** |
| 92 | "多轮插话：任务跑起来后只能取消，**不能中途补一句话**" | `steer_task` + `SteerQueue` + "插话"UI 已实现（`WeiModel.swift:453-462`、`TaskRunner.swift:67-107`、`Views.swift:447-513`；commit `78a112e`） | **STALE** |
| 93 | "自动判断：…**还没有**让模型自己提议/派成任务" | `ForegroundTools.dispatch_task` + 系统提示要求自动派活（`Tools.swift:174-196`、`WeiModel.swift:499-508`；commit `4d71dd3`） | **STALE** |
| 94 | "**还没有**前台的 `dispatch_task` / ask_user / compose_brief 工具；任务表也还没有 parent_id / depth" | dispatch_task 已有；ask_user / compose_brief / parent_id / depth 仍无 | 半错（应只留后半句） |
| 100-120 | 代码地图 | 缺 `Layout.swift`（侧栏/主窗/Detail/Composer 实际在这里）、`WeiDesign`/`WeiMarkdown`/`WeiKernel`/`AgentCore`、`WeiRuntime`/`WeiIcon` target；"Views.swift = 侧栏"错误（只剩 legacy 侧栏）；`TopicsView` 列了两次（112、117） | **STALE** |
| 127 | "简报 cell 源码：UserDefaults 的 `wei.mvp.brief.code`" | 现键是 `wei.mvp.brief.cells`（JSON 数组），旧键只在迁移时读（`WeiModel.swift:158, 210-216`） | **STALE** |
| 74 | "任务自动挂到覆盖它的主话题，未覆盖则未归档" | 只在创建时按"最后一条消息"命中；每次重新整理把模型没点名的任务置空（`WeiModel.swift:996-1010`） | 文档强于实现 |
| 63 | "cell 之间可以接管道 … **只能引用前面的 cell**" | 未强制：`cellData` 从上次运行的 `dataByCell` 读，前向引用能拿到旧数据而不报错（`BriefView.swift:255`、`BriefEngine.swift:243-247`） | 未实现 |
| 129-132 | "inbox/（留给下一阶段）、outputs/（留给下一阶段）" | Desk.init 已创建这两个目录但无人写（`Desk.swift:56-59`） | 措辞仍可，但"下一阶段"已过去两轮 |
| 84/48 | key 存 0600 文件、工作集在 `context_revision` | 与代码一致 | ✓ |
| 56 | "跑在 QuickJS 里" | `CodeRuntime` 就是 vendored QuickJS（`CodeRuntime.swift:1`、`Package.swift:42`） | **准确（不要改）** |
| 57-60 | readTable 2000 行 / aggregate 100–500 | 与 `BriefData.swift:151-153, 209` 一致 | **准确** |
| 67 | `brief_cache` 字段与命中逻辑 | 与 `SQLiteStore.swift:81-85` 一致 | **准确** |
| 79 | WeiTools 七个工具 | 与 `Tools.swift:5-108` 一致（但漏了 `ForegroundTools` 三个） | 准确但不全 |
| 136-139 | 阻塞调用、流式不落库、产物是文件 | 与实现一致 | **准确** |
| 95 | 搜索索引每次全量 rebuild | 与 `SQLiteStore.swift:328-360` 一致 | **准确**（但 UI 放大成每按键） |

### 6.2 `docs/product-architecture-v2.md`

- **§7 "现在" 一列（129-137）今天已全部不成立**：侧栏无"对话"、有话题、task 有 `topic_id`、有 output 表、有全局 FTS、一条主线 + 自动派活。应整列改标"迁移前（v1）"或删除，否则读者会把 5 个"还没有"当成现状。
- 146 "第 1–2 条已落在当前代码里；3–4 条接着做" → 3（显式 promote：`WeiModel.swift:1205-1219` + `publish_output`）和 4（防抖重算：`WeiModel.swift:678-686`）也已在代码里。
- §5 102 "点消息展开对话并**定位**" → 实际只开面板，不定位（`SearchHit.itemIndex` 生成了但没被用：`WeiModel.swift:1040-1048`、`Layout.swift:41-49`）；结果也没按类型分组（未分组 `List`，`SearchPalette.swift:55`）。
- §1 18-23 "从某个 view 发消息带 view / topic_id / task_id，agent 因此知道你在看什么" → 实际只存一个展示字符串（"在话题里"等，`Layout.swift:537-546`）；`startNextChat` 读了 `itemContext` 却没进消息（`WeiModel.swift:398-404`），模型不知道；`topic_id/task_id` 从未写入。
- §4 78 上下文 chip 例子"在话题：Q4 合同" → 实际只有"在话题里"，不含对象；84 "底部可拉起的 drawer" → 实际是固定 620 高的底部队齐面板，不可拖拽（`Layout.swift:172-176`）。
- §3 62-68 前台工具草案（topic.create/rename/…/ask_user/compose_brief）、§6 数据结构（`conversation_items/topics/topic_ranges/outputs/brief_revisions/search_document`）仍是目标态，和实际表（`item/topic/topic_range/output/brief_cache/search_doc`）不同。文档已标"草案"，不算错，但别当现状引用。

### 6.3 术语表与其他

- `docs/glossary.md` 采用"工作区 / 会话 / 插话"；UI 用"工作台 / 对话 / 插话"，`runtime-model.md` 用"桌面"。至少"工作台 / 工作区 / 桌面"要选一个并落表（AGENTS §3 要求术语一旦定下三端复用）。
- `docs/runtime-model.md` §7 的 actor 清单（ConversationStore/TaskBoard/…）与实际（`@MainActor WeiModel` + NSLock `SQLiteStore` + 无 actor）不符，是设计稿；若还要当参考，标"未实现"。

---

## 7. 验证与限制

- 只做静态审查，未改源文件、未跑测试/App；`swift build` 由 lead 确认通过。对比度是计算值（NSColor sRGB + WCAG），不是截图取样。
- §1.1-6（Menu 嵌套）、§1.2 双 composer/焦点、§2.4 Shift+Return/输入法需要在真机复验——文中已标"待验证"，不当结论。
- 建议的最小人工复验：① 两个以上 cell 且任务在跑时打开简报页，看任务状态变化是否让某个 cell 消失；② 打开话题 sheet 后触发一次自动整理（连续聊 ≥8 条），再点"归档/精炼"；③ 2000 条消息下 ⌘K 连续输入；④ 流式中向上滚。
