import Foundation
import AgentCore

/// 会话索引：把 `sessions` 目录里的 JSONL 文件翻译成「可以回看的对话列表」。
///
/// 只读，不取写锁 —— 正在运行的会话也要出现在列表里（标注为运行中），只是不允许删除。
/// 会话正在运行的判据是写锁被占：`EventLog` 在存活期间一直持有 `LOCK_EX`。
public struct SessionIndex: Sendable {
  public struct Summary: Identifiable, Hashable, Sendable {
    public let id: String
    /// 该会话的第一条目标；没有就退回占位名。
    public let title: String
    /// 这条会话是在哪个工作目录里开的。`nil` = 日志里没有这条记录（这次改动之前建的会话）。
    public let cwd: String?
    public let lastActivity: Date
    /// 有进程正持有写锁（即正在运行）。
    public let isRunning: Bool

    public init(id: String, title: String, cwd: String? = nil,
                lastActivity: Date, isRunning: Bool) {
      self.id = id; self.title = title; self.cwd = cwd
      self.lastActivity = lastActivity; self.isRunning = isRunning
    }
  }

  public enum IndexError: Error, CustomStringConvertible {
    case running(String)
    case unsafeID(String)
    case missing(String)

    public var description: String {
      switch self {
      case let .running(id): return "会话 \(id) 正在运行，先结束它再删除"
      case let .unsafeID(id): return "会话名不合法：\(id)"
      case let .missing(id): return "找不到这条会话：\(id)"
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

  /// 列表里的一组：一个时间分段的标题和它下面的会话。
  public struct Group: Identifiable, Sendable, Hashable {
    public let title: String
    public let sessions: [Summary]
    public var id: String { title }

    public init(title: String, sessions: [Summary]) {
      self.title = title; self.sessions = sessions
    }
  }

  /// 没有记录项目的会话（这次改动之前建的）。**不猜它们属于哪个项目** ——
  /// 猜错就是把两段历史混在一起，那比多一行「更早的会话」严重得多。
  public static let unattributedCwd = ""

  /// 一个项目：一个工作目录，和它下面全部的会话。
  public struct Project: Identifiable, Sendable, Hashable {
    /// 解析过别名之后的工作目录；空串表示没有记录（见 `unattributedCwd`）。
    public let cwd: String
    public let sessions: [Summary]
    public var id: String { cwd }
    public var isUnattributed: Bool { cwd == SessionIndex.unattributedCwd }

    public init(cwd: String, sessions: [Summary]) {
      self.cwd = cwd; self.sessions = sessions
    }

    /// 列表上显示的名字：路径最后一段。未归属的那一桶用一个说得清楚的标签，
    /// 而不是把空路径画出来。
    public var name: String {
      if isUnattributed { return "更早的会话" }
      let last = URL(fileURLWithPath: cwd).lastPathComponent
      return last.isEmpty ? cwd : last
    }
  }

  /// 把旧路径解析到它现在的路径。
  ///
  /// 别名是**项目级**的事实（「这个项目现在在别处」），不是每条会话各写一遍 ——
  /// 所以一次「重新指向」是一条映射，而不是改 N 个日志文件。日志因此保持只追加。
  ///
  /// 有环时停在当前位置：别名是用户给的，两个互指的别名不能让这里转圈。
  public static func resolve(_ cwd: String, aliases: [String: String]) -> String {
    var current = cwd
    var seen: Set<String> = [current]
    while let next = aliases[current], next != current, !seen.contains(next) {
      current = next
      seen.insert(next)
    }
    return current
  }

  /// 「唯一候选」的重接建议：值得接过来的那个项目，没有就返回 nil。
  ///
  /// **只在唯一候选时才给** —— 有多个就不猜：猜错是把两段历史混在一起，
  /// 那比多问一句严重得多。这条规则的**全部**就是这一句，所以它是一个纯函数、有测试守着。
  ///
  /// `exists` 由调用方注入（目录在不在是平台的事），规则本身不碰磁盘。
  public static func relinkCandidate(projects: [Project], target: String,
                                     exists: (String) -> Bool) -> Project? {
    // 目标文件夹已经有会话了：它不是一个新项目，没什么可接的
    let existing = projects.first { $0.cwd == target }?.sessions.count ?? 0
    guard existing == 0 else { return nil }
    let orphans = projects.filter {
      !$0.isUnattributed && !$0.sessions.isEmpty && !exists($0.cwd)
    }
    guard orphans.count == 1 else { return nil }
    return orphans.first
  }

  /// 按项目归组：项目之间按各自最新一条会话倒序，项目内部同样倒序。
  /// `hidden` 是「从列表移除过」的项目：**它们只是不在这里列出来，会话一个都没动**。
  /// 过滤发生在这条纯函数里而不是视图里，所以「移除之后真的消失」是可以被测的。
  public static func projects(_ sessions: [Summary],
                              aliases: [String: String] = [:],
                              hidden: Set<String> = []) -> [Project] {
    var buckets: [String: [Summary]] = [:]
    for summary in sessions {
      // 没有项目记录的旧会话**也走别名**：认出「这一桶就是那个项目」的唯一办法是读者说一句，
      // 而别名表正好能表达这件事（旧键是空串）。
      let key = resolve(summary.cwd ?? unattributedCwd, aliases: aliases)
      buckets[key, default: []].append(summary)
    }
    return buckets
      .filter { !hidden.contains($0.key) }
      .map { Project(cwd: $0.key, sessions: $0.value.sorted { $0.lastActivity > $1.lastActivity }) }
      .sorted { ($0.sessions.first?.lastActivity ?? .distantPast)
              > ($1.sessions.first?.lastActivity ?? .distantPast) }
  }

  /// 列表的两条规则：先按搜索词筛，再按「今天 / 昨天 / 过去 7 天 / 更早」分组。
  ///
  /// 抽成纯函数放在这里，是因为它们是**规则**而不是排版：时间是最自然的目录、
  /// 空组不出现、**只搜标题**（搜正文要读每个文件，而那正是这个 shell 处处在避免的成本）。
  /// 规则写在视图里就只能靠看。
  /// Pin 住的那些会话自成一组，排在最上面。
  public static let pinnedGroupTitle = "Pin"

  public static func groups(_ sessions: [Summary], query: String, pinned: Set<String> = [],
                            now: Date = Date(),
                            calendar: Calendar = .current) -> [Group] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let matching = needle.isEmpty
      ? sessions
      : sessions.filter { $0.title.lowercased().contains(needle) }

    // Pin 是**把一条从时间轴里抬出来**，不是给它加个标记：抬出来才叫「一直在最上面」，
    // 留在原来的日子组里再加个图钉，位置还是会随着别的会话变。
    let lifted = matching.filter { pinned.contains($0.id) }
    let bucketed = matching.filter { !pinned.contains($0.id) }

    var today: [Summary] = []
    var yesterday: [Summary] = []
    var week: [Summary] = []
    var older: [Summary] = []
    for summary in bucketed {
      if calendar.isDateInToday(summary.lastActivity) {
        today.append(summary)
      } else if calendar.isDateInYesterday(summary.lastActivity) {
        yesterday.append(summary)
      } else if let days = calendar.dateComponents([.day], from: summary.lastActivity, to: now).day,
                days < 7 {
        week.append(summary)
      } else {
        older.append(summary)
      }
    }
    let sections = [Group(title: "今天", sessions: today),
                    Group(title: "昨天", sessions: yesterday),
                    Group(title: "过去 7 天", sessions: week),
                    Group(title: "更早", sessions: older)]
      .filter { !$0.sessions.isEmpty }
    // 搜索结果里 Pin 仍然排在最前：那一条确实匹配，只是它同时还是被 Pin 住的。
    guard !lifted.isEmpty else { return sections }
    return [Group(title: pinnedGroupTitle, sessions: lifted)] + sections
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
      let header = Self.header(in: url)
      summaries.append(Summary(id: id,
                               title: header.title ?? Self.untitled,
                               cwd: header.cwd,
                               lastActivity: modified,
                               isRunning: Self.isLocked(at: Self.lockURL(sessionsDirectory, id))))
    }
    return summaries.sorted { $0.lastActivity > $1.lastActivity }
  }

