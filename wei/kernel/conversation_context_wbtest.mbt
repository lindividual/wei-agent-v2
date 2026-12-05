///|
test "assemble messages projects composer context metadata for the model" {
  let items = [
    Item::new(
      id="u1",
      kind=ItemKind::User,
      text="继续",
      created_at_ms=1L,
      metadata="{\"view\":\"topics\",\"topic_id\":\"topic-1\"}",
    ),
  ]
  let messages = assemble_messages(items, "", None)
  guard messages.length() == 1 else { fail("one message") }
  let text = messages[0].stringify()
  assert_true(text.contains("继续"))
  assert_true(text.contains("composer_context view=topics"))
  assert_true(text.contains("topic_id=topic-1"))
}

///|
test "assemble messages replaces compressed topic originals with summary context" {
  let storage = Storage::open(":memory:")
  let board = TaskBoard::new(storage, clock=fn() { 1000L })
  let topics = TopicBoard::new(storage, clock=fn() { 1000L })
  let long_text = "甲".repeat(8100)
  let items : Array[Item] = []
  for i = 1; i <= 13; i = i + 1 {
    let item = Item::new(
      id="m" + i.to_string(),
      kind=if i == 1 { ItemKind::User } else { ItemKind::Assistant },
      text=if i == 1 { long_text } else { "短消息" + i.to_string() },
      created_at_ms=i.to_int64(),
    )
    items.push(item)
    storage.insert(item)
  }
  let topic = topics.create(
    title="合同审查",
    summary="付款与违约风险已确认",
  )
  ignore(topics.add_range(topic.id, start_item_id="m1", end_item_id="m1"))
  let tools = TaskToolset::new(board, topics=Some(topics))
  let messages = assemble_messages(items, "", Some(tools))
  let text = Json::array(messages).stringify()
  assert_true(text.contains("早期话题已按精炼摘要压缩"))
  assert_true(text.contains("付款与违约风险已确认"))
  assert_false(text.contains("甲甲甲"))
  assert_true(text.contains("短消息13"))
}
