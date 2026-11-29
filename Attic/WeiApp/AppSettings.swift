import AgentCore
import AgentHarness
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
  /// 第一栏列出来的那些文件夹，**顺序就是它们被加进来的顺序**（新的在最前）。
  ///
  /// 曾经是「最近用的在前」，代价是**点一下工作区它就跳到第一个**：读者正要找的那一列在他手底下
  /// 重排，而他并没有要求这件事。现在只有「添加」（见 addWorkspace）会动顺序。
  /// 名字里的 recent 与键名一起沿用：改成别的会让已经配好的列表读不回来。
  private(set) var recentWorkspaces: [String] = []
  /// 「这个项目现在在别处」：旧路径 → 新路径。项目级的一条事实，不是每条会话各写一遍。
  private(set) var projectAliases: [String: String] = [:]
  /// 从侧边栏移除过的项目。
  ///
  /// **只是不列出来，会话一个都没动** —— 把那个文件夹再加一次就回来了，那就是撤销。
  /// 移除一个列表项不该能毁掉对话，所以「删除会话」是另一件要显式勾选的事。
  private(set) var hiddenProjects: Set<String> = []
  /// 没写完的那句话，按会话 id 存。
  ///
  /// **按会话存，不是按窗口。** 输入框是同一个视图，切会话时它不会重建 —— 于是一句写了一半的话
  /// 会跟着人走到另一条会话里去，而那句话是写给别处的问题。存下来（而不是切走就丢）是因为
  /// 「写到一半去看一眼别的会话再回来」是常事，回来时它该还在。
  ///
  /// **落盘，而不是只留在内存里。** 关掉 App 再打开没写完的话还在 —— 这才是「草稿」这个词
  /// 对读者唯一有意义的意思。文字很轻，几 KB 的字典不值得为它设计生命周期。
  private(set) var drafts: [String: String] = [:]
  /// 上次离开时正在看的那条会话。
  ///
  /// 存它只为了一件事：**那条会话里还有没写完的话**。不然「新建会话 → 写一半 → 关掉 App」
  /// 之后，重新打开会停在另一条会话上，那句话虽然还在磁盘里，却没有任何一条路能走回去 ——
  /// 存了草稿却拿不回来，和没存是一样的。
  private(set) var currentSessionID = ""
  /// Pin 住的会话。
  ///
  /// 它是**列表里的一条位置**，不是会话的内容：所以既不写进会话日志，也不该让会话文件为它改一个字节。
  /// 会话删掉时这一条跟着清掉 —— 按会话存的东西，会话没了就没有意义。
  private(set) var pinnedSessions: Set<String> = []
  var workspacePath: String {
    didSet {
      defaults.set(workspacePath, forKey: Key.workspace)
      // **选中一个工作区不改这一栏的顺序。** 顺序只在「把一个文件夹加进来」时变（见 addWorkspace）——
      // 点一下就把它挪到最前面，是在读者没要求的时候重排他正要找的那一列。
      unhideProject(workspacePath)
    }
  }
  var serviceAddress: String { didSet { defaults.set(serviceAddress, forKey: Key.serviceAddress) } }
  var modelName: String { didSet { defaults.set(modelName, forKey: Key.modelName) } }
  var offline: Bool { didSet { defaults.set(offline, forKey: Key.offline) } }
  var access: AccessChoice { didSet { defaults.set(access.rawValue, forKey: Key.access) } }
  var allowNetwork: Bool { didSet { defaults.set(allowNetwork, forKey: Key.allowNetwork) } }

  // MARK: - 一次运行的上限

  /// 三条上限。**`0` = 用户没说**（留空或填 0），那时用出厂默认（见 `limits`）。
  ///
  /// 没有「关掉上限」这个状态：上限一定在。留给用户的自由只有「填多大」，
  /// 以及「不说」—— 而「不说」是没意见，不是不要保险。
  var limitTurns: Int { didSet { defaults.set(limitTurns, forKey: Key.limitTurns) } }
  var limitCostUSD: Double { didSet { defaults.set(limitCostUSD, forKey: Key.limitCostUSD) } }
  /// 界面填分钟，存的也是分钟 —— 换算成秒只发生在 `limits` 里，只有一处。
  var limitMinutes: Int { didSet { defaults.set(limitMinutes, forKey: Key.limitMinutes) } }

  /// 自己填的单价（美元 / 百万 token）。三项都是 0 = 用内置价目表。
  /// 读者关掉的 MCP 服务器（按配置里的名字）。它是一条**设置**而不是配置文件的一部分：
  /// 关掉一台服务器是在说「这段时间别用它」，而不是在改这台服务器是什么。
  ///
  /// 关掉的仍然要列出来（见 MCPHub.statuses）：一个读者看不见的开关，就是一个他撤不掉的开关。
  private(set) var disabledServers: Set<String> = []

  var priceInput: Double { didSet { defaults.set(priceInput, forKey: Key.priceInput) } }
  var priceCachedInput: Double { didSet { defaults.set(priceCachedInput, forKey: Key.priceCachedInput) } }
  var priceOutput: Double { didSet { defaults.set(priceOutput, forKey: Key.priceOutput) } }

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
    // 存的是「用户说的那个数」，没说过就是 0 —— 出厂默认**不落到盘上**，
    // 由 `limits` 现算。这样默认值将来改了，从没表过态的人也跟得上。
    limitTurns = defaults.integer(forKey: Key.limitTurns)
    limitCostUSD = defaults.double(forKey: Key.limitCostUSD)
    limitMinutes = defaults.integer(forKey: Key.limitMinutes)
    priceInput = defaults.double(forKey: Key.priceInput)
    priceCachedInput = defaults.double(forKey: Key.priceCachedInput)
    priceOutput = defaults.double(forKey: Key.priceOutput)
    recentWorkspaces = defaults.stringArray(forKey: Key.recentWorkspaces) ?? []
    projectAliases = defaults.dictionary(forKey: Key.projectAliases) as? [String: String] ?? [:]
    hiddenProjects = Set(defaults.stringArray(forKey: Key.hiddenProjects) ?? [])
    drafts = defaults.dictionary(forKey: Key.drafts) as? [String: String] ?? [:]
    currentSessionID = defaults.string(forKey: Key.currentSession) ?? ""
    pinnedSessions = Set(defaults.stringArray(forKey: Key.pinnedSessions) ?? [])
    disabledServers = Set(defaults.stringArray(forKey: Key.disabledServers) ?? [])
    refreshKeyState()
    // init 里赋值不触发 didSet，当前工作区要自己补进列表（已经有了就留在原位置）
    addWorkspace(workspacePath)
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
    static let limitTurns = "limitTurns"
    static let limitCostUSD = "limitCostUSD"
    static let limitMinutes = "limitMinutes"
    static let priceInput = "priceInput"
    static let priceCachedInput = "priceCachedInput"
    static let priceOutput = "priceOutput"
    static let pinnedSessions = "pinnedSessions"
    static let recentWorkspaces = "recentWorkspaces"
    static let projectAliases = "projectAliases"
    static let hiddenProjects = "hiddenProjects"
    static let drafts = "drafts"
    static let currentSession = "currentSessionID"
    static let disabledServers = "disabledServers"
  }

  // MARK: - 草稿

  func draft(for sessionID: String) -> String {
    sessionID.isEmpty ? "" : drafts[sessionID] ?? ""
  }

  /// 记下这一条会话没写完的话。清空就是**删掉这一条** —— 一个空字符串不是一份草稿。
  func saveDraft(_ text: String, for sessionID: String) {
    guard !sessionID.isEmpty else { return }
    if text.isEmpty {
      guard drafts.removeValue(forKey: sessionID) != nil else { return }
    } else {
      guard drafts[sessionID] != text else { return }
      drafts[sessionID] = text
    }
    defaults.set(drafts, forKey: Key.drafts)
  }

  /// 记住「现在在这条会话里」。见 `currentSessionID`。
  func rememberCurrentSession(_ sessionID: String) {
    guard !sessionID.isEmpty, currentSessionID != sessionID else { return }
    currentSessionID = sessionID
    defaults.set(sessionID, forKey: Key.currentSession)
  }

  func forgetDraft(_ sessionID: String) {
    guard drafts.removeValue(forKey: sessionID) != nil else { return }
    defaults.set(drafts, forKey: Key.drafts)
  }

  /// 会话已经被删掉的那些草稿也一起清掉。按会话存的东西，会话没了就没有意义 ——
  /// 而它是会话的**派生**，不该比会话活得久（这一条也顺手把历史遗留的孤儿清干净）。
  func pruneDrafts(keeping live: Set<String>) {
    let survivors = drafts.filter { live.contains($0.key) }
    guard survivors.count != drafts.count else { return }
    drafts = survivors
    defaults.set(drafts, forKey: Key.drafts)
  }

  // MARK: - Pin

  func isPinned(_ sessionID: String) -> Bool {
    !sessionID.isEmpty && pinnedSessions.contains(sessionID)
  }

  /// Pin / 取消 Pin。**只动这一个集合**：会话日志一个字节都不改 ——
  /// 位置是列表的事，把它写进会话等于让一条历史记住它当时排在哪。
  func setPinned(_ sessionID: String, to pinned: Bool) {
    guard !sessionID.isEmpty else { return }
    if pinned {
      guard pinnedSessions.insert(sessionID).inserted else { return }
    } else {
      guard pinnedSessions.remove(sessionID) != nil else { return }
    }
    defaults.set(Array(pinnedSessions).sorted(), forKey: Key.pinnedSessions)
  }

  func forgetPin(_ sessionID: String) {
    setPinned(sessionID, to: false)
  }

  // MARK: - MCP 服务器的开关

  func isServerEnabled(_ name: String) -> Bool {
    !name.isEmpty && !disabledServers.contains(name)
  }

  /// 打开或关掉一台服务器。**只动这一个集合**，配置文件一个字节都不改 ——
  /// 读者在这里按下的是一次临时决定，不该顺手改写他手写的那个文件。
  func setServer(_ name: String, enabled: Bool) {
    guard !name.isEmpty else { return }
    if enabled {
      guard disabledServers.remove(name) != nil else { return }
    } else {
      guard disabledServers.insert(name).inserted else { return }
    }
    defaults.set(Array(disabledServers).sorted(), forKey: Key.disabledServers)
  }

  // MARK: - 从列表移除 / 恢复

  /// 把它从这一栏拿掉。**不碰磁盘上的任何东西**，也不碰它的会话。
  func hideProject(_ path: String) {
    guard !path.isEmpty else { return }
    hiddenProjects.insert(path)
    recentWorkspaces.removeAll { $0 == path }
    defaults.set(Array(hiddenProjects), forKey: Key.hiddenProjects)
    defaults.set(recentWorkspaces, forKey: Key.recentWorkspaces)
  }

  func unhideProject(_ path: String) {
    guard hiddenProjects.contains(path) else { return }
    hiddenProjects.remove(path)
    defaults.set(Array(hiddenProjects), forKey: Key.hiddenProjects)
  }

  // MARK: - 项目重新指向

  /// 把「旧路径的项目」接到新路径上。
  ///
  /// 做的是**加一条映射**，不是改写 N 个会话文件：归属是项目级的事实，
  /// 而改写历史代价大、不可逆，还会让「这些会话为什么换了项目」变成日志里查不到的事。
  /// 而且**永不静默写入** —— 只有读者按下「重新指向…」才会有条目。
  func relink(from old: String, to new: String) {
    // `old` 可以是空串：「更早的会话」那一桶没有路径，而它同样需要一个归入某处的办法。
    guard !new.isEmpty, old != new else { return }
    var next = projectAliases
    next[old] = new
    projectAliases = next
    defaults.set(next, forKey: Key.projectAliases)
    addWorkspace(new)
  }

  func unlink(_ old: String) {
    guard projectAliases[old] != nil else { return }
    var next = projectAliases
    next.removeValue(forKey: old)
    projectAliases = next
    defaults.set(next, forKey: Key.projectAliases)
  }

  // MARK: - 工作区列表

  /// 把一个文件夹加进这一栏。**已经有的不动位置** —— 只有新来的排到最前。
  ///
  /// 这是「列表顺序」唯一的写入口，而且只有**添加**这个动作会走它（选一个已有的工作区不走）：
  /// 顺序是读者自己攒出来的，一次点击不该把它重排。
  func addWorkspace(_ path: String) {
    guard !path.isEmpty else { return }
    // 再加一次同一个文件夹 = 把它从「移除过」里拿回来。这就是撤销，不需要第二个入口。
    unhideProject(path)
    guard !recentWorkspaces.contains(path) else { return }
    var list = recentWorkspaces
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

  // MARK: - 上限与单价

  /// 交给 `TurnLoop` 的三条上限。
  ///
  /// **它永远是有界的**：`0`（没填）由 `SessionLimits` 的构造入口补上出厂默认 ——
  /// 「不限制」这个状态在那个类型里根本不存在，所以这里也没有分支要写。
  var limits: SessionLimits {
    SessionLimits(maxTurns: limitTurns, maxCostUSD: limitCostUSD, maxSeconds: limitMinutes * 60)
  }

  /// 自己填了任意一项，就整份用自己填的 —— 一半内置一半自填的账单没人能核对。
  var pricingIsCustom: Bool { priceInput > 0 || priceCachedInput > 0 || priceOutput > 0 }

  /// 这次运行按哪份单价算钱。`nil` = 认不出这个模型，**费用上限不会生效** ——
  /// 界面必须把这句话说出来（一个静默失效的开关比没有这个开关更坏）。
  var pricing: ModelPricing? {
    if pricingIsCustom {
      return ModelPricing(inputPerMillion: priceInput,
                          cachedInputPerMillion: priceCachedInput,
                          outputPerMillion: priceOutput)
    }
    return ModelPricing.catalog(for: modelName)
  }

  /// 单价从哪来。给界面显示用：这个数会变，读者要知道自己在看谁给的价。
  var pricingSource: String {
    if pricingIsCustom { return "自己填的" }
    return pricing == nil ? "没有单价" : "内置价目表"
  }

  /// 退回出厂默认 = **把三个字段清空**（清空就是「没意见」）。
  /// 不是把默认值抄进去 —— 抄进去之后，默认值再改就与这些用户无关了。
  func resetLimits() {
    limitTurns = 0
    limitCostUSD = 0
    limitMinutes = 0
  }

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
    if let path = flow.workspacePath {
      workspacePath = path
      // 向导刚挑的文件夹是**新加进来的**，所以它排到最前。
      addWorkspace(path)
    }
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
