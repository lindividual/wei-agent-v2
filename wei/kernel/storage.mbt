///|
/// SQLite-backed persistence for the conversation stream.
///
/// Design rules:
/// - schema changes are versioned migrations, applied transactionally
///   at open time — never ad-hoc ALTERs scattered through the code;
/// - the storage layer is dumb persistence: it knows rows, not semantics;
/// - text crosses the boundary as UTF-8 bytes; domain code sees String;
/// - all writes go through prepared statements, never string interpolation.
#derive(Show)
pub(all) suberror StorageError {
  OpenFailed
  ExecFailed(String)
  MigrationFailed(version~ : Int32, sql~ : String)
  CorruptRow(String)
}

///|
pub struct Storage {
  db : @sqlite.Database
}

///|
/// Migrations, in order. user_version N means migrations 1..=N applied.
/// Never edit an existing entry — append only.
let migrations : Array[String] = [
  (
    #|CREATE TABLE items (
    #|  id TEXT PRIMARY KEY,
    #|  kind TEXT NOT NULL,
    #|  text TEXT NOT NULL,
    #|  created_at_ms INTEGER NOT NULL,
    #|  metadata TEXT NOT NULL DEFAULT '{}'
    #|);
    #|CREATE INDEX idx_items_created ON items(created_at_ms);
  ),
  (
    #|CREATE TABLE topics (
    #|  id TEXT PRIMARY KEY,
    #|  title TEXT NOT NULL,
    #|  summary TEXT NOT NULL,
    #|  status TEXT NOT NULL,
    #|  created_at_ms INTEGER NOT NULL,
    #|  updated_at_ms INTEGER NOT NULL
    #|);
    #|CREATE TABLE topic_ranges (
    #|  id TEXT PRIMARY KEY,
    #|  topic_id TEXT NOT NULL REFERENCES topics(id),
    #|  start_item_id TEXT NOT NULL,
    #|  end_item_id TEXT NOT NULL,
    #|  position INTEGER NOT NULL
    #|);
    #|CREATE INDEX idx_topic_ranges_topic ON topic_ranges(topic_id, position);
    #|CREATE TABLE tasks (
    #|  id TEXT PRIMARY KEY,
    #|  topic_id TEXT,
    #|  parent_task_id TEXT,
    #|  title TEXT NOT NULL,
    #|  goal TEXT NOT NULL,
    #|  status TEXT NOT NULL,
    #|  workspace_path TEXT NOT NULL,
    #|  created_at_ms INTEGER NOT NULL,
    #|  started_at_ms INTEGER,
    #|  finished_at_ms INTEGER
    #|);
    #|CREATE INDEX idx_tasks_status ON tasks(status, created_at_ms);
    #|CREATE TABLE outputs (
    #|  id TEXT PRIMARY KEY,
    #|  task_id TEXT NOT NULL REFERENCES tasks(id),
    #|  topic_id TEXT,
    #|  title TEXT NOT NULL,
    #|  path TEXT NOT NULL,
    #|  kind TEXT NOT NULL,
    #|  created_at_ms INTEGER NOT NULL
    #|);
    #|CREATE INDEX idx_outputs_task ON outputs(task_id, created_at_ms);
    #|CREATE TABLE brief_revisions (
    #|  id TEXT PRIMARY KEY,
    #|  surface_json TEXT NOT NULL,
    #|  fingerprint TEXT NOT NULL,
    #|  created_at_ms INTEGER NOT NULL
    #|);
    #|CREATE VIRTUAL TABLE search_document USING fts5(
    #|  type UNINDEXED,
    #|  ref_id UNINDEXED,
    #|  title,
    #|  body,
    #|  topic_id UNINDEXED,
    #|  task_id UNINDEXED,
    #|  created_at_ms UNINDEXED,
    #|  tokenize='trigram'
    #|);
  ),
  (
    #|CREATE TABLE task_steps (
    #|  id TEXT PRIMARY KEY,
    #|  task_id TEXT NOT NULL REFERENCES tasks(id),
    #|  kind TEXT NOT NULL,
    #|  text TEXT NOT NULL,
    #|  created_at_ms INTEGER NOT NULL
    #|);
    #|CREATE INDEX idx_task_steps_task ON task_steps(task_id, created_at_ms);
  ),
]

