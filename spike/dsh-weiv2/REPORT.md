# V2 × DSH 插件 spike 报告

一句话：**V2 的数据面可以做成「日志即真相」——UI 写操作就是会话日志里的 `command/run`，四个视图只是投影。不需要自开 HTTP/RPC，也不需要第一方 RPC codegen。**

这条结论来自一个真装进 DSH（0.2.1-rc.5）跑起来的 spike，不是纸面推演。

---

## 做了什么

一个可安装的 bundle `@local/wei-v2-spike`，装在**独立的 `web` profile**（`~/.dsh/profiles/web`），没有碰 desktop profile：

| 半侧 | 内容 |
|---|---|
| Host `index.js` | 1 个会话投影（key `wei`）+ 3 个工具（`wei_topic_assign` / `wei_task_create` / `wei_output_publish`）+ 3 条命令（`/wei-topic` / `/wei-task` / `/wei-output`） |
| Client `client.js` | 4 个 `sidebar.panellist` 行 + 4 个 `main` keyed 整页 + 1 条 `shell.bottom` composer + 1 个 `shell.overlay` 抽屉 |
| 其它 | `package.json`（bundle patch + dsh.client 清单）、`cordis.patch.yml`、`locale/{en,zh}.json`、`icon.svg` |

零依赖：host 半不 import 任何 `@deepseek-ai/*`（原因见发现 1）。

---

## 四个验证目标

### 1. UI 写操作是否落进会话日志、投影能否折叠 —— 通过

在同一会话里，用**宿主 composer** 和**插件自己的 composer** 各发过命令。会话日志里拿到：

```json
{ "seq": 4, "type": "command/run", "data": { "commandId": "cmd-755a82c3-1", "name": "wei-task", "args": " {\"title\":\"验证数据面\",\"goal\":\"跑通 UI→日志→投影\"}", "source": { "kind": "user" } } }
{ "seq": 5, "type": "command/done", "data": { "commandId": "cmd-755a82c3-1", "kind": "success", "text": "Task recorded: 验证数据面" } }
...
{ "seq": 25, "type": "command/run", "data": { "name": "wei-output", "args": " {\"title\":\"contract draft\",\"path\":\"out/contract.md\"}", "source": { "kind": "user" } } }
```

插件 composer 发 `/wei-output {…}` 后，Outputs 面板立刻出现 `document / contract draft / t25`；Tasks 面板出现 3 条 `t4/t6/t8`（id 由 `event.seq` 派生，重放稳定）。**证明链路：UI → `commands.execute` → `command/run` 落日志 → 投影折叠 → `wire.view` → 客户端面板。**

![Tasks 面板与自绘抽屉](screenshots/tasks-and-drawer.png)

### 2. `shell.bottom` composer —— 部分通过

- 真机（`web` profile + Chromium）可见、可输入、可发送、失败有红字、无会话时禁用；
- 只在 `wei.*` 四个面板出现：Conversation 页 0 个、Plugins 页 0 个、Topics 页 1 个（实测计数）；
- **未验证**：macOS 桌面 chrome（`--dsh-frame-top-clearance: 48px`、红绿灯、`shell.leading`），因为桌面 App 用的是 desktop profile，没装这个插件。要做桌面版验证得把它装进 desktop profile 并重启 App（本次没做，避免动用户主 profile）。

![Outputs 面板与插件 composer](screenshots/outputs.png)

### 3. 自绘抽屉 —— 通过（可用，但设计要调）

`shell.overlay` 打开一个 `role="dialog"` 的 sheet，Esc 关闭、焦点锁、显示 `recent`、有「回到会话」。发现两个设计问题：

- 当前落成的是**右侧 sheet**，不是 V2 要的「底部可拉起 drawer」；
- 遮罩没有盖住 `shell.bottom` 的 composer（抽屉打开时底部输入条仍是亮的）。

### 4. 子 agent 任务与沙箱边界 —— 文档结论（未运行时验证）

