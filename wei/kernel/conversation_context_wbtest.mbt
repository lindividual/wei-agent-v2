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
