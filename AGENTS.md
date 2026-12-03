# AGENTS.md

## 设计与文案规范（摘自 Apple 官方资料）

### 1. Voice 先定义，Tone 随场景调节

- Mado 的 voice 固定四个词：**clarity / simplicity / helpfulness / friendliness**（直接沿用 Apple 的四项，不卖萌、不拟人化过度）。voice 全App 不变，tone 随情境变化。这一组定义如需改动，先改本节再改代码。
- Tone 随场景调制（放大某些维度、压制另一些）：

| 场景 | 做法 |
|---|---|
| 连接断开 / 发送失败 | 清晰度拉满，去掉安慰语，直接给下一步 |
| 首次进入公开地图 | 友善 + 适度解释规则，篇幅可稍长 |
| 空状态 | 友善但必须给出可点的下一步 |
| 权限请求（通知、相册、联系人） | 先说用户得到什么，再说要授权 |

- 人格放在"特殊时刻"，功能性指令里不要加性格。**实用性永远优先于表现力**。

### 2. 句子怎么写

- 主动语态，动词开头，按钮标签用动词：`发送` 而不是 `来吧！`；`添加支付方式` 而不是 `确认`。
- 一行只说一件事，最重要的信息放最前（标题 > 正文 > 按钮），正文不要复述标题。
- 删填充词：`快速`、`简单`、`一键`、`轻松地`、`哦`、`哎呀`、连续的`抱歉/谢谢/请`、用于打气的感叹号。
- **收益前置**：写成 `为了收到会议更新，填写手机号`，不要 `填写手机号以收到会议更新`。
- 少用所有格代词：`收藏` 优于 `你的收藏`；**禁止使用"我们"**（"我们加载遇到问题"应写成 `无法加载内容`）。
- 错误信息：不指责、就近显示、给可执行方案。`密码至少需要 8 个字符` 优于 `密码太短`；`只用字母填写姓名` 优于 `不要输入数字或符号`；不要出现 `无效输入` 或错误码。若大量用户触发同一错误，说明交互本身要重做。
- 设置项标签描述**开启后会发生什么**，不必解释关闭时的反面；需要引导用户去设置时给直达按钮，不要描述路径。
- 多步流程用统一词汇：入口 `开始使用` → 中间 `继续`/`下一步` → 结束 `完成`，同一App内不混用。
- 每端描述手势要准确：触屏端说 `点按`/`轻扫`，不说 `点击`；Web 端保留 `点击`。
- 读一遍出声：听起来不像正常人说话就重写。

### 3. 命名与术语

- 命名三问：**是否属于这个产品的语域**、**能否预判点进去是什么**、**能否在各端与各语言里成立**。涉及敏感数据时，清晰与信任优先于品牌趣味。
- 不用工程术语面向用户：`resync`、`seq gap`、`DO`、`重放` 一律改成用户语言（如 `消息同步中`）。
- 不做价值判断式命名（Apple 的反例是 `Spending Power` → 改为中性的 `Balance`）。
- 建立并维护术语表 `docs/glossary.md`：三列——**采用** / **禁用（同义词）** / **含义**。地图功能命名要落进这张表，例如 `公开频道` 与 `地图` 只能留一个作为用户可见名。
- 术语一旦定下，三端所有新界面、通知、错误文案复用；同义改写视为 bug。
- 命名检验法：把名字放进 `看看这个「X」` 句里读一遍，别扭就弃用。

### 4. 排版与色彩

