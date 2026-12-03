import Foundation
import os
import SQLite3

/// Wei 的 SQLite 存储：任务、对话、步骤、工作集。
///
/// 设计约束（见 docs/mvp-store-task.md）：
/// - 单个连接 + NSLock + FULLMUTEX，所有公开方法线程安全。
/// - 工作集存在 context_revision，数据库是唯一权威；不自动写文件，界面按需导出 CONTEXT.md。
/// - 迁移只发生在「库为空且旧 mvp-state.json 还在」时，导入后把旧文件改名 .migrated。
final class SQLiteStore: @unchecked Sendable {
  private let log = Logger(subsystem: "dev.wei.app", category: "sqlite")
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

  /// 搜索索引是否可用：触发器已建好、索引已迁移时才算可用。
  /// 不可用时 search 抛错，调用方退回内存扫描。
  private var searchIndexReady = false
  /// FTS5 trigram 是否可用。不可用时 search_doc 的只读 LIKE 扫描兜底。
  private var searchFTSUsable = false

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
    // remember 工具留下的原始记忆；编译器沉淀进记忆库页面后标 consumed_at。
    try execute("""
      CREATE TABLE IF NOT EXISTS memory(
        id TEXT PRIMARY KEY, text TEXT, source TEXT,
        created_at REAL, consumed_at REAL)
      """)
    // 任务 journal：关键决策点的结构化记录，task_step 是给人看的步骤流，
    // 这个是给「这任务进行到哪了」做审计的。
    try execute("""
      CREATE TABLE IF NOT EXISTS task_event(
        id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT,
        kind TEXT, payload TEXT, created_at REAL)
      """)
    try execute("CREATE INDEX IF NOT EXISTS idx_task_event_task ON task_event(task_id, id)")
    try execute("CREATE INDEX IF NOT EXISTS idx_output_task ON output(task_id)")
    // 轻量迁移：老库补列，不重建表。
    try ensureColumn(table: "task", column: "topic_id", type: "TEXT")
    try ensureColumn(table: "item", column: "context", type: "TEXT")
    try ensureColumn(table: "topic", column: "is_archived", type: "INTEGER DEFAULT 0")
    try ensureColumn(table: "topic", column: "compacted_summary", type: "TEXT DEFAULT ''")
    // 话题区间从「数组下标」改成「item id」：下标会在启动过滤空 assistant 占位后漂移。
    try ensureColumn(table: "topic_range", column: "start_item_id", type: "TEXT")
    try ensureColumn(table: "topic_range", column: "end_item_id", type: "TEXT")
    // 搜索索引：写入时由触发器增量维护，查询只读（review/app.md P1-5）。
    // trigram 分词器支持中文/ASCII 的任意 ≥3 字子串；1–2 字的查询退回 LIKE。
    // FTS5 或 trigram 不可用时静默降级：search_doc 仍由触发器维护，查询走 LIKE。
    try? execute("""
      CREATE TABLE IF NOT EXISTS search_doc(
        id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT, ref_id TEXT,
        title TEXT, body TEXT, created_at REAL, UNIQUE(type, ref_id))
      """)
    try? execute("CREATE TABLE IF NOT EXISTS search_meta(key TEXT PRIMARY KEY, value TEXT)")
    createSearchIndexLocked()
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