///|
fn utf8(s : String) -> Bytes {
  @encoding.encode(UTF8, s)
}

///|
fn unutf8(b : Bytes) -> String {
  let sb = StringBuilder()
  @encoding.decode_to(b[:], sb, encoding=UTF8) catch {
    _ => ()
  }
  sb.to_string()
}

///|
fn finalize_stmt(stmt : @sqlite.Statement) -> Unit {
  stmt.finalize()
}

///|
fn user_version(db : @sqlite.Database) -> Int32 {
  let stmt = db.prepare("PRAGMA user_version")
  guard stmt is Some(stmt) else { return 0 }
  let v = if stmt.step() { stmt.column_int(0) } else { 0 }
  finalize_stmt(stmt)
  v
}

///|
fn set_user_version(db : @sqlite.Database, v : Int32) -> Unit {
  ignore(db.exec("PRAGMA user_version = " + v.to_string()))
}

///|
/// Open (or create) the database and apply pending migrations.
pub fn Storage::open(path : String) -> Storage raise StorageError {
  guard @sqlite.Database::open(path) is Some(db) else { raise OpenFailed }
  let current = user_version(db)
  for v = current + 1; v <= migrations.length(); v = v + 1 {
    let sql = migrations[v - 1]
    ignore(db.begin())
    if db.exec(sql) {
      set_user_version(db, v)
      ignore(db.commit())
    } else {
      ignore(db.rollback())
      db.close()
      raise MigrationFailed(version=v, sql~)
    }
  }
  { db, }
}

///|
pub fn Storage::close(self : Storage) -> Unit {
  self.db.close()
}

///|
fn bind_item(stmt : @sqlite.Statement, item : Item) -> Unit {
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(item.id))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(item.kind.to_text()))))
  ignore(stmt.bind(3, @sqlite.SqlValue::Text(utf8(item.text))))
  ignore(stmt.bind(4, @sqlite.SqlValue::Int64(item.created_at_ms)))
  ignore(stmt.bind(5, @sqlite.SqlValue::Text(utf8(item.metadata))))
}

///|
/// Append one item. The stream is append-only: rows are never edited
/// once finalized, but see `update_text` for the streaming exception.
pub fn Storage::insert(self : Storage, item : Item) -> Unit raise StorageError {
  guard self.db.prepare(
      "INSERT INTO items (id, kind, text, created_at_ms, metadata) VALUES (?, ?, ?, ?, ?)",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare insert")
  }
  bind_item(stmt, item)
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("insert item " + item.id)
  }
}

///|
/// The streaming exception: an in-flight assistant reply grows in place.
/// This is a deliberate, narrow exception to append-only — the alternative
/// (one row per token) pollutes the stream with non-events.
pub fn Storage::update_text(
  self : Storage,
  id : String,
  text : String,
) -> Unit raise StorageError {
  guard self.db.prepare("UPDATE items SET text = ? WHERE id = ?") is Some(stmt) else {
    raise ExecFailed("prepare update")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(text))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(id))))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("update item " + id)
  }
}

///|
fn col_text(stmt : @sqlite.Statement, col : Int32) -> String {
  match stmt.column(col) {
    @sqlite.SqlValue::Text(b) => unutf8(b)
    _ => ""
  }
}

///|
fn col_int64(stmt : @sqlite.Statement, col : Int32) -> Int64 {
  match stmt.column(col) {
    @sqlite.SqlValue::Int64(n) => n
    @sqlite.SqlValue::Int(n) => n.to_int64()
    _ => 0L
  }
}