- iOS 用系统字体 SF Pro 与系统 Text Style（`body` / `headline` / `callout` / `footnote` / `caption1`），**不要写死字号**；这样才自动支持 Dynamic Type。
- iOS/iPadOS 正文默认 17pt，最小 11pt；Web 正文不小于 16px。
- **本项目不再有自己的排版标尺。** 字号、间距、圆角、材质一律用平台默认：文字只写系统 Text Style（`.body` / `.headline` / `.callout` / `.subheadline` / `.title2`），间距用 stack 自己的默认间距与 `.padding()`，浮层用 `.glassEffect`。**禁止再引入 `TypeScale` / `Space` / `Radius` 这类命名的尺度枚举** —— 那是设计系统，本项目已经清掉；要调就调在调用点，让那个数字显眼。
- macOS 上系统 Text Style 的实测尺寸：`.largeTitle` 26 / `.title` 22 / `.title2` 17 / `.title3` 15 / `.headline` 13 粗 / `.subheadline` 11 / `.body` 13 / `.callout` 12 / `.footnote` 10 / `.caption` 10 / `.caption2` 10。macOS 正文是 13pt，不是 iOS 的 17pt —— 引用 iOS 的数字前先看这条。
- 字重只用 Regular / Medium / Semibold / Bold，避免 Thin、Light、Ultralight（消息气泡正文尤其）。
- 层级靠字号+字重+颜色三者区分，并在用户放大字号后仍成立；同屏少用字体家族数量。
- 必须支持 Dynamic Type：布局要能在大字号下把横向并排的元素（时间戳、状态徽标）改为纵向堆叠，多列减为单列，宁可换行不要截断。
- 行距：宽段落用松行距，列表行内用紧行距；显示 3 行以上文本时禁止紧行距。
- 聊天流里"谁说的"比"几点说的"重要：发送者名用 `footnote/caption`+次级色但保持一致，时间戳统一格式（同日 `HH:mm`，跨日显示日期分隔）。
- 不要内嵌系统字体文件，也不要用彩色 emoji 堆装饰。
- 颜色优先用系统语义色（`label` / `secondaryLabel` / `systemRed` / `separator`），它们自带 vibrancy、深浅色与 Increase Contrast 变体。
- 自定义色必须同时提供：浅色版、深色版、以及各自的高对比版本；只做一个外观视为缺陷。
  - 现状：品牌绿**四套都齐了** —— `Wei.Appearance` 存浅色 / 深色 / 高对比浅色 / 高对比深色四个值，`Wei.Palette.dynamic` 用 `bestMatch` 一次问清（含 `accessibilityHighContrast*`）。`DesignTests` 把每条比值算出来，文字色按 **7:1** 守着。`Wei.Appearance.fixed` 是唯一的例外，给**不是文字**的东西（标志）：它四种情形共用一组色，因为它是一张图。
- 同一颜色不要在界面里表示两件不同的事（品牌色既表示"可点"又用来装饰正文，会造成误读）。
- 地图视图等大面积背景会改变相邻控件的观感：内容层与控件层的配色要一起测试，半透明栏体上的颜色要单独复核。
- 让用户选色时用系统 `ColorPicker`，不自绘取色器。
- 同一色值在两种外观下不能直接复用：一般规律是浅色外观下更深、深色外观下更亮。
- 自定义色与小字号文本按 **7:1** 设计对比度（最低线 4.5:1，见 §6）；地图上的低饱和底色尤其容易在户外强光下糊成一片。
- **不做App内的深浅色手动开关**，跟随系统外观；用户只该在系统层面选。

### 5. 布局与层级

- 按阅读顺序排布：最重要的内容靠上、靠引导边（leading）；对齐表示相关，缩进表示从属。
- 用留白、容器、分隔线做分组；相关控件聚在一组。
- **渐进披露**：一屏只解决一个问题；次要选项收进菜单/下一级，不做"全铺开"。
- 控件与内容要在视觉上分离（支持 Liquid Glass 的系统用系统材质与 scroll edge effect，不要自绘半透明底色）。
- 尊重 safe area、系统边距；适配 size class、横竖屏、iPad 分屏/窗口缩放、外部键盘。
- 背景图按填充缩放，不改变宽高比。
- 全屏内容（地图）延伸到栏体之下，但控件必须始终可读、可点。

### 6. 可达性（硬性要求，不是 nice-to-have）

