import Foundation
import SQLite3

/// Wei 的 SQLite 存储：任务、对话、步骤、工作集。
///
/// 设计约束（见 docs/mvp-store-task.md）：
/// - 单个连接 + NSLock + FULLMUTEX，所有公开方法线程安全。
/// - 工作集存在 context_revision，数据库是唯一权威；不自动写文件，界面按需导出 CONTEXT.md。
/// - 迁移只发生在「库为空且旧 mvp-state.json 还在」时，导入后把旧文件改名 .migrated。
final class SQLiteStore: @unchecked Sendable {
  enum StoreError: Error, CustomStringConvertible {
    case openFailed(String, String)
    case sqlFailed(String, String)
    case notFound(String)

    var description: String {
      switch self {
      case let .openFailed(path, reason): return "打不开数据库（\(path)）：\(reason)"
      case let .sqlFailed(reason, sql): return "数据库执行失败：\(reason) — \(sql)"
      case let .notFound(id): return "数据库里找不到：\(id)"
      }
    }
  }

  let path: URL
  private let db: OpaquePointer?
  private let lock = NSLock()

  // MARK: - 打开

  init(path: URL) throws {
    self.path = path
    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    guard sqlite3_open_v2(path.path, &handle, flags, nil) == SQLITE_OK else {
      let reason = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no handle"
      if let handle { sqlite3_close_v2(handle) }
      throw StoreError.openFailed(path.path, reason)
    }
    db = handle
    sqlite3_busy_timeout(handle, 5_000)
    try execute("PRAGMA journal_mode=WAL")
    try execute("PRAGMA busy_timeout=5000")
    try execute("PRAGMA foreign_keys=ON")
    try execute("PRAGMA synchronous=NORMAL")
    try createSchema()
    migrateLegacyJSONIfNeeded()
  }

  deinit { sqlite3_close_v2(db) }

  private func createSchema() throws {
    try execute("""
      CREATE TABLE IF NOT EXISTS item(
        id TEXT PRIMARY KEY, kind TEXT, text TEXT, task_id TEXT,
        created_at REAL, position INTEGER)
      """)
    try execute("""
      CREATE TABLE IF NOT EXISTS task(
        id TEXT PRIMARY KEY, title TEXT, brief TEXT, status TEXT,
        text TEXT DEFAULT '', error TEXT, folder_path TEXT,
        created_at REAL, started_at REAL, finished_at REAL, position INTEGER)
      """)
    try execute("""
      CREATE TABLE IF NOT EXISTS task_step(
        id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT,
        line TEXT, position INTEGER)
      """)
    try execute("""
      CREATE TABLE IF NOT EXISTS context_revision(
        id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT,
        markdown TEXT, created_at REAL)
      """)
    try execute("CREATE INDEX IF NOT EXISTS idx_item_position ON item(position)")
    try execute("CREATE INDEX IF NOT EXISTS idx_task_position ON task(position)")
    try execute("CREATE INDEX IF NOT EXISTS idx_step_task_position ON task_step(task_id, position)")
    try execute("CREATE INDEX IF NOT EXISTS idx_context_task_id ON context_revision(task_id, id)")
    try execute("""
      CREATE TABLE IF NOT EXISTS brief_cache(
        cell_id TEXT PRIMARY KEY, code_hash TEXT, fingerprint TEXT,
        deps_json TEXT, node_json TEXT, data_json TEXT, updated_at REAL)
      """)
    try execute("""
      CREATE TABLE IF NOT EXISTS topic(
        id TEXT PRIMARY KEY, title TEXT, summary TEXT,
        created_at REAL, updated_at REAL)
      """)
    try execute("""
      CREATE TABLE IF NOT EXISTS topic_range(
        id INTEGER PRIMARY KEY AUTOINCREMENT, topic_id TEXT,
        start_index INTEGER, end_index INTEGER, position INTEGER,
        start_item_id TEXT, end_item_id TEXT)
      """)
    try execute("CREATE INDEX IF NOT EXISTS idx_topic_range_topic ON topic_range(topic_id, position)")
    try execute("""
      CREATE TABLE IF NOT EXISTS output(
        id TEXT PRIMARY KEY, task_id TEXT, topic_id TEXT,
        title TEXT, path TEXT, kind TEXT, created_at REAL)
      """)
    try execute("CREATE INDEX IF NOT EXISTS idx_output_task ON output(task_id)")
    // 轻量迁移：老库补列，不重建表。
    try ensureColumn(table: "task", column: "topic_id", type: "TEXT")
    try ensureColumn(table: "item", column: "context", type: "TEXT")
    try ensureColumn(table: "topic", column: "is_archived", type: "INTEGER DEFAULT 0")
    try ensureColumn(table: "topic", column: "compacted_summary", type: "TEXT DEFAULT ''")
    // 话题区间从「数组下标」改成「item id」：下标会在启动过滤空 assistant 占位后漂移。
    try ensureColumn(table: "topic_range", column: "start_item_id", type: "TEXT")
    try ensureColumn(table: "topic_range", column: "end_item_id", type: "TEXT")
    // FTS5 不可用时静默跳过，搜索会退回内存扫描。
    try? execute("""
      CREATE TABLE IF NOT EXISTS search_doc(
        id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT, ref_id TEXT,
        title TEXT, body TEXT, created_at REAL, UNIQUE(type, ref_id))
      """)
    try? execute("CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5(title, body, type UNINDEXED, ref_id UNINDEXED, content='search_doc', content_rowid='id')")
  }

