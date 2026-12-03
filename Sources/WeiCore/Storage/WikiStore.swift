import Foundation
import os

/// 记忆库（`Documents/Wei/memory/`）的文件管理。
///
/// 和 Desk 同一条纪律：所有路径限制在 memoryRoot 内，越界、绝对路径、软链祖先一律拒绝。
/// 页面是 markdown 文件 —— agent 维护、人可读可改；搜索索引由 WikiCenter 写 search_doc。
struct WikiPage: Sendable, Hashable {
  /// 相对 memoryRoot 的路径，例如 "entities/lin-yi.md"。
  let path: String
  let title: String
  /// 第一行实质内容，相关性打分和目录页共用，省得每次再读一遍文件。
  let excerpt: String
  let size: Int
  let modifiedAt: Date?
}

enum WikiError: Error, CustomStringConvertible {
  case invalidPath(String)
  case missing(String)
  case notMarkdown(String)

  var description: String {
    switch self {
    case let .invalidPath(p): return "记忆库路径不合法：\(p)"
    case let .missing(p): return "记忆库里没有这个页面：\(p)"
    case let .notMarkdown(p): return "记忆库页面必须是 .md：\(p)"
    }
  }
}

final class WikiStore: @unchecked Sendable {
  private static let log = Logger(subsystem: "dev.wei.app", category: "wiki")
  let root: URL

  /// 允许的一级目录。编译器只能往这些分区写，防止页面结构失控。
  static let sections = ["entities", "decisions", "topics", "open-loops"]

  init(root: URL) {
    self.root = root.standardizedFileURL
  }

  // MARK: - 路径安全

  /// 只允许 `<section>/<slug>.md` 或根级单个 .md 文件；拒绝 ..、绝对路径、软链逃逸。
  static func isValidPagePath(_ path: String) -> Bool {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasSuffix(".md"), !trimmed.hasPrefix("/"), !trimmed.contains("..") else {
      return false
    }
    let parts = trimmed.split(separator: "/").map(String.init)
    guard parts.count == 2, sections.contains(parts[0]) else { return false }
    let filename = parts[1]
    guard filename.hasSuffix(".md"), filename != "index.md" else { return false }
    let slug = String(filename.dropLast(3))
    guard !slug.isEmpty else { return false }
    return slug.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
  }

  private func resolve(_ path: String) throws -> URL {
    guard Self.isValidPagePath(path) else { throw WikiError.invalidPath(path) }
    // root 可能还没建（首次写入前），先建好再做软链祖先复查，否则探针会爬出 base。
    try? ensureRoot()
    let base = root.standardizedFileURL
    let candidate = base.appendingPathComponent(path).standardizedFileURL
    let basePath = base.path
    guard candidate.path.hasPrefix(basePath + "/") else { throw WikiError.invalidPath(path) }
    // 软链祖先复查，与 Desk.resolve 同一条防线。
    var probe = candidate
    while !FileManager.default.fileExists(atPath: probe.path) {
      let parent = probe.deletingLastPathComponent()
      if parent.path == probe.path { break }
      probe = parent
    }
    let real = probe.resolvingSymlinksInPath().standardizedFileURL
    let realBase = base.resolvingSymlinksInPath().standardizedFileURL
    guard real.path == realBase.path || real.path.hasPrefix(realBase.path + "/") else {
      throw WikiError.invalidPath(path)
    }
    return candidate
  }

  // MARK: - 读写

  func ensureRoot() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  func list() -> [WikiPage] {
    var result: [WikiPage] = []
    let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
    guard let enumerator = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: keys,
      options: [.skipsHiddenFiles]) else { return [] }
    for case let url as URL in enumerator {
      guard url.pathExtension == "md", url.lastPathComponent != "index.md" else { continue }
      let relative = Self.relativePath(of: url, in: root)
      guard Self.isValidPagePath(relative) else { continue }
      let values = try? url.resourceValues(forKeys: Set(keys))
      // 一次读内容同时拿标题和摘要：页面都很小，比为标题单独读一遍文件便宜。
      let content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
      result.append(WikiPage(path: relative,
                             title: Self.title(from: content, fallback: url),
                             excerpt: Self.excerpt(of: content),
                             size: values?.fileSize ?? 0,
                             modifiedAt: values?.contentModificationDate))
    }
    return result.sorted { $0.path < $1.path }
  }

  func read(_ path: String) throws -> String {
    let url = try resolve(path)
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw WikiError.missing(path)
    }
    return try String(contentsOf: url, encoding: .utf8)
  }

  @discardableResult
  func write(_ path: String, content: String) throws -> Int {
    let url = try resolve(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data(content.utf8).write(to: url, options: .atomic)
    return content.utf8.count
  }

  func delete(_ path: String) throws {
    let url = try resolve(path)
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw WikiError.missing(path)
    }
    try FileManager.default.removeItem(at: url)
  }

  // MARK: - index.md

  /// 目录页：每页一行「标题 — 一句话」。由 WikiCenter 在编译后重建，
  /// 是「有哪些记忆」的唯一清单，进 system prompt 时按预算截断。
  func writeIndex(_ lines: [String]) throws {
    try ensureRoot()
    let content = "# 记忆库目录\n\n" + lines.joined(separator: "\n") + "\n"
    try Data(content.utf8).write(to: root.appendingPathComponent("index.md"), options: .atomic)
  }

  // MARK: - 工具

  /// 页面标题：内容里第一个 `# ` 标题，没有就用文件名。
  static func title(from content: String, fallback url: URL) -> String {
    for line in content.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("# ") {
        return String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
      }
    }
    return url.deletingPathExtension().lastPathComponent
  }

  /// 一句话摘要：第一个非空、非标题、非分隔线的行，截 120 字。
  static func excerpt(of content: String) -> String {
    for line in content.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed == "---" { continue }
      return trimmed.count > 120 ? String(trimmed.prefix(120)) + "…" : trimmed
    }
    return ""
  }

  private static func relativePath(of url: URL, in base: URL) -> String {
    let basePath = base.standardizedFileURL.path
    let path = url.standardizedFileURL.path
    guard path.hasPrefix(basePath + "/") else { return url.lastPathComponent }
    return String(path.dropFirst(basePath.count + 1))
  }
}