///|
fn row_to_item(stmt : @sqlite.Statement) -> Item raise StorageError {
  let kind_text = col_text(stmt, 1)
  guard ItemKind::from_text(kind_text) is Some(kind) else {
    raise CorruptRow("unknown kind: " + kind_text)
  }
  {
    id: col_text(stmt, 0),
    kind,
    text: col_text(stmt, 2),
    created_at_ms: col_int64(stmt, 3),
    metadata: col_text(stmt, 4),
  }
}

///|
/// All items in stream order. v2 loads the whole stream into memory —
/// correct at conversation scale, and the projection views need it anyway.
pub fn Storage::all_items(self : Storage) -> Array[Item] raise StorageError {
  guard self.db.prepare(
      "SELECT id, kind, text, created_at_ms, metadata FROM items ORDER BY created_at_ms, rowid",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare select")
  }
  let items : Array[Item] = []
  while stmt.step() {
    items.push(row_to_item(stmt))
  }
  finalize_stmt(stmt)
  items
}

///|
fn hex_lower(b : Bytes) -> String {
  let digits = "0123456789abcdef"
  let sb = StringBuilder()
  for byte in b {
    let v = byte.to_int()
    sb.write_char(digits[(v >> 4) & 0xf].to_int().unsafe_to_char())
    sb.write_char(digits[v & 0xf].to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
/// Generate a UUIDv4-shaped unique id using sqlite's CSPRNG.
/// sqlite is already this layer's hardest dependency; randomblob is
/// documented as cryptographically strong. Format: canonical lowercase
/// uuid with version/variant bits set correctly.
pub fn Storage::gen_id(self : Storage) -> String raise StorageError {
  guard self.db.prepare("SELECT randomblob(16)") is Some(stmt) else {
    raise ExecFailed("prepare randomblob")
  }
  let mut out = ""
  if stmt.step() {
    match stmt.column(0) {
      @sqlite.SqlValue::Blob(b) => {
        let arr = b.to_array()
        // version 4 and variant 10xx per RFC 4122
        if arr.length() == 16 {
          arr[6] = ((arr[6].to_int() & 0x0f) | 0x40).to_byte()
          arr[8] = ((arr[8].to_int() & 0x3f) | 0x80).to_byte()
        }
        let h = hex_lower(Bytes::from_array(arr))
        out = h.substring(start=0, end=8) +
          "-" +
          h.substring(start=8, end=12) +
          "-" +
          h.substring(start=12, end=16) +
          "-" +
          h.substring(start=16, end=20) +
          "-" +
          h.substring(start=20, end=32)
      }
      _ => ()
    }
  }
  finalize_stmt(stmt)
  if out == "" {
    raise ExecFailed("randomblob returned no blob")
  }
  out
}

///|
/// Replace an item's metadata. Metadata is where non-stream facts live —
/// view context, failure records, usage stats. Unlike text it is not
/// streamed, so wholesale replacement is the correct granularity.
pub fn Storage::set_metadata(
  self : Storage,
  id : String,
  metadata : String,
) -> Unit raise StorageError {
  guard self.db.prepare("UPDATE items SET metadata = ? WHERE id = ?")
    is Some(stmt) else {
    raise ExecFailed("prepare set_metadata")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(metadata))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(id))))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("set_metadata " + id)
  }
}

///|
fn bind_nullable_text(
  stmt : @sqlite.Statement,
  idx : Int32,
  value : String?,
) -> Unit {
  match value {
    Some(v) => ignore(stmt.bind(idx, @sqlite.SqlValue::Text(utf8(v))))
    None => ignore(stmt.bind(idx, @sqlite.SqlValue::Null))
  }
}

///|
fn bind_nullable_int64(
  stmt : @sqlite.Statement,
  idx : Int32,
  value : Int64?,
) -> Unit {
  match value {
    Some(v) => ignore(stmt.bind(idx, @sqlite.SqlValue::Int64(v)))
    None => ignore(stmt.bind(idx, @sqlite.SqlValue::Null))
  }
}

