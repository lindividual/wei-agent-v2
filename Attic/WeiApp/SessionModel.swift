@preconcurrency import AgentCore
import AgentHarness
import AppKit
import Foundation
import Observation
import SwiftUI

/// 会话模型：把用户意图交给 `TurnLoop`，把事件流变成能渲染的对话与步骤，把状态交给 SwiftUI。
/// 所有 agent 工作都在独立线程上跑，主线程只画界面。
///
/// 配置不在这里 —— 那是 `AppSettings` 的事，这里只读它。
@MainActor
@Observable
final class SessionModel {
  enum Item: Identifiable {
    case user(id: String, date: Date, text: String, images: [ImagePart], isSteer: Bool)
    case assistant(id: String, date: Date, text: String, streaming: Bool)
    case thinking(id: String, date: Date, text: String, streaming: Bool)
    case code(id: String, date: Date, source: String, outcome: RunOutcome)
    case effect(id: String, date: Date, title: String, kind: String, outcome: EffectOutcome)
    case wait(id: String, date: Date, seconds: Double)
    case approval(id: String, date: Date, scope: String, decision: ApprovalDecision)
    case notice(id: String, date: Date, text: String)
    case error(id: String, date: Date, kind: String, message: String)

    var id: String {
      switch self {
      case let .user(id, _, _, _, _), let .assistant(id, _, _, _), let .thinking(id, _, _, _),
           let .code(id, _, _, _), let .effect(id, _, _, _, _), let .wait(id, _, _),
           let .approval(id, _, _, _), let .notice(id, _, _), let .error(id, _, _, _):
        return id
      }
    }

    /// 事件落进日志的时刻。回看时来自日志的 `ts`，实时时是当时的时间。
    var date: Date {
      switch self {
      case let .user(_, date, _, _, _), let .assistant(_, date, _, _), let .thinking(_, date, _, _),
           let .code(_, date, _, _), let .effect(_, date, _, _, _), let .wait(_, date, _),
           let .approval(_, date, _, _), let .notice(_, date, _), let .error(_, date, _, _):
        return date
      }
    }
  }

  /// 轨迹里的一步：用户视角的「它做了什么、成没成」。
  struct Step: Identifiable {
    let id: String
    let turn: Int
    let title: String
    let detail: String
    let status: StepStatus
  }

  private let settings: AppSettings

  // MARK: - 每条会话的运行态

  /// **一条会话的运行时状态**：它在跑什么、跑到哪、花了多少。
  ///
  /// 为什么要有这个类型：底层本来就是**每条会话一套** —— 日志按会话分文件、写锁在各自那个文件上、
  /// journal 也是各自的（见 `EventLog`/`Journal`）。从前外壳只有一份 `loop`/`running`，于是
  /// 「两条不同工作区的会话同时跑」只剩下另一个进程在做得到。装进这张表之后，切走不再打断别的那条：
  /// 它的增量继续落进它自己这一格，回到它时屏幕上那份就是最新的。
  ///
  /// 值类型 + 字典：字典是 `@Observable` 观察的那个属性，改一条就是改它 —— 界面照旧自动重绘。
  struct Run {
    var loop: TurnLoop?
    var toolkit: Toolkit?
    /// 会话内的行号。**每条会话自己数**，否则两条会话的行 id 会互相踩。
    var counter = 0
    /// 步骤归属的轮次。实时运行时有 `onTurnStarted` 报数，但重放旧会话时没有 ——
    /// 所以两边都靠数 `modelTurn` 事件重建：`TurnLoop` 每一轮恰好记一条。
    var stepTurn = 0
    /// requestID -> 原语请求，用来给轨迹里的动作起一个能读懂的名字。
    var requests: [String: PrimitiveRequest] = [:]
    /// 这次运行的上限与单价，在**开始的那一刻**定下来。
    /// 运行中改设置改的是「下一次」，不是正在跑的这一次 —— 上限中途变松，等于没有上限。
    var activeLimits = SessionLimits.builtIn
    var activePricing: ModelPricing?
    var items: [Item] = []
    /// **本轮正在流式累积的那两行的身份**（正文一枚、思考一枚；没有就是 nil）。
    ///
    /// 收尾认的是身份，不是「最后一行」：`TurnLoop` 收尾时先记 `.reasoning` 再记 `.modelTurn`，
    /// 而正文增量夹在两者之间到达 —— 于是收思考时最后一行是正文、收正文时最后一行是刚补上的
    /// 思考，按位置找谁都不认识谁，各自**新加**了一行，同一段话在屏幕上就是两遍。
    ///
    /// 身份为空时查一次是 O(1)，所以重放两万条事件不会退化成平方（`SessionOpenTests` 守着这条）；
    /// 有身份时从尾巴往回找 —— 流式那两行永远在窗口末尾。
    var liveAssistantID: String?
    var liveThinkingID: String?
    var steps: [Step] = []
    var running = false
    var turn = 0
    var changes = 0
    var reused = 0
    /// 最近一次模型调用实报的用量。输入区那排数字读它 —— 按**每次调用**更新，不是按每轮。
    var lastUsage: Usage?
    /// 这次运行累计的估算花费（美元）。上限是一个数字，但只有**看得见离它多远**时，
    /// 这个数字才真的在替人做决定。
    var runCostUSD = 0.0
    /// 每次请求前的上下文占用读数（锚定：provider 实报 + 增量估算）。
    var contextPressure: Projection.Pressure?
    /// 输入框里的字。**每一次改动都落进这条会话的草稿** —— 切走再回来它还在，
    /// 关掉 App 再打开也在（见 `AppSettings.drafts`）。
    var composer = ""
    /// 挂在输入区、还没发出去的图片。发出去的那一刻它们已经进了日志（见 `ImagePart`）。
    /// 它跟着会话走：拍张截图去看一眼别的会话再回来，图还在。
    var attachments: [Attachment] = []
    /// 最近一次加图片没成功时的那句话，就近显示在输入区（AGENTS §2：错误信息就近显示）。
    /// 不塞进底下的会话状态 —— 那一条讲的是运行，会把读者引到错的地方去找原因。
    var attachmentTrouble: String?
    var lastGoal = ""
    var statusMessage = "就绪"
    var actionEntries: [Journal.Entry] = []

    // MARK: 从日志建这份转录的进度

    /// 已经重放到日志的哪个字节。日志只追加，读过的字节不会再变 —— 这就是「接着读」的位置。
    ///
    /// 为什么不是「第几条」：条数没法直接寻址，拿它当游标还是得把整个文件读进来、
    /// 再把前半截丢掉 —— 那只是看起来像增量。
    var readOffset: Int64 = 0
    /// 这份转录已经从日志里建起来了吗。
    ///
    /// **「空会话」和「还没打开」是两件事**：前者是一个答案，该画空状态；后者是人还没到，
    /// 该说一句「正在打开」。只有这个标志能把它们分开 —— 分不开的时候读者看到的就是一片白，
    /// 而白既是「这里还没有内容」，也是「这里坏了」。
    var opened = false
    /// 正在后台读日志。读盘不在主线程上，所以这几帧屏幕上确实是上一批内容。
    var opening = false

    // MARK: 这一窗行在日志里的位置

    /// 每一行（记录）在文件里的起点，与读过的记录一一对应。
    /// 翻更早的页只靠它 + `lineBytes`：知道每一行在哪，就能只读那一页的字节，
    /// 而不必把记录本身留在内存里等下一次。
    var lineOffsets: [Int64] = []
    /// 每一行占多少字节，用来算一页装得下多少。
    var lineBytes: [Int] = []
    /// 哪些行是**一轮的开头**（提问）。轮是分页的单位：一页从轮的开头开始。
    var turnStarts: [Int] = []
    /// 手上这一窗行从第几行开始。它前面的行还在文件里，只是还没读进来。
    var windowStart = 0
    /// 正在往前翻一页。
    var loadingEarlier = false

    /// 这一窗之前还有更早的**内容**。
    ///
    /// 边界是**第一个提问**，不是第 0 行：日志开头那几行不是内容（「这条会话是在哪开的」
    /// 什么也不画），拿 0 当边界，翻到头之后还会杵着一个「载入更早」，点下去什么也不发生。
    var hasEarlier: Bool { windowStart > (turnStarts.first ?? 0) }
  }

  /// 每条会话的运行态。**这个外壳能同时跑几条会话，全靠这张表**。
  /// 只读交出去（测试要能看另一条会话的那一格），改一律走 `withRun`。
  private(set) var runs: [String: Run] = [:]

  /// 屏幕上这条会话的运行态。只读用；要改就 `withRun`。
  var run: Run { runs[sessionID] ?? Run() }

  /// 改**某一条**会话的运行态。所有写路径都从这里过，所以「写错会话」只有一种写法，而它很显眼。
  ///
  /// **就地改，不拷进拷出。** 从前是 `var current = runs[id]; body(&current); runs[id] = current`，
  /// 而 `Run` 里装着数组 —— 值类型 + 写时复制：拷出来那一刻 buffer 的引用计数变成 2，
  /// 于是闭包里的第一次 append 就把**整个数组**复制一份。重放一条会话是「每条事件一次
  /// withRun」，于是第 i 条事件复制 i 个元素，整场重放是 n²/2 次拷贝（实测 8000 条：
  /// 140ms 对 0.9ms）。下标直接给出 inout，buffer 从头到尾只有一个持有者。
  func withRun(_ id: String, _ body: (inout Run) -> Void) {
    guard !id.isEmpty else { return }
    if runs[id] == nil { runs[id] = Run() }
    body(&runs[id, default: Run()])
  }

  /// 把一件事推**出这一轮更新**。
  ///
  /// 为什么需要它：切会话是从 `List` 的选中回调里进来的，那时 AppKit 正拿着表格视图在更新。
  /// 在那里面改可观察状态、再同步读盘重放，就是让 SwiftUI 回头去动一张正在被画的表 ——
  /// 实测 AppKit 每次都会报 "performed a reentrant operation in its NSTableView delegate"，
  /// 而且它说这以后会变成断言。让选中回调先返回，这一条就没有了。
  private func afterUpdate(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
  }

