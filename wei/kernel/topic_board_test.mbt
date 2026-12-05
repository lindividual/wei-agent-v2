///|
fn seed_items(storage : @kernel.Storage) -> Array[@kernel.Item] raise {
  let items = [
    @kernel.Item::new(
      id="i1",
      kind=@kernel.ItemKind::User,
      text="先看合同",
      created_at_ms=1L,
    ),
    @kernel.Item::new(
      id="i2",
      kind=@kernel.ItemKind::Assistant,
      text="好的",
      created_at_ms=2L,
    ),
    @kernel.Item::new(
      id="i3",
      kind=@kernel.ItemKind::User,
      text="再整理周报",
      created_at_ms=3L,
    ),
    @kernel.Item::new(
      id="i4",
      kind=@kernel.ItemKind::Assistant,
      text="可以",
      created_at_ms=4L,
    ),
  ]
  for item in items {
    storage.insert(item)
  }
  items
}

///|
test "topic board creates topic and validates overlapping ranges" {
  let storage = @kernel.Storage::open(":memory:")
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let items = seed_items(storage)
  let topic = topics.create(title="合同审查", summary="合同相关")
  let range = topics.add_range(
    topic.id,
    start_item_id=items[0].id,
    end_item_id=items[1].id,
  )
  assert_eq(range.start_item_id, items[0].id)
  assert_eq(range.end_item_id, items[1].id)
  let other = topics.create(title="周报")
  let overlap = try {
    ignore(
      topics.add_range(
        other.id,
        start_item_id=items[1].id,
        end_item_id=items[2].id,
      ),
    )
    false
  } catch {
    _ => true
  }
  assert_true(overlap)
  let next = topics.add_range(
    other.id,
    start_item_id=items[2].id,
    end_item_id=items[3].id,
  )
  assert_eq(next.start_item_id, items[2].id)
}

///|
test "topic board renames and archives indexed projections" {
  let storage = @kernel.Storage::open(":memory:")
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let topic = topics.create(title="合同", summary="旧摘要")
  let renamed = topics.rename(topic.id, "合同审查")
  assert_eq(renamed.title, "合同审查")
  let archived = topics.set_status(topic.id, @kernel.TopicStatus::Archived)
  assert_eq(archived.status, @kernel.TopicStatus::Archived)
  let hits = storage.search("合同审查", 10)
  assert_true(hits.length() > 0)
}

///|
test "topic detail returns annotated stream items in order" {
  let storage = @kernel.Storage::open(":memory:")
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let items = seed_items(storage)
  let topic = topics.create(title="合同审查")
  ignore(
    topics.add_range(
      topic.id,
      start_item_id=items[0].id,
      end_item_id=items[1].id,
    ),
  )
  let detail = topics.items(topic.id)
  assert_eq(detail.length(), 2)
  assert_eq(detail[0].id, items[0].id)
  assert_eq(detail[1].id, items[1].id)
}
