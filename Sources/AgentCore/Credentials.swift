import Foundation
import Security

/// API key 存 Keychain，不落任何配置文件。
/// 环境变量优先：CLI 与 CI 用 `DEEPSEEK_API_KEY` / `WEI_API_KEY`，桌面应用用 Keychain。
public enum Credentials {
  public static let service = "dev.wei.agent"
  private static let account = "api-key"

  public enum LoadOutcome {
    case found(String)
    case empty
    /// 条目存在但读不出来。ad-hoc 签名下每次重编译都会改变 code identity，
    /// 早先创建的条目就不再信任新二进制 —— 这必须说出来，不能静默当成「未配置」。
    case denied(OSStatus)
  }

  /// `permissive` 为真时给条目挂一个允许本机任意应用读取的 ACL。
  /// 开发期重编译不再需要重新填 key，代价是失去「只信任自己」的保护，默认关闭。
  public static func save(apiKey: String, permissive: Bool = false) throws {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    SecItemDelete(query as CFDictionary)

    var attributes = query
    attributes[kSecValueData as String] = Data(apiKey.utf8)
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    if permissive {
      var access: SecAccess?
      guard SecAccessCreate(service as CFString, nil, &access) == errSecSuccess, let access else {
        throw CredentialError.keychain(errSecParam)
      }
      attributes[kSecAttrAccess as String] = access
    }
    let status = SecItemAdd(attributes as CFDictionary, nil)
    guard status == errSecSuccess else { throw CredentialError.keychain(status) }
  }

  public static func loadOutcome() -> LoadOutcome {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    switch status {
    case errSecSuccess:
      guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
        return .denied(errSecInvalidData)
      }
      return .found(text)
    case errSecItemNotFound:
      return .empty
    default:
      return .denied(status)
    }
  }

  public static func load() -> String? {
    if case let .found(key) = loadOutcome() { return key }
    return nil
  }

  public static func delete() {
    SecItemDelete([
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ] as CFDictionary)
  }

  /// 环境变量优先，其次 Keychain
  public static func resolvedAPIKey(_ env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    if let key = env["WEI_API_KEY"] ?? env["DEEPSEEK_API_KEY"], !key.isEmpty { return key }
    return load()
  }

  public static var sourceDescription: String {
    let env = ProcessInfo.processInfo.environment
    if let key = env["WEI_API_KEY"] ?? env["DEEPSEEK_API_KEY"], !key.isEmpty {
      return "环境变量（\(key.prefix(4))…）"
    }
    switch loadOutcome() {
    case let .found(key):
      return "Keychain（\(key.prefix(4))…）"
    case .empty:
      return "未配置"
    case let .denied(status):
      let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
      return "Keychain 拒绝访问（\(message)）—— 重编译会改变签名，请重新填入 key"
    }
  }
}

public enum CredentialError: Error, CustomStringConvertible {
  case keychain(OSStatus)

  public var description: String {
    switch self {
    case let .keychain(status):
      let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
      return "Keychain 写入失败：\(message)"
    }
  }
}
