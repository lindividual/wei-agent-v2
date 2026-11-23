import Foundation
import SQLite3
import AgentCore

/// Control Journal：SQLite 里的执行记录，恢复语义的唯一依据。
///
/// 与 Context Log 分工：Log 记「模型看到什么」，Journal 记「世界被改成什么」。
/// key 是内容寻址身份（kind + 参数规范化串），所以编码器变更即身份变更，不会命中陈旧结果。
///
/// 为什么用锁而不是 actor：QuickJS 的宿主回调是同步的（`@convention(block)`），
/// 从同步回调里 await actor 会编译失败 —— 这是实测结论，不是风格偏好。
public final class Journal {
  /// 一次副作用请求的判决
  public enum Claim {
    /// 没有记录，或上次记录是 failed —— 可以真执行
    case execute(Slot)
    /// 上次已成功，直接返回存档结果，零重放
    case replay(outcome: String)
    /// 上次被人拒绝。永久有效：拒绝是人的决定，重放与重试都不得覆盖它
    case denied
    /// 记录停在 running —— 上次执行结果未知。要不要重跑由幂等等级决定，Journal 不替调用方判断
    case uncertain(Slot)
    /// 存储层给不出判决（事务开不起来、记录读不出来）。**绝不是**「人的拒绝」：
    /// 把故障伪装成永久否决，会让模型从此不再尝试一件从未被人否决过的事。
    case error(String)
  }

  public struct Slot: Hashable, Sendable { public let id: Int64; public let key: String }

  /// 本次进程里真执行过的次数（对应成本记账）
  public private(set) var executions = 0
  /// 由 journal 命中而免执行的次数
  public private(set) var replayHits = 0

  private let db: OpaquePointer?
  private let lock = NSLock()

  public init(path: URL) throws {
    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    guard sqlite3_open_v2(path.path, &handle, flags, nil) == SQLITE_OK else {
      let reason = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no handle"
      throw JournalError.openFailed(path.path, reason)
    }
    db = handle
    try execute("PRAGMA journal_mode=WAL")
    try execute("PRAGMA synchronous=FULL")
    try execute("""
      CREATE TABLE IF NOT EXISTS journal_entry(
        id        INTEGER PRIMARY KEY AUTOINCREMENT,
        key       TEXT NOT NULL UNIQUE,
        session_id TEXT NOT NULL,
        kind      TEXT NOT NULL,
        status    TEXT NOT NULL,
        outcome   TEXT,
        started_at INTEGER,
        finished_at INTEGER
      )
      """)
  }

  deinit { sqlite3_close_v2(db) }

  /// 声明「我要做这件事」。返回判决，并把状态推进到 running。
  public func claim(kind: String, identity: String, sessionID: String) -> Claim {
    lock.lock()
    defer { lock.unlock() }
    let key = "\(kind)|\(identity)"
    guard beginImmediate() else { return .error("无法开启 journal 事务（key=\(key)）") }
    defer { commit() }

    let inserted = insertIfAbsent(key: key, sessionID: sessionID, kind: kind)
    // 读不出记录就是存储故障，不是人的决定 —— 必须与 denied 分开
    guard let row = try? firstRow("SELECT id, status, COALESCE(outcome,'') AS outcome "
                                  + "FROM journal_entry WHERE key=?", [.text(key)])
    else { return .error("无法读取 journal 记录（key=\(key)）") }
    let slot = Slot(id: Int64(row["id"] ?? "") ?? 0, key: key)

    // 真正新插入的行是我们自己刚写的 running —— 那是「可执行」，不是「结果未知」
    if inserted {
      executions += 1
      return .execute(slot)
    }
    switch row["status"] ?? "" {
    case "resolved":
      replayHits += 1
      return .replay(outcome: row["outcome"] ?? "")
    case "denied":
      replayHits += 1
      return .denied
    case "running":  // 别的进程/上一次运行留下的未完成记录
      return .uncertain(slot)
    default:  // failed：允许重试
      // **必须把行推回 running，且与这次 claim 在同一个事务里**。否则重试执行到一半崩溃时，
      // 行仍是 failed，下次 claim 又把它当成「可重试」自动重跑 —— 一次结果未知的非幂等
      // 操作（exec）会被悄悄执行第二遍，正好破坏这个文件承诺的恢复语义。
      do {
        try bind("UPDATE journal_entry SET status='running', started_at=? WHERE id=?",
                 [.int(EventLog.nowMillis()), .int(slot.id)])
      } catch {
        return .error("无法把 journal 记录重置为运行中（key=\(key)）：\(error)")
      }
      executions += 1
      return .execute(slot)
    }
  }

  /// 执行成功：写入结果，后续同 key 请求一律走 replay。
  public func settle(_ slot: Slot, outcome: String) throws {
    lock.lock(); defer { lock.unlock() }
    try bind("UPDATE journal_entry SET status='resolved', outcome=?, finished_at=? WHERE id=?",
             [.text(outcome), .int(EventLog.nowMillis()), .int(slot.id)])
  }