  var sessionID: String
  var sessions: [SessionIndex.Summary] = []
  /// 这次运行里进过的会话。
  ///
  /// 草稿的清理按它来：**新建的会话还没有文件**，光看磁盘上列出来的会话，
  /// 会把「刚写了一半、还没发出去的那句话」当成孤儿清掉 —— 而那正是草稿要保住的东西。
  private var visited: Set<String> = []
  /// 会话列表的筛选词。
  var searchQuery = ""
  /// 中间栏正在列哪个项目（解析过别名之后的路径）。空串 = 还没选过。
  /// 它和「agent 在哪干活」是两件事：浏览一个已经不存在的文件夹，不该把 agent 搬过去。
  var browsing = ""
  var connectionTest = ""

  // MARK: - 屏幕上这条会话（视图读的就是这些名字）

  var items: [Item] { run.items }
  var steps: [Step] { run.steps }
  var running: Bool { run.running }
  var turn: Int { run.turn }
  var changes: Int { run.changes }
  var reused: Int { run.reused }
  var lastUsage: Usage? { run.lastUsage }
  var runCostUSD: Double { run.runCostUSD }
  var contextPressure: Projection.Pressure? { run.contextPressure }
  var attachments: [Attachment] { run.attachments }
  var attachmentTrouble: String? { run.attachmentTrouble }
  /// 屏幕上这条会话此刻该说「正在打开」吗。
  ///
  /// 判据是「**还没建起来过**，而且正在读」：已经有内容的会话在补读尾巴时，屏幕上那份照旧是对的，
  /// 不该被一句「正在打开」盖掉。而没有它，读者在看到第一批内容之前面对的是一片白 ——
  /// 白既是「这里还没有内容」，也是「这里坏了」，两种意思必须分开。
  var opening: Bool { run.opening && !run.opened }
  /// 屏幕上这条会话前面还有没有更早的内容（有就说明滚到顶上时该去要一页）。
  var hasEarlier: Bool { run.hasEarlier }
  /// 正在要更早的那一页。
  var loadingEarlier: Bool { run.loadingEarlier }
  var lastGoal: String { run.lastGoal }

  /// 正在跑的这条会话的 MCP 服务器（没在跑就是 nil）。
  /// 设置页读它来回答「起着吗、有几个工具」—— 服务器是这次运行起的，也随它结束。
  var liveMCPHub: MCPHub? { run.toolkit?.mcp }

  /// 状态栏那句话。写它就是写屏幕上这条会话的状态 —— 后台那条有自己的那一句。
  var statusMessage: String {
    get { run.statusMessage }
    set { withRun(sessionID) { $0.statusMessage = newValue } }
  }
  var actionEntries: [Journal.Entry] { run.actionEntries }

  var composer: String {
    get { run.composer }
    set {
      guard newValue != run.composer else { return }
      withRun(sessionID) { $0.composer = newValue }
      settings.saveDraft(newValue, for: sessionID)
    }
  }

  init(settings: AppSettings) {
    self.settings = settings
    sessionID = Self.freshSessionID()
    visited.insert(sessionID)
    // 列出会话的同时会把已经没有会话的草稿清掉（见 refreshSessions）
    refreshSessions()
    // 接着上次的会话继续，比每次开一个新会话符合预期。**例外是那条会话里还有没写完的话**：
    // 存了草稿却没有任何一条路走回去，和没存是一样的（见 AppSettings.currentSessionID）。
    let pending = settings.currentSessionID
    if !pending.isEmpty, !settings.draft(for: pending).isEmpty {
      sessionID = pending
      visited.insert(pending)
    } else if let newest = sessions.first {
      sessionID = newest.id
      visited.insert(sessionID)
    }
    settings.rememberCurrentSession(sessionID)
    // 屏幕上这条会话属于哪个项目，第一栏就高亮哪个 —— 窗口里「我在哪」只能有一个答案
    // （见 select）。恢复上次会话时也要这样，否则会拿另一个项目的工作区去跑它。
    if let cwd = sessions.first(where: { $0.id == sessionID })?.cwd {
      browse(SessionIndex.resolve(cwd, aliases: settings.projectAliases))
    }
    // 那条会话没写完的话，回来时还在
    withRun(sessionID) { $0.composer = settings.draft(for: sessionID) }
    open(sessionID)
  }

  /// 有字，或者有图 —— 「这张图里是什么」配一句话是常事，只发一张图也是。
  /// （空输入框加空图片列表时禁止发送：那是误触，不是「重跑上一目标」—— 重跑是菜单里那条命令。）
  var canSend: Bool {
    !composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
  }

  /// 会话标题：第一条目标，取不到就用占位名。
  var title: String {
    sessions.first { $0.id == sessionID }?.title ?? SessionIndex.untitled
  }

  // MARK: - 项目

  /// 左栏当前高亮的项目。空 `browsing` 不是「没有项目」，是「还没选过」——
  /// 那时它就是屏幕上这条会话所在的项目（参考的说法：一个还没选过项目的窗口，
  /// 和读者选了「没有」的窗口是同一个状态）。
  var browsedProject: String {
    browsing.isEmpty
      ? SessionIndex.resolve(settings.workspacePath, aliases: settings.projectAliases)
      : browsing
  }

  /// 左栏那一列项目。**它是四项输入的纯函数**：会话列表、别名、隐藏、最近用过的。
  ///
  /// 缓存拿**输入**当键，而不是让「谁改了谁记得重建」。差别不是风格：后者每加一条写路径
  /// 都可能漏，而漏了的症状是「界面上那一行怎么点都不消失」——看起来像功能坏了。
  /// 用输入当键之后，漏不掉。
  ///
  /// 视图会在无关状态变化时重新求值，所以没有缓存的话每一帧都要遍历全部会话并逐个解析路径。
  /// （参考项目为同一件事量过：10000 行 23.1ms → 1.05ms。）
  var projects: [SessionIndex.Project] {
    let inputs = ProjectInputs(revision: sessionsRevision,
                               aliases: settings.projectAliases,
                               hidden: settings.hiddenProjects,
                               recent: settings.recentWorkspaces)
    if let cached = projectCache, cached.inputs == inputs { return cached.projects }
    let built = Self.buildProjects(sessions: sessions, from: inputs)
    projectCache = (inputs: inputs, projects: built)
    return built
  }

  /// 纯函数：给一组输入，算出这一栏要画什么。
  private static func buildProjects(sessions: [SessionIndex.Summary],
                                    from inputs: ProjectInputs) -> [SessionIndex.Project] {
    var listed = SessionIndex.projects(sessions, aliases: inputs.aliases,
                                      hidden: inputs.hidden)
    let known = Set(listed.map(\.cwd))
    // 「加过但还没用过」的也是项目：它没有会话、没有 header 可读，
    // 是**被加进来这件事本身**让它成为一个工作区的。
    for path in inputs.recent {
      let resolved = SessionIndex.resolve(path, aliases: inputs.aliases)
      guard !resolved.isEmpty, !known.contains(resolved),
            !inputs.hidden.contains(resolved) else { continue }
      listed.append(SessionIndex.Project(cwd: resolved, sessions: []))
    }
    return listed
  }

  /// 缓存以**输入**为键。会话那部分用版本号（O(1)），其余三项都很小、直接比。
  private struct ProjectInputs: Equatable {
    let revision: Int
    let aliases: [String: String]
    let hidden: Set<String>
    let recent: [String]
  }

  /// `sessions` 的版本号，每次重新列一遍就 +1。
  private var sessionsRevision = 0

  /// 缓存**不参与观察**：它是派生物，写它不该引起一次重绘（那会自激）。
  @ObservationIgnored private var projectCache:
    (inputs: ProjectInputs, projects: [SessionIndex.Project])?

  // MARK: - 重新指向

  /// 一次重接的建议。**只在唯一候选时才有值** —— 有多个候选就不猜：
  /// 猜错是把两段历史混在一起，那比多问一句严重得多。
  struct RelinkOffer {
    let old: String
    let oldName: String
    let count: Int
    let new: String
    let newName: String
  }

  /// 刚往一个**全新的**文件夹里加项目时，看看有没有值得接过来的孤儿。
  ///
  /// 时机的选择是有理由的：读者刚刚挑完文件夹，正好知道新路径 —— 也是他唯一知道该做什么的时刻。
  /// 而且这是在一个已经发生的流程里补一句，不是凭空打断。
  func relinkOffer(forAdding target: String) -> RelinkOffer? {
    let resolvedTarget = SessionIndex.resolve(target, aliases: settings.projectAliases)
    // 规则本身在 `SessionIndex.relinkCandidate` —— 它是纯的，所以有测试守着「唯一候选才问」
    guard let orphan = SessionIndex.relinkCandidate(projects: projects, target: resolvedTarget,
                                                    exists: { settings.workspaceExists($0) })
    else { return nil }
    let newName = URL(fileURLWithPath: resolvedTarget).lastPathComponent
    return RelinkOffer(old: orphan.cwd, oldName: orphan.name, count: orphan.sessions.count,
                       new: resolvedTarget, newName: newName.isEmpty ? resolvedTarget : newName)
  }

  func relink(_ old: String, to new: String) {
    settings.relink(from: old, to: new)
    browse(new)
    refreshSessions()
  }

  func unlink(_ old: String) {
    // 别名变了，`projects` 的键就变了 —— 不需要谁记得重建
    settings.unlink(old)
  }

  // MARK: - 从列表移除 / 归入