- 对比度：≤17pt 文本 ≥4.5:1；≥18pt 或粗体 ≥3:1；深浅色两套都要过。优先使用系统语义色（`label`、`secondaryLabel`、`systemRed`），它自带 Increase Contrast 变体。
- **不靠颜色单独承载信息**：Agent 与人类成员、发送成功与失败，除颜色外还要有形状/图标/文字差异。地图格子里的身份区分尤其不能只靠色相。
- **头像形状是固定语法，不是风格选择**：人 = 圆角矩形，Agent = 圆形，全 App 一致（列表、气泡旁、个人中心、通知里都不变）。个体之间再靠色相与格内标记区分，轮廓本身只表达"人 / Agent"这一类。首启不要求昵称也不要求上传头像——从一批默认头像里按账号确定性取一个，用户可在个人中心换。**地图格子里也显示头像**：未换过用按 `user_id` 确定性取的默认头像，换过则显示用户自选的；格子里的身份区分靠**类别轮廓 + 格内标记**，头像只是让"这是同一个人"可辨认，不承载名字。
- 触控目标：iOS 默认 44×44pt，绝对下限 28×28pt；无边界元素四周留约 24pt，有边界留约 12pt。
- 常用交互用最简单的手势，并提供非手势替代（左滑回复必须同时有菜单项）。
- 少用定时自动消失的界面：toast/临时提示必须可停留或手动关闭，读不完就被吞掉是缺陷。
- 语音消息必须有文字路径（转写或字幕，至少允许文字消息等价表达）。
- VoiceOver/无障碍标签描述**意图**而非外观：`来自林一的未读消息，14:20`，不是 `气泡`。Web 端等价物是语义化元素 + `aria-label` + 可见焦点。
- 键盘可达：Web 端全功能可 Tab 到、Enter/Space 触发，不被 `click` 独占。
- 尊重系统辅助功能开关：`Reduce Motion`（降级为交叉淡入）、`Reduce Transparency`、`Increase Contrast`、`Bold Text`；照片/头像在智能反色下标记 `accessibilityIgnoresInvertColors`。
- 文本宁可换行完整显示，不做截断；必须限制行数时提供读全文的路径。


### 7. 通知与送达方式

- 按紧急度选载体：需要立即处理且离当前任务远 → 系统通知；阻断性 → alert；多选项 → action sheet；能就地解决 → 行内提示。
- 通知正文同样遵守收益前置与去填充规则，并且**脱离App上下文也能读懂**（`林一在「设计评审」@了你`，不是 `新消息`）。
- 隐私模式通知文案统一为不含内容的提示，如 `收到 1 条新消息`。
- 打断是特权：每条通知必须有明确目的（要传达的具体信息或要完成的任务），不能当作拉起App的手段。
- **不要在启动时索权**：先让用户看到价值，再在相关场景请求通知权限；被拒后不反复索取。
- **可见即不通知**：用户正在看这个会话时新消息只就地插入列表，发通知既多余又扰人（与活跃连接判定一致）。
- 同一件事不重复推送，即使用户没有回应；
- 通知分级 passive / active / Time Sensitive；Time Sensitive 会穿透专注模式与摘要，**不得滥用**。

### 8. 动效与手感（反馈、手势、触感、声音）

**响应**

- 反馈发生在**按下**：按下即刻高亮，抬起才提交；按钮命中区要比可见边界更大，拖出可取消、拖回可再确认。
- 要追的是**输入到响应的延迟**，不是动画时长；Apple 的表述是"任何可察觉的滞后都会让交互陡然崩塌"，tap、press、拖拽都要逐一查有没有多余定时器。
- 不要依赖"手势结束才识别"的路径（如只在结束时触发的 `UISwipeGestureRecognizer`）；候选手势从按下起**并行**判定，确认意图后再取消落选者。
- 手势必须**可中途改向、可打断**，让"想"和"做"并行而不是串行。
- 一旦给某交互加双击，普通点按就背上约 0.5 秒的系统延迟——常用功能不要用双击承载。

**运动**

- 内容与手指 1:1 跟随；小输入放大成大输出靠能量与动量曲线（位置、速度、力），不是固定倍率。
- 边界用橡皮筋**软性表达**，硬停在观感上等同于"卡死"；嵌套滚动容器之间要平滑交接速度。
- 动效参数用 spring 的 **damping + response** 表达，不用 duration（duration 暗示匀速）。
- 默认 **100% damping（不回弹）**；只有需要回报手势已有的动量时才欠阻尼（例：点按展开 100%，轻扫关闭 80%）。
- 减速停在"察觉不到确切停止点"的一致摩擦上，暗示内容随时可以再被抓住。
- 高频出现的交互不加动画；要做就做得极快，否则不做；不要让人等动画结束才能继续操作。
- 动效不是信息唯一通道：所有动画承载的信息都要能在 `Reduce Motion` 下用静态形式读到。

