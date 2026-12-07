# Deng protocol v0.1

Deng 的权威 UI 模型是 **semantic tree**。平台 shell 只镜像这棵树并回传事件；canvas/display-list 是同一模型的一种 raster backend，不是第二套 UI 协议。

## 平台优先级

1. macOS SwiftUI semantic shell：当前产品主后端。
2. iOS SwiftUI semantic shell：与 macOS 共享镜像模型，优先验证触摸、键盘、safe area、生命周期。
3. Android Compose semantic shell：用于证明协议不是 Apple-only。
4. Linux/X11 canvas shell：低成本 headless contract-test 参照，不作为产品主线。
5. Windows：协议稳定后再做 thin-shell spike。

## Node 与 identity

每个语义节点有：

- `kind`：`column|row|text|button|text_input|scroll|spacer`
- `key`：reconciliation identity；同层 keyed 节点按 `(key, kind)` 匹配，可移动复用
- `test_id`：agent/testing/automation 稳定标识，不参与 reconciliation
- `role`：语义角色，供 agent 与 accessibility 共用
- `accessibility-label` / `accessibility-hint`：面向 assistive tooling 与自动化
- `semantic-state`：业务状态投影，如 `selected`、`disabled`、`loading`
- `props`：尺寸、颜色、placeholder、value、focused 等渲染/编辑属性；`backdrop-blur` 与 `fade-transition` 是呈现提示，backend 可用平台材质/原生 transition 实现，不能改变语义状态
- `events`：`click`、`input`、`submit`

`key` 与 `test_id` 不得混用：`key` 可随局部列表结构调整，`test_id` 必须跨重构稳定。

## Ops wire format

`deng_ops` 返回 JSON object：

```json
{"version":1,"seq":12,"ops":[{"op":"create","id":1,"parent":0,"kind":"text","props":[],"text":"hello","on":[]}]}
```

字段：

- `version`：协议版本，目前为 `1`
- `seq`：单调递增 batch 序号；shell 渲染完成后调用 `deng_draw_ack(seq)`
- `ops`：按顺序应用

操作：

- `create`：创建节点。当前 reconciler 对新增兄弟采用 append，再通过 `move` 达到目标顺序。
- `update`：替换 props/text/events；实例 identity 保留，存活事件的 handler id 保持稳定。
- `remove`：递归删除实例，并释放全部 handler id。
- `move`：`{op:"move",id,parent,index}`，把节点移动到目标父节点的目标位置。v0.1 主要用于同父重排；跨父移动按同一字段定义，backend 必须支持。

事件 payload：

- `click`：无 payload
- `input`：完整 authoritative text，不是增量 key event
- `submit`：无 payload

## Automation/debug protocol v1

debug bridge 是 loopback-only newline-delimited JSON。除底层坐标/帧命令外，semantic shell 必须提供：

```json
{"cmd":"ui_tree"}
{"cmd":"ui_tap","test_id":"composer.send"}
{"cmd":"ui_input","test_id":"composer.input","text":"hello"}
{"cmd":"ui_submit","test_id":"composer.input"}
{"cmd":"settle"}
{"cmd":"wait_settle"}
{"cmd":"wait_for","test_id":"composer.input","text":"hello","timeout_ms":5000}
{"cmd":"trace_start"}
{"cmd":"trace_stop"}
{"cmd":"trace_replay"}
{"cmd":"platform"}
```

`ui_tree` 返回：

```json
{"version":1,"backend":"semantic","tree":[{"path":"/0","kind":"row","role":"group","test_id":"","events":[],"children":[]}]}
```

节点包含 `path/kind/role/key/test_id/label/hint/state/text/focused/events/children`。`path` 是调试辅助，不作为稳定选择器；agent 必须优先用 `test_id`，其次是 role+label，坐标只作最后手段。`wait_for` 的 `text` 是 substring filter，`state`/`focused` 是精确条件；除 `test_id` 外条件都可省略，`timeout_ms` 默认 5000、上限 30000。

`trace_*` v1 记录 deterministic intention stream（input/key/tap/ui_* mutating commands），不记录 wall-clock 延迟；`trace_replay` 按原顺序同步重放，调用方用 `wait_settle` 分层等待。`WEI_DEBUG_PORT=0` 允许系统分配端口，进程 stderr（Android 为 logcat）打印 `WEI_DEBUG_ACTUAL_PORT=<port>`；stderr 是为了避免 stdout 被 GUI launcher 全缓冲时丢失发现信息。

`settle` 语义：

