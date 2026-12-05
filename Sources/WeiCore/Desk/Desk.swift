#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import Foundation
import os

/// 工作台：模型可以自己整理的目录。
///
/// 三个根：
/// - desk/tasks/<id>/   每个任务自己的文件夹（模型可自由整理）
/// - inbox/             用户给的文件（下一阶段）
/// - outputs/           可以拿走的产出（下一阶段）
///
/// 所有模型可达的路径都限制在任务的文件夹内；越界、绝对路径、软链祖先一律拒绝。
struct DeskEntry: Identifiable, Hashable, Sendable {
  let id: String
  let name: String
  let relativePath: String
  let isDirectory: Bool
  let depth: Int
  let size: Int
  let modifiedAt: Date?
}

enum DeskError: Error, CustomStringConvertible {
  case invalidTaskID(String)
  case absolutePath(String)
  case outsideTask(String)
  case readTooLarge(String)
  case writeTooLarge(String)
  case missing(String)
  case notAFile(String)

  var description: String {
    switch self {
    case let .invalidTaskID(id): return "非法任务标识：\(id)"
    case let .absolutePath(p): return "不能使用绝对路径：\(p)"
    case let .outsideTask(p): return "路径不在任务文件夹里：\(p)"
    case let .readTooLarge(p): return "文件太大，先分块读：\(p)"
    case let .writeTooLarge(p): return "写入内容太大（上限 512KB）：\(p)"
    case let .missing(p): return "文件不存在：\(p)"
    case let .notAFile(p): return "不是一个文件：\(p)"
    }
  }
}

final class Desk: @unchecked Sendable {
  private static let log = Logger(subsystem: "dev.wei.app", category: "desk")
  let root: URL
  let tasksRoot: URL
  let inboxRoot: URL
  let outputsRoot: URL

  private let maxRead = 128 * 1024
  private let maxWrite = 512 * 1024