**触感与声音**

- 三原则：**因果性**（一眼看出是什么触发的）、**和谐**（视觉、声音、触感同一节奏， tempo 不一致会被感知为故障）、**效用**（"能做"不等于"该做"；加得越多，真正重要的反馈越被稀释）。
- 触感只有两类原语：transient（瞬时冲击）与 continuous（持续），各用 intensity 与 sharpness 调节；连续触发时第一次常被感知为"空"，要有意识地利用。
- 提示音必须短、轻，高频操作的音量绝不接近铃声；按压的听感由"按下"和"抬起"两段构成。
- 任何声音/触感提示都要有视觉等价物（见 §6）。

### 10. PR 自检清单（涉及 UI 或文案）

- [ ] 这段文案读出声自然吗？有没有可删的填充词？
- [ ] 按钮标签是否点明动作、脱离正文也能理解？
- [ ] 最大可访问字号下不截断、不错位？
- [ ] 深浅色、窄容器、RTL/中文标点挤压都检查过？
- [ ] 对比度达标，且信息不只靠颜色表达？
- [ ] 有非手势与键盘替代路径？
- [ ] 错误/空状态给了下一步动作而不是只报告问题？
- [ ] 按下即有反馈，手势可打断、可改向？高频路径没有多余的等待与动画？
- [ ] 通知有明确目的、当前会话可见时不重复打扰、没有启动即索权？
- [ ] 没有重新引入设计系统标尺（`TypeScale` / `Space` / `Radius`），字号只写系统 Text Style？

## 出处

HIG（页面为 JS 渲染，正文可直接取 JSON：`https://developer.apple.com/tutorials/data/design/human-interface-guidelines/<slug>.json`）：

- Writing — https://developer.apple.com/design/human-interface-guidelines/writing （更新记录 2025-12-16）
- Typography — https://developer.apple.com/design/human-interface-guidelines/typography
- Accessibility — https://developer.apple.com/design/human-interface-guidelines/accessibility
- Color — https://developer.apple.com/design/human-interface-guidelines/color
- Layout — https://developer.apple.com/design/human-interface-guidelines/layout （更新记录 2026-09-09）
- Motion / Dark Mode / Feedback / Notifications / Onboarding — 同域名下对应 slug（`haptics`、`colors`、`list-cells` 等 slug 不存在，别按直觉拼）

WWDC（场次页面是纯 HTML 文字稿，可直接抓取）：

- 2018-803 Designing Fluid Interfaces — 响应、手势、弹簧与摩擦 — https://developer.apple.com/videos/play/wwdc2018/803/
- 2018-804 The Life of a Button — 按下/抬起、标签、UI 声音 — https://developer.apple.com/videos/play/wwdc2018/804/
- 2018-806 / 2021-10091 Notifications — 打扰的分寸、分组、分级
- 2019-810 Designing Audio-Haptic Experiences — 因果性/和谐/效用 — https://developer.apple.com/videos/play/wwdc2019/810/
- 2020-10020 / 2024-10074 Accessibility & Dark Mode — 颜色不单独承载信息、深浅色配色、系统辅助开关
- 2022-10037 Writing for interfaces — PACE：Purpose / Anticipation / Context / Empathy
- 2024-10140 Add personality to your app through UX writing — voice 与 tone
- 2025-404 Make a big impact with small writing changes — 去填充、不重复、收益前置、术语表
- 2026-290 Craft clear names for features and labels in your app — 命名三标准

其他：Apple Style Guide（术语与包容性写法） https://help.apple.com/applestyleguide/#/

---

# 会话交接（2026 记忆架构系列工作之后）

## 待办路线图（按优先级）

