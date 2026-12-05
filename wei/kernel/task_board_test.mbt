///|
fn board_with_time() -> (@kernel.TaskBoard, Array[Int64]) raise {
  let times : Array[Int64] = [1000L]
  let storage = @kernel.Storage::open(":memory:")
  let board = @kernel.TaskBoard::new(storage, clock=fn() { times[0] })
  (board, times)
}

///|
test "task board persists created tasks in queue order" {
  let (board, _) = board_with_time()
  ignore(board.create(title="第一件事", goal="目标一"))
  ignore(board.create(title="第二件事", goal="目标二"))
  let tasks = board.list()
  assert_eq(tasks.length(), 2)
  assert_eq(tasks[0].status, @kernel.TaskStatus::Queued)
  assert_true(tasks[0].workspace_path.has_prefix("desk/tasks/"))
}

///|
test "task board starts at most three concurrent tasks in fifo order" {
  let (board, times) = board_with_time()
  let first = board.create(title="一", goal="g1")
  ignore(board.create(title="二", goal="g2"))
  ignore(board.create(title="三", goal="g3"))
  ignore(board.create(title="四", goal="g4"))
  times[0] = 1001L
  match board.start_ready() {
    Some(t) => assert_eq(t.id, first.id)
    None => fail("expected first task to start")
  }
  ignore(board.start_ready())
  ignore(board.start_ready())
  assert_true(board.start_ready() is None)
  let running = board
    .list()
    .filter(fn(t) { t.status is @kernel.TaskStatus::Running })
  assert_eq(running.length(), 3)
}

///|
test "finishing a task frees capacity" {
  let (board, times) = board_with_time()
  let first = board.create(title="一", goal="g1")
  ignore(board.create(title="二", goal="g2"))
  ignore(board.start_ready())
  times[0] = 2000L
  board.finish(first.id)
  let tasks = board.list()
  let mut finished : @kernel.Task? = None
  for task in tasks {
    if task.id == first.id {
      finished = Some(task)
    }
  }
  match finished {
    Some(task) => {
      assert_eq(task.status, @kernel.TaskStatus::Completed)
      assert_eq(task.finished_at_ms, Some(2000L))
    }
    None => fail("missing task")
  }
  assert_true(board.start_ready() is Some(_))
}