///|
fn col_nullable_text(stmt : @sqlite.Statement, col : Int32) -> String? {
  match stmt.column(col) {
    @sqlite.SqlValue::Text(b) => Some(unutf8(b))
    _ => None
  }
}

///|
fn col_nullable_int64(stmt : @sqlite.Statement, col : Int32) -> Int64? {
  match stmt.column(col) {
    @sqlite.SqlValue::Int64(n) => Some(n)
    @sqlite.SqlValue::Int(n) => Some(n.to_int64())
    _ => None
  }
}

///|
pub fn Storage::create_topic(
  self : Storage,
  topic : Topic,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "INSERT INTO topics (id,title,summary,status,created_at_ms,updated_at_ms) VALUES (?,?,?,?,?,?)",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare insert topic")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(topic.id))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(topic.title))))
  ignore(stmt.bind(3, @sqlite.SqlValue::Text(utf8(topic.summary))))
  ignore(stmt.bind(4, @sqlite.SqlValue::Text(utf8(topic.status.to_text()))))
  ignore(stmt.bind(5, @sqlite.SqlValue::Int64(topic.created_at_ms)))
  ignore(stmt.bind(6, @sqlite.SqlValue::Int64(topic.updated_at_ms)))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("insert topic " + topic.id)
  }
}

///|
fn row_to_topic(stmt : @sqlite.Statement) -> Topic raise StorageError {
  guard TopicStatus::from_text(col_text(stmt, 3)) is Some(status) else {
    raise CorruptRow("unknown topic status")
  }
  {
    id: col_text(stmt, 0),
    title: col_text(stmt, 1),
    summary: col_text(stmt, 2),
    status,
    created_at_ms: col_int64(stmt, 4),
    updated_at_ms: col_int64(stmt, 5),
  }
}

///|
pub fn Storage::list_topics(self : Storage) -> Array[Topic] raise StorageError {
  guard self.db.prepare(
      "SELECT id,title,summary,status,created_at_ms,updated_at_ms FROM topics ORDER BY updated_at_ms DESC",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare list topics")
  }
  let out : Array[Topic] = []
  while stmt.step() {
    out.push(row_to_topic(stmt))
  }
  finalize_stmt(stmt)
  out
}

///|
pub fn Storage::update_topic_status(
  self : Storage,
  id : String,
  status : TopicStatus,
  updated_at_ms : Int64,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "UPDATE topics SET status=?, updated_at_ms=? WHERE id=?",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare update topic")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(status.to_text()))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Int64(updated_at_ms)))
  ignore(stmt.bind(3, @sqlite.SqlValue::Text(utf8(id))))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("update topic " + id)
  }
}

///|

///|
pub fn Storage::update_topic_text(
  self : Storage,
  topic : Topic,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "UPDATE topics SET title=?, summary=?, updated_at_ms=? WHERE id=?",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare update topic text")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(topic.title))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(topic.summary))))
  ignore(stmt.bind(3, @sqlite.SqlValue::Int64(topic.updated_at_ms)))
  ignore(stmt.bind(4, @sqlite.SqlValue::Text(utf8(topic.id))))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("update topic " + topic.id)
  }
}

///|
pub fn Storage::add_topic_range(
  self : Storage,
  range : TopicRange,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "INSERT INTO topic_ranges (id,topic_id,start_item_id,end_item_id,position) VALUES (?,?,?,?,?)",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare insert topic range")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(range.id))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(range.topic_id))))
  ignore(stmt.bind(3, @sqlite.SqlValue::Text(utf8(range.start_item_id))))
  ignore(stmt.bind(4, @sqlite.SqlValue::Text(utf8(range.end_item_id))))
  ignore(stmt.bind(5, @sqlite.SqlValue::Int(range.position)))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("insert topic range " + range.id)
  }
}

