@preconcurrency import AgentCore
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
    case user(id: String, date: Date, text: String, isSteer: Bool)
    case assistant(id: String, date: Date, text: String, streaming: Bool)
    case code(id: String, date: Date, source: String, outcome: RunOutcome)
    case effect(id: String, date: Date, title: String, kind: String, outcome: EffectOutcome)
    case wait(id: String, date: Date, seconds: Double)
    case approval(id: String, date: Date, scope: String, decision: ApprovalDecision)
    case notice(id: String, date: Date, text: String)
    case error(id: String, date: Date, kind: String, message: String)

    var id: String {
      switch self {
      case let .user(id, _, _, _), let .assistant(id, _, _, _), let .code(id, _, _, _),
           let .effect(id, _, _, _, _), let .wait(id, _, _), let .approval(id, _, _, _),
           let .notice(id, _, _), let .error(id, _, _, _):
        return id
      }
    }

    /// 事件落进日志的时刻。回看时来自日志的 `ts`，实时时是当时的时间。
    var date: Date {
      switch self {
      case let .user(_, date, _, _), let .assistant(_, date, _, _), let .code(_, date, _, _),
           let .effect(_, date, _, _, _), let .wait(_, date, _), let .approval(_, date, _, _),
           let .notice(_, date, _), let .error(_, date, _, _):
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
  private var loop: TurnLoop?
  private var toolkit: Toolkit?
  private var counter = 0
  /// 步骤归属的轮次。实时运行时有 `onTurnStarted` 报数，但重放旧会话时没有 ——
  /// 所以两边都靠数 `modelTurn` 事件重建：`TurnLoop` 每一轮恰好记一条（见 §record(.modelTurn)）。
  private var stepTurn = 0
  /// requestID -> 原语请求，用来给轨迹里的动作起一个能读懂的名字。
  private var requests: [String: PrimitiveRequest] = [:]

  var sessionID: String
  var sessions: [SessionIndex.Summary] = []
  var items: [Item] = []
  var steps: [Step] = []
  var running = false
  var turn = 0
  var changes = 0
  var reused = 0
  var composer = ""
  var lastGoal = ""
  var statusMessage = "就绪"
  var actionEntries: [Journal.Entry] = []
  var connectionTest = ""

  init(settings: AppSettings) {
    self.settings = settings
    sessionID = Self.freshSessionID()
    refreshSessions()
    // 接着上次的会话继续，比每次开一个新会话符合预期
    if let newest = sessions.first { sessionID = newest.id }
    load()
  }

  var canSend: Bool { !composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !lastGoal.isEmpty }

  /// 会话标题：第一条目标，取不到就用占位名。
  var title: String {
    sessions.first { $0.id == sessionID }?.title ?? SessionIndex.untitled
  }

  // MARK: - 会话切换

  func refreshSessions() {
    sessions = (try? settings.index.list()) ?? []
  }

  func select(_ summary: SessionIndex.Summary) {
    guard !running, summary.id != sessionID else { return }
    sessionID = summary.id
    dropRun()
    load()
  }

  func newSession() {
    guard !running else { return }
    sessionID = Self.freshSessionID()
    dropRun()
    items.removeAll(); steps.removeAll(); actionEntries.removeAll()
    turn = 0; stepTurn = 0; changes = 0; reused = 0
    lastGoal = ""; composer = ""
    statusMessage = "新会话"
  }

  func delete(_ summary: SessionIndex.Summary) {
    guard !running else { return }
    do {
      try settings.index.delete(summary.id)
      refreshSessions()
      if summary.id == sessionID {
        if let newest = sessions.first { select(newest) } else { newSession() }
      }
    } catch {
      statusMessage = "\(error)"
    }
  }

  /// 放掉上一次运行的 TurnLoop：它持有事件日志的文件锁，
  /// 不释放就会在第二次运行时响亮地报「已被另一个写入者打开」。
  private func dropRun() {
    loop = nil
    toolkit = nil
  }

  // MARK: - 用户动作

  func send() {
    let text = composer.trimmingCharacters(in: .whitespacesAndNewlines)
    if running {
      guard !text.isEmpty else { return }
      composer = ""
      loop?.steer(text)          // 运行中发送 = 插话，不打断当前步骤
      return
    }
    let goal = text.isEmpty ? lastGoal : text
    guard !goal.isEmpty else { return }
    composer = ""
    lastGoal = goal
    start(goal: goal)
  }

  func start(goal: String) {
    guard !running else { return }
    guard settings.hasWorkspace else {
      statusMessage = "先在设置里选一个工作区"
      return
    }
    do {
      dropRun()
      let loop = try makeStack(goal: goal)
      running = true
      turn = 0
      stepTurn = 0
      steps.removeAll()
      requests.removeAll()
      statusMessage = settings.offline ? "用示例模型运行中" : "正在请求 \(settings.modelName)"
      refreshSessions()   // 让侧边栏立刻标出「运行中」
      let thread = Thread {
        _ = try? loop.run(goal: goal, maxTurns: 40)
      }
      thread.qualityOfService = .userInitiated
      thread.stackSize = 4 << 20
      thread.start()
    } catch {
      statusMessage = "\(error)"
    }
  }

  func cancel() {
    loop?.cancel()
    toolkit?.jobs.stopAll()   // 取消即收掉后台进程，不留孤儿
    statusMessage = "正在取消…"
  }

  /// 用户主动放宽改动范围。放宽到完全访问要记一条授权事件。
  func setAccess(_ choice: AccessChoice) {
    guard choice != settings.access else { return }
    settings.access = choice
    toolkit?.policy.level = choice.level
    if choice == .fullAccess { loop?.noteApproval(scope: .fullAccess, decision: .approved) }
  }

  /// 用户主动放开联网。放开记一条授权事件。
  func setNetwork(_ on: Bool) {
    guard on != settings.allowNetwork else { return }
    settings.allowNetwork = on
    toolkit?.policy.allowNetwork = on
    if on { loop?.noteApproval(scope: .network, decision: .approved) }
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
          let reply = try provider.complete(messages: [.user("只回复两个字：收到")], onTextDelta: { _ in })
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

  private func makeToolkit() throws -> Toolkit {
    let workspace = try Workspace(root: URL(fileURLWithPath: settings.workspacePath))
    let journal = try Journal(path: settings.runtimeRoot.appendingPathComponent("journals/\(sessionID).sqlite"))
    let toolkit = Toolkit(workspace: workspace, journal: journal, policy: settings.policy,
                          sessionID: sessionID, budget: ContextBudget.fromEnvironment())
    // 越权申请：交给一个原生弹窗裁决。决定由 TurnLoop 记进事件流。
    toolkit.approver = { request in
      DispatchQueue.main.sync { presentApproval(request) }
    }
    return toolkit
  }

  private func makeStack(goal: String) throws -> TurnLoop {
    let toolkit = try makeToolkit()
    self.toolkit = toolkit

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
                        log: try EventLog(directory: settings.index.eventLogDirectory, sessionID: sessionID))
    loop.observer = TurnLoop.Observer(
      onTurnStarted: { [weak self] turn in
        DispatchQueue.main.async { self?.turn = turn }
      },
      onTextDelta: { [weak self] delta in
        DispatchQueue.main.async { self?.appendDelta(delta) }
      },
      onNotice: { [weak self] notice in
        DispatchQueue.main.async {
          self?.items.append(.notice(id: self?.nextID() ?? "n", date: Date(), text: notice))
        }
      },
      onEvent: { [weak self] event in
        DispatchQueue.main.async { self?.apply(event, at: Date()) }
      },
      onFinished: { [weak self] report in
        DispatchQueue.main.async { self?.finish(report) }
      })
    self.loop = loop
    return loop
  }

  func load() {
    items.removeAll()
    steps.removeAll()
    requests.removeAll()
    actionEntries.removeAll()
    changes = 0
    reused = 0
    turn = 0
    stepTurn = 0
    do {
      let records = try EventLog.readWithoutLock(directory: settings.index.eventLogDirectory,
                                                 sessionID: sessionID)
      for record in records {
        apply(record.event, at: Date(timeIntervalSince1970: Double(record.timestampMillis) / 1000))
      }
    } catch {
      statusMessage = "\(error)"
    }
    refreshActions()
  }

  func refreshActions() {
    guard settings.hasWorkspace else { actionEntries = []; return }
    if toolkit == nil { toolkit = try? makeToolkit() }
    actionEntries = (try? toolkit?.journal.entries(sessionID: sessionID)) ?? []
  }

  // MARK: - 事件 -> 对话与轨迹

  private func nextID() -> String {
    counter += 1
    return "item-\(counter)"
  }

  private func appendDelta(_ delta: String) {
    let now = Date()
    if case let .assistant(id, _, text, true)? = items.last {
      items[items.count - 1] = .assistant(id: id, date: now, text: text + delta, streaming: true)
    } else {
      items.append(.assistant(id: nextID(), date: now, text: delta, streaming: true))
    }
  }

  private func apply(_ event: SessionEvent, at date: Date) {
    switch event {
    case let .userPrompt(text):
      items.append(.user(id: nextID(), date: date, text: text, isSteer: false))
    case let .steer(text):
      items.append(.user(id: nextID(), date: date, text: text, isSteer: true))
    case let .modelTurn(text, requests):
      // 每轮恰好一条，实时与重放都靠它推进轮次
      stepTurn += 1
      for request in requests { self.requests[request.id] = request }
      if case let .assistant(id, _, _, true)? = items.last {
        items[items.count - 1] = .assistant(id: id, date: date, text: text, streaming: false)
      } else if !text.isEmpty {
        items.append(.assistant(id: nextID(), date: date, text: text, streaming: false))
      }
    // 行的身份一律用会话内自增 id，**不能用模型给的 requestID**：
    // 同一条会话再跑一次时请求 id 会重复（模型自己也常每轮从 1 开始），
    // `ForEach` 拿到重复身份就整行画不出来 —— 表现是卡片位置留白。
    case .codeRun(_, let source, let outcome):
      items.append(.code(id: nextID(), date: date, source: source, outcome: outcome))
      steps.append(Step(id: nextID(), turn: stepTurn, title: "执行一段脚本",
                        detail: runDetail(outcome), status: Self.status(of: outcome)))
    case let .effect(requestID, kind, _, outcome):
      items.append(.effect(id: nextID(), date: date,
                           title: actionTitle(kind: kind, requestID: requestID),
                           kind: kind, outcome: outcome))
      steps.append(Step(id: nextID(), turn: stepTurn,
                        title: actionTitle(kind: kind, requestID: requestID),
                        detail: Self.present(kind: kind, outcome: outcome).summary,
                        status: Self.status(of: outcome.status)))
    case let .wait(_, seconds):
      items.append(.wait(id: nextID(), date: date, seconds: seconds))
      steps.append(Step(id: nextID(), turn: stepTurn, title: "等一会儿",
                        detail: String(format: "%.0f 秒", seconds), status: .done))
    case let .approval(_, kind, decision):
      items.append(.approval(id: nextID(), date: date, scope: kind, decision: decision))
      steps.append(Step(id: nextID(), turn: stepTurn,
                        title: approvalTitle(kind: kind, decision: decision),
                        detail: "", status: decision == .approved ? .done : .denied))
    case let .error(kind, message):
      items.append(.error(id: nextID(), date: date, kind: kind, message: message))
      steps.append(Step(id: nextID(), turn: stepTurn, title: "出错了",
                        detail: message, status: .failed))
    case .summary:
      break
    }
  }

  private func finish(_ report: TurnLoop.Report) {
    running = false
    // 放掉 TurnLoop：它持有事件日志的写锁。不放的话，这条会话在侧边栏里会一直显示「运行中」
    // （索引是按写锁占用判断的），而且文件锁会一直攥到下一次运行。
    loop = nil
    changes = report.liveEffects
    reused = report.replayedEffects
    statusMessage = report.cancelled
      ? "已取消"
      : report.turnsExhausted
        ? "达到轮次上限，可以继续发消息接着做"
        : "完成：\(report.turns) 轮，\(report.liveEffects) 处改动"
    refreshActions()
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
    default: return kind
    }
  }

  private func actionTitle(kind: String, requestID: String) -> String {
    let args = requests[requestID].flatMap { Self.arguments($0.arguments) } ?? []
    switch kind {
    case "read": return args.count == 1 ? "读取 \(args[0])" : "读取文件"
    case "write": return args.count == 2 ? "写入 \(args[0])" : "写入文件"
    case "edit": return args.count == 3 ? "修改 \(args[0])" : "修改文件"
    case "list": return args.count == 1 ? "列出 \(args[0])" : "列出目录"
    case "grep": return args.count == 2 ? "搜索「\(args[0])」" : "搜索"
    case "exec": return args.count == 1 ? "运行命令：\(args[0])" : "运行命令"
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
