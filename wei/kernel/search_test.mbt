///|
test "search service groups Chinese short-query hits across projections" {
  let storage = @kernel.Storage::open(":memory:")
  let service = @kernel.SearchService::new(storage)
  let board = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let task = board.create(title="续签域名", goal="检查 dengs 续签")
  storage.create_topic({
    id: "topic-1",
    title: "续签事项",
    summary: "跟踪域名续签",
    status: @kernel.TopicStatus::Active,
    created_at_ms: 900L,
    updated_at_ms: 1000L,
  })
  service.index_topic({
    id: "topic-1",
    title: "续签事项",
    summary: "跟踪域名续签",
    status: @kernel.TopicStatus::Active,
    created_at_ms: 900L,
    updated_at_ms: 1000L,
  })
  storage.index_search_document({
    type_: "message",
    ref_id: "m1",
    title: "用户消息",
    body: "记得续签",
    topic_id: None,
    task_id: None,
    created_at_ms: 800L,
  })
  let results = service.query("续签")
  assert_true(results.total >= 3)
  assert_eq(results.groups.length(), 3)
  assert_eq(results.groups[0].type_, "message")
  assert_eq(results.groups[1].type_, "topic")
  assert_eq(results.groups[2].type_, "task")
  assert_eq(results.groups[2].hits[0].ref_id, task.id)
}

///|
test "search service empty and missing queries are explicit" {
  let storage = @kernel.Storage::open(":memory:")
  let service = @kernel.SearchService::new(storage)
  let empty = service.query("  ")
  assert_eq(empty.total, 0)
  assert_eq(empty.groups.length(), 0)
  let missing = service.query("不存在")
  assert_eq(missing.total, 0)
  assert_eq(missing.groups.length(), 0)
}