  /// 把一个项目从这一栏拿掉。
  ///
  /// **默认只隐藏，一个字节都不碰。** `deletingSessions` 为真才动磁盘 —— 那是读者在二次确认里
  /// 显式勾选的事，而且不可逆。撤销的办法是把这个文件夹再加一次（`rememberWorkspace` 会取消隐藏）。
  func forget(_ project: String, deletingSessions: Bool) {
    let victims = projects.first { $0.cwd == project }?.sessions ?? []
    if deletingSessions {
      // 正在跑的那条删不掉（写锁在它手里），也不该为了删一个项目去动它。
      // 这里必须**连隐藏一起放弃**：`delete` 在运行中会静默什么也不做，
      // 于是项目被隐藏了、会话却还在 —— 那是界面在说谎。
      // 两个都要看：isRunning 是磁盘上的写锁（别的进程跑的也算），runs 是这一份外壳驱动着的。
      guard !victims.contains(where: { $0.isRunning || runs[$0.id]?.running == true }) else {
        statusMessage = "这个项目里有会话正在运行，先结束它再删"
        return
      }
      for victim in victims { delete(victim) }
    }
    settings.hideProject(project)
    refreshSessions()
  }

  /// 把「更早的会话」那一桶归到某个文件夹下。
  ///
  /// 机制就是别名表，旧键是空串 —— **日志一个字节都不用改**，归属本来就是一条项目级的事实。
  func assignUnattributed(to path: String) {
    guard !path.isEmpty else { return }
    settings.relink(from: SessionIndex.unattributedCwd, to: path)
    browse(path)
    refreshSessions()
  }

  /// 中间栏要列的那一批：当前浏览的项目下的会话。
  var scopedSessions: [SessionIndex.Summary] {
    projects.first { $0.cwd == browsedProject }?.sessions ?? []
  }

  /// 选中一个项目 = 看它的会话 + **把 agent 搬过去**。
  /// 两件事放在一起，是因为左栏选中的东西和 agent 干活的地方本来就是同一件事的两种说法 ——
  /// 分开就会出现「我在哪」有两个答案。
  ///
  /// 它**不动第一栏的顺序**：那一条列表是读者攒出来的，选一下不该让它在手底下重排
  /// （见 AppSettings.addWorkspace —— 只有「添加」会把新文件夹排到最前）。
  func browse(_ project: String) {
    browsing = project
    guard !project.isEmpty, project != settings.workspacePath else { return }
    settings.workspacePath = project
    // 左栏高亮要立刻跟上（`browsing` 是这一栏自己的事实），但「改动记录」不是这一下要读的东西。
    refreshActionsSoon()
  }

  // MARK: - 会话切换

  func refreshSessions() {
    // 列表读不出来时留住上一次的答案，并且**什么也不清**：一次 IO 抖动不该把读者的草稿删掉。
    if let listed = try? settings.index.list() {
      sessions = listed
      settings.pruneDrafts(keeping: Set(listed.map(\.id))
        .union(visited)
        .union([settings.currentSessionID]))
    }
    sessionsRevision &+= 1
    guard browsing.isEmpty else { return }
    // 还没选过项目：默认看当前项目。但如果它一条会话都没有，而「更早的会话」有，
    // 就先给读者看那些 —— 一个空列表在屏幕上和「你没有任何会话」长得一模一样，
    // 而这次改动之前建的会话全都在那一桶里。
    let home = SessionIndex.resolve(settings.workspacePath, aliases: settings.projectAliases)
    let listed = projects
    let homeHasSessions = listed.first { $0.cwd == home }?.sessions.isEmpty == false
    let hasUnattributed = listed.contains { $0.isUnattributed && !$0.sessions.isEmpty }
    browsing = (!homeHasSessions && hasUnattributed) ? SessionIndex.unattributedCwd : home
  }

  /// 切到另一条会话。**运行中也能切** —— 别的那条在跑，和这一条看不看它无关；
  /// 输入框里的字与挂着的图各自待在各自的 Run 里，不需要谁替谁保管。
  func select(_ summary: SessionIndex.Summary) {
    guard summary.id != sessionID else { return }
    sessionID = summary.id
    visited.insert(summary.id)
    settings.rememberCurrentSession(sessionID)
    // 第一次进这条会话：把没写完的那句话从草稿里拿回来（之后再进，Run 里那份就是最新的）。
    if runs[summary.id] == nil {
      withRun(summary.id) { $0.composer = settings.draft(for: summary.id) }
    }
    // 点开别的项目里的会话 = 把 agent 搬过去。读一条会话本身不需要那个文件夹存在，
    // 但下一条命令要在那儿跑，所以归属和「在哪干活」在这里必须是同一个答案。
    if let cwd = summary.cwd {
      browse(SessionIndex.resolve(cwd, aliases: settings.projectAliases))
    }
    // 上面这几行都很便宜：它们只回答「选中了哪一条」。真正重的那一段推到这一轮更新之外 ——
    // 这一句是从 List 的选中回调里进来的，在 AppKit 还拿着表格更新时读盘重放会把它重入掉
    // （见 afterUpdate）。
    //
    // **不 dropRun**：跑着的那条要继续跑，这正是这次改动的全部意义。
    // 但它屏幕上那一份就是最新的，从日志重放一遍会把还没落盘的半句流式回答抹掉。
    let id = summary.id
    afterUpdate { [weak self] in
      guard let self, self.sessionID == id else { return }
      if self.runs[id]?.running == true { self.refreshActions() } else { self.open(id) }
    }
  }

  /// 开一条新会话。**别的那条在跑也照开** —— 新会话是空的，它不欠谁什么。
  func newSession() {
    sessionID = Self.freshSessionID()
    visited.insert(sessionID)
    settings.rememberCurrentSession(sessionID)
    // 新会话的运行态是空的，唯一的初始化就是那句话：状态栏说得出它是什么。
    withRun(sessionID) { $0.statusMessage = "新会话" }
  }

  /// 删一条会话。挡住的只有**这一条**在不在跑 —— 别的那条跑着，与删它无关。
  func delete(_ summary: SessionIndex.Summary) {
    guard runs[summary.id]?.running != true else {
      statusMessage = "这条会话正在运行，先结束它再删除"
      return
    }
    do {
      try settings.index.delete(summary.id)
      settings.forgetDraft(summary.id)
      settings.forgetPin(summary.id)
      runs[summary.id] = nil
      refreshSessions()
      if summary.id == sessionID {
        if let newest = sessions.first { select(newest) } else { newSession() }
      }
    } catch {
      statusMessage = "\(error)"
    }
  }

  // MARK: - Fork / Pin

  /// 屏幕上这条会话的列表条目。它同时是「一条已落盘的会话」的判据 ——
  /// 刚新建、还没跑过的会话没有文件，也就没有可 Fork 的东西。
  var currentSummary: SessionIndex.Summary? {
    sessions.first { $0.id == sessionID }
  }

  var isPinned: Bool { settings.isPinned(sessionID) }

  /// Pin 住的那一批。列表要按它分组，所以整份交出去。
  var pinnedSessions: Set<String> { settings.pinnedSessions }

  /// Pin / 取消 Pin。位置是一条列表事实，所以它不进会话日志 —— 切去看一眼别的会话再回来，
  /// 它还在最上面。
  func togglePin() {
    settings.setPinned(sessionID, to: !isPinned)
  }

  /// Fork：把这条会话整条复制成新的一条，然后切过去。
  ///
  /// **复制日志，而不是「从某一条开始重放」**：Fork 出来的那条要能独立活下去，
  /// 原会话之后写什么与它无关（见 SessionIndex.fork 的那段说明）。
  func fork() {
    guard runs[sessionID]?.running != true, currentSummary != nil else { return }
    let child = Self.freshSessionID()
    do {
      try settings.index.fork(sessionID, to: child)
    } catch {
      statusMessage = "\(error)"
      return
    }
    refreshSessions()
    if let summary = sessions.first(where: { $0.id == child }) { select(summary) }
    statusMessage = "已 Fork 出一条新会话"
  }

  /// 放掉**这一条**会话上一次的 TurnLoop：它持有事件日志的文件锁，
  /// 不释放就会在第二次运行时响亮地报「已被另一个写入者打开」。
  /// 只放这一条 —— 别的会话跑着的那些碰不得。
  private func dropRun(_ id: String) {
    withRun(id) {
      $0.loop = nil
      $0.toolkit = nil
    }
  }

  // MARK: - 用户动作

  /// 发出去。三种情形各走各的路，但它们对「有什么可发」的判断只有一份（`canSend`）。
  func send() {
    let text = run.composer.trimmingCharacters(in: .whitespacesAndNewlines)
    if run.running {
      // 运行中发送 = 插话，不打断当前步骤。**插话只带文字**：它进的是下一轮的上下文，
      // 而不是这条已经发出去的提问（见 `TurnLoop.steer`）。
      guard !text.isEmpty else { return }
      composer = ""
      run.loop?.steer(text)
      return
    }
    // 空输入框且没有图：没有东西可发。**Return 键不该在这里「重跑上一目标」** ——
    // 那是一条明确的命令（菜单里的「重新执行上一目标」），不是在这个框里按一次回车的意思。
    guard !text.isEmpty || !run.attachments.isEmpty else { return }
    // 光一条 `/skill`：读者在问「有什么」，不是点名要哪一个。回一份名单，**不起一轮运行** ——
    // 为一个「有什么」的问题去调用模型，既慢又要花钱，而答案本来就在磁盘上。
    if SkillCommand.isListCommand(text) {
      composer = ""
      appendNotice(skillListMessage, to: sessionID)
      return
    }
    start(goal: text)
  }

  /// 这个工作目录里能看到的技能。按需现算：设置页要能反映**刚放进去的**文件。
  func skillsHere() -> SkillLibrary {
    SkillLibrary.discover(cwd: workspacePath(for: sessionID),
                          home: FileManager.default.homeDirectoryForCurrentUser.path)
  }

