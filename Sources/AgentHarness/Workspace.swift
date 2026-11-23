import Foundation
import AgentCore

/// 工作区：code mode 里唯一被允许真实触碰的文件范围。
///
/// 这是 `effect` 门的落地：模型脚本里没有 fs，只有这里暴露出去的几个具名函数，
/// 而每个写操作都要先过 Journal 的 claim。
public final class Workspace {
  public let root: URL
  /// 单次读取上限。读文件是唯一会无节制往 context 里塞东西的地方。
  public let maxReadBytes: Int

  public init(root: URL, maxReadBytes: Int = 256 * 1024) throws {
    // 解析符号链接后再当基准，否则 workspace 自己是个软链时会误判越界
    let resolved = root.resolvingSymlinksInPath().standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
          isDirectory.boolValue else {
      throw WorkspaceError.notADirectory(root.path)
    }
    self.root = resolved
    self.maxReadBytes = maxReadBytes
  }

  /// 把模型给的相对路径解析成绝对路径，越界一律拒绝。
  /// 绝对路径直接报错而不是猜：静默把它当相对路径会让模型以为写到了 `/etc/...`。
  public func resolve(_ relative: String) throws -> URL {
    guard !relative.hasPrefix("/") else {
      throw WorkspaceError.absolutePathNotAllowed(relative)
    }
    let candidate = root.appendingPathComponent(relative).standardizedFileURL
    let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
    guard candidate.path == root.path || candidate.path.hasPrefix(rootPath) else {
      throw WorkspaceError.pathOutsideWorkspace(relative)
    }
    try assertRealPathInsideWorkspace(candidate, rootPath: rootPath, relative: relative)
    return candidate
  }

  /// 检查真实位置，挡住「软链指向外面」这条路。
  ///
  /// 不能只查 candidate 自己：write/edit 会新建文件，那一刻 candidate 还不存在，但它的某个
  /// 祖先目录可能是工作区内的软链（模型能用 exec 造出来）。只对已存在路径做 realpath 复查会
  /// 漏掉这类越界，而 write/edit 走的是父进程 FileManager、不经过 seatbelt —— 一旦漏掉就是
  /// 真正的越权写。所以这里向上找到「最近的已存在祖先」做复查。
  private func assertRealPathInsideWorkspace(_ candidate: URL, rootPath: String, relative: String) throws {
    var probe = candidate
    while !FileManager.default.fileExists(atPath: probe.path) {
      let parent = probe.deletingLastPathComponent()
      guard parent.path != probe.path else { break }   // 走到文件系统根仍不存在：后面的复查会拒绝
      probe = parent
    }
    let real = probe.resolvingSymlinksInPath().standardizedFileURL
    guard real.path == root.path || real.path.hasPrefix(rootPath) else {
      throw WorkspaceError.pathOutsideWorkspace(relative)
    }
  }

  public func read(_ path: String) throws -> String {
    let url = try resolve(path)
    // 目录存在但不该用 read —— 报 "no such file" 会把模型引向完全错误的修正方向
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
      throw WorkspaceError.isADirectory(path)
    }
    guard let data = FileManager.default.contents(atPath: url.path) else {
      throw WorkspaceError.notFound(path)
    }
    if data.count > maxReadBytes {
      let head = String(decoding: data.prefix(maxReadBytes), as: UTF8.self)
      return head + "\n…[截断：文件 \(data.count) 字节，已读前 \(maxReadBytes)]"
    }
    return String(decoding: data, as: UTF8.self)
  }

  public func list(_ path: String) throws -> String {
    let url = try resolve(path)
    let entries = try FileManager.default.contentsOfDirectory(atPath: url.path)
    return entries.sorted().joined(separator: "\n")
  }

  /// 极简搜索：code mode 下模型需要它来做高扇出的只读聚合。
  ///
  /// 两条被真实模型逼出来的约定：
  /// - **支持正则**（`TODO|FIXME` 是模型最自然的写法）。模式无法解析时退回字面量匹配，
  ///   两种用法都不会静默返回空。
  /// - **无匹配返回空串**，不是 "(no match)" 之类的占位文本 —— 占位串会被模型当成命中内容计入统计。
  public func grep(_ pattern: String, _ path: String, limit: Int = 200) throws -> String {
    let url = try resolve(path)
    let regex = try? NSRegularExpression(pattern: pattern)
    var hits: [String] = []
    let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])
    while let file = enumerator?.nextObject() as? URL, hits.count < limit {
      guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
            let data = FileManager.default.contents(atPath: file.path), data.count < maxReadBytes,
            let text = String(data: data, encoding: .utf8) else { continue }
      let relative = file.resolvingSymlinksInPath().path
        .replacingOccurrences(of: root.path, with: "")
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let matched: Bool
        if let regex {
          matched = regex.firstMatch(in: String(line), range: NSRange(line.startIndex..., in: line)) != nil
        } else {
          matched = line.contains(pattern)
        }
        guard matched else { continue }
        hits.append("\(relative):\(number + 1): \(line.trimmingCharacters(in: .whitespaces))")
        if hits.count >= limit { break }
      }
    }
    return hits.joined(separator: "\n")
  }

  /// 写入是 effect 门后的动作：调用方负责先 claim。
  public func write(_ path: String, _ content: String) throws -> String {
    let url = try resolve(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data(content.utf8).write(to: url, options: .atomic)
    return "已写入 \(content.utf8.count) 字节到 \(path)"
  }

  /// 文本替换。找不到目标串时必须失败，否则模型会以为改成功了。
  ///
  /// **只替换第一次出现**，与能力表 summary（`Toolkit.capabilities`）的承诺一致。
  /// 曾经这里用 `replacingOccurrences` 替换全部：模型说「改第一处 `clamp(`」时，
  /// 整文件的同名调用会被静默批量改掉 —— 对配置/测试文件是毁灭性的。
  public func edit(_ path: String, find: String, replace: String) throws -> String {
    let url = try resolve(path)
    guard let data = FileManager.default.contents(atPath: url.path),
          let original = String(data: data, encoding: .utf8) else {
      throw WorkspaceError.notFound(path)
    }
    guard let range = original.range(of: find) else {
      throw WorkspaceError.patternNotFound(path)
    }
    let updated = original.replacingCharacters(in: range, with: replace)
    try Data(updated.utf8).write(to: url, options: .atomic)
    return "edited \(path): 仅替换首次出现，\(original.count - updated.count) 字符净变化"
  }
}

public enum WorkspaceError: Error, CustomStringConvertible {
  case notADirectory(String)
  case pathOutsideWorkspace(String)
  case absolutePathNotAllowed(String)
  case isADirectory(String)
  case notFound(String)
  case patternNotFound(String)

  public var description: String {
    switch self {
    case let .notADirectory(path): return "工作区根目录不存在或不是目录：\(path)"
    case let .pathOutsideWorkspace(path): return "路径越出工作区：\(path)"
    case let .absolutePathNotAllowed(path):
      return "绝对路径不被接受（请用工作区内的相对路径）: \(path)"
    case let .isADirectory(path): return "\(path) 是目录，读取内容请用 list(\(path)) 或 grep(模式, \(path))"
    case let .notFound(path): return "找不到文件：\(path)"
    case let .patternNotFound(path): return "在 \(path) 里找不到要替换的文本 —— 文件未被修改"
    }
  }
}
