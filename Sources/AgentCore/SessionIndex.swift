import Foundation

/// 会话索引：把 `sessions` 目录里的 JSONL 文件翻译成「可以回看的对话列表」。
///
/// 只读，不取写锁 —— 正在运行的会话也要出现在列表里（标注为运行中），只是不允许删除。
/// 会话正在运行的判据是写锁被占：`EventLog` 在存活期间一直持有 `LOCK_EX`。
public struct SessionIndex: Sendable {
  public struct Summary: Identifiable, Hashable, Sendable {
    public let id: String
    /// 该会话的第一条目标；没有就退回占位名。
    public let title: String
    public let lastActivity: Date
    /// 有进程正持有写锁（即正在运行）。
    public let isRunning: Bool
  }

  public enum IndexError: Error, CustomStringConvertible {
    case running(String)
    case unsafeID(String)

    public var description: String {
      switch self {
      case let .running(id): return "会话 \(id) 正在运行，先结束它再删除"
      case let .unsafeID(id): return "会话名不合法：\(id)"
      }
    }
  }

  public static let untitled = "新会话"

  private let sessionsDirectory: URL
  private let journalsDirectory: URL

  /// 事件日志目录。调用方读历史、起新会话都要用它。
  public var eventLogDirectory: URL { sessionsDirectory }

  public init(runtimeRoot: URL) {
    sessionsDirectory = runtimeRoot.appendingPathComponent("sessions")
    journalsDirectory = runtimeRoot.appendingPathComponent("journals")
  }

  /// 按最后活动时间倒序列出会话。目录不存在时返回空列表，不报错。
  public func list() throws -> [Summary] {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
    guard let entries = try? FileManager.default.contentsOfDirectory(
      at: sessionsDirectory, includingPropertiesForKeys: keys) else { return [] }

    var summaries: [Summary] = []
    for url in entries where url.pathExtension == "jsonl" {
      let id = url.deletingPathExtension().lastPathComponent
      guard Self.isSafeID(id) else { continue }
      let values = try? url.resourceValues(forKeys: Set(keys))
      let modified = values?.contentModificationDate ?? Date.distantPast
      summaries.append(Summary(id: id,
                               title: Self.firstGoal(in: url) ?? Self.untitled,
                               lastActivity: modified,
                               isRunning: Self.isLocked(at: Self.lockURL(sessionsDirectory, id))))
    }
    return summaries.sorted { $0.lastActivity > $1.lastActivity }
  }

  /// 删除一个会话：事件日志、写锁，以及它的改动记录。
  public func delete(_ id: String) throws {
    guard Self.isSafeID(id) else { throw IndexError.unsafeID(id) }
    guard !Self.isLocked(at: Self.lockURL(sessionsDirectory, id)) else { throw IndexError.running(id) }
    let fm = FileManager.default
    let victims = [
      Self.lockURL(sessionsDirectory, id),
      sessionsDirectory.appendingPathComponent("\(id).jsonl"),
      journalsDirectory.appendingPathComponent("\(id).sqlite"),
      journalsDirectory.appendingPathComponent("\(id).sqlite-wal"),
      journalsDirectory.appendingPathComponent("\(id).sqlite-shm"),
    ]
    for url in victims { try? fm.removeItem(at: url) }
  }

  private static func lockURL(_ directory: URL, _ id: String) -> URL {
    directory.appendingPathComponent("\(id).lock")
  }

  /// 拒绝能拼出目录穿越的名字。id 通常来自文件名枚举，但删除时来自 UI 选择。
  private static func isSafeID(_ id: String) -> Bool {
    !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\0")
  }

  /// 写锁被占用即视为正在运行。
  private static func isLocked(at url: URL) -> Bool {
    let fd = open(url.path, O_RDWR)
    guard fd >= 0 else { return false }   // 锁文件都不存在，自然没人持有
    defer { close(fd) }
    return flock(fd, LOCK_EX | LOCK_NB) != 0
  }

  /// 只读到够找到第一条目标为止：会话可能很长，列表刷新不该把整个文件读进来。
  private static func firstGoal(in url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var buffer = Data()
    let cap = 128 * 1024
    while buffer.count < cap {
      guard let chunk = try? handle.read(upToCount: 32 * 1024), !chunk.isEmpty else { break }
      buffer.append(chunk)
      if let goal = goal(in: buffer, complete: true) { return goal }
    }
    return goal(in: buffer, complete: buffer.last == 0x0A)
  }

  /// 逐行解码事件，找第一条用户目标。最后一行可能是被读取截断的半行，必须丢掉。
  private static func goal(in data: Data, complete: Bool) -> String? {
    var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
    if !complete, !lines.isEmpty { lines.removeLast() }
    for line in lines {
      guard let decoded = try? JSONDecoder().decode(StoredLine.self, from: Data(line.utf8)) else { continue }
      if case let .userPrompt(text) = decoded.event { return tidy(text) }
    }
    return nil
  }

  /// 只关心 event 字段；seq / ts 不参与。
  private struct StoredLine: Decodable {
    let event: SessionEvent
  }

  /// 标题要能塞进一行：折掉换行与连续空白，按字符截断。
  static func tidy(_ text: String, limit: Int = 36) -> String {
    let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard collapsed.count > limit else { return collapsed }
    return String(collapsed.prefix(limit)) + "…"
  }
}