  /// 一条 `/skill` 的回答。**要带上「到哪儿放技能」** ——
  /// 一个人敲这条命令的下一件事，往往就是「那我要加一个」。
  private var skillListMessage: String {
    let known = skillsHere().listing
    guard !known.isEmpty else {
      return "还没有技能。把技能放在 ~/.wei/skills/<名字>/SKILL.md，"
        + "或工作区里的 .wei/skills/<名字>/SKILL.md；文件开头写一段 frontmatter"
        + "（name 与一行 description）。"
    }
    let lines = known.map { "\($0.name) — \($0.description)" }
    return "这个工作区能用的技能（\(known.count) 个）：\n" + lines.joined(separator: "\n")
  }

  /// 开始一轮：目标的文字 + 输入区里挂着的图。
  ///
  /// `images` 一起交给 `TurnLoop`，因为图片属于**这一句话**：它和文字同一个事件、
  /// 同一次投影、同一个请求（见 `ImagePart`）。分开传，就等于让「这条消息带了哪张图」
  /// 变成两处要各自同意的事。
  func start(goal: String) {
    // 挡住的只有**这一条**会话：它已经在跑就别再起一轮，别的会话在跑与它无关。
    guard !run.running else { return }
    let id = sessionID
    let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
    let images = run.attachments.map(\.part)
    guard !text.isEmpty || !images.isEmpty else { return }
    let workingIn = workspacePath(for: id)
    guard !workingIn.isEmpty, settings.workspaceExists(workingIn) else {
      statusMessage = "这条会话的工作区不在了：\(workingIn)。到第一栏里选一个。"
      return
    }
    // 上限与单价在这里取一次：后台线程不碰主线程隔离的设置，
    // 而且运行中改设置只影响下一次运行 —— 上限中途变松，等于没有上限。
    let limits = settings.limits
    let pricing = settings.pricing
    let running = settings.offline ? "用示例模型运行中" : "正在请求 \(settings.modelName)"
    do {
      dropRun(id)
      let loop = try makeStack(goal: text, for: id)
      withRun(id) {
        $0.running = true
        $0.composer = ""          // 输入区清空 = 这些东西已经交出去了
        $0.attachments = []
        $0.attachmentTrouble = nil
        if !text.isEmpty { $0.lastGoal = text }
        $0.turn = 0
        $0.stepTurn = 0
        $0.steps.removeAll()
        $0.requests.removeAll()
        $0.runCostUSD = 0
        $0.activeLimits = limits
        $0.activePricing = pricing
        $0.statusMessage = running
      }
      settings.saveDraft("", for: id)
      refreshSessions()   // 让侧边栏立刻把这条标成「运行中」
      let thread = Thread {
        _ = try? loop.run(goal: text, images: images, limits: limits, pricing: pricing)
      }
      thread.qualityOfService = .userInitiated
      thread.stackSize = 4 << 20
      thread.start()
    } catch {
      withRun(id) { $0.statusMessage = "\(error)" }
    }
  }

  /// 结束**某一条**会话的运行。默认是屏幕上这条；列表里的行也能叫它 ——
  /// 后台那条跑飞了，不该只有「切过去再按停止」这一条路。
  func cancel(_ id: String? = nil) {
    let target = id ?? sessionID
    let live = runs[target]
    live?.loop?.cancel()
    live?.toolkit?.jobs.stopAll()   // 取消即收掉后台进程，不留孤儿
    live?.toolkit?.mcp?.dispose()   // MCP 服务器同样不留：窗口之外没有地方能停掉它们
    withRun(target) { $0.statusMessage = "正在取消…" }
  }

  /// 用户主动放宽改动范围。放宽到完全访问要记一条授权事件。
  /// 改动范围是**全局设置**（下一次运行都按它），而放宽这一下只作用于屏幕上这条会话正在跑的那套。
  func setAccess(_ choice: AccessChoice) {
    guard choice != settings.access else { return }
    settings.access = choice
    run.toolkit?.policy.level = choice.level
    if choice == .fullAccess { run.loop?.noteApproval(scope: .fullAccess, decision: .approved) }
  }

  /// 用户主动放开联网。放开记一条授权事件。
  func setNetwork(_ on: Bool) {
    guard on != settings.allowNetwork else { return }
    settings.allowNetwork = on
    run.toolkit?.policy.allowNetwork = on
    if on { run.loop?.noteApproval(scope: .network, decision: .approved) }
  }

  // MARK: - 图片

  /// 把一张图挂到输入区。
  ///
  /// 收 `Result` 而不是让调用点各自去处理失败：**失败要说出来** ——
  /// 读者点了一张 30MB 的图而界面毫无反应，他唯一会做的事就是再点一次。
  func attach(_ outcome: Result<Attachment, Error>) {
    attach(outcome, to: sessionID)
  }

  /// 挂到**指定**那条会话的输入区。读图是异步的，读完时读者可能已经切走了 ——
  /// 那时这张图属于他按下按钮时看着的那条会话，不属于现在这条。
  func attach(_ outcome: Result<Attachment, Error>, to id: String) {
    withRun(id) { run in
      switch outcome {
      case let .success(attachment):
        run.attachments.append(attachment)
        run.attachmentTrouble = nil
      case let .failure(error):
        run.attachmentTrouble = "\(error)"
      }
    }
  }

  func dismissAttachmentTrouble() {
    withRun(sessionID) { $0.attachmentTrouble = nil }
  }

  func detach(_ attachment: Attachment) {
    withRun(sessionID) { $0.attachments.removeAll { $0.id == attachment.id } }
  }

  /// 加一张图，字节活儿放到后台做。
  ///
  /// 读一个 10 MB 的文件、再把它 base64 一遍，是**几十毫秒**的事，而它发生在主线程上时
  /// 就是读者能感觉到的一次卡顿 —— 选了三张图就是三次。这里它不必发生：读与编码都是纯函数，
  /// 回到主线程的只有那一次赋值。
  func attach(later work: @escaping @Sendable () throws -> Attachment) {
    let id = sessionID
    Task {
      // 失败跨线程带回来的只是**一句话**，所以用它自己的形状：`any Error` 过不了 `Sendable`
      // 这道门，而界面上要的本来就只是那句话。
      let loaded: Result<Attachment, AttachmentLoadFailure> = await Task.detached {
        do { return .success(try work()) } catch { return .failure(.init(message: "\(error)")) }
      }.value
      switch loaded {
      case let .success(attachment): attach(.success(attachment), to: id)
      case let .failure(failure): withRun(id) { $0.attachmentTrouble = failure.message }
      }
    }
  }

  /// 发一个最小请求，验证 key、服务地址、模型名与流式通路。
  /// 走的是和真实运行完全相同的流式代码路径，所以它验证的不止「key 对不对」。
  func testConnection() {
    connectionTest = "测试中…"
    let address = settings.serviceAddress
    let modelName = settings.modelName
    let offline = settings.offline
    // key 在主线程先取好：后台线程不该去碰主线程隔离的设置
    let key = (try? settings.credentials.resolve()) ?? nil
    let thread = Thread { [weak self] in
      let outcome: String
      do {
        if offline {
          outcome = "当前用示例模型运行，不发网络请求"
        } else {
          guard let key, !key.isEmpty else { throw SessionError.missingAPIKey }
          guard let endpoint = OpenAICompatProvider.Config.endpoint(from: address) else {
            throw SessionError.badEndpoint(address)
          }
          let provider = OpenAICompatProvider(config: .init(endpoint: endpoint, apiKey: key, model: modelName),
                                              tools: [])
          let reply = try provider.complete(
            messages: [.user(text: "只回复两个字：收到", images: [])], onTextDelta: { _ in })
          let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
          outcome = text.isEmpty ? "连接上了，但模型没有返回文本" : "连接成功：\(modelName) 回复「\(text.prefix(40))」"
        }
      } catch {
        outcome = "连接失败：\(error)"
      }
      DispatchQueue.main.async { self?.connectionTest = outcome }
    }
    thread.qualityOfService = .userInitiated
    thread.start()
  }

  // MARK: - 构造一次运行所需的一切

  /// 一条会话一套 workspace / journal / toolkit。**工作区按开始这一刻取**：
  /// 另一条会话跑在别的文件夹里，靠的就是各取各的这一份，而不是共用「当前工作区」。
  /// 这条会话该在哪个文件夹里干活：**会话自己的项目**（日志里记着），没有就退回当前浏览的那个。
  ///
  /// 这一条是多工作区的地基：跑起来之后窗口可能已经浏览到别的项目去了，而这一条仍然要在它自己的
  /// 文件夹里动手。不按会话算，两条「同时跑」的会话会一起用窗口正在浏览的那个文件夹。
  func workspacePath(for id: String) -> String {
    let own = sessions.first { $0.id == id }?.cwd
    return SessionIndex.resolve(own ?? settings.workspacePath,
                               aliases: settings.projectAliases)
  }

  private func makeToolkit(_ id: String) throws -> Toolkit {
    let root = workspacePath(for: id)
    let workspace = try Workspace(root: URL(fileURLWithPath: root))
    let journal = try Journal(path: settings.runtimeRoot.appendingPathComponent("journals/\(id).sqlite"))
    // 技能与 MCP 服务器都是**按工作目录**的事实：两个仓库各配各的，所以它们跟着这一条会话的
    // 工作区走，而不是跟着窗口此刻在浏览哪儿走。扫描与读配置都有界（见 SkillLibrary / MCPConfig），
    // 代价和这里已经在做的打开 SQLite 是一个量级。
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let toolkit = Toolkit(workspace: workspace, journal: journal, policy: settings.policy,
                          sessionID: id, budget: ContextBudget.fromEnvironment(model: settings.modelName),
                          mcp: MCPHub(workspace: root, home: home,
                                      disabled: settings.disabledServers),
                          skills: SkillLibrary.discover(cwd: root, home: home))
    // 越权申请：交给一个原生弹窗裁决。决定由 TurnLoop 记进事件流。
    toolkit.approver = { request in
      DispatchQueue.main.sync { presentApproval(request) }
    }
    return toolkit
  }

