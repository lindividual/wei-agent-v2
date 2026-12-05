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
let retained_statements : Array[@sqlite.Statement] = []

///|
// Work around daqing/sqlite native opaque-pointer ownership: dropping the
// Statement wrapper makes MoonBit treat the sqlite3_stmt allocation as a
// MoonBit object. Retain wrappers after explicit finalization until the
// dependency is fixed/vendored.
fn finalize_stmt(stmt : @sqlite.Statement) -> Unit {
  stmt.finalize()
  retained_statements.push(stmt)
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
