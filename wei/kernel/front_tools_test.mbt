///|
fn toolset_with_task() -> (@kernel.TaskToolset, @kernel.Task) raise {
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="整理周报", goal="收集本周产出")
  (@kernel.TaskToolset::new(board), task)
}

///|
test "foreground schemas expose task and topic actions" {
  let schemas = @kernel.task_tool_schemas()
  assert_eq(schemas.length(), 12)
  let text = Json::array(schemas).stringify()
  assert_true(text.contains("dispatch_task"))
  assert_true(text.contains("cancel_task"))
  assert_true(text.contains("steer_task"))
  assert_true(text.contains("create_topic"))
  assert_true(text.contains("add_messages_to_topic"))
  assert_true(text.contains("search"))
  assert_true(text.contains("merge_topic"))
  assert_true(text.contains("web_search"))
  assert_true(text.contains("fetch_url"))
  assert_true(text.contains("refine_topic"))
}

///|
test "dispatch_task tool creates a durable queued task" {
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let tools = @kernel.TaskToolset::new(board)
  let result = tools.execute({
    id: "call1",
    name: "dispatch_task",
    arguments: "{\"title\":\"整理周报\",\"goal\":\"收集本周产出\"}",
  })
  assert_true(result.contains("\"ok\":true"))
  let tasks = board.list()
  assert_eq(tasks.length(), 1)
  assert_eq(tasks[0].status, @kernel.TaskStatus::Queued)
}

///|
test "cancel and steer validate exact task state" {
  let (tools, task) = toolset_with_task()
  let bad_steer = tools.execute({
    id: "call1",
    name: "steer_task",
    arguments: "{\"task_id\":\"" + task.id + "\",\"text\":\"补充\"}",
  })
  assert_true(bad_steer.contains("only running tasks"))
  let cancel = tools.execute({
    id: "call2",
    name: "cancel_task",
    arguments: "{\"task_id\":\"" + task.id + "\"}",
  })
  assert_true(cancel.contains("\"ok\":true"))
  let saved = tools.board.storage.get_task(task.id).unwrap()
  assert_eq(saved.status, @kernel.TaskStatus::Cancelled)
}

///|
test "task tool context exposes exact active ids" {
  let (tools, task) = toolset_with_task()
  let context = tools.context()
  assert_true(context.contains(task.id))
  assert_true(context.contains("整理周报"))
}

///|
test "topic tools create and annotate explicit stream ranges" {
  let storage = @kernel.Storage::open(":memory:")
  storage.insert(
    @kernel.Item::new(
      id="m1",
      kind=@kernel.ItemKind::User,
      text="整理合同",
      created_at_ms=1L,
    ),
  )
  storage.insert(
    @kernel.Item::new(
      id="m2",
      kind=@kernel.ItemKind::Assistant,
      text="可以",
      created_at_ms=2L,
    ),
  )
  let tasks = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let tools = @kernel.TaskToolset::new(tasks, topics=Some(topics))
  let created = tools.execute({
    id: "call1",
    name: "create_topic",
    arguments: "{\"title\":\"合同审查\",\"summary\":\"合同\",\"start_item_id\":\"m1\",\"end_item_id\":\"m2\"}",
  })
  assert_true(created.contains("\"ok\":true"))
  let all = topics.list()
  assert_eq(all.length(), 1)
  assert_eq(storage.topic_ranges(all[0].id).length(), 1)
  let context = tools.context()
  assert_true(context.contains(all[0].id))
  assert_true(context.contains("m1"))
}

///|
test "search tool returns grouped durable hits" {
  let storage = @kernel.Storage::open(":memory:")
  storage.index_search_document({
    type_: "message",
    ref_id: "m1",
    title: "user",
    body: "记得续签域名",
    topic_id: None,
    task_id: None,
    created_at_ms: 1L,
  })
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let search = @kernel.SearchService::new(storage)
  let tools = @kernel.TaskToolset::new(board, search=Some(search))
  let result = tools.execute({
    id: "call1",
    name: "search",
    arguments: "{\"query\":\"续签\"}",
  })
  assert_true(result.contains("\"ok\":true"))
  assert_true(result.contains("续签域名"))
  assert_true(result.contains("m1"))
}

///|
test "dispatch_task accepts an exact existing topic id" {
  let storage = @kernel.Storage::open(":memory:")
  let tasks = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let topic = topics.create(title="合同审查")
  let tools = @kernel.TaskToolset::new(tasks, topics=Some(topics))
  let result = tools.execute({
    id: "call1",
    name: "dispatch_task",
    arguments: "{\"title\":\"整理合同\",\"goal\":\"汇总风险\",\"topic_id\":\"" +
    topic.id +
    "\"}",
  })
  assert_true(result.contains("\"ok\":true"))
  let created = tasks.list()
  assert_eq(created.length(), 1)
  assert_eq(created[0].topic_id, Some(topic.id))
  let missing = tools.execute({
    id: "call2",
    name: "dispatch_task",
    arguments: "{\"title\":\"整理合同\",\"goal\":\"汇总风险\",\"topic_id\":\"missing\"}",
  })
  assert_true(missing.contains("topic not found"))
}

///|
test "merge_topic tool merges exact source into target" {
  let storage = @kernel.Storage::open(":memory:")
  let tasks = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let source = topics.create(title="旧话题")
  let target = topics.create(title="主话题")
  let tools = @kernel.TaskToolset::new(tasks, topics=Some(topics))
  let result = tools.execute({
    id: "call1",
    name: "merge_topic",
    arguments: "{\"source_topic_id\":\"" +
    source.id +
    "\",\"target_topic_id\":\"" +
    target.id +
    "\"}",
  })
  assert_true(result.contains("\"ok\":true"))
  assert_true(topics.get(source.id) is None)
  assert_true(topics.get(target.id) is Some(_))
}