  /// 上次退出时还在 running 的任务标失败（中断没法续跑）；
  /// queued 的任务**保持排队**，启动后由 TaskBoard 重新泵起 ——
  /// 它们从没开始过，没有「中断」可言。
  func failInterruptedTasks() throws {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("UPDATE task SET status=?, error=?, finished_at=?"
                                      + " WHERE status=?",
                                      [.text(TaskStatus.failed.rawValue),
                                       .text("上次退出时中断"),
                                       .real(Date().timeIntervalSince1970),
                                       .text(TaskStatus.running.rawValue)])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "fail interrupted tasks")
  }




  // MARK: - 搜索
  //
  // 设计（review/app.md P1-5）：
  // - search_doc 一份文档一行；item/task/topic/output 的触发器在写入时增量
  //   upsert / delete，查询路径不再重建索引。
  // - search_fts 是 search_doc 的 external-content FTS5 索引，用 trigram 分词器：
  //   中文没有空格，unicode61 会把整段当一个 token，查「合同」永远查不到；
  //   trigram 支持任意至少 3 个 Unicode 字符的子串，ASCII 大小写不敏感。
  // - trigram 不索引 1–2 字的查询，这类查询用只读 LIKE 扫描 search_doc 兜底。
  // - 老库分词器不对或索引为空时，启动时一次性重建。

  struct SearchRow: Sendable {
    let type: String
    let refID: String
    let title: String
    let body: String
  }

  /// 索引/分词器版本：老库（unicode61、没有触发器维护的 search_doc）靠它触发一次性重建。
  private static let searchIndexVersion = "2"

  /// 只读查询。
  ///
  /// 中文检索的特殊性：模型/用户写的查询是自然语言（「供应商报价 结论」），
  /// 而原文是另一种写法（「供应商的报价」）——逐词连续子串 + AND 在这种错位下永远零命中，
  /// 模型拿到空结果会如实回答「查不到」，这是事实性错误的源头。
  /// 所以 CJK 长词拆成重叠 bigram、按命中数排序、宽进严排：
  /// search_history 的消费者是 LLM，它能自己判断相关性 —— 召回率比精确率重要。
  /// 纯 ASCII 词不受影响（空格分词本来就是开的），仍走 FTS 连续匹配。
  ///
  /// 索引没有迁移成功时抛错，调用方可以退回内存扫描。
  func search(_ query: String, limit: Int = 60) throws -> [SearchRow] {
    let terms = Self.searchTerms(query)
    guard !terms.isEmpty else { return [] }
    lock.lock(); defer { lock.unlock() }
    guard searchIndexReady else {
      throw StoreError.sqlFailed("搜索索引不可用", "search")
    }
    let atoms = Self.searchAtoms(terms)
    let needsFuzzy = atoms != terms
    if !needsFuzzy, searchFTSUsable, terms.allSatisfy({ $0.unicodeScalars.count >= 3 }) {
      do {
        return try searchFTSLocked(terms, limit: limit)
      } catch {
        // FTS 挂了退回扫描，结果仍正确但会变慢 —— 留痕以便发现索引损坏。
        log.error("FTS search failed, falling back to scan: \(String(describing: error), privacy: .public)")
      }
    }
    return try rankedScanLocked(atoms: atoms, limit: limit)
  }

  private static func searchTerms(_ query: String) -> [String] {
    query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
  }

  /// 检索词 → 匹配原子。含 CJK 且长度 ≥3 的词拆成重叠 bigram
  /// （"供应商报价" → 供应/应商/商报/报价）；短词与纯 ASCII 词保持原样。
  static func searchAtoms(_ terms: [String]) -> [String] {
    var atoms: [String] = []
    for term in terms {
      let chars = Array(term)
      let hasCJK = term.unicodeScalars.contains { $0.value >= 0x2E80 }
      if hasCJK && chars.count >= 3 {
        for index in 0..<(chars.count - 1) {
          atoms.append(String(chars[index]) + String(chars[index + 1]))
        }
      } else {
        atoms.append(term)
      }
    }
    // 去重保序：重复 atom 会让命中数虚高
    var seen = Set<String>()
    return atoms.filter { seen.insert($0).inserted }
  }

  private func searchFTSLocked(_ terms: [String], limit: Int) throws -> [SearchRow] {
    let match = terms.map { "\"" + $0 + "\"" }.joined(separator: " AND ")
    let statement = try prepareLocked("SELECT type, ref_id, title, body FROM search_fts"
                                      + " WHERE search_fts MATCH ? ORDER BY rank LIMIT ?",
                                      [.text(match), .int(Int64(limit))])
    defer { sqlite3_finalize(statement) }
    return try readSearchRowsLocked(statement)
  }

  /// 宽进严排的扫描：按命中 atom 数排序，命中 ≥ min(2, atom 数) 才收录。
  /// search_doc 是个人级数据量（千行级、每行几百字节），全扫成本可忽略；
  /// 换来的是召回语义完全可控，不受分词器对中文的处理方式牵制。
  /// 主动召回专用检索，和 search() 是不同的契约：
  /// search 服务模型主动查 —— 查询短而精，AND 阈值防噪声；
  /// recall 服务自动注入 —— 查询是整句口语（又长又稀），AND 阈值必死
  /// （实测：「随便聊聊蔚来前景…」整句查询对「蔚来成本价」种子零命中）。
  /// 做法是一遍扫描的穷人版 IDF：bigram 的文档频率 1-6 才算「有信息量」，
  /// 满大街的（我们/就是/一个）不算数。闲聊查询没有稀有 bigram，自然零注入 ——
  /// 噪声抑制不是靠阈值而是靠「没什么可说的」。消费者是模型，宽进它自己会筛。
  ///
  /// 排名看信息密度而不是原始命中数：长文档即使不相关，也有更多位置偶然撞上
  /// 查询里的 bigram；不除以正文长度，短而关键的种子会被这些偶然命中压过去。
  /// body 是 canonical 正文（message 的 title 与 body 相同），所以长度只按 body 算。
  func recall(query: String, limit: Int = 4) throws -> [SearchRow] {
    lock.lock(); defer { lock.unlock() }
    let atoms = Self.searchAtoms(Self.searchTerms(query)).map { $0.lowercased() }
    guard !atoms.isEmpty else { return [] }
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

    let statement = try prepareLocked("SELECT type, ref_id, title, body, created_at FROM search_doc")
    defer { sqlite3_finalize(statement) }

    struct DocStat {
      var row: SearchRow
      var matched: [String]
      var created: Double
    }
    var docs: [DocStat] = []
    var df: [String: Int] = [:]
    while true {
      let step = sqlite3_step(statement)
      if step == SQLITE_DONE { break }
      guard step == SQLITE_ROW else {
        throw StoreError.sqlFailed(String(cString: sqlite3_errmsg(db)), "scan search_doc")
      }
      guard let type = columnText(statement, 0),
            let refID = columnText(statement, 1),
            let title = columnText(statement, 2),
            let body = columnText(statement, 3) else { continue }
      // 自命中过滤：提问本身刚入库，body 与 query 全同的那篇不是「召回」是复读。
      if body.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedQuery { continue }
      let haystack = (title + "\n" + body).lowercased()
      let matched = atoms.filter { haystack.contains($0) }
      guard !matched.isEmpty else { continue }
      for atom in matched { df[atom, default: 0] += 1 }
      docs.append(DocStat(row: SearchRow(type: type, refID: refID, title: title, body: body),
                          matched: matched,
                          created: sqlite3_column_double(statement, 4)))
    }

    // 信息量过滤 + 评分：命中稀有 bigram 才算数
    func informative(_ atom: String) -> Bool {
      let freq = df[atom] ?? 0
      return freq >= 1 && freq <= 6
    }
    var scored: [(row: SearchRow, density: Double, hits: Int, created: Double)] = []
    for doc in docs {
      let hits = doc.matched.filter(informative).count
      guard hits > 0 else { continue }
      // 24 字以下的正文不再继续放大密度：超短残片撞上一个大词不该凭「短」
      // 压过真正有内容的记忆；24 以上按线性长度归一，因为偶然命中的机会随长度线性增长。
      let length = max(24, doc.row.body.count)
      let density = Double(hits) / Double(length)
      scored.append((doc.row, density, hits, doc.created))
    }
    scored.sort { lhs, rhs in
      if lhs.density != rhs.density { return lhs.density > rhs.density }
      if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
      if lhs.created != rhs.created { return lhs.created > rhs.created }
      return lhs.row.refID < rhs.row.refID
    }
    return scored.prefix(limit).map(\.row)
  }

  private func rankedScanLocked(atoms: [String], limit: Int) throws -> [SearchRow] {
    let statement = try prepareLocked("SELECT type, ref_id, title, body, created_at FROM search_doc")
    defer { sqlite3_finalize(statement) }
    let lowered = atoms.map { $0.lowercased() }
    let needed = min(2, atoms.count)

    struct Scored {
      var row: SearchRow
      var hits: Int
      var created: Double
    }
    var scored: [Scored] = []
    while true {
      let step = sqlite3_step(statement)
      if step == SQLITE_DONE { break }
      guard step == SQLITE_ROW else {
        throw StoreError.sqlFailed(String(cString: sqlite3_errmsg(db)), "scan search_doc")
      }
      guard let type = columnText(statement, 0),
            let refID = columnText(statement, 1),
            let title = columnText(statement, 2),
            let body = columnText(statement, 3) else { continue }
      let haystack = (title + "\n" + body).lowercased()
      var hits = 0
      for atom in lowered where haystack.contains(atom) { hits += 1 }
      guard hits >= needed else { continue }
      scored.append(Scored(row: SearchRow(type: type, refID: refID, title: title, body: body),
                           hits: hits,
                           created: sqlite3_column_double(statement, 4)))
    }
    scored.sort { lhs, rhs in
      if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
      if lhs.created != rhs.created { return lhs.created > rhs.created }
      return lhs.row.refID < rhs.row.refID
    }
    return scored.prefix(limit).map(\.row)
  }

  private func readSearchRowsLocked(_ statement: OpaquePointer) throws -> [SearchRow] {
    var rows: [SearchRow] = []
    while true {
      let step = sqlite3_step(statement)
      if step == SQLITE_DONE { break }
      guard step == SQLITE_ROW else {
        throw StoreError.sqlFailed(String(cString: sqlite3_errmsg(db)), "read search row")
      }
      guard let type = columnText(statement, 0),
            let refID = columnText(statement, 1),
            let title = columnText(statement, 2),
            let body = columnText(statement, 3) else { continue }
      rows.append(SearchRow(type: type, refID: refID, title: title, body: body))
    }
    return rows
  }

  // MARK: 索引维护

  /// 启动时建索引/迁移（调用方持锁）。顺序很重要：
  /// 换分词器 → 建 FTS → 必要时重建 search_doc → 建同步触发器并回填 FTS → 建源表触发器。
  private func createSearchIndexLocked() {
    let existingSQL = objectSQLLocked("search_fts")
    // 索引表不存在（新库，或上次降级时删掉了）也要重建一次内容；
    // 老库的分词器不是 trigram：中文子串查不到，必须换掉。
    var needsRebuild = existingSQL == nil
    if let existingSQL, !existingSQL.lowercased().contains("trigram") {
      for trigger in Self.searchDocTriggers {
        try? execute("DROP TRIGGER IF EXISTS " + trigger)
      }
      try? execute("DROP TABLE search_fts")
      needsRebuild = true
    }

    do {
      try execute("CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5("
        + "title, body, type UNINDEXED, ref_id UNINDEXED, content='search_doc',"
        + " content_rowid='id', tokenize='trigram')")
      searchFTSUsable = true
    } catch {
      searchFTSUsable = false
    }

    let storedVersion = try? metaValueLocked("index_version")
    let docCount = (try? intLocked("SELECT COUNT(*) FROM search_doc")) ?? 0
    let sourceCount = (try? intLocked("SELECT (SELECT COUNT(*) FROM item) + (SELECT COUNT(*) FROM task)"
                                      + " + (SELECT COUNT(*) FROM topic) + (SELECT COUNT(*) FROM output)"
                                      + " + (SELECT COUNT(*) FROM memory)")) ?? 0
    if storedVersion != Self.searchIndexVersion || (docCount == 0 && sourceCount > 0) {
      needsRebuild = true
    }

    if needsRebuild {
      // 重建前必须先摘掉同步触发器：external-content FTS 的 'delete' 命令要求
      // 该行确实在索引里，在空索引上删旧行会被 FTS5 判成索引损坏。
      for trigger in Self.searchDocTriggers {
        try? execute("DROP TRIGGER IF EXISTS " + trigger)
      }
      do {
        try rebuildSearchDocLocked()
      } catch {
        searchIndexReady = false
        return
      }
    }

    if searchFTSUsable {
      do {
        for sql in Self.searchDocTriggerSQL { try execute(sql) }
        if needsRebuild { try execute("INSERT INTO search_fts(search_fts) VALUES('rebuild')") }
      } catch {
        // 索引无法和 search_doc 保持同步：整体退回 LIKE / 内存扫描，不返回陈旧结果。
        searchFTSUsable = false
        for trigger in Self.searchDocTriggers {
          try? execute("DROP TRIGGER IF EXISTS " + trigger)
        }
        try? execute("DROP TABLE search_fts")
      }
    }

    // 源表触发器建好之后索引才算真正可用；任何一步失败都不写版本号，
    // 下次启动会重新迁移，而不是带着半套索引跑。
    do {
      for sql in Self.sourceTriggerSQL { try execute(sql) }
    } catch {
      searchIndexReady = false
      return
    }

    do {
      let versionStatement = try prepareLocked(
        "INSERT OR REPLACE INTO search_meta(key, value) VALUES('index_version', ?)",
        [.text(Self.searchIndexVersion)])
      defer { sqlite3_finalize(versionStatement) }
      try stepDoneLocked(versionStatement, "write search index version")
    } catch {
      searchIndexReady = false
      return
    }

    searchIndexReady = true
  }

  /// 一次性重建 search_doc：把四类源表的内容灌回去。FTS 由调用方随后回填。
  /// 只在启动/迁移时调用，查询路径绝不走这里。
  private func rebuildSearchDocLocked() throws {
    try execute("DELETE FROM search_doc")
    try execute("""
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      SELECT 'message', id, COALESCE(text, ''), COALESCE(text, ''), COALESCE(created_at, 0) FROM item
      """)
    try execute("""
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      SELECT 'topic', id, COALESCE(title, ''),
             COALESCE(title, '') || ' ' || COALESCE(summary, '') || ' ' || COALESCE(compacted_summary, ''),
             COALESCE(updated_at, 0) FROM topic
      """)
    try execute("""
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      SELECT 'task', id, COALESCE(title, ''),
             COALESCE(title, '') || ' ' || COALESCE(brief, '') || ' ' || COALESCE(text, ''),
             COALESCE(created_at, 0) FROM task
      """)
    try execute("""
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      SELECT 'output', id, COALESCE(title, ''),
             COALESCE(title, '') || ' ' || COALESCE(path, ''), COALESCE(created_at, 0) FROM output
      """)
    try execute("""
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      SELECT 'memory', id, '记忆', COALESCE(text, ''), COALESCE(created_at, 0) FROM memory
      """)
    // wiki 页是文件不是表：重建后由 WikiCenter.load 重新 upsert（见 WikiCenter.reindexSearch）。
  }

  private func objectSQLLocked(_ name: String) -> String? {
    guard let statement = try? prepareLocked("SELECT sql FROM sqlite_master WHERE name=?", [.text(name)])
    else { return nil }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
    return columnText(statement, 0)
  }

  private func metaValueLocked(_ key: String) throws -> String? {
    let statement = try prepareLocked("SELECT value FROM search_meta WHERE key=?", [.text(key)])
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
    return columnText(statement, 0)
  }

  private static let searchDocTriggers = ["search_doc_ai", "search_doc_ad", "search_doc_au"]

  /// search_doc 是 FTS5 external-content 表：内容表的每次增删改都要同步到 FTS。
  private static let searchDocTriggerSQL = [
    """
    CREATE TRIGGER IF NOT EXISTS search_doc_ai AFTER INSERT ON search_doc BEGIN
      INSERT INTO search_fts(rowid, title, body, type, ref_id)
      VALUES (new.id, new.title, new.body, new.type, new.ref_id);
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS search_doc_ad AFTER DELETE ON search_doc BEGIN
      INSERT INTO search_fts(search_fts, rowid, title, body, type, ref_id)
      VALUES ('delete', old.id, old.title, old.body, old.type, old.ref_id);
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS search_doc_au AFTER UPDATE ON search_doc BEGIN
      INSERT INTO search_fts(search_fts, rowid, title, body, type, ref_id)
      VALUES ('delete', old.id, old.title, old.body, old.type, old.ref_id);
      INSERT INTO search_fts(rowid, title, body, type, ref_id)
      VALUES (new.id, new.title, new.body, new.type, new.ref_id);
    END
    """,
  ]

  /// 源表触发器：写入时增量维护 search_doc，不再依赖查询前 rebuild。
  private static let sourceTriggerSQL = [
    """
    CREATE TRIGGER IF NOT EXISTS item_search_ai AFTER INSERT ON item BEGIN
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES ('message', new.id, COALESCE(new.text, ''), COALESCE(new.text, ''),
              COALESCE(new.created_at, 0))
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS item_search_au AFTER UPDATE OF text, created_at ON item
    WHEN old.text IS NOT new.text OR old.created_at IS NOT new.created_at BEGIN
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES ('message', new.id, COALESCE(new.text, ''), COALESCE(new.text, ''),
              COALESCE(new.created_at, 0))
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS item_search_ad AFTER DELETE ON item BEGIN
      DELETE FROM search_doc WHERE type = 'message' AND ref_id = old.id;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS task_search_ai AFTER INSERT ON task BEGIN
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES ('task', new.id, COALESCE(new.title, ''),
              COALESCE(new.title, '') || ' ' || COALESCE(new.brief, '') || ' ' || COALESCE(new.text, ''),
              COALESCE(new.created_at, 0))
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS task_search_au AFTER UPDATE OF title, brief, text, created_at ON task
    WHEN old.title IS NOT new.title OR old.brief IS NOT new.brief
      OR old.text IS NOT new.text OR old.created_at IS NOT new.created_at BEGIN
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES ('task', new.id, COALESCE(new.title, ''),
              COALESCE(new.title, '') || ' ' || COALESCE(new.brief, '') || ' ' || COALESCE(new.text, ''),
              COALESCE(new.created_at, 0))
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS task_search_ad AFTER DELETE ON task BEGIN
      DELETE FROM search_doc WHERE type = 'task' AND ref_id = old.id;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS topic_search_ai AFTER INSERT ON topic BEGIN
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES ('topic', new.id, COALESCE(new.title, ''),
              COALESCE(new.title, '') || ' ' || COALESCE(new.summary, '')
              || ' ' || COALESCE(new.compacted_summary, ''),
              COALESCE(new.updated_at, 0))
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS topic_search_au AFTER UPDATE OF title, summary, compacted_summary, updated_at ON topic
    WHEN old.title IS NOT new.title OR old.summary IS NOT new.summary
      OR old.compacted_summary IS NOT new.compacted_summary OR old.updated_at IS NOT new.updated_at BEGIN
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES ('topic', new.id, COALESCE(new.title, ''),
              COALESCE(new.title, '') || ' ' || COALESCE(new.summary, '')
              || ' ' || COALESCE(new.compacted_summary, ''),
              COALESCE(new.updated_at, 0))
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS topic_search_ad AFTER DELETE ON topic BEGIN
      DELETE FROM search_doc WHERE type = 'topic' AND ref_id = old.id;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS output_search_ai AFTER INSERT ON output BEGIN
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES ('output', new.id, COALESCE(new.title, ''),
              COALESCE(new.title, '') || ' ' || COALESCE(new.path, ''),
              COALESCE(new.created_at, 0))
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS output_search_au AFTER UPDATE OF title, path, created_at ON output
    WHEN old.title IS NOT new.title OR old.path IS NOT new.path
      OR old.created_at IS NOT new.created_at BEGIN
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES ('output', new.id, COALESCE(new.title, ''),
              COALESCE(new.title, '') || ' ' || COALESCE(new.path, ''),
              COALESCE(new.created_at, 0))
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at;
    END
    """,
    """
    CREATE TRIGGER IF NOT EXISTS output_search_ad AFTER DELETE ON output BEGIN
      DELETE FROM search_doc WHERE type = 'output' AND ref_id = old.id;
    END
    """,
  ]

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

  // MARK: - 记忆（remember 原始条目）

  /// remember 工具的落点。返回条目 id。
  @discardableResult
  func addMemory(text: String, source: String) throws -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw StoreError.sqlFailed("记忆内容为空", "addMemory") }
    let id = "mem_" + UUID().uuidString.prefix(8).lowercased()
    let now = Date().timeIntervalSince1970
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("INSERT INTO memory(id, text, source, created_at)"
                                      + " VALUES(?,?,?,?)",
                                      [.text(id), .text(trimmed), .text(source), .real(now)])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "add memory")
    // 原始记忆也进搜索索引：编译之前它就应该能被 search_history 命中。
    try upsertSearchDocLocked(type: "memory", refID: id, title: "记忆",
                              body: trimmed, createdAt: now)
    return id
  }

  /// 还没被编译器沉淀的记忆条目。
  func pendingMemories() throws -> [MemoryEntry] {
    lock.lock(); defer { lock.unlock() }
    let statement = try prepareLocked("SELECT id, text, source, created_at FROM memory"
                                      + " WHERE consumed_at IS NULL ORDER BY created_at, rowid")
    defer { sqlite3_finalize(statement) }
    var result: [MemoryEntry] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let id = columnText(statement, 0),
            let text = columnText(statement, 1) else { continue }
      result.append(MemoryEntry(id: id, text: text,
                                source: columnText(statement, 2) ?? "user",
                                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                                consumedAt: nil))
    }
    return result
  }

  /// 编译成功后把这批记忆标为已沉淀。只标传入的 id，不误伤后到的条目。
  func consumeMemories(ids: [String]) throws {
    guard !ids.isEmpty else { return }
    lock.lock(); defer { lock.unlock() }
    let now = Date().timeIntervalSince1970
    for id in ids {
      try runLocked("UPDATE memory SET consumed_at=? WHERE id=? AND consumed_at IS NULL",
                    [.real(now), .text(id)], what: "consume memory " + id)
    }
  }

  // MARK: - 任务 journal

  /// 关键决策点的结构化记录。写失败由调用方记日志 —— journal 不能反过来弄挂任务。
  func appendTaskEvent(taskID: String, kind: String, payload: String = "") {
    lock.lock(); defer { lock.unlock() }
    guard let statement = try? prepareLocked(
      "INSERT INTO task_event(task_id, kind, payload, created_at) VALUES(?,?,?,?)",
      [.text(taskID), .text(kind), .text(payload),
       .real(Date().timeIntervalSince1970)]) else { return }
    defer { sqlite3_finalize(statement) }
    try? stepDoneLocked(statement, "append task event")
  }

  // MARK: - 搜索索引手工维护

  /// 手工维护的索引行（memory / wiki 页）：没有源表触发器，写入方自己 upsert。
  /// search_doc 的触发器会把它同步进 FTS。
  func upsertSearchDoc(type: String, refID: String, title: String, body: String) {
    lock.lock(); defer { lock.unlock() }
    try? upsertSearchDocLocked(type: type, refID: refID, title: title, body: body,
                               createdAt: Date().timeIntervalSince1970)
  }

  private func upsertSearchDocLocked(type: String, refID: String, title: String,
                                     body: String, createdAt: Double) throws {
    let statement = try prepareLocked("""
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES(?,?,?,?,?)
      ON CONFLICT(type, ref_id) DO UPDATE SET
        title = excluded.title, body = excluded.body, created_at = excluded.created_at
      """, [.text(type), .text(refID), .text(title), .text(body), .real(createdAt)])
    defer { sqlite3_finalize(statement) }
    try stepDoneLocked(statement, "upsert search doc")
  }

  func removeSearchDoc(type: String, refID: String) {
    lock.lock(); defer { lock.unlock() }
    guard let statement = try? prepareLocked("DELETE FROM search_doc WHERE type=? AND ref_id=?",
                                             [.text(type), .text(refID)]) else { return }
    defer { sqlite3_finalize(statement) }
    try? stepDoneLocked(statement, "remove search doc")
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
