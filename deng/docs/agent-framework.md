# Deng's Agent Framework v0.1

`deng/agent` 是从 Wei（`wei/kernel`）、Dengs Wallet（`moonserver/worker/agent*.mbt`）与 Mado（`packages/core/agent`）三套 Agent 代码中抽出的共同内核。它和 `deng/core`（语义 UI 树）同属 Deng's Framework：UI 层回答「界面是什么」，agent 层回答「Agent 下一步做什么」。

## 1. 三个项目里重复出现的东西

| 概念 | Wei | Dengs Wallet | Mado | 框架 |
| --- | --- | --- | --- | --- |
| ReAct 循环 | `Conversation::say`（3 轮）、`run_workspace_agent`（8 轮） | `run_agent`（6 轮） | `engine_*` 帧引擎（8 轮，纯状态机） | `Engine`（纯、可持久化的 step 状态机）+ `run` 参考驱动 |
| 何时算答完 | 前台：文本即终态；任务：`finish` 工具 | 文本即终态 | `reply` 工具，文本只是草稿 + nudge 一次 | `Completion::{TextIsFinal, ReplyTool, FinishTool}` |
| 能力表 | `task_tool_schemas` + `TaskToolset::execute` | `agent_cap.mbt`「唯一真源」+ L0/L1/L2 + 幂等 | `engine_tools_json` + `check_args` | `ToolSpec{risk, idempotency}` → schema / 校验 / prompt 说明书 |
| 风险边界 | workspace 沙箱 | Agent 永不签名；资金走 policy + 用户确认 | 主人设额度、预留结算 | `Risk::{Read, Draft, Effect, Fund}`；`Fund` 永不对模型可见/可调 |
| Provider | `provider.mbt` + `sse.mbt`（native async） | `agent_llm.mbt`（Workers promise） | `model.ts`（TS 外壳） | `encode_request` / `parse_completion` / `StreamAccumulator`；传输留在宿主 |
| Prompt 组装 | system + 话题投影 | system（含日期）→ 历史 → 输入 | 身份→准则→记忆→场景；稳定进 system，变化进末尾 | `Section::{stable, dynamic}` + `assemble` |
| 预算 | 窗口推导上限 | `max_tokens` | `estimate_input_tokens`、`history_window`（=钱） | `estimate_tokens` / `history_window` / `fit_history` |
| 插话 | `steer_task` → 下一轮 user 消息 | — | 新帧 | `Engine::steer`（工具未回灌完时排队，保证 tool 消息紧邻） |
| 生成式 UI | A2UI brief surface | A2UI v1.0 + catalog 护栏 | — | 由 `deng/core` 语义树 + 各自 catalog 承担（见 §4） |

## 2. 不变量（三边都已踩坑验证）

1. **纯内核，薄外壳。** 判定全在 `deng/agent`：不读时钟、不发请求、不碰存储。宿主只做三件事：调模型、执行工具、存状态。
2. **一张能力表是唯一真源。** schema、参数校验、prompt 说明书从同一 `Toolset` 派生；校验只在内核做一次，非法调用就地回灌错误，不进宿主。
3. **资金/签名/不可逆动作不属于 Agent。** `Fund` 级工具对模型不可见、即使被调用也拒绝；只能经用户确认路径执行。
4. **失败是数据。** provider 错误体、空 choices、流中 error 都是失败，不是空成功；`Engine::fail` 保留已产出的部分文本。
5. **`messages` 就是下一次请求。** 宿主不重拼，避免两处实现。
6. **缓存友好序。** 稳定 system → 历史 → 变化上下文 → 当前输入。
7. **记忆是消化后的结论，不是原文**；公司层只收去标识化洞察（Dengs Company Agent、Mado 记忆可见性）。这条留在宿主策略层，v0.1 不进内核。

## 3. 包结构

```
deng/agent/
  types.mbt    Role / Message / ToolCall / Usage / ModelTurn
  tool.mbt     Risk / Idempotency / ToolSpec / Toolset（visible、schemas、manual、validate）
  policy.mbt   Completion / Policy（max_turns、nudge、max_risk、steer_prefix）
  engine.mbt   Engine：begin → on_model → on_tool_result → End(Outcome)
  openai.mbt   OpenAI 兼容编解码 + 流式累加器
  prompt.mbt   Section / assemble / truncate_chars
  budget.mbt   estimate_tokens / estimate_messages / history_window / fit_history
  driver.mbt   run：async 宿主的参考驱动（模型、工具都是注入的 async 函数）
```

内核只依赖 `moonbitlang/core/json`，`moon test` 在 native / js / wasm-gc 三个 target 都跑。

## 4. 各项目怎么接

- **Wei（native）**：`Conversation::say` 与 `run_workspace_agent` 改为 `Engine` + `run`；前台 `TextIsFinal`，任务 `FinishTool("finish")`；`steer_task` 走 `Engine::steer`；SSE 解析仍用 `wei/kernel/sse.mbt`，chunk 交给 `StreamAccumulator`。
- **Dengs Wallet（Workers）**：`agent_cap.mbt` 的 `ToolDef` + L0/L1 映射到 `ToolSpec`（`create_order_draft`/`create_card`/`render_surface` = `Draft`），`run_agent` 换成 `run`，`chat_completion` 只保留 promise 传输。
- **Mado（Workers + DO）**：帧引擎语义即 `ReplyTool("reply")`；DO 每步持久化 `Engine`（需要 v0.2 的 JSON codec）；预留/结算继续用 `estimate_*`。
- **依赖方式**：v0.1 先在本仓库落地并接 Wei；Dengs Wallet / Mado 需要把 `wei/deng` 发布到 mooncakes（或拆独立仓库）后再按 registry 依赖接入。

## 5. 已知限制 / 下一步

- `Engine` 的 JSON codec（DO / 崩溃恢复）。
- Workers 约束：Mado 记录过 `Map[String, _]` 会在 js 产物里引入全局 `random_seed()`；接入 Workers 前要用 `wrangler dev` 验证 `deng/agent` 产物。
- effect journal（Wei `agent-design.md` 的内容寻址幂等）与 `Idempotency` 的宿主实现。
- 记忆准入（Mado `memory.mbt`）、隐私洞察桥（Dengs `user_agent.mbt`）的通用化。