  /// 这条会话此刻有没有人在写。判据就是文件上的那把写锁（flock），所以**别的进程**在跑也算 ——
  /// 界面里那个「运行中」和读取端这条判断必须看同一件事，不能有一处另算一遍。
  public func isRunning(_ id: String) -> Bool {
    guard Self.isSafeID(id) else { return false }
    return Self.isLocked(at: Self.lockURL(sessionsDirectory, id))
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

  /// 把一条会话复制成新的一条（Fork），返回新会话的 id。
  ///
  /// 复制的是**日志本身**，不是「从某一条开始重放」：Fork 出来的那条要能脱离原会话独立活下去，
  /// 而复制一段只追加的文件正好是这个意思 —— 原会话之后写什么，与它无关。
  ///
  /// 改动记录（journal）一起带过来：Fork 出来的一条应当记得「哪些改动此前已经做过」，
  /// 否则它会以为自己第一次做那些事，把同样的改动再做一遍。
  ///
  /// 正在运行的会话不能 Fork：它的日志正被另一个写入者追加，复制到的是半截。
  @discardableResult
  public func fork(_ id: String, to newID: String) throws -> String {
    guard Self.isSafeID(id), Self.isSafeID(newID) else { throw IndexError.unsafeID(id) }
    guard !Self.isLocked(at: Self.lockURL(sessionsDirectory, id)) else { throw IndexError.running(id) }
    let fm = FileManager.default
    let source = sessionsDirectory.appendingPathComponent("\(id).jsonl")
    guard fm.fileExists(atPath: source.path) else { throw IndexError.missing(id) }
    let target = sessionsDirectory.appendingPathComponent("\(newID).jsonl")
    try? fm.removeItem(at: target)
    try fm.copyItem(at: source, to: target)
    for suffix in ["sqlite", "sqlite-wal", "sqlite-shm"] {
      let from = journalsDirectory.appendingPathComponent("\(id).\(suffix)")
      guard fm.fileExists(atPath: from.path) else { continue }
      let to = journalsDirectory.appendingPathComponent("\(newID).\(suffix)")
      try? fm.removeItem(at: to)
      try? fm.copyItem(at: from, to: to)
    }
    return newID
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

  /// 会话文件开头那两件事：它的标题，以及它属于哪个项目。
  ///
  /// 只读到够找到它们为止：会话可能很长，列表刷新不该把整个文件读进来。
  /// `sessionStarted` 在日志最前面且只写一次，所以和标题一趟就能读完。
  private static func header(in url: URL) -> (title: String?, cwd: String?) {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return (nil, nil) }
    defer { try? handle.close() }
    var buffer = Data()
    let cap = 128 * 1024
    while buffer.count < cap {
      guard let chunk = try? handle.read(upToCount: 32 * 1024), !chunk.isEmpty else { break }
      buffer.append(chunk)
      let found = parse(in: buffer, complete: true)
      if found.title != nil, found.cwd != nil { return found }
    }
    return parse(in: buffer, complete: buffer.last == 0x0A)
  }

  /// 逐行解码事件，找第一条用户目标与那条项目记录。
  /// 最后一行可能是被读取截断的半行，必须丢掉。
  private static func parse(in data: Data, complete: Bool) -> (title: String?, cwd: String?) {
    var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
    if !complete, !lines.isEmpty { lines.removeLast() }
    var title: String?
    var cwd: String?
    for line in lines {
      guard let decoded = try? JSONDecoder().decode(StoredLine.self, from: Data(line.utf8)) else { continue }
      switch decoded.event {
      case let .userPrompt(text, _):
        // 一个字都没写、只发了一张图也是正常的提问。那种会话没有标题，而**空字符串不是标题** ——
        // 它绕过了 `?? untitled`，让侧边栏那一行看起来像坏了。
        let clean = tidy(text)
        if title == nil, !clean.isEmpty { title = clean }
      case let .sessionStarted(path): if cwd == nil { cwd = path }
      default: break
      }
    }
    return (title, cwd)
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
