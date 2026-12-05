///|
test "brief projection groups operational state and dedupes revisions" {
  let storage = @kernel.Storage::open(":memory:")
  let times : Array[Int64] = [1000L]
  let board = @kernel.TaskBoard::new(storage, clock=fn() { times[0] })
  let failed = board.create(title="修复账本", goal="检查失败原因")
  ignore(board.start_ready())
  let running = board.create(title="整理周报", goal="生成本周摘要")
  let projector = @kernel.BriefProjector::new(storage, clock=fn() { times[0] })
  // mark the first one failed without finishing it
  storage.update_task_status(
    failed.id,
    @kernel.TaskStatus::Failed,
    None,
    Some(1100L),
  )
  let (surface, changed) = projector.refresh()
  assert_true(changed)
  assert_eq(surface.sections.length(), 4)
  assert_eq(surface.sections[0].entries.length(), 1)
  assert_eq(surface.sections[0].entries[0].title, "修复账本")
  assert_eq(surface.sections[1].entries.length(), 1)
  assert_eq(surface.sections[1].entries[0].title, "整理周报")
  let (_, changed_again) = projector.refresh()
  assert_false(changed_again)
  board.finish(running.id)
  let (after, changed_after_finish) = projector.refresh()
  assert_true(changed_after_finish)
  assert_eq(after.sections[2].entries.length(), 1)
  assert_eq(after.sections[2].entries[0].title, "整理周报")
}

///|
test "brief projection handles empty database" {
  let storage = @kernel.Storage::open(":memory:")
  let projector = @kernel.BriefProjector::new(storage, clock=fn() { 1L })
  let (surface, changed) = projector.refresh()
  assert_true(changed)
  assert_eq(surface.sections.length(), 4)
  for section in surface.sections {
    assert_eq(section.entries.length(), 0)
  }
}
