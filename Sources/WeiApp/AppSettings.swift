import AgentCore
import Foundation
import Observation
import SwiftUI

/// 用户可见的改动范围档位，与 `SandboxPolicy.Level` 一一对应。
enum AccessChoice: String, CaseIterable, Identifiable {
  case readOnly, workspaceWrite, fullAccess

  var id: String { rawValue }

  var label: String {
    switch self {
    case .readOnly: return "仅可读"
    case .workspaceWrite: return "可改工作区"
    case .fullAccess: return "完全访问"
    }
  }

  /// 说明这一档允许什么。设置项要写「开启后会发生什么」（AGENTS.md §2）。
  var help: String {
    switch self {
    case .readOnly: return "只看文件，不改任何东西"
    case .workspaceWrite: return "只在工作区里读写，别处不动"
    case .fullAccess: return "这台机器上任意位置都可以改，命令也不再受限（包括读到你保存的 key）"
    }
  }

  var level: SandboxPolicy.Level {
    switch self {
    case .readOnly: return .readOnly
    case .workspaceWrite: return .workspaceWrite
    case .fullAccess: return .fullAccess
    }
  }
}

/// 应用级设置。它是这些值的唯一真源：视图读写它，`SessionModel` 也从它取配置，
/// 不再各自持久化一份。
@MainActor
@Observable
final class AppSettings {
  /// API key 的可用状态。`unreadable` 必须说出来，不能静默当成「未配置」。
  enum KeyState: Equatable {
    case missing
    case ready(String)
    case unreadable(String)

    var isReady: Bool { if case .ready = self { return true }; return false }
  }

  private(set) var hasCompletedOnboarding: Bool
  /// 用过的文件夹，最近用的在前。第一栏（工作区）要列出来，所以得持久化。
  private(set) var recentWorkspaces: [String] = []
  var workspacePath: String {
    didSet {
      defaults.set(workspacePath, forKey: Key.workspace)
      rememberWorkspace(workspacePath)
    }
  }
  var serviceAddress: String { didSet { defaults.set(serviceAddress, forKey: Key.serviceAddress) } }
  var modelName: String { didSet { defaults.set(modelName, forKey: Key.modelName) } }
  var offline: Bool { didSet { defaults.set(offline, forKey: Key.offline) } }
  var access: AccessChoice { didSet { defaults.set(access.rawValue, forKey: Key.access) } }
  var allowNetwork: Bool { didSet { defaults.set(allowNetwork, forKey: Key.allowNetwork) } }

  private(set) var keyState: KeyState = .missing

  let runtimeRoot: URL
  /// key 的存放处。与界面共用同一个实例，`SessionModel`、命令行都从这里取。
  let credentials: CredentialStore
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let home = FileManager.default.homeDirectoryForCurrentUser
    let root = ProcessInfo.processInfo.environment["WEI_HOME"].map { URL(fileURLWithPath: $0) }
      ?? home.appendingPathComponent("Library/Application Support/wei")
    runtimeRoot = root
    credentials = CredentialStore(runtimeRoot: root)

    hasCompletedOnboarding = defaults.bool(forKey: Key.onboarded)
    workspacePath = defaults.string(forKey: Key.workspace) ?? ""
    serviceAddress = defaults.string(forKey: Key.serviceAddress)
      ?? OpenAICompatProvider.Config.defaultEndpoint
    modelName = defaults.string(forKey: Key.modelName) ?? OpenAICompatProvider.Config.defaultModel
    offline = defaults.object(forKey: Key.offline) as? Bool ?? true
    access = AccessChoice(rawValue: defaults.string(forKey: Key.access) ?? "") ?? .workspaceWrite
    allowNetwork = defaults.bool(forKey: Key.allowNetwork)
    recentWorkspaces = defaults.stringArray(forKey: Key.recentWorkspaces) ?? []
    refreshKeyState()
    // init 里赋值不触发 didSet，当前工作区要自己补进列表
    rememberWorkspace(workspacePath)
  }

  private enum Key {
    static let onboarded = "onboarded"
    static let workspace = "workspacePath"
    // 这两个沿用历史键名：用户已经配好的服务地址与模型，不该因为改了个键名就丢失
    static let serviceAddress = "baseURL"
    static let modelName = "model"
    static let offline = "offline"
    static let access = "access"
    static let allowNetwork = "allowNetwork"
    static let recentWorkspaces = "recentWorkspaces"
  }

  // MARK: - 工作区列表

  /// 记住一个工作区，排到最前。同一个路径不重复出现。
  private func rememberWorkspace(_ path: String) {
    guard !path.isEmpty else { return }
    var list = recentWorkspaces
    list.removeAll { $0 == path }
    list.insert(path, at: 0)
    recentWorkspaces = list
    defaults.set(list, forKey: Key.recentWorkspaces)
  }

  /// 从列表里拿掉一个条目。**只动列表，不碰磁盘上的文件夹。**
  /// 正在用的那个不允许移除 —— 否则当前工作区会从界面上消失。
  func forgetWorkspace(_ path: String) {
    guard path != workspacePath else { return }
    recentWorkspaces.removeAll { $0 == path }
    defaults.set(recentWorkspaces, forKey: Key.recentWorkspaces)
  }

  /// 这个文件夹现在还在不在。列表里要标出来，而不是等运行才报错。
  func workspaceExists(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
      && isDirectory.boolValue
  }

  // MARK: - 配置是否够用

  var isModelConfigured: Bool {
    keyState.isReady && OpenAICompatProvider.Config.isUsableAddress(serviceAddress)
  }

  var hasWorkspace: Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: workspacePath, isDirectory: &isDirectory)
      && isDirectory.boolValue
  }

  var policy: SandboxPolicy {
    // 运行数据目录里存着 key，而 exec 默认能读整个文件系统 —— 必须在这里挡住。
    SandboxPolicy(level: access.level, allowNetwork: allowNetwork,
                  readDeniedPaths: [runtimeRoot.path])
  }

  var index: SessionIndex { SessionIndex(runtimeRoot: runtimeRoot) }

  // MARK: - key

  func refreshKeyState() {
    let env = ProcessInfo.processInfo.environment
    do {
      guard let key = try credentials.resolve(env: env) else {
        keyState = .missing
        return
      }
      keyState = .ready(CredentialStore.fromEnvironment(env) != nil
                        ? "环境变量（\(key.prefix(4))…）"
                        : "本机文件（\(key.prefix(4))…）")
    } catch {
      keyState = .unreadable("\(error)")
    }
  }

  func saveKey(_ raw: String) throws {
    try credentials.save(raw)
    refreshKeyState()
  }

  func forgetKey() {
    try? credentials.delete()
    refreshKeyState()
  }

  // MARK: - 向导结果落盘

  func applyOnboarding(_ flow: OnboardingFlow) {
    if let path = flow.workspacePath { workspacePath = path }
    serviceAddress = flow.serviceAddress
    modelName = flow.modelName
    offline = flow.destination.usesOfflineDemo
    access = flow.allowsFullAccess ? .fullAccess : .workspaceWrite
    allowNetwork = flow.allowsNetwork
    refreshKeyState()
    completeOnboarding()
  }

  func completeOnboarding() {
    hasCompletedOnboarding = true
    defaults.set(true, forKey: Key.onboarded)
  }

  /// 「重新看一遍初次设置」：只重置这个标记，不动用户已经填好的配置。
  func restartOnboarding() {
    hasCompletedOnboarding = false
    defaults.set(false, forKey: Key.onboarded)
  }
}