///|
pub fn Storage::topic_ranges(
  self : Storage,
  topic_id : String,
) -> Array[TopicRange] raise StorageError {
  guard self.db.prepare(
      "SELECT id,topic_id,start_item_id,end_item_id,position FROM topic_ranges WHERE topic_id=? ORDER BY position",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare topic ranges")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(topic_id))))
  let out : Array[TopicRange] = []
  while stmt.step() {
    out.push({
      id: col_text(stmt, 0),
      topic_id: col_text(stmt, 1),
      start_item_id: col_text(stmt, 2),
      end_item_id: col_text(stmt, 3),
      position: col_int64(stmt, 4).to_int(),
    })
  }
  finalize_stmt(stmt)
  out
}

///|
fn exec_bound(
  db : @sqlite.Database,
  sql : String,
  binds : Array[(Int32, @sqlite.SqlValue)],
  label : String,
) -> Unit raise StorageError {
  guard db.prepare(sql) is Some(stmt) else {
    raise ExecFailed("prepare " + label)
  }
  for pair in binds {
    ignore(stmt.bind(pair.0, pair.1))
  }
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed(label)
  }
}

///|
fn storage_item_position(items : Array[Item], id : String) -> Int32 {
  for i, item in items {
    if item.id == id {
      return i
    }
  }
  -1
}

///|
/// Merge one topic into another as storage facts: ranges, tasks, outputs and
/// search rows move to the surviving topic, then the source row disappears.
/// The caller owns semantic validation and reindexing the surviving topic.
pub fn Storage::merge_topic(
  self : Storage,
  source_id : String,
  target_id : String,
  updated_at_ms : Int64,
) -> Unit raise StorageError {
  if !self.db.exec("BEGIN IMMEDIATE") {
    raise ExecFailed("begin merge topic")
  }
  try {
    exec_bound(
      self.db,
      "UPDATE topic_ranges SET topic_id=? WHERE topic_id=?",
      [
        (1, @sqlite.SqlValue::Text(utf8(target_id))),
        (2, @sqlite.SqlValue::Text(utf8(source_id))),
      ],
      "move topic ranges",
    )
    exec_bound(
      self.db,
      "UPDATE tasks SET topic_id=? WHERE topic_id=?",
      [
        (1, @sqlite.SqlValue::Text(utf8(target_id))),
        (2, @sqlite.SqlValue::Text(utf8(source_id))),
      ],
      "move topic tasks",
    )
    exec_bound(
      self.db,
      "UPDATE outputs SET topic_id=? WHERE topic_id=?",
      [
        (1, @sqlite.SqlValue::Text(utf8(target_id))),
        (2, @sqlite.SqlValue::Text(utf8(source_id))),
      ],
      "move topic outputs",
    )
    exec_bound(
      self.db,
      "UPDATE search_document SET topic_id=? WHERE topic_id=?",
      [
        (1, @sqlite.SqlValue::Text(utf8(target_id))),
        (2, @sqlite.SqlValue::Text(utf8(source_id))),
      ],
      "move topic search rows",
    )
    exec_bound(
      self.db,
      "DELETE FROM search_document WHERE type='topic' AND ref_id=?",
      [(1, @sqlite.SqlValue::Text(utf8(source_id)))],
      "delete source topic search row",
    )
    exec_bound(
      self.db,
      "DELETE FROM topics WHERE id=?",
      [(1, @sqlite.SqlValue::Text(utf8(source_id)))],
      "delete source topic",
    )
    exec_bound(
      self.db,
      "UPDATE topics SET updated_at_ms=? WHERE id=?",
      [
        (1, @sqlite.SqlValue::Int64(updated_at_ms)),
        (2, @sqlite.SqlValue::Text(utf8(target_id))),
      ],
      "touch target topic",
    )
    // Range positions are per-topic ordinals. After moving two sets together,
    // rewrite them in stream order so detail projection remains chronological.
    let ranges = self.topic_ranges(target_id)
    let items = self.all_items()
    ranges.sort_by(fn(a, b) {
      storage_item_position(items, a.start_item_id) -
      storage_item_position(items, b.start_item_id)
    })
    for index, range in ranges {
      exec_bound(
        self.db,
        "UPDATE topic_ranges SET position=? WHERE id=?",
        [
          (1, @sqlite.SqlValue::Int(index)),
          (2, @sqlite.SqlValue::Text(utf8(range.id))),
        ],
        "rewrite topic range position",
      )
    }
    if !self.db.exec("COMMIT") {
      raise ExecFailed("commit merge topic")
    }
  } catch {
    e => {
      ignore(self.db.exec("ROLLBACK"))
      raise e
    }
  }
}