  init(root: URL) throws {
    self.root = root.standardizedFileURL
    tasksRoot = self.root.appendingPathComponent("desk/tasks", isDirectory: true)
    inboxRoot = self.root.appendingPathComponent("inbox", isDirectory: true)
    outputsRoot = self.root.appendingPathComponent("outputs", isDirectory: true)
    for url in [self.root, tasksRoot, inboxRoot, outputsRoot] {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
  }

  // MARK: - 任务文件夹

  static func isValidTaskID(_ id: String) -> Bool {
    let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          !trimmed.hasPrefix("."),
          !trimmed.contains("/"),
          !trimmed.contains("\\"),
          !trimmed.contains("..") else {
      return false
    }
    return true
  }

  func taskFolder(_ id: String) -> URL {
    let safe = Self.isValidTaskID(id) ? id : "invalid_task"
    return tasksRoot.appendingPathComponent(safe, isDirectory: true)
  }

  func ensureTask(_ id: String) throws -> URL {
    guard Self.isValidTaskID(id) else { throw DeskError.invalidTaskID(id) }
    let folder = taskFolder(id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  func writeBrief(_ id: String, _ text: String) throws {
    try writeFile(at: ensureTask(id).appendingPathComponent("BRIEF.md"), text)
  }

  func readContext(_ id: String) -> String {
    let url = taskFolder(id).appendingPathComponent("CONTEXT.md")
    // 还没有上下文文件是正常状态（任务第一次跑之前不会有），只有真读失败才留痕 ——
    // 否则每个新任务都会刷一条 error。
    guard FileManager.default.fileExists(atPath: url.path) else { return "" }
    do {
      return try String(contentsOf: url, encoding: .utf8)
    } catch {
      Self.log.error("read context failed for task \(id, privacy: .public): \(String(describing: error), privacy: .public)")
      return ""
    }
  }

  func writeResult(_ id: String, _ text: String) throws {
    try writeFile(at: ensureTask(id).appendingPathComponent("RESULT.md"), text)
  }

  // MARK: - 模型可调用的文件操作

  func list(taskID: String, path: String = "") throws -> [DeskEntry] {
    let base = try resolve(taskID: taskID, path: path)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: base.path, isDirectory: &isDirectory) else {
      throw DeskError.missing(path.isEmpty ? "." : path)
    }
    guard isDirectory.boolValue else { return [entry(base, taskID: taskID, depth: 0)] }

    var result: [DeskEntry] = []
    let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .nameKey, .contentModificationDateKey]
    let rootDepth = path.isEmpty ? 0 : path.split(separator: "/").count
    if let enumerator = FileManager.default.enumerator(at: base,
                                                       includingPropertiesForKeys: keys,
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
      for case let url as URL in enumerator {
        if result.count >= 200 { break }
        let values = try? url.resourceValues(forKeys: Set(keys))
        let isDir = values?.isDirectory ?? false
        let relative = relativePath(of: url, in: taskFolder(taskID))
        let depth = relative.split(separator: "/").count - 1
        if depth > 3 { continue }
        result.append(DeskEntry(id: taskID + ":" + relative,
                                name: url.lastPathComponent,
                                relativePath: relative,
                                isDirectory: isDir,
                                depth: max(0, depth - rootDepth),
                                size: values?.fileSize ?? 0,
                                modifiedAt: values?.contentModificationDate))
      }
    }
    return result.sorted { $0.relativePath < $1.relativePath }
  }

  func read(taskID: String, path: String) throws -> String {
    let url = try resolve(taskID: taskID, path: path)
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
    if values?.isDirectory == true { throw DeskError.notAFile(path) }
    guard let size = values?.fileSize else { throw DeskError.missing(path) }
    guard size <= maxRead else { throw DeskError.readTooLarge(path) }
    guard let data = FileManager.default.contents(atPath: url.path) else { throw DeskError.missing(path) }
    return String(decoding: data, as: UTF8.self)
  }

  /// 给宿主侧统计/解析用的一次性读取：不把整份数据交给 JS，只在 Swift 里处理。
  /// 路径安全仍走 resolve；上限比普通 read 大，但仍然有硬顶。
  func readForData(taskID: String, path: String, maxBytes: Int = 8 * 1024 * 1024) throws -> String {
    let url = try resolve(taskID: taskID, path: path)
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
    if values?.isDirectory == true { throw DeskError.notAFile(path) }
    guard let size = values?.fileSize else { throw DeskError.missing(path) }
    guard size <= maxBytes else { throw DeskError.readTooLarge(path) }
    guard let data = FileManager.default.contents(atPath: url.path) else { throw DeskError.missing(path) }
    return String(decoding: data, as: UTF8.self)
  }

  @discardableResult
  func write(taskID: String, path: String, content: String) throws -> Int {
    let url = try resolve(taskID: taskID, path: path)
    try writeFile(at: url, content)
    return content.utf8.count
  }

  func makeFolder(taskID: String, path: String) throws {
    let url = try resolve(taskID: taskID, path: path)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  func move(taskID: String, from: String, to: String) throws {
    let source = try resolve(taskID: taskID, path: from)
    let target = try resolve(taskID: taskID, path: to)
    guard FileManager.default.fileExists(atPath: source.path) else { throw DeskError.missing(from) }
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: target.path) {
      try FileManager.default.removeItem(at: target)
    }
    try FileManager.default.moveItem(at: source, to: target)
  }

  // MARK: - 界面用的树

  func tree() -> [DeskEntry] {
    var result: [DeskEntry] = []
    let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
    guard let enumerator = FileManager.default.enumerator(at: tasksRoot,
                                                           includingPropertiesForKeys: keys,
                                                           options: [.skipsHiddenFiles]) else { return [] }
    for case let url as URL in enumerator {
      if result.count >= 240 { break }
      let values = try? url.resourceValues(forKeys: Set(keys))
      let relative = relativePath(of: url, in: tasksRoot)
      let depth = relative.split(separator: "/").count - 1
      if depth > 2 { continue }
      result.append(DeskEntry(id: "desk:" + relative,
                              name: url.lastPathComponent,
                              relativePath: relative,
                              isDirectory: values?.isDirectory ?? false,
                              depth: depth,
                              size: values?.fileSize ?? 0,
                              modifiedAt: values?.contentModificationDate))
    }
    return result.sorted { $0.relativePath < $1.relativePath }
  }

  func reveal(_ url: URL) {
    #if os(macOS)
    NSWorkspace.shared.activateFileViewerSelecting([url])
    #else
    _ = url
    #endif
  }

  // MARK: - 路径安全

  private func resolve(taskID: String, path: String) throws -> URL {
    guard Self.isValidTaskID(taskID) else { throw DeskError.invalidTaskID(taskID) }
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("/") { throw DeskError.absolutePath(trimmed) }
    let base = taskFolder(taskID).standardizedFileURL
    let candidate = base.appendingPathComponent(trimmed.isEmpty ? "." : trimmed).standardizedFileURL
    let basePath = base.path
    guard candidate.path == basePath || candidate.path.hasPrefix(basePath + "/") else {
      throw DeskError.outsideTask(path)
    }
    // 对最近的已存在祖先做 realpath 复查，挡住「软链指向外面」。
    var probe = candidate
    while !FileManager.default.fileExists(atPath: probe.path) {
      let parent = probe.deletingLastPathComponent()
      if parent.path == probe.path { break }
      probe = parent
    }
    let real = probe.resolvingSymlinksInPath().standardizedFileURL
    let realBase = base.resolvingSymlinksInPath().standardizedFileURL
    guard real.path == realBase.path || real.path.hasPrefix(realBase.path + "/") else {
      throw DeskError.outsideTask(path)
    }
    return candidate
  }

  private func writeFile(at url: URL, _ content: String) throws {
    let data = Data(content.utf8)
    guard data.count <= maxWrite else { throw DeskError.writeTooLarge(url.lastPathComponent) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
  }

  private func relativePath(of url: URL, in base: URL) -> String {
    let basePath = base.standardizedFileURL.path
    let path = url.standardizedFileURL.path
    guard path.hasPrefix(basePath + "/") else { return url.lastPathComponent }
    return String(path.dropFirst(basePath.count + 1))
  }

  private func entry(_ url: URL, taskID: String, depth: Int) -> DeskEntry {
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
    let relative = relativePath(of: url, in: taskFolder(taskID))
    return DeskEntry(id: taskID + ":" + relative,
                     name: url.lastPathComponent,
                     relativePath: relative,
                     isDirectory: values?.isDirectory ?? false,
                     depth: depth,
                     size: values?.fileSize ?? 0,
                     modifiedAt: values?.contentModificationDate)
  }
}
