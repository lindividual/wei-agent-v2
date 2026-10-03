import Foundation

/// Context Log：append-only JSONL。每行一个事件。
///
/// 两条硬约束来自实测：
/// 1. 同一 session 文件只允许一个写者（`session.lock` + flock）。文件行格式做不到并发写，
///    与其在应用层模拟锁语义，不如让违规直接失败。
/// 2. 崩溃可能留下半行尾。加载时跳过无法解析的尾行（Control Journal 在 SQLite 里，
///    原子性由事务保证，不需要这种兜底）。
public final class EventLog {
  public struct Record: Sendable {
    public let seq: Int
    public let timestampMillis: Int64
    public let event: SessionEvent
  }

  private let fileURL: URL
  private let lockURL: URL
  private var lockDescriptor: Int32 = -1
  private var nextSeq: Int
  private let encoder = JSONEncoder()

  public init(directory: URL, sessionID: String) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    self.fileURL = directory.appendingPathComponent("\(sessionID).jsonl")
    self.lockURL = directory.appendingPathComponent("\(sessionID).lock")
    self.nextSeq = 0
    // 会话文件是追加目标，必须先存在，否则 append 打不开句柄
    if !FileManager.default.fileExists(atPath: fileURL.path) {
      FileManager.default.createFile(atPath: fileURL.path, contents: Data())
    }
    try acquireLock()
    self.nextSeq = (try load()).last.map { $0.seq + 1 } ?? 0
  }

  deinit { releaseLock() }

  public var sessionFileURL: URL { fileURL }

  /// 追加一个事件并立即落盘。返回分配的 seq。
  @discardableResult
  public func append(_ event: SessionEvent) throws -> Int {
    let line = try encoder.encode(StoredLine(seq: nextSeq,
                                            ts: Self.nowMillis(),
                                            event: event))
    let handle = try FileHandle(forWritingTo: fileURL)
    defer { try? handle.close() }
    handle.seekToEndOfFile()
    handle.write(line)
    handle.write(Data([0x0A]))
    try handle.synchronize()
    let assigned = nextSeq
    nextSeq += 1
    return assigned
  }

  public func load() throws -> [Record] {
    let (records, ignoredTail) = try Self.parse(fileURL)
    ignoredTrailingLine = ignoredTrailingLine || ignoredTail
    return records
  }

  /// 只读加载，不取写锁 —— 查看历史不该和正在运行的会话抢锁。
  /// 会读到什么由文件系统一致性保证；正在追加的尾行若写了一半会被忽略。
  public static func readWithoutLock(directory: URL, sessionID: String) throws -> [Record] {
    let url = directory.appendingPathComponent("\(sessionID).jsonl")
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    return try parse(url).records
  }

  /// 加载时是否丢弃了无法解析的尾行。调用方应当把它当作"上次崩在写入中途"的信号。
  public private(set) var ignoredTrailingLine = false

  private static func parse(_ url: URL) throws -> (records: [Record], ignoredTail: Bool) {
    guard FileManager.default.fileExists(atPath: url.path) else { return ([], false) }
    let text = try String(contentsOf: url, encoding: .utf8)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    var records: [Record] = []
    var ignoredTail = false
    for (index, line) in lines.enumerated() {
      guard let decoded = try? JSONDecoder().decode(StoredLine.self, from: Data(line.utf8)) else {
        // 只容忍最后一行（崩溃留下的半写）；中间行损坏是数据事故，必须响亮失败
        if index == lines.count - 1 { ignoredTail = true; continue }
        throw EventLogError.corrupt(line: index + 1, path: url.path)
      }
      records.append(Record(seq: decoded.seq, timestampMillis: decoded.ts, event: decoded.event))
    }
    return (records, ignoredTail)
  }

  public static func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  private struct StoredLine: Codable { let seq: Int; let ts: Int64; let event: SessionEvent }

  private func acquireLock() throws {
    let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
    guard fd >= 0 else { throw EventLogError.lockUnavailable(lockURL.path) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      throw EventLogError.alreadyOpen(fileURL.path)
    }
    lockDescriptor = fd
  }

  private func releaseLock() {
    if lockDescriptor >= 0 {
      flock(lockDescriptor, LOCK_UN)
      close(lockDescriptor)
      lockDescriptor = -1
    }
  }
}

public enum EventLogError: Error, CustomStringConvertible {
  case corrupt(line: Int, path: String)
  case alreadyOpen(String)
  case lockUnavailable(String)

  public var description: String {
    switch self {
    case let .corrupt(line, path): return "context log \(path) is corrupt at line \(line)"
    case let .alreadyOpen(path): return "session \(path) is already open by another writer"
    case let .lockUnavailable(path): return "cannot create or lock \(path)"
    }
  }
}
