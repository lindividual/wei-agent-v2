import Foundation

/// 模型 key 的存放与解析。
///
/// 存在本机一个 0600 的文件里，**不进钥匙串**：ad-hoc 签名的二进制每次重编译都会改变
/// code identity，钥匙串里那条旧 ACL 就不认新二进制，于是每次启动都要输密码 ——
/// 开发与自动化会被彻底卡死。0600 文件是 gh / aws / npm / gcloud 这一票命令行工具的
/// 共同做法：同一个账户下的其他进程读得到，别的账户读不到。
///
/// 优先级：环境变量 > 文件。环境变量排在前面是为了 CI 与临时覆盖。
public struct CredentialStore: Sendable {
  public static let fileName = "credentials.json"

  public let fileURL: URL

  public init(runtimeRoot: URL) {
    fileURL = runtimeRoot.appendingPathComponent(Self.fileName)
  }

  public enum StoreError: Error, CustomStringConvertible {
    case empty
    case unreadable(String)
    case malformed(String)

    public var description: String {
      switch self {
      case .empty: return "key 不能为空"
      case let .unreadable(reason): return "读不到 key 文件：\(reason)"
      case let .malformed(path): return "key 文件格式不对：\(path)。删掉它，重新填一次即可。"
      }
    }
  }

  /// 环境变量最优先，其次是文件。两者都没有时返回 nil，表示还没配置。
  public func resolve(env: [String: String] = ProcessInfo.processInfo.environment) throws -> String? {
    if let key = Self.fromEnvironment(env) { return key }
    return try load()
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    guard let key = env["WEI_API_KEY"] ?? env["DEEPSEEK_API_KEY"],
          !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return key
  }

  /// 文件不存在返回 nil。文件在但解不开必须报错 —— 不能静默当成「未配置」。
  public func load() throws -> String? {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
    tightenPermissions()
    let data: Data
    do {
      data = try Data(contentsOf: fileURL)
    } catch {
      throw StoreError.unreadable(error.localizedDescription)
    }
    guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
      throw StoreError.malformed(fileURL.path)
    }
    let key = stored.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    return key.isEmpty ? nil : key
  }

  public func save(_ apiKey: String) throws {
    let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { throw StoreError.empty }
    try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                            withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    let data = try JSONEncoder().encode(Stored(apiKey: key))
    // 建文件时就带上 0600：不要出现「先宽松再收紧」的窗口
    guard FileManager.default.createFile(atPath: fileURL.path, contents: data,
                                        attributes: [.posixPermissions: 0o600]) else {
      throw StoreError.unreadable("无法写入 \(fileURL.path)")
    }
    tightenPermissions()
  }

  public func delete() throws {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
    try FileManager.default.removeItem(at: fileURL)
  }

  /// 覆盖写入时权限未必跟着变，别的工具也可能把文件改松，这里收回 0600。
  private func tightenPermissions() {
    let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
    let current = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
    guard current & 0o077 != 0 else { return }
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
  }

  private struct Stored: Codable { let apiKey: String }
}
