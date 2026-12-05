# Composer capture — DSH 输入区截图与草图

给 DSH 的 composer 加两个入口：**截图**和**草图**。产出的 PNG 直接插入当前草稿的图片附件，和粘贴/拖拽进来的图走同一条 attach 管线。

- 插件包：`@local/dsh-composer-capture`（DSH 0.2.2-rc.1，Desktop + Web 验证）
- 安装位置：`~/.dsh/profiles/desktop`（已启用，热加载生效）
- 代码：`spike/dsh-composer-capture`

![Composer 入口：相机 + 铅笔](docs/composer-entry.png)

![两枚图标对齐后的放大对比](docs/icon-pair.png)

![草图弹窗：颜色、文字与图形](docs/sketch-dialog.png)

## 用法

入口在 composer 工具栏左侧、访问模式控件之后：

- **截图（相机）**：单击打开系统截图工具，框选区域或按空格选窗口。选完进入「截图标注」，可以画、写、选颜色，点 Insert 插入草稿。
- **截图时不想把 DSH 自己拍进去**：双击相机。应用窗口会先隐藏，系统截图工具出现；选完区域后窗口自动恢复，再进入标注弹窗。取消截图同样会恢复窗口。
- **草图（铅笔）**：打开一张白纸。
- 工具：**选择** / 画笔 / 直线 / 箭头 / 矩形 / 椭圆 / **文字**；颜色盘 7 色（蓝、红、橙、绿、紫、黑、白）；撤销、清除。
- **文字**：选 T 后在画布上点一下，输入文字，Enter 提交，Esc 取消；文字用当前颜色。
- **编辑已有内容**：切到「选择」后点文字或图形会选中（虚线框），拖动即可移动；**双击文字**进入行内编辑，Enter 提交、Esc 取消；Backspace / Delete 删除选中，⌘Z 撤销。选中状态下点颜色盘会改它的颜色。
- Insert 后附件出现在 *Pending attachments*；Cancel 或 Esc 不留任何东西。

## 按钮位置（为什么不在 + 紧右侧）

DSH 的 composer 工具行由 `ui-conversation` 的 InputBar 固定为：

```
[+ 命令/文件] [.modes（访问模式 + plan）] [conversation.input.left 槽] … [右侧：input.right / 模型 / 发送]
```

公开 slot 中唯一符合「左侧工具条」的是 `conversation.input.left`，它**挂在访问模式之后**，所以现在的位置是相机/铅笔紧挨 `Full access`。要真正紧贴 `+` 且位于访问模式之前，只有三条路：

1. DSH 在 InputBar 里新增一个 slot（例如 `conversation.input.leading`）——最干净，建议上游提。
2. 占用 `conversation.input.plan` 座位并靠 CSS `order:-1` 前移——能贴到 `+`，但会抢 Plan 模式的座位，不建议。
3. DOM 注入/负边距——违反插件约定，不做。

如果你更想要「在 + 菜单里加两项」，可以改成注册两个命令（`/screenshot`、`/sketch`），那是受支持的，但入口就不在工具行上了。

## 实现方式

- **图标尺寸**：两个入口都用 `size=18`；相机不是 24 网格的手写路径，而是按 DSH 自身的 **16 单位网格 + 1 单位描边** 自绘，和 primitives 的铅笔图标同一套网格。实测两枚图标的墨迹外框都是约 15×14px（放大对比见 `docs/icon-pair.png`），视觉重量对齐。
- **Client 半**（`client.js`）：注册 `conversation.input.left`（list，id `composer-capture`，order 10）。弹窗用 `@deepseek-ai/dsh-client-ui-primitives`（Modal / Button / Tooltip）和 `--dsw-*` token；画布按图片像素坐标绘制，导出长边上限 2560。
- **对象模型**：每个 mark 带 id 与 bbox；选择工具做反向命中测试，拖动时平移整个 mark，双击文字用同一条行内输入框编辑；`past` 保存快照供撤销，删除/改色/移动/文字编辑都进同一条历史。选中框是 DOM 叠层，不会进导出图。
- **附件插入**：slot 的 `inject(sessionId)` 取得该会话的 `conversation` service → `createDrafts(...)` 造 draft → 组件标准 prop `inputActions.addAttachments(ids)`；失败时 `releaseDraftAttachments`。没有伪造点击、没有第二套附件模型。
- **Host 半**（`index.js`）：`/composer-capture` 路由：
  - `POST /screenshot`：起 `/usr/sbin/screencapture -i`，用字节 + 退出码 + stderr 判定「拍到 / 取消 / 拒绝」；`hideSelf:true` 时先通过 System Events 把 DeepSeek Harness 隐藏，子进程结束后恢复并激活；图片在内存里 10 分钟、最多 8 张；
  - `GET /image/<id>.png`：给弹窗当底图；
  - `POST /open-settings`：打开屏幕录制面板；
  - `POST /health`。
- **为什么不用 `getDisplayMedia`**：Desktop 的 Electron 会话把 display-media 请求处理器置空（`callback({})`），页面侧只能拿到空帧；系统截图工具才是可用路径。隐藏窗口也不能用 `BrowserWindow.hide()` —— Host 插件跑在 profile 的 utility 进程里，不是 Electron main，所以用 System Events（等同 Command-H）。
- **双击判定**：用原生 click 的 `event.detail`；第一次单击延时 240ms 等第二击，双击时取消单击定时器并带上 `hideSelf`。只有 Desktop 页面（存在 `__DSH_HOST_PATHS__`）才会请求隐藏，浏览器宿主里双击等同单击。

