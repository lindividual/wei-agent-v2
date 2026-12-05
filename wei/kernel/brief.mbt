///|
/// First brief projection: deterministic, explainable, and cheap. This is
/// intentionally not the eventual sandboxed cell editor; it establishes the
/// projection/revision contract that the richer brief agent will reuse.
#derive(Eq, Show, Debug)
pub(all) struct BriefEntry {
  id : String
  kind : String
  ref_id : String
  title : String
  body : String
  status : String
}

///|
#derive(Eq, Show, Debug)
pub(all) struct BriefSection {
  id : String
  title : String
  entries : Array[BriefEntry]
}

///|
#derive(Eq, Show, Debug)
pub(all) struct BriefSurface {
  sections : Array[BriefSection]
}

///|
pub(all) struct BriefProjector {
  storage : Storage
  clock : () -> Int64
}

///|
pub fn BriefProjector::new(
  storage : Storage,
  clock~ : () -> Int64,
) -> BriefProjector {
  { storage, clock, }
}

///|
fn task_status_label(status : TaskStatus) -> String {
  match status {
    Queued => "排队中"
    Running => "执行中"
    WaitingUser => "等待你"
    Completed => "已完成"
    Failed => "失败"
    Cancelled => "已取消"
  }
}

///|
fn task_entry(task : Task) -> BriefEntry {
  {
    id: "task:" + task.id,
    kind: "task",
    ref_id: task.id,
    title: task.title,
    body: task.goal,
    status: task_status_label(task.status),
  }
}

///|
fn output_entry(output : Output) -> BriefEntry {
  {
    id: "output:" + output.id,
    kind: "output",
    ref_id: output.id,
    title: output.title,
    body: output.path,
    status: output.kind,
  }
}

///|
fn take_entries(
  entries : Array[BriefEntry],
  limit : Int32,
) -> Array[BriefEntry] {
  let out : Array[BriefEntry] = []
  for entry in entries {
    if out.length() < limit {
      out.push(entry)
    }
  }
  out
}

///|
/// Build the current surface from authoritative projections. The first
/// version is operational rather than editorial: what needs attention,
/// what is moving, what recently completed, and what was delivered.
pub fn BriefProjector::build(
  self : BriefProjector,
) -> BriefSurface raise StorageError {
  let tasks = self.storage.list_tasks()
  let outputs = self.storage.list_outputs()
  let attention : Array[BriefEntry] = []
  let active : Array[BriefEntry] = []
  let completed : Array[BriefEntry] = []
  for task in tasks {
    match task.status {
      Failed | WaitingUser => attention.push(task_entry(task))
      Queued | Running => active.push(task_entry(task))
      Completed => completed.push(task_entry(task))
      Cancelled => ()
    }
  }
  let delivered : Array[BriefEntry] = []
  for output in outputs {
    delivered.push(output_entry(output))
  }
  {
    sections: [
      {
        id: "attention",
        title: "需要处理",
        entries: take_entries(attention, 5),
      },
      { id: "active", title: "正在推进", entries: take_entries(active, 5), },
      {
        id: "completed",
        title: "最近完成",
        entries: take_entries(completed, 3),
      },
      {
        id: "delivered",
        title: "最新产出",
        entries: take_entries(delivered, 5),
      },
    ],
  }
}

///|
fn entry_json(entry : BriefEntry) -> Json {
  Json::object({
    "id": entry.id,
    "kind": entry.kind,
    "ref_id": entry.ref_id,
    "title": entry.title,
    "body": entry.body,
    "status": entry.status,
  })
}

///|
pub fn brief_surface_json(surface : BriefSurface) -> Json {
  let sections = surface.sections.map(fn(section) {
    Json::object({
      "id": section.id,
      "title": section.title,
      "entries": Json::array(section.entries.map(entry_json)),
    })
  })
  Json::object({ "version": 1, "sections": Json::array(sections) })
}

///|
fn fingerprint_text(text : String) -> String {
  let bytes = @encoding.encode(UTF8, text)
  let mut hash = 5381L
  for byte in bytes {
    hash = (hash * 131L + byte.to_int().to_int64()) % 1000000007L
  }
  text.length().to_string() + ":" + hash.to_string()
}

///|
/// Refresh the durable brief revision. Returns true exactly when a new
/// revision was inserted; unchanged projections are cache hits, not history.
pub fn BriefProjector::refresh(
  self : BriefProjector,
) -> (BriefSurface, Bool) raise StorageError {
  let surface = self.build()
  let surface_text = brief_a2ui_surface_text(surface)
  let fingerprint = fingerprint_text(brief_surface_json(surface).stringify())
  let latest = self.storage.latest_brief_revision()
  let unchanged = match latest {
    Some(revision) => revision.fingerprint == fingerprint
    None => false
  }
  if unchanged {
    return (surface, false)
  }
  self.storage.insert_brief_revision({
    id: self.storage.gen_id(),
    surface_json: surface_text,
    fingerprint,
    created_at_ms: (self.clock)(),
  })
  (surface, true)
}

///|
/// Persist a validated final A2UI surface snapshot. Returns true when a new
/// revision was inserted; identical snapshots are cache hits, not history.
pub fn BriefProjector::persist_a2ui_surface(
  self : BriefProjector,
  surface : A2uiSurface,
  semantic~ : BriefSurface,
) -> Bool raise StorageError {
  let surface_text = a2ui_surface_create_json(surface).stringify()
  let fingerprint = fingerprint_text(brief_surface_json(semantic).stringify())
  let unchanged = match self.storage.latest_brief_revision() {
    Some(revision) =>
      revision.fingerprint == fingerprint &&
      revision.surface_json == surface_text
    None => false
  }
  if unchanged {
    return false
  }
  self.storage.insert_brief_revision({
    id: self.storage.gen_id(),
    surface_json: surface_text,
    fingerprint,
    created_at_ms: (self.clock)(),
  })
  true
}