  /// 一次运行的整套东西。**每条会话各建一套**，而且回调里带着 `id` ——
  /// 事件到达时读者可能已经切到别的会话去了，落点不能按「现在看着哪条」算。
  private func makeStack(goal: String, for id: String) throws -> TurnLoop {
    let toolkit = try makeToolkit(id)
    withRun(id) { $0.toolkit = toolkit }

    let provider: Provider
    if settings.offline {
      let scripted = ScriptedProvider(Self.demoScript(for: goal))
      scripted.simulateStreaming = true
      provider = scripted
    } else {
      guard let key = try settings.credentials.resolve() else {
        throw SessionError.missingAPIKey
      }
      guard let endpoint = OpenAICompatProvider.Config.endpoint(from: settings.serviceAddress) else {
        throw SessionError.badEndpoint(settings.serviceAddress)
      }
      provider = OpenAICompatProvider(
        config: .init(endpoint: endpoint, apiKey: key, model: settings.modelName),
        tools: toolkit.toolSchemas())
    }

    let loop = TurnLoop(provider: provider, toolkit: toolkit,
                        log: try EventLog(directory: settings.index.eventLogDirectory, sessionID: id))
    loop.observer = TurnLoop.Observer(
      onTurnStarted: { [weak self] turn in
        DispatchQueue.main.async { self?.withRun(id) { $0.turn = turn } }
      },
      onTextDelta: { [weak self] delta in
        DispatchQueue.main.async { self?.appendDelta(delta, to: id) }
      },
      onNotice: { [weak self] notice in
        DispatchQueue.main.async { self?.appendNotice(notice, to: id) }
      },
      onEvent: { [weak self] event in
        DispatchQueue.main.async { self?.apply(event, at: Date(), to: id) }
      },
      onFinished: { [weak self] report in
        DispatchQueue.main.async { self?.finish(report, for: id) }
      },
      onPressure: { [weak self] pressure in
        DispatchQueue.main.async { self?.withRun(id) { $0.contextPressure = pressure } }
      },
      onReasoningDelta: { [weak self] delta in
        DispatchQueue.main.async { self?.appendReasoningDelta(delta, to: id) }
      })
    withRun(id) { $0.loop = loop }
    return loop
  }

  /// 打开**某一条**会话：把日志里**还没读过的**那一段重放进来。
  ///
  /// 与「把整条会话从头重放一遍」的差别有三条，都是量出来的：
  ///
  /// 1. **已经建好的那份不推倒重来。** 日志是只追加的，读过的字节不会再变 —— 该读的是
  ///    「这期间新追加的那一段」。从前切走再切回同一条会话，要把整份重放第二遍。
  /// 2. **读盘在后台线程。** 主线程只做「应用」这一步，那是唯一非碰界面模型不可的部分。
  ///    从前读盘就在主线程上，一条长会话的表现是整个窗口不动。
  /// 3. **应用是一次性的**：一整批记录走**一条** withRun，不是每条事件一条。后者除了 n² 的拷贝
  ///    （见 withRun），还会把界面失效 n 次。
  func open(_ id: String = "") {
    let target = id.isEmpty ? sessionID : id
    guard !target.isEmpty else { return }
    // 同一条会话已经有一趟在读：等它落地就行。两趟并行会把同一批记录应用两次。
    guard runs[target]?.opening != true else { return }
    let from = runs[target]?.readOffset ?? 0
    withRun(target) { $0.opening = true }
    let directory = settings.index.eventLogDirectory
    Task { [weak self] in
      // 读与解码都是纯 IO，放后台。回到主线程的只有那批记录本身。
      let outcome: LogRead = await Task.detached(priority: .userInitiated) {
        do { return .tail(try EventLog.readTail(directory: directory, sessionID: target, from: from)) }
        catch { return .failed("\(error)") }
      }.value
      self?.adopt(outcome, for: target, from: from)
    }
  }

  /// 后台读回来的那一段。
  /// 记录是 Sendable 的纯数据，所以它能跨线程；`any Error` 不是，所以失败只带一句话回来。
  private enum LogRead: Sendable {
    case tail(EventLog.Tail)
    case failed(String)
  }

  /// 把读回来的那一段落进**某一条**会话。事件从哪条来就落到哪条去 —— 这里带的是 id，
  /// 不是「现在看着哪条」：读是异步的，结果回来时读者可能已经切走了。
  private func adopt(_ outcome: LogRead, for id: String, from: Int64) {
    // 读还在路上时这条会话被删了：`withRun` 会顺手把那一格建回来，于是删掉的会话复活。
    guard runs[id] != nil else { return }
    switch outcome {
    case let .failed(message):
      withRun(id) {
        $0.opening = false
        $0.statusMessage = message
      }

    case let .tail(tail):
      var midTurn = false
      withRun(id) { run in
        // 这趟结果可能已经过期：期间另一批先落了进来（两趟读的起点不同）。
        guard run.opening, run.readOffset == from else { return }
        run.opening = false
        // **文件被换过**（删了又建、或者被搬到别处）：位置落在文件之外时，读返回的是
        // 从头开始的那一份，而这一格还留着上一个文件的转录 —— 不放开就是两份叠在一起，
        // 屏幕上一次出现两条同样的对话。判据是「我从中间读，却拿到了第 0 行」。
        if from > 0, tail.offsets.first == 0, !run.lineOffsets.isEmpty {
          run.items.removeAll()
          run.steps.removeAll()
          run.requests.removeAll()
          run.lineOffsets.removeAll()
          run.lineBytes.removeAll()
          run.turnStarts.removeAll()
          run.windowStart = 0
          run.counter = 0
          run.opened = false
          run.readOffset = 0
        }
        // 行位置与「哪些行是一轮的开头」：翻更早的页只靠这两个数组，记录本身不必留在内存里。
        let firstLine = run.lineOffsets.count
        for (index, record) in tail.records.enumerated() {
          let next = index + 1 < tail.offsets.count ? tail.offsets[index + 1] : tail.offset
          run.lineOffsets.append(tail.offsets[index])
          run.lineBytes.append(Int(max(0, next - tail.offsets[index])))
          if case .userPrompt = record.event { run.turnStarts.append(firstLine + index) }
        }
        run.readOffset = tail.offset

        // **第一次打开只铺最新那一页。** 之后读到的都是新追加的，接在后面就行。
        let page: Range<Int>
        if run.opened {
          page = 0..<tail.records.count
        } else {
          page = TranscriptPage.page(endingAt: tail.records.count,
                                     boundaries: run.turnStarts,
                                     sizes: run.lineBytes)
          run.windowStart = page.lowerBound
        }
        replay(tail.records[page], from: firstLine + page.lowerBound, into: &run)
        run.opened = true
        midTurn = tail.ignoredTail || Self.endedMidTurn(tail.records)
      }
      // **上一轮没有收尾。** 判据是日志的尾巴停在一条提问（或插话）上：TurnLoop 先落盘、
      // 再通知界面（"model-visible means logged"），所以反过来也成立 —— 盘上没有的，界面上就不该有。
      // 尾巴是提问，等于那一轮流式渲染出来的正文一个字都没来得及落盘（见 appendDelta），
      // 读者于是只看到自己那句话孤零零挂在那儿。这里把那件事说出来，并给出下一步。
      //
      // 但**正在被别的进程写**的那条不算：它尾巴同样还是提问，那不是没跑完，是还在跑。
      if midTurn, !settings.index.isRunning(id) {
        appendNotice(Self.endedMidTurnNotice, to: id)
      }
      // 改动记录是另一个页签的东西，跟着这一条会话一起补上（见 refreshActionsSoon）。
      if id == sessionID { refreshActionsSoon() }
    }
  }

  /// 往前翻一页。读者滚到顶上时才会被叫到（见 ConversationView）。
  ///
  /// 要读的字节是**算出来的**：`lineOffsets` 记着每一行的起点，所以这一页就是
  /// `lineOffsets[start]` 到 `lineOffsets[end]` 之间那一段 —— 既不重读整个前缀，
  /// 也不把记录留在内存里等下一次。
  /// 返回「这一趟真的发出去了吗」：界面靠它决定要不要立「有一页在路上」，而立了没人回应
  /// 就等于把后面每一次请求都锁住。
  @discardableResult
  func loadEarlier() -> Bool {
    let id = sessionID
    guard let run = runs[id], run.hasEarlier, !run.loadingEarlier else { return false }
    let end = run.windowStart
    let page = TranscriptPage.page(endingAt: end, boundaries: run.turnStarts,
                                   sizes: run.lineBytes)
    guard page.lowerBound < end else { return false }
    let from = run.lineOffsets[page.lowerBound]
    let length = Int(run.lineOffsets[end] - from)
    withRun(id) { $0.loadingEarlier = true }
    let directory = settings.index.eventLogDirectory
    Task { [weak self] in
      let outcome: LogRead = await Task.detached(priority: .userInitiated) {
        do {
          return .tail(try EventLog.readTail(directory: directory, sessionID: id,
                                             from: from, length: length))
        } catch { return .failed("\(error)") }
      }.value
      self?.prepend(outcome, for: id, to: page.lowerBound, endingAt: end)
    }
    return true
  }

