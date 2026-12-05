///|
fn item(id : String, kind : ItemKind, text : String, at : Int64) -> Item {
  Item::new(id~, kind~, text~, created_at_ms=at)
}

///|
test "open creates schema and round-trips items" {
  let s = @kernel.Storage::open(":memory:")
  s.insert(item("a", User, "你好", 1000L))
  s.insert(item("b", Assistant, "你好！有什么可以帮你？", 1001L))
  let items = s.all_items()
  assert_eq(items.length(), 2)
  assert_eq(items[0].text, "你好")
  assert_eq(items[1].kind, Assistant)
  assert_eq(items[0].metadata, "{}")
  s.close()
}

///|
test "stream order is by timestamp then insertion" {
  let s = @kernel.Storage::open(":memory:")
  s.insert(item("c", User, "third", 1002L))
  s.insert(item("a", User, "first", 1000L))
  s.insert(item("b", User, "second", 1001L))
  let items = s.all_items()
  let texts = items.map(fn(i) { i.text })
  assert_eq(texts, ["first", "second", "third"])
  s.close()
}

///|
test "update_text grows an in-flight assistant reply" {
  let s = @kernel.Storage::open(":memory:")
  s.insert(item("u", User, "问题", 1000L))
  s.insert(item("a", Assistant, "", 1001L))
  s.update_text("a", "正在")
  s.update_text("a", "正在回答")
  let items = s.all_items()
  assert_eq(items[1].text, "正在回答")
  // user item untouched
  assert_eq(items[0].text, "问题")
  s.close()
}

///|
test "migration is idempotent across reopen" {
  let path = "/tmp/wei_kernel_test_reopen.sqlite"
  // clean slate: the file persists across test runs
  @fs.remove_file(path) catch {
    _ => ()
  }
  {
    let s = @kernel.Storage::open(path)
    s.insert(item("x", User, "persisted", 1000L))
    s.close()
  }
  // reopen: same migrations must not run twice
  let s2 = @kernel.Storage::open(path)
  let items = s2.all_items()
  assert_eq(items.length(), 1)
  assert_eq(items[0].text, "persisted")
  s2.close()
}

///|
test "v2 projections round-trip topics tasks outputs and brief" {
  let s = @kernel.Storage::open(":memory:")
  s.create_topic({
    id: "t1",
    title: "合同续签",
    summary: "等待报价对比",
    status: @kernel.TopicStatus::Active,
    created_at_ms: 1000L,
    updated_at_ms: 1001L,
  })
  s.add_topic_range({
    id: "r1",
    topic_id: "t1",
    start_item_id: "m1",
    end_item_id: "m4",
    position: 0,
  })
  s.create_task({
    id: "task1",
    topic_id: Some("t1"),
    parent_task_id: None,
    title: "对比报价",
    goal: "找出续签一年是否合适",
    status: @kernel.TaskStatus::Queued,
    workspace_path: "desk/tasks/task1",
    created_at_ms: 1002L,
    started_at_ms: None,
    finished_at_ms: None,
  })
  s.update_task_status("task1", @kernel.TaskStatus::Running, Some(1003L), None)
  s.create_output({
    id: "o1",
    task_id: "task1",
    topic_id: Some("t1"),
    title: "报价对比表",
    path: "desk/tasks/task1/comparison.md",
    kind: "markdown",
    created_at_ms: 1004L,
  })
  s.insert_brief_revision({
    id: "b1",
    surface_json: "{\"children\":[]}",
    fingerprint: "fp1",
    created_at_ms: 1005L,
  })
  let topics = s.list_topics()
  assert_eq(topics.length(), 1)
  assert_eq(topics[0].title, "合同续签")
  assert_eq(s.topic_ranges("t1").length(), 1)
  let tasks = s.list_tasks()
  assert_eq(tasks.length(), 1)
  assert_eq(tasks[0].status, @kernel.TaskStatus::Running)
  assert_eq(tasks[0].started_at_ms, Some(1003L))
  assert_eq(s.list_outputs().length(), 1)
  match s.latest_brief_revision() {
    Some(b) => assert_eq(b.fingerprint, "fp1")
    None => fail("missing brief revision")
  }
  s.close()
}

///|
test "fts search indexes and replaces typed documents" {
  let s = @kernel.Storage::open(":memory:")
  s.index_search_document({
    type_: "output",
    ref_id: "o1",
    title: "报价对比表",
    body: "供应商 A 更便宜，供应商 B 服务更好",
    topic_id: Some("t1"),
    task_id: Some("task1"),
    created_at_ms: 1000L,
  })
  s.index_search_document({
    type_: "output",
    ref_id: "o1",
    title: "报价对比表 v2",
    body: "最终建议续签一年",
    topic_id: Some("t1"),
    task_id: Some("task1"),
    created_at_ms: 1001L,
  })
  let hits = s.search("续签", 10)
  assert_eq(hits.length(), 1)
  assert_eq(hits[0].title, "报价对比表 v2")
  assert_eq(hits[0].topic_id, Some("t1"))
  s.close()
}
