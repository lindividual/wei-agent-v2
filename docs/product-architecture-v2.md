# Wei 产品 / 技术方案 v2

## 一句话

**一个主对话线程是唯一的输入与历史；话题、任务、简报、产出都是它的投影或派生物。**

不是「一个视图一个会话」，而是「一条流，四个读法」。

## 1. 一个流

~~~text
ConversationItem (append-only)
  id, role, text, created_at, metadata_json
~~~

- 用户和 agent 的所有往返都在这一条流里；
- 每个 view 只是对这条流的筛选/聚合，不是新的 session；
- 从某个 view 发出的消息，带一个 context：
  - 来自简报：view=brief
  - 来自话题：view=topic, topic_id
  - 来自任务：view=task, task_id
  - 来自产出：view=output, output_id
- agent 因此知道「这句话是在看什么的时候说的」，但历史仍然只有一条。

## 2. 四个派生对象

| 对象 | 是什么 | 不是什么 |
|---|---|---|
| 话题 Topic | 对一段/多段对话的语义标注，可以有多个任务 | 不是会话容器，不拥有消息 |
| 任务 Task | 持久的工作单位，由子 agent 执行 | 不是聊天记录，不是一次模型调用 |
| 产出 Output | 任务工作空间里被提升为一等对象的交付物 | 不是任务文件夹里的任意文件 |
| 简报 Brief | 从当前状态算出来的一屏版面，由子 agent 编辑 | 不是真相，不是消息摘要 |

### 关系

~~~text
ConversationItem 1 ── n TopicRange n ── 1 Topic
Topic 1 ── n Task
Task 1 ── n Output
Brief ──reads──> Topic / Task / Output / ConversationItem
~~~

规则：

- 任务可以没有话题（未归档）；
- 话题可以有 0 个任务；
- 一个话题可以有多个任务；
- 一个任务可以有多个产出，也可以没有产出；
- 任务属于一个主话题（可选），不搞多父；
- 删除话题不删除消息和任务，只取消标注；
- 简报引用这些对象，但不反向拥有它们。

## 3. 子 agent 分工

| 角色 | 谁 | 做什么 | 不做什么 |
|---|---|---|---|
| 前台 | 主对话 agent | 回答、轻量联网核实、整理话题、建任务、决定何时出简报 | 不直接写工作台文件，不做批量抓取或长期执行 |
| 任务 agent | 每个任务一个子 agent | 在自己的 workspace 里干活、写产出 | 不改主对话，不调度别的任务 |
| 简报 agent | 一个子 agent | 读状态快照，编排一屏简报 | 不把版面当真相 |
| 搜索 | 运行时索引，不是 agent | FTS 查询、返回带类型的命中 | 不做语义总结 |

前台调用的工具（草案）：

- topic.create / rename / add_messages / merge
- task.create(topic?, goal) / task.cancel / task.steer
- brief.compose（触发简报 agent）
- search(query, types?)
- web_search(query) / fetch_url(url)（只读、少量、单点事实核实；批量抓取与整理仍派任务）
- reply / ask_user

任务 agent 只负责执行；它通过 finish(result) 交回状态，产出由 runtime 索引。

## 4. 视图与 composer

四个视图：**简报、话题、任务、产出**。没有独立的「对话」导航项。

聊天不是一个第五视图，而是 composer 的展开态：

- 收起：一行输入 + 当前上下文 chip（例如「在话题：Q4 合同」）；
- 点击/快捷键展开：一条覆盖当前内容的对话面板，显示主线程最近消息；
- 关闭：回到原视图，滚动位置不变；
- 从任何视图发消息，都写同一条流，只是 metadata 带 view/context；
- 对话面板不创建新会话，也不复制历史。

四个视图底部都有同一个 composer 组件，状态共享；展开面板建议做成底部可拉起的 drawer（保留当前视图可见），而不是切路由。

## 5. 全局搜索

搜索不是第五个视图，是全局命令面板（⌘K）+ 每个视图内的过滤。

索引对象：

- 对话消息（含角色、时间、话题、任务引用）
- 话题（标题、摘要）
- 任务（标题、目标、状态、结果）
- 产出（标题、类型、正文/元数据）
- 任务工作空间里的文本文件（Markdown/CSV/JSON；PDF/Excel 先归一化）

实现：

- SQLite FTS5，一张统一的 search_document(type, ref_id, title, body, topic_id, task_id, created_at)；
- 写入时增量索引；启动时补齐；
- 结果按类型分组，点消息展开对话并定位，点话题/任务/产出跳到对应详情；
- 同一个索引也给前台 agent 一个 search/recall 工具，UI 和 agent 共用。

## 6. 数据模型草案

~~~text
conversation_items(id, role, text, created_at, metadata_json)

topics(id, title, summary, status, created_at, updated_at)
topic_ranges(id, topic_id, start_item_id, end_item_id, position)
  -- 一个话题可以有多段，允许对话中间离开又回来

tasks(id, topic_id?, parent_task_id?, title, goal, status,
      workspace_path, created_at, started_at, finished_at)

outputs(id, task_id, topic_id?, title, path, kind, created_at)
  -- task_id 必填：产出是任务的副作用

brief_revisions(id, surface_json, fingerprint, created_at)

search_document(type, ref_id, title, body, topic_id, task_id, created_at)
~~~

话题成员用「多个 range」而不是单一 range：话题可以跨段，但每段仍连续，存储便宜；如果以后需要任意多对多，再换成 topic_items 也不破坏上层。

## 7. 和 v1 的差距（迁移前 vs 现在）

v1 指 v2 架构落地之前的旧外壳。下表左列是 v1 的样子，右列是当前代码（2026-11-23）已经做到的；
留在这里是因为它记录了「为什么拆成一条流 + 四个读法」，不要再把它当成现状。

| v1 | 现在 |
|---|---|
| 侧栏有「对话」 | 四个视图 + composer 展开的对话面板 |
| 没有话题 | topics + topic_ranges（区间按 item id 存），前台可整理、归档、精炼 |
| 任务没有 topic_id | 任务可选挂话题，支持未归档 |
| 产出是任务文件夹里的 RESULT.md | outputs 表 + 索引 + 预览，任务可有多个产出 |
| 简报是 cell 生成的页面 | 简报 agent 从状态快照生成，带 revision/fingerprint 缓存 |
| 只有 view 内数据 | FTS5 全局搜索 + 前台工具 dispatch/cancel/steer |
| 对话与任务是两个入口 | 一个主线程，任务由前台/工具派生 |

## 8. 已确认的四个决定

1. **话题成员**：一条消息只属于一个主话题；话题可以有多段连续 range。
2. **对话展开**：底部 drawer，保留当前视图。
3. **产出提升**：任务结束时显式 promote；不是 workspace 所有文件都算产出。
4. **简报触发**：任务状态变化后防抖重算 + 用户手动刷新。

四条都已落在当前代码里：产出由 `promoteResult` + `publish_output` 显式提升；简报由任务/话题变化后防抖重算。