- shell dirty bit 已清空；
- 已注册的产品 settle provider 返回 true。Wei 当前以没有前台发送中状态为准；后台任务不阻断 UI settle。
- `wait_settle` 最长等待 5 秒并返回最终状态。

`state` 是 versioned introspection schema，目前 `version:1`，包含 active view、dock/search/sending、draft/items/tasks/topics/outputs 计数、selection 与 output loading 状态。

`platform` 是 shell-owned diagnostics schema，不从 MoonBit layout/model 推断。v1 包含 `os`、`scene_phase`、`screen`（width/height/scale）、`safe_area`（top/bottom/left/right）与 `keyboard`（visible/bottom_inset）；iOS 用 `content_size_category` 上报 Dynamic Type category，Android 用 `font_scale` 上报系统字体比例并保留派生的 category 诊断。safe/system-bar insets、软件键盘、生命周期和字体缩放是平台事实；backend 必须原样上报，产品逻辑不得反向猜这些值。

## Controlled text input contract v1

文本输入是跨平台最容易分叉的部分。语义树中的 text input 是 controlled component：

1. MoonBit model 中的 value 是权威值。
2. 每次 `input` event 携带完整候选值；update 后 reconciler 下发新的 authoritative `value` prop。
3. backend 必须把 echo acknowledgement 与 authoritative reset 区分：
   - echo：用户输入先在本地控件可见，同时进入 backend 的 in-flight echo 队列；
   - acknowledgement：收到的 `value` 等于某个 in-flight echo 时，只确认该 echo（及更早 echo），不得重置用户后续输入；
   - reset/transform：收到的 `value` 不匹配任何 in-flight echo 时，本地 echo 队列失效，以权威值替换。
4. `submit` 不清空本地文本；清空必须由 model update 产生新的 authoritative empty value。若消息根本没有被 runtime 接受，产品层必须恢复未发送 draft，不能静默丢用户输入。
5. selection/cursor、IME composition/preedit、cut/copy/paste 不进入 v0.1 wire schema：semantic shell 使用平台原生 text editor，因此这些瞬态编辑行为由平台控件拥有；backend 不得用 authoritative sync 主动破坏 composition/selection。marked text 在提交前不得作为 `input` candidate 发给 MoonBit；若 authoritative reset 与 composition 冲突，reset 不得改写正在组合的 native editor，提交后的完整文本按新的 echo reconcile。未来只有把 selection 变成业务语义（例如引用回复、局部编辑）时才进入 schema，并一律使用 UTF-16 offsets。
6. `focused` prop 是请求态，不是 backend 焦点事实。backend 尝试满足；真实焦点变化通过平台行为或后续 focus event 反映。

## Backend contract

backend 必须：

- 保序应用 ops；
- 对未知 op/kind/prop 忽略而不是崩溃；
- `remove` 递归删除子树；
- `move` 先 detach 再 insert，index clamp 到合法范围；
- handler id 只在其事件仍存在于同一实例时保持有效；实例删除后不得再 dispatch；
- 渲染完一个 batch 后 ack 对应 `seq`；
- 支持 `create` 先于 `remove` 的替换顺序；不同实例 id 保证这不是同一对象。

## 验证基线

```bash
moon test --target native
moon check --target native wei/shellmain deng/shell wei/app deng/core
```

macOS semantic shell smoke 必须验证：`ui_tree` 可见 composer IDs、`ui_input` 更新 draft state、`wait_settle` 完成、`ui_tap composer.send` 不依赖坐标。

iOS smoke 必须额外验证：真实 iOS Simulator 对象交叉编译、safe area/screen metrics、`input_focused` 触发软件键盘并更新 keyboard inset、Dynamic Type category 上报、background/foreground lifecycle 恢复，以及无凭证 send 的 draft restore。Xcode project path 必须有 XCUITest 覆盖平台原生 text entry、系统 pasteboard paste、selection/cut/paste roundtrip，以及真实 Pinyin IME composition commit；这些测试必须通过 UIKit/XCTest 输入路径，不能用 semantic bridge 伪造验证。IME 测试还必须用 debug bridge 确认 composition 期间 semantic draft 保持为空、候选提交后才进入 model。设备侧至少验证 unsigned Release compile/link；签名 archive/export 与真机运行需要 Apple development identity、provisioning 和实体设备。设置 `WEI_LIVE_API_KEY` 时，iOS smoke 还必须完成一次真实 provider TLS roundtrip；该凭证只通过 simulator child environment 注入，不写入日志或磁盘。
