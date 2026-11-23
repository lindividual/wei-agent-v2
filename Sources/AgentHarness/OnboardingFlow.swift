import Foundation
import AgentCore

/// 首次使用的向导状态机。
///
/// 刻意与视图分离：步骤推进、跳过规则、每一步的放行条件都能直接测，
/// 不必靠点界面来验证。视图只负责画出来，以及把用户的选择写回来。
public struct OnboardingFlow: Equatable, Sendable {
  /// 起始页上用户选的那条路。
  public enum Destination: Equatable, Sendable {
    /// 连接自己的模型，需要 API key 与服务地址。
    case connectModel
    /// 先用示例项目试用，走内置的离线演示，零配置。
    case trySample

    public var usesOfflineDemo: Bool { self == .trySample }
  }

  public enum Step: Int, Comparable, Sendable {
    case welcome, folder, model, permissions, ready

    public static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  public private(set) var step: Step = .welcome
  public private(set) var destination: Destination = .connectModel
  /// 选定的工作区。示例路线下由 `chooseSample(at:)` 填好。
  public private(set) var workspacePath: String?
  /// API key 已经写进钥匙串。由视图在保存成功后置位 —— 这里不碰钥匙串，才测得住。
  public var hasAPIKey = false
  /// 用户正在输入、还没保存的 key。存在的唯一理由是让「继续」的放行条件能在这里被测到；
  /// 存进钥匙串之后视图会立刻清空它，它不落盘、也不进任何日志。
  public var pendingKey = ""
  public var serviceAddress = "https://api.deepseek.com"
  public var modelName = "deepseek-chat"
  /// 放宽项。默认都是最保守的那一档。
  public var allowsFullAccess = false
  public var allowsNetwork = false

  public init() {}

  /// 钥匙串里已经有，或者输入框里刚填了 —— 两者都算「填过了」。
  public var hasUsableKey: Bool {
    hasAPIKey || !pendingKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  // MARK: - 每一步的放行条件

  /// 当前这一步是否满足「继续」。不满足时按钮该禁用，并在旁边写清缺什么。
  public var canAdvance: Bool {
    switch step {
    case .welcome: return destination.usesOfflineDemo ? isWorkspaceUsable : true
    case .folder: return isWorkspaceUsable
    case .model: return isServiceAddressValid && hasUsableKey
    case .permissions, .ready: return true
    }
  }

  /// 禁用「继续」时说明缺什么。错误要给可执行的下一步，而不是只报告问题（AGENTS.md §2）。
  public var blockingHint: String? {
    guard !canAdvance else { return nil }
    switch step {
    case .welcome: return "先选一个文件夹，或改用示例项目"
    case .folder: return "选一个存在的文件夹"
    case .model:
      return isServiceAddressValid ? "填入 API key 才能继续" : "服务地址要以 http:// 或 https:// 开头"
    case .permissions, .ready: return nil
    }
  }

  public var isWorkspaceUsable: Bool {
    guard let path = workspacePath else { return false }
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
    return exists && isDirectory.boolValue
  }

  public var isServiceAddressValid: Bool {
    OpenAICompatProvider.Config.isUsableAddress(serviceAddress)
  }

  // MARK: - 用户的选择

  public mutating func chooseSample(at url: URL) {
    destination = .trySample
    workspacePath = url.path
  }

  public mutating func selectWorkspace(_ url: URL) {
    destination = .connectModel
    workspacePath = url.path
  }

  // MARK: - 推进

  public var canGoBack: Bool { step != .welcome }

  /// 前进一步。示例路线不经过「连接模型」—— 那条路本来就不需要配置。
  public mutating func advance() {
    guard canAdvance else { return }
    switch step {
    case .welcome: step = destination.usesOfflineDemo ? .permissions : .folder
    case .folder: step = .model
    case .model: step = .permissions
    case .permissions: step = .ready
    case .ready: break
    }
  }

  public mutating func goBack() {
    switch step {
    case .welcome: break
    case .folder: step = .welcome
    case .model: step = .folder
    case .permissions: step = destination.usesOfflineDemo ? .welcome : .model
    case .ready: step = .permissions
    }
  }

  /// 步骤指示器要显示哪几步。示例路线没有「连接模型」这一步，就不该占一格。
  public var visibleSteps: [Step] {
    destination.usesOfflineDemo ? [.welcome, .permissions, .ready] : [.welcome, .folder, .model, .permissions, .ready]
  }
}