  private func ensureColumn(table: String, column: String, type: String) throws {
    let statement = try prepareLocked("PRAGMA table_info(" + table + ")")
    defer { sqlite3_finalize(statement) }
    var exists = false
    while sqlite3_step(statement) == SQLITE_ROW {
      if columnText(statement, 1) == column { exists = true; break }
    }
    if !exists {
      try execute("ALTER TABLE " + table + " ADD COLUMN " + column + " " + type)
    }
  }

  // MARK: - 读

  /// 按 position 排序读出全部记录；steps 按 position 聚合回各自的任务。
  func load() throws -> (items: [TimelineItem], tasks: [TaskRecord]) {
    lock.lock(); defer { lock.unlock() }
    let items = try loadItemsLocked()
    var tasks = try loadTasksLocked()
    let steps = try loadStepsLocked()
    for index in tasks.indices {
      tasks[index].steps = steps[tasks[index].id] ?? []
    }
    return (items, tasks)
  }

  private func loadItemsLocked() throws -> [TimelineItem] {
    let statement = try prepareLocked("SELECT id, kind, text, task_id, created_at, context"
                                      + " FROM item ORDER BY position, rowid")
    defer { sqlite3_finalize(statement) }
    var result: [TimelineItem] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let id = columnText(statement, 0),
            let kindText = columnText(statement, 1),
            let kind = TimelineItem.Kind(rawValue: kindText),
            let text = columnText(statement, 2) else { continue }
      let taskID = columnText(statement, 3)
      let date = Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))
      result.append(TimelineItem(id: id, kind: kind, text: text, taskID: taskID, date: date,
                                 context: columnText(statement, 5)))
    }
    return result
  }

  private func loadTasksLocked() throws -> [TaskRecord] {
    let statement = try prepareLocked("SELECT id, title, brief, status, text, error,"
                                      + " folder_path, created_at, started_at, finished_at, topic_id"
                                      + " FROM task ORDER BY position, rowid")
    defer { sqlite3_finalize(statement) }
    var result: [TaskRecord] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let id = columnText(statement, 0),
            let title = columnText(statement, 1),
            let brief = columnText(statement, 2),
            let statusText = columnText(statement, 3),
            let status = TaskStatus(rawValue: statusText),
            let text = columnText(statement, 4),
            let folder = columnText(statement, 6) else { continue }
      let error = columnText(statement, 5)
      let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 7))
      let startedAt = columnDate(statement, 8)
      let finishedAt = columnDate(statement, 9)
      result.append(TaskRecord(id: id, title: title, brief: brief, status: status,
                               text: text, steps: [], error: error, folderPath: folder,
                               createdAt: createdAt, startedAt: startedAt,
                               finishedAt: finishedAt, topicID: columnText(statement, 10)))
    }
    return result
  }

  private func loadStepsLocked() throws -> [String: [String]] {
    let statement = try prepareLocked("SELECT task_id, line FROM task_step"
                                      + " ORDER BY task_id, position, id")
    defer { sqlite3_finalize(statement) }
    var result: [String: [String]] = [:]
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let taskID = columnText(statement, 0), let line = columnText(statement, 1) else { continue }
      result[taskID, default: []].append(line)
    }
    return result
  }

  // MARK: - 写

  func insertItem(_ item: TimelineItem) throws {
    lock.lock(); defer { lock.unlock() }
    try insertItemLocked(item, position: try nextItemPositionLocked())
  }

  private func insertItemLocked(_ item: TimelineItem, position: Int) throws {
    let statement = try prepareLocked("INSERT INTO item(id, kind, text, task_id, created_at, position, context)"
                                      + " VALUES(?,?,?,?,?,?,?)",
                                      [.text(item.id), .text(item.kind.rawValue), .text(item.text),
                                       item.taskID.map(Value.text) ?? .null,
                                       .real(item.date.timeIntervalSince1970), .int(Int64(position)),
                                       item.context.map(Value.text) ?? .null])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "insert item")
  }

  func updateItemText(id: String, text: String) throws {
    lock.lock(); defer { lock.unlock() }
    try runLocked("UPDATE item SET text=? WHERE id=?", [.text(text), .text(id)], what: id)
  }

  func insertTask(_ task: TaskRecord) throws {
    lock.lock(); defer { lock.unlock() }
    try insertTaskLocked(task, position: try nextTaskPositionLocked())
  }

  /// 一问答两条 item 一次提交：进程在中间退出时不会只留下用户那句话。
  func appendExchange(user: TimelineItem, assistant: TimelineItem) throws {
    lock.lock(); defer { lock.unlock() }
    try execute("BEGIN IMMEDIATE")
    do {
      var position = try nextItemPositionLocked()
      try insertItemLocked(user, position: position)
      position += 1
      try insertItemLocked(assistant, position: position)
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  /// 建任务：任务行 + 卡片 item 一次提交。BRIEF.md 是文件，失败由调用方记日志。
  func createTask(_ task: TaskRecord, card: TimelineItem) throws {
    lock.lock(); defer { lock.unlock() }
    try execute("BEGIN IMMEDIATE")
    do {
      try insertTaskLocked(task, position: try nextTaskPositionLocked())
      try insertItemLocked(card, position: try nextItemPositionLocked())
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  private func insertTaskLocked(_ task: TaskRecord, position: Int) throws {
    let statement = try prepareLocked("""
      INSERT INTO task(id, title, brief, status, text, error, folder_path,
                       created_at, started_at, finished_at, position, topic_id)
      VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
      """, [.text(task.id), .text(task.title), .text(task.brief),
            .text(task.status.rawValue), .text(task.text),
            task.error.map(Value.text) ?? .null, .text(task.folderPath),
            .real(task.createdAt.timeIntervalSince1970),
            task.startedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
            task.finishedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
            .int(Int64(position)), task.topicID.map(Value.text) ?? .null])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "insert task")
  }

  func updateTask(_ task: TaskRecord) throws {
    lock.lock(); defer { lock.unlock() }
    try runLocked("""
      UPDATE task SET title=?, brief=?, status=?, text=?, error=?, folder_path=?,
                      created_at=?, started_at=?, finished_at=?, topic_id=? WHERE id=?
      """, [.text(task.title), .text(task.brief), .text(task.status.rawValue),
            .text(task.text), task.error.map(Value.text) ?? .null, .text(task.folderPath),
            .real(task.createdAt.timeIntervalSince1970),
            task.startedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
            task.finishedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
            task.topicID.map(Value.text) ?? .null,
            .text(task.id)], what: task.id)
  }

  func appendStep(taskID: String, line: String) throws {
    lock.lock(); defer { lock.unlock() }
    try appendStepLocked(taskID: taskID, line: line)
  }

  private func appendStepLocked(taskID: String, line: String) throws {
    let position = try intLocked("SELECT COALESCE(MAX(position) + 1, 0) FROM task_step WHERE task_id=?",
                                 [.text(taskID)])
    let statement = try prepareLocked("INSERT INTO task_step(task_id, line, position) VALUES(?,?,?)",
                                      [.text(taskID), .text(line), .int(Int64(position))])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "append step")
  }

  /// 最新一版工作集。内容与最新 revision 相同就跳过；否则插一条新版本。
  /// 数据库是唯一权威：不自动写 CONTEXT.md；需要文件时从界面导出。
  func saveContext(taskID: String, markdown: String) throws {
    lock.lock(); defer { lock.unlock() }
    if let latest = try? latestContextLocked(taskID: taskID), latest == markdown { return }

    let statement = try prepareLocked("INSERT INTO context_revision(task_id, markdown, created_at)"
                                      + " VALUES(?,?,?)",
                                      [.text(taskID), .text(markdown),
                                       .real(Date().timeIntervalSince1970)])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "save context")
  }

  /// 这个任务的工作集有几版。界面用它显示「第 N 版」。
  func contextRevisionCount(taskID: String) -> Int {
    lock.lock(); defer { lock.unlock() }
    return (try? intLocked("SELECT COUNT(*) FROM context_revision WHERE task_id=?",
                           [.text(taskID)])) ?? 0
  }

  /// 最新 revision；没有 revision 时回退读旧任务文件夹里的 CONTEXT.md（只读兼容，不再写回）。
  func currentContext(taskID: String) -> String {
    lock.lock(); defer { lock.unlock() }
    if let latest = try? latestContextLocked(taskID: taskID), !latest.isEmpty {
      return latest
    }
    guard let folder = (try? folderPathLocked(taskID: taskID)) ?? nil, !folder.isEmpty else { return "" }
    let url = URL(fileURLWithPath: folder).appendingPathComponent("CONTEXT.md")
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
  }

  /// 上次退出时还停在 running / queued 的任务一律标失败，原因写清楚。
  func markUnfinishedFailed() throws {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("UPDATE task SET status=?, error=?, finished_at=?"
                                      + " WHERE status IN (?,?)",
                                      [.text(TaskStatus.failed.rawValue),
                                       .text("上次退出时未完成"),
                                       .real(Date().timeIntervalSince1970),
                                       .text(TaskStatus.running.rawValue),
                                       .text(TaskStatus.queued.rawValue)])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "mark unfinished failed")
  }




  // MARK: - 搜索

  struct SearchRow: Sendable {
    let type: String
    let refID: String
    let title: String
    let body: String
  }

  func rebuildSearch(items: [TimelineItem], topics: [TopicRecord],
                     tasks: [TaskRecord], outputs: [OutputRecord]) throws {
    lock.lock(); defer { lock.unlock() }
    try execute("BEGIN IMMEDIATE")
    do {
      try execute("DELETE FROM search_doc")
      func insert(_ type: String, _ refID: String, _ title: String, _ body: String, _ date: Date) throws {
        let statement = try prepareLocked("INSERT INTO search_doc(type, ref_id, title, body, created_at)"
          + " VALUES(?,?,?,?,?)",
          [.text(type), .text(refID), .text(title), .text(body), .real(date.timeIntervalSince1970)])
        defer { sqlite3_finalize(statement) }
        try stepDoneLocked(statement, "insert search doc")
      }
      for item in items {
        try insert("message", item.id, item.text, item.text, item.date)
      }
      for topic in topics {
        let body = [topic.title, topic.summary, topic.compactedSummary].filter { !$0.isEmpty }.joined(separator: " ")
        try insert("topic", topic.id, topic.title, body, topic.updatedAt)
      }
      for task in tasks {
        try insert("task", task.id, task.title, task.title + " " + task.brief + " " + task.text, task.createdAt)
      }
      for output in outputs {
        try insert("output", output.id, output.title, output.title + " " + output.path, output.createdAt)
      }
      try execute("INSERT INTO search_fts(search_fts) VALUES('rebuild')")
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  func searchFTS(_ query: String) throws -> [SearchRow] {
    let terms = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    guard !terms.isEmpty else { return [] }
    let match = terms.map { "\"" + $0 + "\"" }.joined(separator: " AND ")
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("SELECT type, ref_id, title, body FROM search_fts"
                                      + " WHERE search_fts MATCH ? ORDER BY rank LIMIT 60",
                                      [.text(match)])
    defer { sqlite3_finalize(statement) }
    var rows: [SearchRow] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let type = columnText(statement, 0),
            let refID = columnText(statement, 1),
            let title = columnText(statement, 2),
            let body = columnText(statement, 3) else { continue }
      rows.append(SearchRow(type: type, refID: refID, title: title, body: body))
    }
    return rows
  }

  // MARK: - 产出


  func topicID(forTask taskID: String) -> String? {
    lock.lock(); defer { lock.unlock() }
    guard let statement = try? prepareLocked("SELECT topic_id FROM task WHERE id=?", [.text(taskID)]) else { return nil }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
    return columnText(statement, 0)
  }

  func loadOutputs() throws -> [OutputRecord] {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("SELECT id, task_id, topic_id, title, path, kind, created_at"
                                      + " FROM output ORDER BY created_at DESC, rowid DESC")
    defer { sqlite3_finalize(statement) }
    var result: [OutputRecord] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let id = columnText(statement, 0),
            let taskID = columnText(statement, 1),
            let title = columnText(statement, 3),
            let path = columnText(statement, 4),
            let kind = columnText(statement, 5) else { continue }
      result.append(OutputRecord(
        id: id, taskID: taskID, topicID: columnText(statement, 2),
        title: title, path: path, kind: kind,
        createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
      ))
    }
    return result
  }

  func insertOutput(_ output: OutputRecord) throws {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("""
      INSERT OR REPLACE INTO output(id, task_id, topic_id, title, path, kind, created_at)
      VALUES(?,?,?,?,?,?,?)
      """, [.text(output.id), .text(output.taskID),
            output.topicID.map(Value.text) ?? .null,
            .text(output.title), .text(output.path), .text(output.kind),
            .real(output.createdAt.timeIntervalSince1970)])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "insert output")
  }

  func deleteOutputs(taskID: String) throws {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("DELETE FROM output WHERE task_id=?", [.text(taskID)])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "delete outputs")
  }

  // MARK: - 话题

  /// 读话题。老库的 topic_range 只有数组下标：用 `itemIDs`（调用方过滤后的 items 顺序）
  /// 换算成 item id，并返回 `migrated = true` 让调用方写回，避免每次启动都重算。
  /// 下标越界的区间直接丢弃（对应的消息已经不在 items 里）。
  func loadTopics(itemIDs: [String]) throws -> (topics: [TopicRecord], migrated: Bool) {
    lock.lock(); defer { lock.unlock() }
    let rangeStatement = try prepareLocked("SELECT topic_id, start_index, end_index, start_item_id, end_item_id"
                                           + " FROM topic_range ORDER BY topic_id, position, id")
    defer { sqlite3_finalize(rangeStatement) }
    var ranges: [String: [TopicRange]] = [:]
    var migrated = false
    while sqlite3_step(rangeStatement) == SQLITE_ROW {
      guard let topicID = columnText(rangeStatement, 0) else { continue }
      let startIndex = Int(sqlite3_column_int64(rangeStatement, 1))
      let endIndex = Int(sqlite3_column_int64(rangeStatement, 2))
      let startID = columnText(rangeStatement, 3)
      let endID = columnText(rangeStatement, 4)
      if let startID, let endID, !startID.isEmpty, !endID.isEmpty {
        ranges[topicID, default: []].append(TopicRange(startID: startID, endID: endID))
      } else if itemIDs.indices.contains(startIndex), itemIDs.indices.contains(endIndex),
                startIndex <= endIndex {
        ranges[topicID, default: []].append(
          TopicRange(startID: itemIDs[startIndex], endID: itemIDs[endIndex])
        )
        migrated = true
      } else {
        migrated = true
      }
    }

    let statement = try prepareLocked("SELECT id, title, summary, created_at, updated_at, is_archived, compacted_summary"
                                      + " FROM topic ORDER BY is_archived ASC, updated_at DESC, rowid DESC")
    defer { sqlite3_finalize(statement) }
    var result: [TopicRecord] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let id = columnText(statement, 0),
            let title = columnText(statement, 1) else { continue }
      let isArchived = sqlite3_column_int64(statement, 5) != 0
      let compacted = columnText(statement, 6) ?? ""
      result.append(TopicRecord(
        id: id,
        title: title,
        summary: columnText(statement, 2) ?? "",
        ranges: ranges[id] ?? [],
        createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
        updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
        isArchived: isArchived,
        compactedSummary: compacted
      ))
    }
    return (result, migrated)
  }

  func replaceTopics(_ topics: [TopicRecord]) throws {
    lock.lock(); defer { lock.unlock() }
    try execute("BEGIN IMMEDIATE")
    do {
      try replaceTopicsLocked(topics)
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  /// 话题快照 + 归属变更一次提交：整理中途崩溃不会留下指向已删话题的 topicID。
  func applyTopicSnapshot(
    topics: [TopicRecord],
    taskTopics: [String: String?],
    outputTopics: [String: String?]
  ) throws {
    lock.lock(); defer { lock.unlock() }
    try execute("BEGIN IMMEDIATE")
    do {
      try replaceTopicsLocked(topics)
      for (taskID, topicID) in taskTopics {
        let statement = try prepareLocked(
          "UPDATE task SET topic_id = ? WHERE id = ?",
          [topicID.map(Value.text) ?? .null, .text(taskID)]
        )
        defer { sqlite3_finalize(statement) }
        try stepDoneLocked(statement, "assign task topic")
      }
      for (outputID, topicID) in outputTopics {
        let statement = try prepareLocked(
          "UPDATE output SET topic_id = ? WHERE id = ?",
          [topicID.map(Value.text) ?? .null, .text(outputID)]
        )
        defer { sqlite3_finalize(statement) }
        try stepDoneLocked(statement, "assign output topic")
      }
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  private func replaceTopicsLocked(_ topics: [TopicRecord]) throws {
      try execute("DELETE FROM topic_range")
      try execute("DELETE FROM topic")
      for topic in topics {
        let statement = try prepareLocked("INSERT INTO topic(id, title, summary, created_at, updated_at, is_archived, compacted_summary)"
          + " VALUES(?,?,?,?,?,?,?)",
          [.text(topic.id), .text(topic.title), .text(topic.summary),
           .real(topic.createdAt.timeIntervalSince1970),
           .real(topic.updatedAt.timeIntervalSince1970),
           .int(topic.isArchived ? 1 : 0),
           .text(topic.compactedSummary)])
        defer { sqlite3_finalize(statement) }
        try stepDoneLocked(statement, "insert topic")
        for (position, range) in topic.ranges.enumerated() {
          // 只写 item id；start_index/end_index 留给老版本读，留空即可。
          let rangeStatement = try prepareLocked(
            "INSERT INTO topic_range(topic_id, position, start_item_id, end_item_id)"
              + " VALUES(?,?,?,?)",
            [.text(topic.id), .int(Int64(position)),
             .text(range.startID), .text(range.endID)]
          )
          defer { sqlite3_finalize(rangeStatement) }
          try stepDoneLocked(rangeStatement, "insert topic range")
        }
      }
  }

  func updateTopic(_ topic: TopicRecord) throws {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked(
      "UPDATE topic SET title = ?, summary = ?, updated_at = ?, is_archived = ?, compacted_summary = ? WHERE id = ?",
      [.text(topic.title), .text(topic.summary), .real(topic.updatedAt.timeIntervalSince1970),
       .int(topic.isArchived ? 1 : 0), .text(topic.compactedSummary), .text(topic.id)]
    )
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "update topic")
    // UPDATE 影响 0 行时 sqlite3_step 仍是 DONE：不校验就会「成功」写进不存在的行。
    if sqlite3_changes(db) == 0 {
      throw StoreError.notFound("topic " + topic.id)
    }
  }

  // MARK: - 简报缓存

  func loadBriefCache() throws -> [String: BriefCacheEntry] {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("SELECT cell_id, code_hash, fingerprint, deps_json, node_json, data_json, updated_at FROM brief_cache")
    defer { sqlite3_finalize(statement) }
    var result: [String: BriefCacheEntry] = [:]
    let decoder = JSONDecoder()
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let cellID = columnText(statement, 0),
            let codeHash = columnText(statement, 1),
            let fingerprint = columnText(statement, 2),
            let depsJSON = columnText(statement, 3),
            let nodeJSON = columnText(statement, 4),
            let depsData = depsJSON.data(using: .utf8),
            let deps = try? decoder.decode([String].self, from: depsData) else { continue }
      let entry = BriefCacheEntry(
        cellID: cellID,
        codeHash: codeHash,
        fingerprint: fingerprint,
        deps: deps,
        nodeJSON: nodeJSON,
        dataJSON: columnText(statement, 5),
        updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
      )
      result[cellID] = entry
    }
    return result
  }

  func saveBriefCache(_ entries: [BriefCacheEntry]) throws {
    guard !entries.isEmpty else { return }
    lock.lock(); defer { lock.unlock() }
    try execute("BEGIN IMMEDIATE")
    do {
      let encoder = JSONEncoder()
      for entry in entries {
        let depsJSON = (try? encoder.encode(entry.deps))
          .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let statement = try prepareLocked("INSERT OR REPLACE INTO brief_cache"
          + "(cell_id, code_hash, fingerprint, deps_json, node_json, data_json, updated_at)"
          + " VALUES(?,?,?,?,?,?,?)",
          [.text(entry.cellID), .text(entry.codeHash), .text(entry.fingerprint),
           .text(depsJSON), .text(entry.nodeJSON),
           entry.dataJSON.map { .text($0) } ?? .null,
           .real(entry.updatedAt.timeIntervalSince1970)])
        defer { sqlite3_finalize(statement) }
        try stepDoneLocked(statement, "save brief cache")
      }
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  func clearBriefCache() throws {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("DELETE FROM brief_cache")
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "clear brief cache")
  }

  // MARK: - 旧数据迁移

  /// 旧版本的整份 JSON：只在库为空时导入一次，导入成功后把文件改名 .migrated。
  private struct LegacyState: Codable {
    var items: [TimelineItem]
    var tasks: [TaskRecord]
  }

  private func migrateLegacyJSONIfNeeded() {
    lock.lock(); defer { lock.unlock() }
    let itemCount = (try? intLocked("SELECT COUNT(*) FROM item")) ?? -1
    let taskCount = (try? intLocked("SELECT COUNT(*) FROM task")) ?? -1
    guard itemCount == 0, taskCount == 0 else { return }

    let legacy = path.deletingLastPathComponent().appendingPathComponent("mvp-state.json")
    guard FileManager.default.fileExists(atPath: legacy.path),
          let data = try? Data(contentsOf: legacy),
          let state = try? JSONDecoder().decode(LegacyState.self, from: data) else { return }

    do {
      try execute("BEGIN IMMEDIATE")
      for (position, item) in state.items.enumerated() {
        try insertItemLocked(item, position: position)
      }
      for (position, task) in state.tasks.enumerated() {
        try insertTaskLocked(task, position: position)
        for line in task.steps {
          try appendStepLocked(taskID: task.id, line: line)
        }
      }
      try execute("COMMIT")
      try? FileManager.default.moveItem(at: legacy,
                                        to: legacy.appendingPathExtension("migrated"))
    } catch {
      _ = try? execute("ROLLBACK")
    }
  }

  // MARK: - SQLite plumbing（调用方持锁）

  private enum Value {
    case text(String)
    case real(Double)
    case int(Int64)
    case null
  }

  private func execute(_ sql: String) throws {
    var message: UnsafeMutablePointer<CChar>?
    guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
      let reason = message.map { String(cString: $0) } ?? "unknown"
      sqlite3_free(message)
      throw StoreError.sqlFailed(reason, sql)
    }
  }

  private func prepareLocked(_ sql: String, _ values: [Value] = []) throws -> OpaquePointer {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
          let statement else {
      throw StoreError.sqlFailed(String(cString: sqlite3_errmsg(db)), sql)
    }
    for (offset, value) in values.enumerated() {
      let index = Int32(offset + 1)
      switch value {
      case let .text(text): sqlite3_bind_text(statement, index, text, -1, SQLITE_TRANSIENT)
      case let .real(number): sqlite3_bind_double(statement, index, number)
      case let .int(number): sqlite3_bind_int64(statement, index, number)
      case .null: sqlite3_bind_null(statement, index)
      }
    }
    return statement
  }

  private func stepDoneLocked(_ statement: OpaquePointer, _ what: String) throws {
    guard sqlite3_step(statement) == SQLITE_DONE else {
      throw StoreError.sqlFailed(String(cString: sqlite3_errmsg(db)), what)
    }
  }

  @discardableResult
  private func runLocked(_ sql: String, _ values: [Value], what: String) throws -> Int {
    let statement = try prepareLocked(sql, values)
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, what)
    let changes = Int(sqlite3_changes(db))
    if changes == 0 { throw StoreError.notFound(what) }
    return changes
  }

  private func intLocked(_ sql: String, _ values: [Value] = []) throws -> Int {
    let statement = try prepareLocked(sql, values)
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
    return Int(sqlite3_column_int64(statement, 0))
  }

  private func nextItemPositionLocked() throws -> Int {
    try intLocked("SELECT COALESCE(MAX(position) + 1, 0) FROM item")
  }

  private func nextTaskPositionLocked() throws -> Int {
    try intLocked("SELECT COALESCE(MAX(position) + 1, 0) FROM task")
  }

  private func latestContextLocked(taskID: String) throws -> String? {
    let statement = try prepareLocked("SELECT markdown FROM context_revision"
                                      + " WHERE task_id=? ORDER BY id DESC LIMIT 1",
                                      [.text(taskID)])
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
    return columnText(statement, 0)
  }

  private func folderPathLocked(taskID: String) throws -> String? {
    let statement = try prepareLocked("SELECT folder_path FROM task WHERE id=?", [.text(taskID)])
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
    return columnText(statement, 0)
  }

  private func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
    guard sqlite3_column_type(statement, index) != SQLITE_NULL,
          let raw = sqlite3_column_text(statement, index) else { return nil }
    return String(cString: raw)
  }

  private func columnDate(_ statement: OpaquePointer, _ index: Int32) -> Date? {
    guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
    return Date(timeIntervalSince1970: sqlite3_column_double(statement, index))
  }
}

/// SQLITE_TRANSIENT：让 SQLite 复制字符串，而不是等我们释放。
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