  /// 失败保持可重试：`failed` 不等于 `resolved`。
  public func markFailed(_ slot: Slot, reason: String) throws {
    lock.lock(); defer { lock.unlock() }
    try bind("UPDATE journal_entry SET status='failed', outcome=? WHERE id=?",
             [.text(reason), .int(slot.id)])
  }

  /// 人的拒绝必须落盘并永久生效。
  public func markDenied(_ slot: Slot, reason: String) throws {
    lock.lock(); defer { lock.unlock() }
    try bind("UPDATE journal_entry SET status='denied', outcome=?, finished_at=? WHERE id=?",
             [.text(reason), .int(EventLog.nowMillis()), .int(slot.id)])
  }

  public struct Entry: Sendable {
    public let key: String, kind: String, status: String, outcome: String
  }

  public func entries(sessionID: String? = nil) throws -> [Entry] {
    lock.lock(); defer { lock.unlock() }
    let sql = "SELECT key, kind, status, COALESCE(outcome,'') AS outcome FROM journal_entry"
    let rows: [[String: String]]
    if let sessionID {
      rows = try query(sql + " WHERE session_id=? ORDER BY id", [.text(sessionID)])
    } else {
      rows = try query(sql + " ORDER BY id", [])
    }
    return rows.map { Entry(key: $0["key"] ?? "", kind: $0["kind"] ?? "",
                            status: $0["status"] ?? "", outcome: $0["outcome"] ?? "") }
  }

  /// 仅供测试：破坏表结构以制造一次存储故障，验证 claim 不会把它伪装成「人的拒绝」。
  func dropTableForTesting() { _ = try? execute("DROP TABLE journal_entry") }

  // MARK: - SQLite plumbing

  private enum Value { case text(String), int(Int64) }

  private func beginImmediate() -> Bool {
    (try? execute("BEGIN IMMEDIATE")) != nil
  }
  private func commit() { _ = try? execute("COMMIT") }

  private func execute(_ sql: String) throws {
    var message: UnsafeMutablePointer<CChar>?
    guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
      let reason = message.map { String(cString: $0) } ?? "unknown"
      sqlite3_free(message)
      throw JournalError.sqlFailed(reason, sql)
    }
  }

  private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer? {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
      let reason = String(cString: sqlite3_errmsg(db))
      throw JournalError.sqlFailed(reason, sql)
    }
    for (offset, value) in values.enumerated() {
      let index = Int32(offset + 1)
      switch value {
      case .text(let text):
        sqlite3_bind_text(statement, index, text, -1, SQLITE_TRANSIENT)
      case .int(let number):
        sqlite3_bind_int64(statement, index, number)
      }
    }
    return statement
  }

  /// 绑定参数执行，不拼接 SQL。
  private func bind(_ sql: String, _ values: [Value]) throws {
    guard let statement = try prepare(sql, values) else { return }
    defer { sqlite3_finalize(statement) }
    let code = sqlite3_step(statement)
    guard code == SQLITE_DONE || code == SQLITE_ROW else {
      throw JournalError.sqlFailed(String(cString: sqlite3_errmsg(db)), sql)
    }
  }

  /// 幂等插入：返回 true 表示这一行是本次新开的（ON CONFLICT DO NOTHING 命中时 changes 为 0）。
  private func insertIfAbsent(key: String, sessionID: String, kind: String) -> Bool {
    guard let statement = try? prepare("""
      INSERT INTO journal_entry(key, session_id, kind, status, started_at)
      VALUES(?,?,?,?,?) ON CONFLICT(key) DO NOTHING
      """, [.text(key), .text(sessionID), .text(kind), .text("running"), .int(EventLog.nowMillis())])
    else { return false }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_DONE else { return false }
    return sqlite3_changes(db) > 0
  }

  private func firstRow(_ sql: String, _ values: [Value]) throws -> [String: String]? {
    try query(sql, values).first
  }

  private func query(_ sql: String, _ values: [Value]) throws -> [[String: String]] {
    guard let statement = try prepare(sql, values) else { return [] }
    defer { sqlite3_finalize(statement) }
    var rows: [[String: String]] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      var row: [String: String] = [:]
      for column in 0..<sqlite3_column_count(statement) {
        let name = String(cString: sqlite3_column_name(statement, column))
        row[name] = sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
      }
      rows.append(row)
    }
    return rows
  }
}

public enum JournalError: Error, CustomStringConvertible {
  case openFailed(String, String)
  case sqlFailed(String, String)

  public var description: String {
    switch self {
    case let .openFailed(path, reason): return "cannot open journal at \(path): \(reason)"
    case let .sqlFailed(reason, sql): return "journal SQL failed: \(reason) — \(sql)"
    }
  }
}

/// SQLITE_TRANSIENT：让 SQLite 复制字符串，而不是等我们释放
let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