///|
pub fn Storage::create_task(
  self : Storage,
  task : Task,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "INSERT INTO tasks (id,topic_id,parent_task_id,title,goal,status,workspace_path,created_at_ms,started_at_ms,finished_at_ms) VALUES (?,?,?,?,?,?,?,?,?,?)",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare insert task")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(task.id))))
  bind_nullable_text(stmt, 2, task.topic_id)
  bind_nullable_text(stmt, 3, task.parent_task_id)
  ignore(stmt.bind(4, @sqlite.SqlValue::Text(utf8(task.title))))
  ignore(stmt.bind(5, @sqlite.SqlValue::Text(utf8(task.goal))))
  ignore(stmt.bind(6, @sqlite.SqlValue::Text(utf8(task.status.to_text()))))
  ignore(stmt.bind(7, @sqlite.SqlValue::Text(utf8(task.workspace_path))))
  ignore(stmt.bind(8, @sqlite.SqlValue::Int64(task.created_at_ms)))
  bind_nullable_int64(stmt, 9, task.started_at_ms)
  bind_nullable_int64(stmt, 10, task.finished_at_ms)
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("insert task " + task.id)
  }
}

///|
fn row_to_task(stmt : @sqlite.Statement) -> Task raise StorageError {
  guard TaskStatus::from_text(col_text(stmt, 5)) is Some(status) else {
    raise CorruptRow("unknown task status")
  }
  {
    id: col_text(stmt, 0),
    topic_id: col_nullable_text(stmt, 1),
    parent_task_id: col_nullable_text(stmt, 2),
    title: col_text(stmt, 3),
    goal: col_text(stmt, 4),
    status,
    workspace_path: col_text(stmt, 6),
    created_at_ms: col_int64(stmt, 7),
    started_at_ms: col_nullable_int64(stmt, 8),
    finished_at_ms: col_nullable_int64(stmt, 9),
  }
}

///|
pub fn Storage::list_tasks(self : Storage) -> Array[Task] raise StorageError {
  guard self.db.prepare(
      "SELECT id,topic_id,parent_task_id,title,goal,status,workspace_path,created_at_ms,started_at_ms,finished_at_ms FROM tasks ORDER BY created_at_ms DESC",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare list tasks")
  }
  let out : Array[Task] = []
  while stmt.step() {
    out.push(row_to_task(stmt))
  }
  finalize_stmt(stmt)
  out
}

///|
pub fn Storage::update_task_status(
  self : Storage,
  id : String,
  status : TaskStatus,
  started_at_ms : Int64?,
  finished_at_ms : Int64?,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "UPDATE tasks SET status=?, started_at_ms=COALESCE(?,started_at_ms), finished_at_ms=? WHERE id=?",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare update task")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(status.to_text()))))
  bind_nullable_int64(stmt, 2, started_at_ms)
  bind_nullable_int64(stmt, 3, finished_at_ms)
  ignore(stmt.bind(4, @sqlite.SqlValue::Text(utf8(id))))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("update task " + id)
  }
}

///|
pub fn Storage::requeue_task(
  self : Storage,
  id : String,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "UPDATE tasks SET status='queued', started_at_ms=NULL, finished_at_ms=NULL WHERE id=?",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare requeue task")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(id))))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("requeue task " + id)
  }
}