  /// 把更早的那一页接在**前面**。
  private func prepend(_ outcome: LogRead, for id: String, to start: Int, endingAt end: Int) {
    guard runs[id] != nil else { return }
    switch outcome {
    case let .failed(message):
      withRun(id) {
        $0.loadingEarlier = false
        $0.statusMessage = message
      }

    case let .tail(tail):
      withRun(id) { run in
        // 这一趟可能已经过期：窗口在这期间动过（又翻了一页，或者读者已经切走了）。
        guard run.loadingEarlier, run.windowStart == end else { return }
        run.loadingEarlier = false
        let firstItem = run.items.count
        let firstStep = run.steps.count
        // 轮次要按**全局**行号算，所以 `replay` 会改它；翻完这一页要还回去，
        // 否则实时那一轮会从一个更早的轮次接着数。
        let resume = run.stepTurn
        replay(tail.records[...], from: start, into: &run)
        // **新读到的那一段要转到前面去。** `replay` 是「接着往下写」，所以 id 接着数、不会撞，
        // 但位置得在旧的之前 —— 更早的内容在上。转一下比重新编号便宜，也不会让屏幕上已经画着的
        // 那几行换身份（换了身份，它们那份展开/收起的状态就没了）。
        run.items = Array(run.items[firstItem...]) + Array(run.items[..<firstItem])
        run.steps = Array(run.steps[firstStep...]) + Array(run.steps[..<firstStep])
        run.stepTurn = resume
        run.windowStart = start
      }
    }
  }

  /// 把一批记录翻译进这一格。
  ///
  /// `startLine` 是这批里第一条记录在日志里的行号：轮次按**全局**行号算，
  /// 否则「第 N 轮」在翻一页之后会重新从 1 开始，而屏幕上还挂着上几页的那些轮。
  private func replay(_ records: ArraySlice<EventLog.Record>, from startLine: Int,
                      into run: inout Run) {
    var turn = run.turnStarts.prefix { $0 < startLine }.count
    for (index, record) in records.enumerated() {
      let line = startLine + index

      if turn < run.turnStarts.count, run.turnStarts[turn] == line {
        // 这一轮的第 0 个 modelTurn 会把它加一，于是这一轮里的步骤落在 N 上（和从前的编号一致）。
        run.stepTurn = turn
        turn += 1
      }
      apply(record.event,
            at: Date(timeIntervalSince1970: Double(record.timestampMillis) / 1000),
            into: &run)
    }
  }

  /// 这条会话的日志现在有多长。文件不在就是 nil。
  ///
  /// 只用来在**一次运行结束**时把读游标推到末尾：那一次运行写下的每一条都已经实时落进界面了
  /// （见 finish），所以文件末尾正是「已经翻到哪一页」的答案，不必把它再读一遍才知道。
  private func logSize(of id: String) -> Int64? {
    let url = settings.index.eventLogDirectory.appendingPathComponent("\(id).jsonl")
    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
          let size = values.fileSize else { return nil }
    return Int64(size)
  }

  /// 日志的尾巴是不是停在「该有人回话」的地方：提问或插话之后什么都没记下来。
  private static func endedMidTurn(_ records: [EventLog.Record]) -> Bool {
    switch records.last?.event {
    case .userPrompt, .steer: return true
    default: return false
    }
  }

  /// 与 `stopped` 的写法一致：先说状态，再说原因，最后给下一步。
  private static let endedMidTurnNotice = "上一轮没有跑完：应用中途退出了。再发一条会重新开始。"

  /// 把改动记录推到这一轮更新之外。
  ///
  /// 「改动」是**另一个页签**里的东西（见 MainWindow 的 tab），而建一次它要开一个 SQLite、
  /// 扫一遍技能目录、读一遍 MCP 配置 —— 全在主线程上。切会话的人这一瞬间要的是对话，
  /// 不是账本。推后一拍：这一帧先把对话画出来，账本随后补上。
  func refreshActionsSoon() {
    let id = sessionID
    afterUpdate { [weak self] in
      guard let self, self.sessionID == id else { return }
      self.refreshActions()
    }
  }

  func refreshActions() {
    let id = sessionID
    let workingIn = workspacePath(for: id)
    guard !workingIn.isEmpty, settings.workspaceExists(workingIn) else {
      withRun(id) { $0.actionEntries = [] }
      return
    }
    if runs[id]?.toolkit == nil { withRun(id) { $0.toolkit = try? self.makeToolkit(id) } }
    let entries = (try? runs[id]?.toolkit?.journal.entries(sessionID: id)) ?? []
    withRun(id) { $0.actionEntries = entries }
  }

  // MARK: - 事件 -> 对话与轨迹

  private static func nextID(_ run: inout Run) -> String {
    run.counter += 1
    return "item-\(run.counter)"
  }

  private func appendNotice(_ text: String, to id: String) {
    withRun(id) { $0.items.append(.notice(id: Self.nextID(&$0), date: Date(), text: text)) }
  }

  // MARK: - 流式那两行（正文一枚、思考一枚）

  /// 本轮里这一行是正文还是思考。
  private enum LiveLine { case assistant, thinking }

  /// 造一行流式内容。
  private static func makeRow(_ line: LiveLine, id: String, date: Date, text: String,
                              streaming: Bool) -> Item {
    switch line {
    case .assistant: return .assistant(id: id, date: date, text: text, streaming: streaming)
    case .thinking: return .thinking(id: id, date: date, text: text, streaming: streaming)
    }
  }

  /// 本轮还没定稿的那一行：下标、身份、文字、时刻。没有就是 nil。
  ///
  /// 找的是身份（`Run.liveAssistantID` / `liveThinkingID`），不是位置 —— 理由见那两行。
  private static func liveRow(_ line: LiveLine, in run: Run)
      -> (index: Int, id: String, text: String, date: Date)? {
    let itemID = line == .assistant ? run.liveAssistantID : run.liveThinkingID
    guard let itemID, let index = run.items.lastIndex(where: { $0.id == itemID }) else {
      return nil
    }
    switch run.items[index] {
    case let .assistant(id, date, text, true): return (index, id, text, date)
    case let .thinking(id, date, text, true): return (index, id, text, date)
    default: return nil   // 身份指着一行已经定稿的（或不是流式行的）：当作没有
    }
  }

  private static func clearLive(_ line: LiveLine, in run: inout Run) {
    if line == .assistant { run.liveAssistantID = nil } else { run.liveThinkingID = nil }
  }

  /// 正常收尾：这一轮的话说完了，**日志里有它的定稿版本**，用日志那份。
  ///
  /// 那一行不在（重放旧会话时必然如此）就新加一行 —— 实时与回看因此落成同一份转录，
  /// 不必各写一套。
  private static func settle(_ run: inout Run, _ line: LiveLine, text: String, at date: Date) {
    let live = liveRow(line, in: run)
    clearLive(line, in: &run)
    guard let live else {
      guard !text.isEmpty else { return }   // 空文本 = 这一轮没说这句话，不留空行
      run.items.append(makeRow(line, id: Self.nextID(&run), date: date, text: text,
                               streaming: false))
      return
    }
    run.items[live.index] = makeRow(line, id: live.id, date: date, text: text, streaming: false)
  }

  /// 收掉本轮还没定稿的行：**文字和时间都留在原处**（读者看见过它），只把「正在写」放下来，
  /// 好让下一轮的增量另起一行。
  ///
  /// 正常收尾不走这里 —— 那是 `.reasoning` / `.modelTurn` 两条事件的事。走到这里的是
  /// 「这一轮没跑完」：出错、被取消，或者读者直接发了下一句。
  private static func endLiveBlock(_ run: inout Run) {
    for line in [LiveLine.assistant, LiveLine.thinking] {
      guard let live = liveRow(line, in: run) else {
        clearLive(line, in: &run)
        continue
      }
      run.items[live.index] = makeRow(line, id: live.id, date: live.date, text: live.text,
                                      streaming: false)
      clearLive(line, in: &run)
    }
  }

  func appendDelta(_ delta: String, to id: String) {
    let now = Date()
    withRun(id) { run in
      if let live = Self.liveRow(.assistant, in: run) {
        run.items[live.index] = Self.makeRow(.assistant, id: live.id, date: now,
                                             text: live.text + delta, streaming: true)
      } else {
        let itemID = Self.nextID(&run)
        run.items.append(Self.makeRow(.assistant, id: itemID, date: now, text: delta,
                                      streaming: true))
        run.liveAssistantID = itemID
      }
    }
  }

  /// 思考增量。和正文分开累积：两者是不同的东西，混在一起会让「它在想还是在说」分不清。
  func appendReasoningDelta(_ delta: String, to id: String) {
    let now = Date()
    withRun(id) { run in
      if let live = Self.liveRow(.thinking, in: run) {
        run.items[live.index] = Self.makeRow(.thinking, id: live.id, date: now,
                                             text: live.text + delta, streaming: true)
      } else {
        let itemID = Self.nextID(&run)
        let row = Self.makeRow(.thinking, id: itemID, date: now, text: delta, streaming: true)
        // 思考排在正文**前面**：模型先想后说，日志里也是这个顺序。正文那一行已经开着了就插到
        // 它前面 —— 反过来的到达顺序（有些端点会这么发）也得落成同一种排布，否则同一段对话
        // 实时和回看画出来是两个样子。
        if let spoken = Self.liveRow(.assistant, in: run) {
          run.items.insert(row, at: spoken.index)
        } else {
          run.items.append(row)
        }
        run.liveThinkingID = itemID
      }
    }
  }

  /// 一个事件落进**某一条**会话的转录与轨迹。事件从哪条来，就落到哪条去 ——
  /// 回调里带着 id，而不是问「现在看着哪条」：事件到达时读者可能已经切走了。
  ///
  /// 不是 private：测试按真实的事件顺序驱动它（见 `StreamingTranscriptTests`）——
  /// 这条路径的另一端是真 API，中间没有别的可注入点。
  func apply(_ event: SessionEvent, at date: Date, to id: String) {
    withRun(id) { run in
      apply(event, at: date, into: &run)
    }
  }

