///|
/// Domain types for the conversation stream — the single source of truth
/// in v2's architecture: one append-only stream, everything else a projection.
///
/// Kinds are stored as text in SQLite so old data survives enum growth;
/// unknown kinds are preserved rather than rejected (forward compatibility
/// for downgrades).
#derive(Eq, Show, Debug)
pub(all) enum ItemKind {
  User
  Assistant
}

///|
pub fn ItemKind::to_text(self : ItemKind) -> String {
  match self {
    User => "user"
    Assistant => "assistant"
  }
}

///|
pub fn ItemKind::from_text(s : String) -> ItemKind? {
  match s {
    "user" => Some(User)
    "assistant" => Some(Assistant)
    _ => None
  }
}

///|
/// One item in the conversation stream.
/// `metadata` is JSON text — the kernel does not interpret it yet;
/// view context (which view the message was sent from) will live there.
#derive(Eq, Show, Debug)
pub(all) struct Item {
  id : String
  kind : ItemKind
  text : String
  created_at_ms : Int64
  metadata : String
}

///|
pub fn Item::new(
  id~ : String,
  kind~ : ItemKind,
  text~ : String,
  created_at_ms~ : Int64,
  metadata~ : String = "{}",
) -> Item {
  { id, kind, text, created_at_ms, metadata, }
}

///|
#derive(Eq, Show, Debug)
pub(all) enum TopicStatus {
  Active
  Waiting
  Archived
}

///|
pub fn TopicStatus::to_text(self : TopicStatus) -> String {
  match self {
    Active => "active"
    Waiting => "waiting"
    Archived => "archived"
  }
}

///|
pub fn TopicStatus::from_text(s : String) -> TopicStatus? {
  match s {
    "active" => Some(Active)
    "waiting" => Some(Waiting)
    "archived" => Some(Archived)
    _ => None
  }
}

///|
#derive(Eq, Show, Debug)
pub(all) struct Topic {
  id : String
  title : String
  summary : String
  status : TopicStatus
  created_at_ms : Int64
  updated_at_ms : Int64
}

///|
#derive(Eq, Show, Debug)
pub(all) struct TopicRange {
  id : String
  topic_id : String
  start_item_id : String
  end_item_id : String
  position : Int32
}

///|
#derive(Eq, Show, Debug)
pub(all) enum TaskStatus {
  Queued
  Running
  WaitingUser
  Completed
  Failed
  Cancelled
}

///|
pub fn TaskStatus::to_text(self : TaskStatus) -> String {
  match self {
    Queued => "queued"
    Running => "running"
    WaitingUser => "waiting_user"
    Completed => "completed"
    Failed => "failed"
    Cancelled => "cancelled"
  }
}

///|
pub fn TaskStatus::from_text(s : String) -> TaskStatus? {
  match s {
    "queued" => Some(Queued)
    "running" => Some(Running)
    "waiting_user" => Some(WaitingUser)
    "completed" => Some(Completed)
    "failed" => Some(Failed)
    "cancelled" => Some(Cancelled)
    _ => None
  }
}

///|
#derive(Eq, Show, Debug)
pub(all) struct Task {
  id : String
  topic_id : String?
  parent_task_id : String?
  title : String
  goal : String
  status : TaskStatus
  workspace_path : String
  created_at_ms : Int64
  started_at_ms : Int64?
  finished_at_ms : Int64?
}

///|
#derive(Eq, Show, Debug)
pub(all) struct TaskStep {
  id : String
  task_id : String
  kind : String
  text : String
  created_at_ms : Int64
}

///|
#derive(Eq, Show, Debug)
pub(all) struct Output {
  id : String
  task_id : String
  topic_id : String?
  title : String
  path : String
  kind : String
  created_at_ms : Int64
}

///|
#derive(Eq, Show, Debug)
pub(all) struct BriefRevision {
  id : String
  surface_json : String
  fingerprint : String
  created_at_ms : Int64
}

///|
#derive(Eq, Show, Debug)
pub(all) struct SearchHit {
  type_ : String
  ref_id : String
  title : String
  body : String
  topic_id : String?
  task_id : String?
  created_at_ms : Int64
}
