///|
/// Persistent task board: the scheduling half of v2 tasks.
///
/// A task is durable before it runs. The board owns only lifecycle state;
/// execution (a child agent working in the workspace) attaches to these
/// states without being allowed to rewrite history or schedule other tasks.
pub(all) struct TaskBoard {
  storage : Storage
  clock : () -> Int64
}

///|
pub fn TaskBoard::new(storage : Storage, clock~ : () -> Int64) -> TaskBoard {
  { storage, clock, }
}

///|
fn index_task(storage : Storage, task : Task) -> Unit {
  storage.index_search_document({
    type_: "task",
    ref_id: task.id,
    title: task.title,
    body: task.goal,
    topic_id: task.topic_id,
    task_id: Some(task.id),
    created_at_ms: task.created_at_ms,
  }) catch {
    _ => ()
  }
}

///|
pub fn TaskBoard::create(
  self : TaskBoard,
  title~ : String,
  goal~ : String,
  topic_id~ : String? = None,
  parent_task_id~ : String? = None,
) -> Task raise StorageError {
  let id = self.storage.gen_id()
  let task = {
    id,
    topic_id,
    parent_task_id,
    title,
    goal,
    status: Queued,
    workspace_path: "desk/tasks/" + id,
    created_at_ms: (self.clock)(),
    started_at_ms: None,
    finished_at_ms: None,
  }
  self.storage.create_task(task)
  index_task(self.storage, task)
  task
}

///|
pub fn TaskBoard::list(self : TaskBoard) -> Array[Task] raise StorageError {
  self.storage.list_tasks()
}

///|
fn running_count(tasks : Array[Task]) -> Int32 {
  let mut n = 0
  for task in tasks {
    if task.status is Running {
      n = n + 1
    }
  }
  n
}

///|
/// Start the oldest queued task when capacity allows. Returns the task
/// that transitioned, or None when the board is saturated/idle.
pub fn TaskBoard::start_ready(
  self : TaskBoard,
  max_concurrent~ : Int32 = 3,
) -> Task? raise StorageError {
  let tasks = self.storage.list_tasks()
  if running_count(tasks) >= max_concurrent {
    return None
  }
  let mut best : Task? = None
  for task in tasks {
    if task.status is Queued {
      match best {
        Some(old) =>
          if task.created_at_ms < old.created_at_ms {
            best = Some(task)
          }
        None => best = Some(task)
      }
    }
  }
  match best {
    None => None
    Some(task) => {
      let now = (self.clock)()
      self.storage.update_task_status(task.id, Running, Some(now), None)
      Some({ ..task, status: Running, started_at_ms: Some(now), })
    }
  }
}

///|
/// Requeue tasks whose process died while they were marked Running. Execution
/// is checkpoint-based, so an interrupted task honestly starts a new execution
/// attempt instead of pretending the old in-flight model round survived.
pub fn TaskBoard::requeue_interrupted(
  self : TaskBoard,
) -> Int32 raise StorageError {
  let tasks = self.storage.list_tasks()
  let mut count = 0
  for task in tasks {
    if task.status is Running {
      self.storage.requeue_task(task.id)
      count = count + 1
    }
  }
  count
}

///|
pub fn TaskBoard::finish(
  self : TaskBoard,
  id : String,
) -> Unit raise StorageError {
  self.storage.update_task_status(id, Completed, None, Some((self.clock)()))
}

///|
pub fn TaskBoard::fail(
  self : TaskBoard,
  id : String,
) -> Unit raise StorageError {
  self.storage.update_task_status(id, Failed, None, Some((self.clock)()))
}

///|
/// Append a user steering instruction for a running task. The runner picks
/// it up at the next model round; it is durable because a crash must not
/// silently drop user intent.
pub fn TaskBoard::steer(
  self : TaskBoard,
  id : String,
  text : String,
) -> Unit raise StorageError {
  self.storage.insert_task_step({
    id: self.storage.gen_id(),
    task_id: id,
    kind: "steer",
    text,
    created_at_ms: (self.clock)(),
  })
}

///|
pub fn TaskBoard::cancel(
  self : TaskBoard,
  id : String,
) -> Unit raise StorageError {
  self.storage.update_task_status(id, Cancelled, None, Some((self.clock)()))
}