  private func apply(_ event: SessionEvent, at date: Date, into run: inout Run) {
    switch event {
    case let .userPrompt(text, images):
      Self.endLiveBlock(&run)   // 上一轮要是没收尾（出错、被取消），这里就是它和这一轮的分界
      run.items.append(.user(id: Self.nextID(&run), date: date, text: text,
                            images: images, isSteer: false))
    case let .steer(text):
      Self.endLiveBlock(&run)
      run.items.append(.user(id: Self.nextID(&run), date: date, text: text,
                            images: [], isSteer: true))
    case let .modelTurn(text, requests):
      // 每轮恰好一条，实时与重放都靠它推进轮次
      run.stepTurn += 1
      for request in requests { run.requests[request.id] = request }
      Self.settle(&run, .assistant, text: text, at: date)
    // 行的身份一律用会话内自增 id，**不能用模型给的 requestID**：
    // 同一条会话再跑一次时请求 id 会重复（模型自己也常每轮从 1 开始），
    // `ForEach` 拿到重复身份就整行画不出来 —— 表现是卡片位置留白。
    case .codeRun(_, let source, let outcome):
      run.items.append(.code(id: Self.nextID(&run), date: date, source: source, outcome: outcome))
      run.steps.append(Step(id: Self.nextID(&run), turn: run.stepTurn, title: "执行一段脚本",
                            detail: runDetail(outcome), status: Self.status(of: outcome)))
    case let .effect(requestID, kind, identity, outcome):
      let title = actionTitle(kind: kind, requestID: requestID, identity: identity,
                              requests: run.requests)
      run.items.append(.effect(id: Self.nextID(&run), date: date, title: title,
                               kind: kind, outcome: outcome))
      run.steps.append(Step(id: Self.nextID(&run), turn: run.stepTurn, title: title,
                            detail: Self.present(kind: kind, outcome: outcome).summary,
                            status: Self.status(of: outcome.status)))
    case let .wait(_, seconds):
      run.items.append(.wait(id: Self.nextID(&run), date: date, seconds: seconds))
      run.steps.append(Step(id: Self.nextID(&run), turn: run.stepTurn, title: "等一会儿",
                            detail: String(format: "%.0f 秒", seconds), status: .done))
    case let .approval(_, kind, decision):
      run.items.append(.approval(id: Self.nextID(&run), date: date, scope: kind,
                                 decision: decision))
      run.steps.append(Step(id: Self.nextID(&run), turn: run.stepTurn,
                            title: approvalTitle(kind: kind, decision: decision),
                            detail: "", status: decision == .approved ? .done : .denied))
    case let .refused(_, name, _):
      // 拒绝文案是写给模型看的（它要照着改），人只需要知道「模型伸手够了一个不存在的东西」。
      // 整段文字摊进对话只会挤掉真正要读的内容，所以留在轨迹里点名。
      run.steps.append(Step(id: Self.nextID(&run), turn: run.stepTurn,
                            title: "没有这个工具：\(name)", detail: "", status: .failed))
    case let .error(kind, message):
      run.items.append(.error(id: Self.nextID(&run), date: date, kind: kind, message: message))
      run.steps.append(Step(id: Self.nextID(&run), turn: run.stepTurn,
                            title: Self.errorTitle(kind), detail: message, status: .failed))
    case let .usage(usage):
      // 用量是账单事实，不是对话内容 —— 它更新输入区那排数字，不往转录里塞一行
      run.lastUsage = usage
      if let pricing = run.activePricing { run.runCostUSD += pricing.cost(of: usage) }
    case let .stopped(_, message):
      // 撞上限不是「出错了」：世界没坏、模型没说错话，只是这次先到这。
      // 它落成对话里的一行（不是错误卡片），回看这条会话时那一行还在。
      run.items.append(.notice(id: Self.nextID(&run), date: date, text: message))
    case let .reasoning(text):
      // 实时时这条是给流式那一块收尾，回看旧会话时它才第一次出现 —— 两者都落成同一行、
      // 同一个位置：它在正文**前面**，因为模型先想后说。
      Self.settle(&run, .thinking, text: text, at: date)
    case .sessionStarted:
      // 项目归属是会话的元信息，不是对话内容 —— 不进转录。
      break
    case .summary:
      // 压缩替换掉的是**读者自己说过的话**，而对话里没有别的东西会说这件事 ——
      // 所以它是一行，落在对话里的那个位置，而不是一条状态消息。
      run.items.append(.notice(id: Self.nextID(&run), date: date, text: "早前的内容已压缩成摘要"))
    }
  }

  private func finish(_ report: TurnLoop.Report, for id: String) {
    // 停留原因那句话由 `TurnLoop` 给（与写进日志的那条逐字相同），状态栏只负责显示。
    // 成功那一支认 `finished` 而不是「没撞上限」：provider 出错、上下文顶到预算都不是完成，
    // 从前它们会走到「完成：」那一支去 —— 那是状态栏在说谎。
    let note = report.stopNote
      ?? (report.cancelled ? "已取消"
          : report.finished ? "完成：\(report.turns) 轮，\(report.liveEffects) 处改动"
          : "未完成：\(report.turns) 轮，原因见对话里的那条提示")
    withRun(id) {
      // 这一轮要是没跑完（出错、被取消），流式那几行得在这里收掉 —— 它们留在转录里，
      // 但不该一直显示成「正在写」。
      Self.endLiveBlock(&$0)
      $0.running = false
      // 放掉 TurnLoop：它持有事件日志的写锁。不放的话，这条会话在侧边栏里会一直显示「运行中」
      // （索引是按写锁占用判断的），而且文件锁会一直攥到下一次运行。
      $0.loop = nil
      // 这次运行起的 MCP 服务器一起收掉。**每台服务器都是这次运行的一部分**，
      // 而不是一件跨会话的常驻设施：留着它们，就是留几个没人看得见的进程在这台机器上。
      $0.toolkit?.mcp?.dispose()
      // **这一次运行写下的每一条，跑的时候就已经实时落进界面了** —— `TurnLoop.record` 落盘与
      // 通知界面是同一个入口（"model-visible means logged"），所以盘上到这里为止的内容，
      // 内存里那份就是它的翻译。游标因此可以直接推到文件末尾：不推的话，下一次打开这条会话
      // 会把这些事件**再读一遍**，屏幕上就是两份。
      $0.readOffset = self.logSize(of: id) ?? $0.readOffset
      $0.opened = true
      $0.changes = report.liveEffects
      $0.reused = report.replayedEffects
      $0.runCostUSD = report.costUSD
      $0.statusMessage = note
    }
    // 改动记录与列表都按**这条会话**刷新：它可能不是屏幕上那条。
    if id == sessionID { refreshActions() }
    refreshSessions()
  }

  // MARK: - 人类可读的标签（不把工程术语露给用户）

  /// 状态映射只有一份：轨迹、对话卡片、改动记录都用它，避免同一件事在三处各译一遍。
  static func status(of outcome: RunOutcome) -> StepStatus {
    switch outcome.status {
    case .ok: return .done
    case .cancelled: return .cancelled
    case .syntaxError, .runtimeError, .timeout, .outOfMemory: return .failed
    }
  }

  static func status(of status: EffectOutcome.Status) -> StepStatus {
    switch status {
    case .applied: return .done
    case .replayed: return .reused
    case .deniedByHuman, .deniedByPolicy: return .denied
    case .failed: return .failed
    }
  }

  /// 改动记录表里的状态字符串。认不出来就返回 nil，由界面原样显示。
  static func status(ofRecord raw: String) -> StepStatus? {
    switch raw {
    case "resolved": return .done
    case "denied": return .denied
    case "running": return .running
    case "failed": return .failed
    default: return nil
    }
  }

  /// 一条 effect 的用户可见措辞。
  /// `exec` 的原始 detail 是 `exit <码>` 打头再接输出 —— 退出码是给模型看的，界面说人话，
  /// 但把码留在括号里，排查时还要用（AGENTS.md §2：不用工程术语面向用户）。
  static func present(kind: String, outcome: EffectOutcome) -> (summary: String, output: String) {
    switch outcome.status {
    case .applied, .failed:
      let parts = effectText(kind: kind, detail: outcome.detail)
      return (String(parts.summary.prefix(200)), parts.output)
    case .replayed:
      return ("此前已经做过，结果沿用", "")
    case .deniedByHuman:
      return ("你拒绝了这一步", "")
    case .deniedByPolicy:
      return ("超出了当前的改动范围", "")
    }
  }

  /// 一段结果的**规模**：「577 行 · 2.9 KB」。
  ///
  /// 一步读了一整篇文件时，行里该出现的是这个，而不是文件的开头两百字 ——
  /// 「读了什么」一句话就够，「读到了什么」是细节，属于弹窗（见 TranscriptRow / DetailSheet）。
  static func sizeText(_ text: String) -> String {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
    let size = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
    return lines > 1 ? "\(lines) 行 · \(size)" : size
  }

  /// 这句话一行说得出吗。说不出的，行里只留摘要，全文进弹窗。
  /// 96 这个数来自实测：正文线那一列在常见窗口宽度下大约放得下这么多字。
  static func fitsOneLine(_ text: String) -> Bool {
    !text.contains("\n") && text.count <= 96
  }

  /// 改动记录里的原始结果串（journal 存的也是给模型看的那份）换成用户能读的一句。
  /// 认不出来的原样显示，不假装懂。
  static func outcomeSummary(kind: String, raw: String) -> String {
    if kind == "request_access" {
      switch raw {
      case "approved": return "已授权（本会话有效）"
      case "denied": return "已拒绝，本次不再询问"
      case "expired": return "确认超时，未授权"
      default: break
      }
    }
    let parts = effectText(kind: kind, detail: raw)
    return parts.output.isEmpty ? parts.summary : "\(parts.summary)\n\(parts.output)"
  }

  private static func effectText(kind: String, detail: String) -> (summary: String, output: String) {
    guard kind == "exec", detail.hasPrefix("exit ") else { return (detail, "") }
    guard let breakIndex = detail.firstIndex(of: "\n") else { return (exitSummary(detail), "") }
    let head = String(detail[detail.startIndex..<breakIndex])
    let output = String(detail[detail.index(after: breakIndex)...])
    return (exitSummary(head), output)
  }