///|
pub fn Storage::get_task(
  self : Storage,
  id : String,
) -> Task? raise StorageError {
  guard self.db.prepare(
      "SELECT id,topic_id,parent_task_id,title,goal,status,workspace_path,created_at_ms,started_at_ms,finished_at_ms FROM tasks WHERE id=?",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare get task")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(id))))
  let out = if stmt.step() { Some(row_to_task(stmt)) } else { None }
  finalize_stmt(stmt)
  out
}

///|
pub fn Storage::insert_task_step(
  self : Storage,
  step : TaskStep,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "INSERT INTO task_steps (id,task_id,kind,text,created_at_ms) VALUES (?,?,?,?,?)",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare insert task step")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(step.id))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(step.task_id))))
  ignore(stmt.bind(3, @sqlite.SqlValue::Text(utf8(step.kind))))
  ignore(stmt.bind(4, @sqlite.SqlValue::Text(utf8(step.text))))
  ignore(stmt.bind(5, @sqlite.SqlValue::Int64(step.created_at_ms)))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("insert task step " + step.id)
  }
}

///|
pub fn Storage::list_task_steps(
  self : Storage,
  task_id : String,
) -> Array[TaskStep] raise StorageError {
  guard self.db.prepare(
      "SELECT id,task_id,kind,text,created_at_ms FROM task_steps WHERE task_id=? ORDER BY created_at_ms,rowid",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare list task steps")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(task_id))))
  let out : Array[TaskStep] = []
  while stmt.step() {
    out.push({
      id: col_text(stmt, 0),
      task_id: col_text(stmt, 1),
      kind: col_text(stmt, 2),
      text: col_text(stmt, 3),
      created_at_ms: col_int64(stmt, 4),
    })
  }
  finalize_stmt(stmt)
  out
}

///|
pub fn Storage::create_output(
  self : Storage,
  output : Output,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "INSERT INTO outputs (id,task_id,topic_id,title,path,kind,created_at_ms) VALUES (?,?,?,?,?,?,?)",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare insert output")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(output.id))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(output.task_id))))
  bind_nullable_text(stmt, 3, output.topic_id)
  ignore(stmt.bind(4, @sqlite.SqlValue::Text(utf8(output.title))))
  ignore(stmt.bind(5, @sqlite.SqlValue::Text(utf8(output.path))))
  ignore(stmt.bind(6, @sqlite.SqlValue::Text(utf8(output.kind))))
  ignore(stmt.bind(7, @sqlite.SqlValue::Int64(output.created_at_ms)))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("insert output " + output.id)
  }
}

///|
pub fn Storage::list_outputs(
  self : Storage,
) -> Array[Output] raise StorageError {
  guard self.db.prepare(
      "SELECT id,task_id,topic_id,title,path,kind,created_at_ms FROM outputs ORDER BY created_at_ms DESC",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare list outputs")
  }
  let out : Array[Output] = []
  while stmt.step() {
    out.push({
      id: col_text(stmt, 0),
      task_id: col_text(stmt, 1),
      topic_id: col_nullable_text(stmt, 2),
      title: col_text(stmt, 3),
      path: col_text(stmt, 4),
      kind: col_text(stmt, 5),
      created_at_ms: col_int64(stmt, 6),
    })
  }
  finalize_stmt(stmt)
  out
}

///|
pub fn Storage::insert_brief_revision(
  self : Storage,
  brief : BriefRevision,
) -> Unit raise StorageError {
  guard self.db.prepare(
      "INSERT INTO brief_revisions (id,surface_json,fingerprint,created_at_ms) VALUES (?,?,?,?)",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare insert brief")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(brief.id))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(brief.surface_json))))
  ignore(stmt.bind(3, @sqlite.SqlValue::Text(utf8(brief.fingerprint))))
  ignore(stmt.bind(4, @sqlite.SqlValue::Int64(brief.created_at_ms)))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("insert brief " + brief.id)
  }
}

