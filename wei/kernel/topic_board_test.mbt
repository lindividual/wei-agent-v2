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

///|
test "topic merge moves ranges and tasks then removes the source topic" {
  let storage = @kernel.Storage::open(":memory:")
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let tasks = @kernel.TaskBoard::new(storage, clock=fn() { 1000L })
  let items = seed_items(storage)
  let target = topics.create(title="主话题")
  ignore(
    topics.add_range(
      target.id,
      start_item_id=items[0].id,
      end_item_id=items[0].id,
    ),
  )
  let source = topics.create(title="被合并")
  ignore(
    topics.add_range(
      source.id,
      start_item_id=items[2].id,
      end_item_id=items[3].id,
    ),
  )
  let task = tasks.create(
    title="整理合同",
    goal="汇总风险",
    topic_id=Some(source.id),
  )
  let merged = topics.merge(source.id, target.id)
  assert_eq(merged.id, target.id)
  assert_true(topics.get(source.id) is None)
  let ranges = storage.topic_ranges(target.id)
  assert_eq(ranges.length(), 2)
  assert_eq(ranges[0].start_item_id, items[0].id)
  assert_eq(ranges[0].position, 0)
  assert_eq(ranges[1].start_item_id, items[2].id)
  assert_eq(ranges[1].position, 1)
  let detail = topics.items(target.id)
  assert_eq(detail.length(), 3)
  assert_eq(detail[0].id, items[0].id)
  assert_eq(detail[1].id, items[2].id)
  assert_eq(detail[2].id, items[3].id)
  assert_eq(storage.get_task(task.id).unwrap().topic_id, Some(target.id))
}

///|
test "topic compression selects only older summarized range items" {
  let storage = @kernel.Storage::open(":memory:")
  let topics = @kernel.TopicBoard::new(storage, clock=fn() { 1000L })
  let items : Array[@kernel.Item] = []
  for i = 1; i <= 14; i = i + 1 {
    let item = @kernel.Item::new(
      id="i" + i.to_string(),
      kind=if i % 2 == 1 {
        @kernel.ItemKind::User
      } else {
        @kernel.ItemKind::Assistant
      },
      text="消息" + i.to_string(),
      created_at_ms=i.to_int64(),
    )
    items.push(item)
    storage.insert(item)
  }
  let topic = topics.create(
    title="合同审查",
    summary="已确认三处付款风险",
  )
  ignore(topics.add_range(topic.id, start_item_id="i1", end_item_id="i4"))
  let compression = topics.compression_projection(
    items,
    keep_recent=4,
    min_chars=1,
  )
  assert_eq(compression.item_ids.length(), 4)
  assert_true(compression.item_ids.iter().any(fn(id) { id == "i1" }))
  assert_true(compression.item_ids.iter().any(fn(id) { id == "i4" }))
  assert_false(compression.item_ids.iter().any(fn(id) { id == "i5" }))
  assert_eq(compression.lines.length(), 1)
  assert_true(compression.lines[0].contains("已确认三处付款风险"))
  let small = topics.compression_projection(
    items,
    keep_recent=4,
    min_chars=8000,
  )
  assert_eq(small.item_ids.length(), 0)
}