  private static func exitSummary(_ head: String) -> String {
    let rest = head.dropFirst("exit ".count)
    let digits = rest.prefix { $0.isNumber }
    guard let code = Int(digits) else { return head }
    let note = rest.dropFirst(digits.count)
    return code == 0 ? "命令已完成（退出码 0）\(note)" : "命令以退出码 \(code) 结束\(note)"
  }

  /// 错误卡片的标题按种类分。**三件事的标题不一样，因为读者要做的事不一样**：
  /// 技能名字打错了要去看有什么技能，MCP 服务器没起来要去改配置，别的才是「这次运行出错了」。
  /// 对话里的卡片与轨迹里的那一步共用这一份，两处不可能说成两种话。
  static func errorTitle(_ kind: String) -> String {
    switch kind {
    case "skill": return "没有这个技能"
    case "mcp": return "MCP 服务器没有起来"
    case "context": return "上下文放不下了"
    default: return "出错了"
    }
  }

  /// 动作的短名。列表里只有一行的位置用它。
  static func kindLabel(_ kind: String) -> String {
    switch kind {
    case "read": return "读取"
    case "write": return "写入"
    case "edit": return "修改"
    case "grep": return "搜索"
    case "list": return "列出"
    case "exec": return "运行命令"
    case "request_access": return "申请放宽权限"
    case "job_start": return "启动后台命令"
    case "job_output", "job_wait": return "查看后台输出"
    case "job_stop": return "结束后台命令"
    case "mcp": return "MCP"
    default: return kind
    }
  }

  /// 一条动作的图标。**它回答的是「读、写还是运行」**，而状态徽标回答的是「成没成」——
  /// 两件事分开，所以颜色只归状态用，图标只归动作种类用（AGENTS §6：不靠颜色单独承载信息）。
  static func kindSymbol(_ kind: String) -> String {
    switch kind {
    case "read": return "doc.text"
    case "write": return "square.and.pencil"
    case "edit": return "pencil"
    case "grep": return "magnifyingglass"
    case "list": return "list.bullet"
    case "exec": return "terminal"
    case "request_access": return "lock.shield"
    case "job_start": return "play.circle"
    case "job_output", "job_wait": return "hourglass"
    case "job_stop": return "stop.circle"
    case "mcp": return "server.rack"
    case "approval": return "checkmark.shield"
    case "wait": return "clock"
    case "code": return "chevron.left.forwardslash.chevron.right"
    default: return "circle"
    }
  }

  /// 动作的短名。请求表是**那条会话自己的**，所以从外面传进来 —— 它记的是「这一轮它请求了什么」。
  private func actionTitle(kind: String, requestID: String, identity: String,
                           requests: [String: PrimitiveRequest]) -> String {
    let args = requests[requestID].flatMap { Self.arguments($0.arguments) } ?? []
    switch kind {
    case "read": return args.count == 1 ? "读取 \(args[0])" : "读取文件"
    case "write": return args.count == 2 ? "写入 \(args[0])" : "写入文件"
    case "edit": return args.count == 3 ? "修改 \(args[0])" : "修改文件"
    case "list": return args.count == 1 ? "列出 \(args[0])" : "列出目录"
    case "grep": return args.count == 2 ? "搜索「\(args[0])」" : "搜索"
    case "exec": return args.count == 1 ? "运行命令：\(args[0])" : "运行命令"
    case "mcp":
      // identity 是 server|tool|参数摘要（见 Toolkit.mcpIdentity），不是那串 JSON ——
      // 卡片标题要说的是「调了谁家的哪个工具」，不是把参数再抄一遍。
      let parts = identity.split(separator: "|", maxSplits: 2).map(String.init)
      guard let server = parts.first, !server.isEmpty else { return "MCP" }
      if parts.count > 1, !parts[1].isEmpty { return "用 \(server) 的 \(parts[1])" }
      return "看看 \(server) 有哪些工具"
    case "request_access": return "申请放宽权限"
    case "job_start": return "启动后台命令"
    case "job_output", "job_wait": return "查看后台输出"
    case "job_stop": return "结束后台命令"
    default: return kind
    }
  }

  private func approvalTitle(kind: String, decision: ApprovalDecision) -> String {
    let scope = AccessScope(rawValue: kind).map { Self.scopeName($0) } ?? kind
    switch decision {
    case .approved: return "已允许\(scope)"
    case .denied: return "已拒绝\(scope)"
    case .expired: return "\(scope) 确认超时"
    }
  }

  /// 完成态的细节和绿色对勾说的是同一件事，不必重复；只有出问题才留一句解释。
  private func runDetail(_ outcome: RunOutcome) -> String {
    switch outcome.status {
    case .ok: return ""
    case .syntaxError: return "脚本有语法错误，没有执行"
    case .runtimeError: return "脚本运行出错"
    case .timeout: return "脚本超时被中断"
    case .outOfMemory: return "脚本超出内存上限"
    case .cancelled: return "已取消"
    }
  }

  /// 权限范围的用户可见名。术语表里定的是「联网」「可改的范围」，不是「网络访问」「取消沙箱」。
  static func scopeName(_ scope: AccessScope) -> String {
    switch scope {
    case .network: return "联网"
    case .fullAccess: return "改动工作区之外的权限"
    }
  }

  private static func arguments(_ json: String) -> [String]? {
    guard let data = json.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    if let list = object["arguments"] as? [String] { return list }
    if let command = object["command"] as? String { return [command] }
    if let source = object["source"] as? String { return [source] }
    return nil
  }

  /// 会话名：时间 + 一小段随机后缀。文件只在这条会话真的跑起来之后才会出现。
  static func freshSessionID(now: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmm"
    return "\(formatter.string(from: now))-\(String(UUID().uuidString.prefix(4)).lowercased())"
  }
}

/// 原生弹窗裁决越权申请。收益前置：先说用户能得到什么，再说要授权。
/// 必须是文件级自由函数：它会在 agent 线程上经 `DispatchQueue.main.sync` 调用，
/// 不能带 MainActor 隔离。
fileprivate func presentApproval(_ request: ApprovalRequest) -> ApprovalDecision {
  let alert = NSAlert()
  switch request.scope {
  case .network:
    alert.messageText = "允许联网？"
    alert.informativeText = "允许后，agent 可以安装依赖、查文档。仅本次会话有效。"
  case .fullAccess:
    alert.messageText = "允许改动工作区之外的文件？"
    alert.informativeText = "允许后，命令不再局限于工作区，可以改动这台机器上任意位置的文件。仅本次会话有效。"
  }
  if !request.reason.isEmpty { alert.informativeText += "\n\n它给出的理由：\(request.reason)" }
  alert.addButton(withTitle: "允许")
  alert.addButton(withTitle: "不允许")
  return alert.runModal() == .alertFirstButtonReturn ? .approved : .denied
}

enum SessionError: Error, CustomStringConvertible {
  case workspaceMissing(String)
  case missingAPIKey
  case badEndpoint(String)

  var description: String {
    switch self {
    case let .workspaceMissing(path): return "找不到这个工作区：\(path)。到设置里重新选一个。"
    case .missingAPIKey: return "还没有配置模型。到设置里填入 API key，或先用示例项目试用。"
    case let .badEndpoint(url): return "服务地址不可用：\(url)。它要以 http:// 或 https:// 开头。"
    }
  }
}

extension SessionModel {
  /// 离线示例脚本：高扇出聚合 + 写入 + 验证，用来看整条链路（含流式与改动记录）。
  ///
  /// 排除 SUMMARY.md 自己是刻意的：内容寻址身份下，把输出算进输入会让「沿用上次结果」永远变成新工作。
  ///
  /// 目标里提到联网 / 依赖 / 安装时，它会先发一次 `request_access` ——
  /// 越权确认只有「模型主动申请」这一条路能触发，脚本若不申请，这条安全路径在演示里就永远看不到。
  static func demoScript(for goal: String) -> [ModelReply] {
    let js = """
    (() => {
      const lines = grep('TODO', '.')
        .split('\\n')
        .filter(l => l.length > 0 && !l.startsWith('SUMMARY.md'))
      print('找到 ' + lines.length + ' 处待办')
      write('SUMMARY.md', '# 待办统计\\n\\n' + lines.join('\\n') + '\\n')
      return lines.length + ' 处已写入 SUMMARY.md'
    })()
    """
    let runCode = (try? JSONSerialization.data(withJSONObject: ["source": js]))
      .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    let exec = (try? JSONSerialization.data(withJSONObject: ["command": "wc -l SUMMARY.md"]))
      .map { String(decoding: $0, as: UTF8.self) } ?? "{}"

    var replies: [ModelReply] = []
    if mentionsNetwork(goal) {
      let access = (try? JSONSerialization.data(withJSONObject: [
        "kind": "request_access",
        "arguments": ["network", "装一个格式化工具，把 SUMMARY.md 排整齐"],
      ])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
      replies.append(ModelReply(text: "这件事要联网才能做，我先跟你申请一下。", requests: [
        PrimitiveRequest(id: "a1", primitive: .effect, arguments: access)
      ]))
    }
    replies.append(contentsOf: [
      ModelReply(text: "我先扫一遍工作区里剩下的待办，汇总到 SUMMARY.md。", requests: [
        PrimitiveRequest(id: "c1", primitive: .runCode, arguments: runCode)
      ]),
      ModelReply(text: "看一眼产物的行数。", requests: [
        PrimitiveRequest(id: "c2", primitive: .exec, arguments: exec)
      ]),
      ModelReply(text: "完成。SUMMARY.md 已经写好了。", requests: []),
    ])
    return replies
  }

  /// 目标里是否在要一件需要联网的事。示例模型能力有限，但至少不该对目标装聋。
  static func mentionsNetwork(_ goal: String) -> Bool {
    ["联网", "依赖", "安装", "装个", "npm", "pip", "cargo", "brew", "下载"]
      .contains { goal.localizedCaseInsensitiveContains($0) }
  }
}