///|
pub fn Storage::latest_brief_revision(
  self : Storage,
) -> BriefRevision? raise StorageError {
  guard self.db.prepare(
      "SELECT id,surface_json,fingerprint,created_at_ms FROM brief_revisions ORDER BY created_at_ms DESC, rowid DESC LIMIT 1",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare latest brief")
  }
  let mut out : BriefRevision? = None
  if stmt.step() {
    out = Some({
      id: col_text(stmt, 0),
      surface_json: col_text(stmt, 1),
      fingerprint: col_text(stmt, 2),
      created_at_ms: col_int64(stmt, 3),
    })
  }
  finalize_stmt(stmt)
  out
}

///|
pub fn Storage::index_search_document(
  self : Storage,
  hit : SearchHit,
) -> Unit raise StorageError {
  guard self.db.prepare("DELETE FROM search_document WHERE type=? AND ref_id=?")
    is Some(delstmt) else {
    raise ExecFailed("prepare delete search document")
  }
  ignore(delstmt.bind(1, @sqlite.SqlValue::Text(utf8(hit.type_))))
  ignore(delstmt.bind(2, @sqlite.SqlValue::Text(utf8(hit.ref_id))))
  ignore(delstmt.execute())
  finalize_stmt(delstmt)
  guard self.db.prepare(
      "INSERT INTO search_document (type,ref_id,title,body,topic_id,task_id,created_at_ms) VALUES (?,?,?,?,?,?,?)",
    )
    is Some(stmt) else {
    raise ExecFailed("prepare insert search document")
  }
  ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(hit.type_))))
  ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(hit.ref_id))))
  ignore(stmt.bind(3, @sqlite.SqlValue::Text(utf8(hit.title))))
  ignore(stmt.bind(4, @sqlite.SqlValue::Text(utf8(hit.body))))
  bind_nullable_text(stmt, 5, hit.topic_id)
  bind_nullable_text(stmt, 6, hit.task_id)
  ignore(stmt.bind(7, @sqlite.SqlValue::Int64(hit.created_at_ms)))
  let ok = stmt.execute()
  finalize_stmt(stmt)
  if !ok {
    raise ExecFailed("insert search document " + hit.ref_id)
  }
}

///|
fn fts_phrase(query : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  for c in query {
    if c == '"' {
      sb.write_char('"')
    }
    sb.write_char(c)
  }
  sb.write_char('"')
  sb.to_string()
}

///|
pub fn Storage::search(
  self : Storage,
  query : String,
  limit : Int32,
) -> Array[SearchHit] raise StorageError {
  let trimmed = query.trim(chars=" \t\r\n").to_string()
  let use_like = trimmed.length() < 3
  let sql = if use_like {
    "SELECT type,ref_id,title,body,topic_id,task_id,created_at_ms FROM search_document WHERE title LIKE ? OR body LIKE ? LIMIT ?"
  } else {
    "SELECT type,ref_id,title,body,topic_id,task_id,created_at_ms FROM search_document WHERE search_document MATCH ? ORDER BY rank LIMIT ?"
  }
  guard self.db.prepare(sql) is Some(stmt) else {
    raise ExecFailed("prepare search")
  }
  if use_like {
    let pattern = "%" + trimmed + "%"
    ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(pattern))))
    ignore(stmt.bind(2, @sqlite.SqlValue::Text(utf8(pattern))))
    ignore(stmt.bind(3, @sqlite.SqlValue::Int(limit)))
  } else {
    ignore(stmt.bind(1, @sqlite.SqlValue::Text(utf8(fts_phrase(trimmed)))))
    ignore(stmt.bind(2, @sqlite.SqlValue::Int(limit)))
  }
  let out : Array[SearchHit] = []
  while stmt.step() {
    out.push({
      type_: col_text(stmt, 0),
      ref_id: col_text(stmt, 1),
      title: col_text(stmt, 2),
      body: col_text(stmt, 3),
      topic_id: col_nullable_text(stmt, 4),
      task_id: col_nullable_text(stmt, 5),
      created_at_ms: col_int64(stmt, 6),
    })
  }
  finalize_stmt(stmt)
  out
}
