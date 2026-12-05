///|
test "composer topic metadata annotates the contiguous turn item range" {
  let storage = @kernel.Storage::open(":memory:")
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let topic = topics.create(title="合同审查")
  let user = @kernel.Item::new(
    id="u1",
    kind=@kernel.ItemKind::User,
    text="继续看付款条款",
    created_at_ms=1L,
    metadata="{\"view\":\"topics\",\"topic_id\":\"" + topic.id + "\"}",
  )
  let assistant = @kernel.Item::new(
    id="a1",
    kind=@kernel.ItemKind::Assistant,
    text="付款节点是主要风险。",
    created_at_ms=2L,
  )
  storage.insert(user)
  storage.insert(assistant)
  let app = WeiApp::new(None, topics=Some(topics))
  annotate_turn_topic(
    app,
    "{\"view\":\"topics\",\"topic_id\":\"" + topic.id + "\"}",
    ["u1", "a1"],
  )
  let detail = topics.items(topic.id)
  assert_eq(detail.length(), 2)
  assert_eq(detail[0].id, "u1")
  assert_eq(detail[1].id, "a1")
}

///|
test "turn annotation ignores composer metadata without a topic" {
  let storage = @kernel.Storage::open(":memory:")
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let topic = topics.create(title="合同审查")
  let app = WeiApp::new(None, topics=Some(topics))
  annotate_turn_topic(app, "{\"view\":\"chat\"}", ["missing"])
  assert_true(storage.topic_ranges(topic.id).is_empty())
}
