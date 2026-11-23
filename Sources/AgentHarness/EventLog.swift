import Foundation
import AgentCore

/// Context Log：append-only JSONL。每行一个事件。
///
/// 两条硬约束来自实测：
/// 1. 同一 session 文件只允许一个写者（`session.lock` + flock）。文件行格式做不到并发写，
///    与其在应用层模拟锁语义，不如让违规直接失败。
/// 2. 崩溃可能留下半行尾。加载时跳过无法解析的尾行（Control Journal 在 SQLite 里，
///    原子性由事务保证，不需要这种兜底）。
public final class EventLog {
  /// 一条记录。类型本身在内核里（它是纯数据），这里只是给旧名字一个别名 ——
  /// 「记录长什么样」不属于这一层，「谁把它写进文件」才属于。
  public typealias Record = SessionRecord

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
    // 崩溃可能留下的半行必须在这里截掉，而不是只在读的时候容忍。
    // append 从文件尾接着写：半行 + 新行会被拼成一条中间坏行，从第二次 append 起
    // `load()` 就抛 corrupt —— 整条会话从此打不开、跑不了。锁已经在手里，这一刻没有别的写者。
    let tail = try Self.readTail(url: fileURL, from: 0)
    self.nextSeq = tail.records.last.map { $0.seq + 1 } ?? 0
    if tail.ignoredTail {
      try Self.truncate(fileURL, to: tail.offset)
      ignoredTrailingLine = true
    }
  }

  /// 把文件截到最后一个完整行的末尾。只由持有写锁的 init 调用。
  private static func truncate(_ url: URL, to offset: Int64) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.truncate(atOffset: UInt64(max(0, offset)))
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

  /// 从某个字节位置往后读到的东西，以及下次该从哪接着读。
  ///
  /// **位置是字节，不是条数。** 日志是只追加的，于是「已经读到哪了」能变成一次 seek；
  /// 用「第几条」当游标的话，每次还是得把整个文件读进来再把前半截丢掉 —— 那只是看起来像增量。
  public struct Tail: Sendable {
    public let records: [Record]
    /// 每条记录那一行在文件里的**起始字节**，与 `records` 一一对应。
    ///
    /// 分页要的正是它：知道每一行在哪，就能只读「上一页那一段字节」，而不是把前缀重读一遍。
    public let offsets: [Int64]
    /// 下次从这里接着读。**只有完整收尾的行才算数**（见 readTail）。
    public let offset: Int64
    /// 尾巴上有一行没读成（写了一半，或者上次崩在写入中途）。
    public let ignoredTail: Bool

    public init(records: [Record], offsets: [Int64], offset: Int64, ignoredTail: Bool) {
      self.records = records
      self.offsets = offsets
      self.offset = offset
      self.ignoredTail = ignoredTail
    }
  }

  /// 从 offset 起把新追加的事件读出来。文件不在、或者没有新东西，就是一个空结果。
  ///
  /// 不取写锁：查看历史不该和正在跑的会话抢锁。读到什么由文件一致性保证。
  /// `length` 给了就只读这么多字节（读一页用），不给就读到文件尾。
  public static func readTail(directory: URL, sessionID: String, from offset: Int64,
                              length: Int? = nil) throws -> Tail {
    try readTail(url: directory.appendingPathComponent("\(sessionID).jsonl"),
                 from: offset, length: length)
  }

  private static func readTail(url: URL, from offset: Int64, length: Int? = nil) throws -> Tail {
    let asked = UInt64(max(0, offset))
    guard let handle = try? FileHandle(forReadingFrom: url) else {
      return Tail(records: [], offsets: [], offset: Int64(asked), ignoredTail: false)
    }
    defer { try? handle.close() }
    // 位置落在文件之外，说明这条日志被换过（删了又建、或者被搬到别处）。那就从头读，
    // 而不是永远读空 —— 后者在屏幕上的样子是「这条会话突然什么都没有了」。
    let size = (try? handle.seekToEnd()) ?? 0
    let head = asked > size ? 0 : asked
    do { try handle.seek(toOffset: head) } catch {
      return Tail(records: [], offsets: [], offset: Int64(head), ignoredTail: false)
    }
    let rest: Data
    if let length {
      rest = Self.read(handle, upTo: max(0, length))          // 一页：只要那一段字节
    } else {
      rest = (try? handle.readToEnd()) ?? Data()
    }
    guard !rest.isEmpty else {
      return Tail(records: [], offsets: [], offset: Int64(head), ignoredTail: false)
    }
    let data = rest

    // 一个 decoder 读整个文件。每行现造一个 JSONDecoder 在长会话上是白花的钱。
    let decoder = JSONDecoder()
    // 只有换行收尾的那部分才算完整行。append 先写正文再写换行，
    // 所以崩在中间留下的正是「有正文、没换行」的那一种 —— 它必须留在原地不消费。
    let lastNewline = data.lastIndex(of: 0x0A)
    var records: [Record] = []
    var offsets: [Int64] = []
    var consumed = Int64(head)
    var start = data.startIndex
    var lineCount = 0
    while let newline = data[start...].firstIndex(of: 0x0A) {
      let line = data[start..<newline]
      let after = data.index(after: newline)
      if !line.isEmpty {
        guard let decoded = try? decoder.decode(StoredLine.self, from: Data(line)) else {
          // 只容忍尾行（崩在写入中途）；中间行损坏是数据事故，必须响亮失败。
          // 尾行**不消费**，下一次从同一个位置再试一遍。
          if newline == lastNewline {
            return Tail(records: records, offsets: offsets, offset: consumed, ignoredTail: true)
          }
          throw EventLogError.corrupt(line: lineCount + 1, path: url.path)
        }
        records.append(Record(seq: decoded.seq, timestampMillis: decoded.ts, event: decoded.event))
        offsets.append(consumed)
        lineCount += 1
      }
      consumed += Int64(line.count) + 1     // 这一行，加上那个换行
      start = after
    }
    // 没有换行收尾的那半行留在原地不消费，但**要说出来**：调用方把它当作
    // 「上次崩在写入中途」的信号。
    return Tail(records: records, offsets: offsets, offset: consumed,
                ignoredTail: start != data.endIndex)
  }

  /// 从当前位置读**正好**这么多字节，或者读到文件尾。
  ///
  /// `FileHandle.read(upToCount:)` 允许少给，所以这里转圈补齐：一段少读的日志会变成一行
  /// 「中间行损坏」，而那是会响亮报错的 —— 读一页本来是最不该报错的一条路。
  private static func read(_ handle: FileHandle, upTo count: Int) -> Data {
    var out = Data()
    while out.count < count {
      guard let chunk = try? handle.read(upToCount: count - out.count), !chunk.isEmpty else { break }
      out.append(chunk)
    }
    return out
  }

  /// 只读加载，不取写锁 —— 查看历史不该和正在运行的会话抢锁。
  /// 会读到什么由文件系统一致性保证；正在追加的尾行若写了一半会被忽略。
  public static func readWithoutLock(directory: URL, sessionID: String) throws -> [Record] {
    try readTail(directory: directory, sessionID: sessionID, from: 0).records
  }

  /// 加载时是否丢弃了无法解析的尾行。调用方应当把它当作"上次崩在写入中途"的信号。
  public private(set) var ignoredTrailingLine = false

  private static func parse(_ url: URL) throws -> (records: [Record], ignoredTail: Bool) {
    let tail = try readTail(url: url, from: 0)
    return (tail.records, tail.ignoredTail)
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