1. ~~换真 HTML parser~~（已完成：HTMLDOM.swift 自研嵌套精确解析器，守住零依赖纪律）：`WebTools.extractMain` 现在是字符串扫描近似（同标签嵌套会提前截断，注释里已标注）。换 SwiftSoup（纯 Swift、成熟、SwiftPM 友好），重写 removeElements/removeNegativeBlocks/positiveClassBlocks/allSlices 为真 DOM 遍历，候选评分逻辑不变。测试夹具已就位（Tests/WeiTests/WebToolsTests.swift 三个 extractMain 测试），换实现后必须全绿，另加嵌套 div 的用例。
2. **100 步端到端验证**：`testLiveTopicSwitchingHard` 的 maxSteps 从 14 调回 100 跑一次（WEI_LIVE_EVAL=1，约 4-8 分钟）。回答：折叠（foldHistory）在实战触发吗？任务活到终点吗？产出质量有没有因为旧 tool 结果折叠而下降？跑完看 eval/live-last/_usage.jsonl 的命中率（应 ≥85%）和 RESULT.md 质量。质量下降明显则说明折叠太激进或 update_context 协议不够强。
3. **追加式前台历史**（最大架构件）：前台现在是 12 条滑动窗口（ContextAssembler.recentMessages），窗口一滑前缀缓存全断。改任务循环同款：追加式持久历史 + 超阈值折叠（foldHistory 可直接复用）。要点：历史持久化到哪（SQLite items 已是权威，重建时怎么保持追加语义）、重启后怎么恢复、压缩点选择。做完前台后台两套机制统一。
4. ~~AI 用户模拟器~~（已完成 2026：sim-user-continuity 全绿；recall 长度偏置也已修——评分改为稀有 bigram 命中数 / 正文长度，live trace 里种子排第一）：解决 turn3-continuity 测不成的问题（模型遇到股价问题总是 dispatch_task 而不是对话承接）。方案已定：剧本节拍 + 即兴台词——模拟用户拿 plot beats（"第 1 幕聊美股提到蔚来；第 2 幕转深圳买房；第 3 幕回蔚来但不许主动重复细节、被派任务就顶回去说'不用查数据就聊聊'"），措辞自由发挥，加 compliance checks 验证模拟用户没违规（第 1 幕必须埋种子、之后不许重复）。只用于多轮连续性场景，协议/机制类场景保持脚本驱动。

## 关键机制与坑（已验证的事实）

- **缓存**：DeepSeek 前缀缓存按精确前缀，system prompt 必须逐字节稳定。任务循环改造后实测 1.4%→88.3%。前台因为滑动窗口问题跨轮命中率仍低（见待办 3）。
- **折叠**：TaskRunner.foldHistory，60k 字符阈值、尾部 10 条保护。消息结构不可破坏（tool_call 配对）。
- **RESULT.md 覆盖 bug 已修**：hasWrittenResult 检查，write_file 成品优先于流式旁白。
- **联网分工**：前台可以用 `web_search` / `fetch_url` 核实少量单点事实；多来源整理、批量抓取、写产出才 `dispatch_task`。是否派任务由模型按工作量判断，但不能谎称「无法联网」。后台任务 prompt 必须明说 `web_search` / `fetch_url` 可用（2026-12-03「查蔚来最新财报」回归；随后按用户决定放开前台轻量联网）。
- **检索**：CJK ≥3 字词拆 bigram 扫描排序（SQLiteStore），AND 语义的 trigram FTS 对中文自然查询零命中。主动 recall 的排名是「稀有 bigram 命中数 / 正文长度」（24 字下限）而不是原始命中数；改回原始命中数会让长闲聊靠偶然命中压过短种子。
- **测试纪律**：EvalTests 写 JSON trace 到 eval/last/，scripts/eval.sh 对比 baseline，prompt/窗口类有意改动后 --update。live eval 门禁 WEI_LIVE_EVAL=1 + WEI_LIVE_EVAL_DIR。
- **live eval 有抖动**：单 check 偶发失败可复跑，成片红才是回归。
- key 在 ~/Library/Application Support/wei/credentials.json。

## 验证命令

- `swift test`（离线全套，必须零失败）
- `./scripts/eval.sh`（确定性回测）
- `WEI_LIVE_EVAL=1 WEI_LIVE_EVAL_DIR="$PWD/eval/live-last" swift test --filter <场景名>`（真实模型）
- `python3 scripts/eval-viewer.py`（生成并打开 eval/viewer.html）