`ctx.subagents.startActivation({provider:'spawn', request:{prompt,parent}, signal, delivery:'caller'})` 可编程派任务、拿 `{childId, messageId, result, dispose}`；子级**继承父级的权限根目录**，所以任务目录若在工作区之外，`workspace-write` 会拒绝。spike 里 `wei_task_create` 只记录不派任务，真实调用形状已写进代码注释。

---

## 会改变 V2 插件方案的六个发现

1. **link 安装的插件 import 不到 `@deepseek-ai/*`**（`ERR_MODULE_NOT_FOUND: @deepseek-ai/schemastery`），宿主不会替插件解析安装图。要么在自己的 package.json 里声明依赖并装进 profile，要么内联。spike 选择内联，反而更好移植。
2. **UI 操作可以进日志**：命令执行前追加 `command/run`（含 `name`、`args` 原文、`source`），结束时追加 `command/done`（含结果文本）。这意味着「四个派生对象」可以完全由日志折叠出来，sidecar 只当缓存，不必自建写路径，也不必自开 HTTP。
3. **投影 schema 必须是带 `.parse` 的对象**（`dsh-session-projection/lib/index.js:254,258,296,304`）；schemastery 是可调用验证器，需要一行适配；不引入 zod 也能跑。
4. **用户消息里混着系统注入**：`runtime-context` / `time-context` 以 `user/message` 记录（`source.kind` 不是 `user`）。导航「最近消息」必须按 `source.kind === 'user'` 过滤，否则抽屉里会冒出运行环境说明。已修（stateVersion 2）。
5. **root 面板确实没有 session binding**：四视图只能自己选「当前会话」。重载后列表最新是一条 blank 的 New Session，初版会选错并显示空数据；按 `SessionSummary.blank` 过滤后正常。这条印证了之前的判断——V2 插件必须自己维护一条「当前会话」的线，或者让四视图做成 `conversation.view` 标签（那样拿得到 binding，但侧栏入口就没了）。
6. **工具路径没跑通**：`web` profile 没有模型 API key（`MISSING_CREDENTIAL`），模型没发出请求，所以 `tool/call` 没真实产生。工具注册本身无激活错误；`tool/call` 与 `command/run` 在投影里同构，离线 harness 已覆盖折叠逻辑。

---

## 怎么跑 / 怎么撤

```bash
# 装（已装过一次，link 到本目录）
dsh plugin --profile web add '<repo>/spike/dsh-weiv2'

# 起
dsh --profile web --port 0 --no-open
# 打开打印出的 URL，左侧应出现 Brief / Topics / Tasks / Outputs 四个入口

# 撤：移除依赖 + 从 profile 的 dsh.profile.bundles 里删掉这一行（或直接删 ~/.dsh/profiles/web）
dsh plugin --profile web remove @local/wei-v2-spike
```

桌面的 `~/.dsh/profiles/desktop` 没有被动过。测试中创建的那条会话（标题 "Call the wei_task_create tool exactly…"）已 **Archive**（DSH 只提供归档，没有删除）。

---

## 对 V2 的意义

- **数据面成立**：四个对象的写入可以是「命令即记录、工具即记录」，读取是投影。V2 的不变量（单流、视图是投影、简报不是真相）在宿主里比在 Swift 里更自然。
- **要补的都是增量**：话题/task/output 的状态流转、任务真执行、简报渲染器、⌘K 替代、对话抽屉的取舍。
- **还要拍板的一件事**：四视图是 `main` 全局面板（能进侧栏，但拿不到 session binding、对话页会被替换）还是 `conversation.view` 标签（对话/composer/滚动全免费，但没有四个侧栏入口）。spike 验证的是前者；从 V2 的「四个侧栏入口」看，前者是唯一符合的形态，代价就是自绘抽屉和自选会话。
- **版本风险不变**：peerDependencies 锁 `0.2.1-rc.5`，DSH 一升级就要重新适配；插件仍是宿主进程内同权限代码。

## 文件

- `index.js` / `client.js` / `package.json` / `cordis.patch.yml` / `locale/*.json` / `icon.svg`
- `screenshots/`：本次真机验证的三张截图