## 权限

- macOS 需要给 **DeepSeek Harness** 屏幕录制权限。没有权限时 Host 返回 `permission`，Client 弹出说明框并提供 **Open Settings**；授权后需重开 App。
- 取消（Esc）是静默的，不弹错误；失败才提示。
- 首屏会带系统快门声（刻意没加 `-x`），也不写剪贴板（没有 `-c`）。

## 平台

| 能力 | macOS Desktop | Web（任意系统浏览器） | Windows / Linux Desktop |
|---|---|---|---|
| 草图 / 颜色 / 文字 / 选择移动编辑 | ✅ | ✅ | ✅（纯 client） |
| 截图 + 标注 | ✅ 系统截图 | ✅ 仅当 Host 在 macOS 上 | ❌ 未实现 |
| 双击隐藏本窗口 | ✅ | ❌（没有可隐藏的宿主窗口，等同单击） | ❌ |

截图目前是 macOS 实现：Windows 需要 PowerShell `CopyFromScreen` + 自绘选区（或全屏截图后在我们的弹窗里裁剪），Linux 需要 portal / `grim` / `gnome-screenshot` 之类；隐藏窗口也要各自的窗口 API。草图不受影响。

## 为什么自研而不是 tldraw / Excalidraw

- **tldraw**：编辑体验最好，但许可证只允许 Development Environment，生产/分发需要 license key；没有 key 时编辑器右下角固定显示水印（导出图不带），bundle 约 5MB。自己用可以接受，但会把插件绑到非开源许可上。
- **Excalidraw**：MIT，可自由使用；但完整 bundle 约 15MB，而且白板风格与截图标注不完全是同一件事。
- **自研**：沿用现有画布，只加一层很薄的对象模型（选中、拖动、双击编辑、删除、撤销）；没有新依赖、没有水印、视觉继续跟 DSH 一致。代价是没有 resize/rotate/多选/重做。

![tldraw 探针（仅研究用）](docs/tldraw-probe.png)

## 安装 / 停用 / 卸载

已装进 desktop profile：

- `~/.dsh/profiles/desktop/package.json` 的 dependencies 指向 `link:/Users/haolin/Documents/Wei Agent/spike/dsh-composer-capture`，`dsh.profile.bundles` 末尾已加入该 bundle。
- 安装前备份：`/tmp/desktop-profile-backup/`。
- 停用：Plugins 页把 **Composer capture** 开关关掉。
- 彻底卸载：

```bash
dsh plugin --profile desktop remove @local/dsh-composer-capture
```

再确认 `dsh.profile.bundles` 没有残留即可；Client 入口在页面重载后消失。

## 验证记录（2026-11-24 / 2026-11-29）

- **2026-11-29 图标对齐**：相机重绘到 16 网格/1px 描边，Desktop 实机与 Web 均确认与铅笔图标等高、同视觉重量；见 `docs/icon-pair.png`。
- **2026-11-29 编辑能力**：Web 宿主验证选中文字/矩形、拖动、双击改字、删除、撤销、选中改色、Insert 导出（1200×800，选中框不入图）。
- **Desktop 实机（2026-11-29）**：新建文字 → 切选择工具 → 选中并拖动 → 双击改字（“Hi”→“Yo”）均正常；取消后草稿无残留。
- **Desktop 实机（当前 App）**：相机图标显示正确；单击 → 系统截图；双击 → DSH 窗口隐藏（`visible=false`）、选区完成 → 窗口恢复并进入「Mark up screenshot」；红色文字 + 图形标注 → Insert → 草稿出现附件；测试附件已删除。
- **Web 宿主 + Chromium**：颜色、文字、矩形、画笔、撤销、Insert、附件尺寸（Retina 1800×1040，导出长边 2560 内）、单击/双击不重复请求。
- Host `/composer-capture/health` 在 desktop 端口返回 200。

## 已知限制

- 入口位置受 slot 约束（见上），当前在访问模式之后，不在 `+` 紧右侧。
- 文字单行、固定字体与字号；没有 resize / rotate / 多选 / 重做（只有 Undo）。
- 截图只有交互式框选/选窗口；没有「隐藏别的窗口」；非 macOS 无截图为预设行为，会提示不支持。
- 隐藏窗口依赖 System Events 辅助功能权限；失败时双击退回为普通截图（不隐藏）。
- 依赖 `conversation.input.left`、`inputActions.addAttachments`、`conversation.createDrafts` 等 API；DSH 升级后需要复核。
- 截图只存在 Host 内存（10 分钟），不落盘；附件由 DSH attachment 管理。

## 文件

| 文件 | 作用 |
|---|---|
| `index.js` | Host 半：截图路由、隐藏/恢复、图片暂存、权限入口、平台判断 |
| `client.js` | Client 半：composer 入口、单击/双击、截图与草图弹窗、颜色/文字/选择移动编辑/画布 |
| `cordis.patch.yml` | bundle 的 Loader 行 |
| `package.json` | `dsh.bundle` + `dsh.client` 清单 |
| `locale/{en,zh}.json` | Plugins 页标题/描述 |
| `icon.svg` | Plugins 页图标 |
| `docs/*.png` | 验证截图 |