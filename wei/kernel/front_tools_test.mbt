///|
fn toolset_with_task() -> (@kernel.TaskToolset, @kernel.Task) raise {
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="整理周报", goal="收集本周产出")
  (@kernel.TaskToolset::new(board), task)
}

///|
test "task tool schemas expose the three foreground actions" {
  let schemas = @kernel.task_tool_schemas()
  assert_eq(schemas.length(), 3)
  let text = Json::array(schemas).stringify()
  assert_true(text.contains("dispatch_task"))
  assert_true(text.contains("cancel_task"))
  assert_true(text.contains("steer_task"))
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
