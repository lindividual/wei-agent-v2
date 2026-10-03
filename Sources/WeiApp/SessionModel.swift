import AgentCore
import Foundation
import SwiftUI

/// UI 的会话模型。它只做三件事：把用户意图交给 TurnLoop、把事件流变成可渲染的条目、
/// 把状态暴露给 SwiftUI。所有 agent 工作都在独立线程上跑，主线程只画界面。
@MainActor
final class SessionModel: ObservableObject {
  enum Item: Identifiable {
    case user(id: String, text: String, isSteer: Bool)
    case assistant(id: String, text: String, streaming: Bool)
    case code(id: String, source: String, outcome: RunOutcome)
    case effect(id: String, kind: String, outcome: EffectOutcome)
    case wait(id: String, seconds: Double)
    case notice(id: String, text: String)
    case error(id: String, kind: String, message: String)

    var id: String {
      switch self {
      case let .user(id, _, _), let .assistant(id, _, _), let .code(id, _, _),
           let .effect(id, _, _), let .wait(id, _), let .notice(id, _), let .error(id, _, _):
        return id
      }
    }
  }

  @Published var items: [Item] = []
  @Published var running = false
  @Published var turn = 0
  @Published var liveEffects = 0
  @Published var replayedEffects = 0
  @Published var composer = ""
  @Published var lastGoal = ""
  @Published var statusMessage = "就绪"
  @Published var journalEntries: [Journal.Entry] = []

  @Published var workspacePath: String { didSet { UserDefaults.standard.set(workspacePath, forKey: "workspacePath") } }
  @Published var offline: Bool { didSet { UserDefaults.standard.set(offline, forKey: "offline") } }
  @Published var model: String { didSet { UserDefaults.standard.set(model, forKey: "model") } }
  @Published var baseURL: String { didSet { UserDefaults.standard.set(baseURL, forKey: "baseURL") } }
  @Published var sessionID: String { didSet { UserDefaults.standard.set(sessionID, forKey: "sessionID") } }

  private var loop: TurnLoop?
  private var toolkit: Toolkit?
  private var counter = 0
  private let runtimeRoot: URL

  init() {
    let defaults = UserDefaults.standard
    let home = FileManager.default.homeDirectoryForCurrentUser
    workspacePath = defaults.string(forKey: "workspacePath") ?? home.appendingPathComponent("Documents").path
    offline = defaults.object(forKey: "offline") as? Bool ?? true
    model = defaults.string(forKey: "model") ?? "deepseek-chat"
    baseURL = defaults.string(forKey: "baseURL") ?? "https://api.deepseek.com"
    sessionID = defaults.string(forKey: "sessionID") ?? "default"
    runtimeRoot = ProcessInfo.processInfo.environment["WEI_HOME"].map { URL(fileURLWithPath: $0) }
      ?? home.appendingPathComponent("Library/Application Support/wei")
  }

  private func nextID() -> String {
    counter += 1
    return "item-\(counter)"
  }

  // MARK: - 构造一次运行所需的一切

  private func makeStack() throws -> TurnLoop {
    guard FileManager.default.fileExists(atPath: workspacePath) else {
      throw SessionError.workspaceMissing(workspacePath)
    }
    let workspace = try Workspace(root: URL(fileURLWithPath: workspacePath))
    let log = try EventLog(directory: runtimeRoot.appendingPathComponent("sessions"), sessionID: sessionID)
    let journal = try Journal(path: runtimeRoot.appendingPathComponent("journals/\(sessionID).sqlite"))
    let toolkit = Toolkit(workspace: workspace, journal: journal,
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: sessionID,
                          budget: ContextBudget.fromEnvironment())
    self.toolkit = toolkit

    let provider: Provider
    if offline {
      let scripted = ScriptedProvider(Self.demoScript())
      scripted.simulateStreaming = true
      provider = scripted
    } else {
      guard let key = Credentials.resolvedAPIKey(), !key.isEmpty else {
        throw SessionError.missingAPIKey
      }
      guard let endpoint = OpenAICompatProvider.Config.endpoint(from: baseURL) else {
        throw SessionError.badEndpoint(baseURL)
      }
      provider = OpenAICompatProvider(
        config: .init(endpoint: endpoint, apiKey: key, model: model),
        tools: toolkit.toolSchemas())
    }
    let loop = TurnLoop(provider: provider, toolkit: toolkit, log: log)
    loop.observer = TurnLoop.Observer(
      onTurnStarted: { [weak self] turn in
        DispatchQueue.main.async { self?.turn = turn }
      },
      onTextDelta: { [weak self] delta in
        DispatchQueue.main.async { self?.appendDelta(delta) }
      },
      onNotice: { [weak self] notice in
        DispatchQueue.main.async { self?.items.append(.notice(id: self?.nextID() ?? "n", text: notice)) }
      },
      onEvent: { [weak self] event in
        DispatchQueue.main.async { self?.apply(event) }
      },
      onFinished: { [weak self] report in
        DispatchQueue.main.async { self?.finish(report) }
      })
    self.loop = loop
    return loop
  }

  // MARK: - 用户动作

  func send() {
    let text = composer.trimmingCharacters(in: .whitespacesAndNewlines)
    if running {
      guard !text.isEmpty else { return }
      composer = ""
      loop?.steer(text)          // 运行中发送 = 插话，不打断当前 step
      return
    }
    let goal = text.isEmpty ? lastGoal : text
    guard !goal.isEmpty else { statusMessage = "先写点什么"; return }
    composer = ""
    lastGoal = goal
    start(goal: goal)
  }

  func start(goal: String) {
    do {
      // 先放掉上一次运行的 TurnLoop：它持有 EventLog 的 flock，
      // 不释放就会在第二次运行时响亮地报「already open by another writer」
      loop = nil
      toolkit = nil
      let loop = try makeStack()
      running = true
      turn = 0
      statusMessage = offline ? "离线演示中" : "请求 \(model)…"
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

  /// 发一个最小请求验证 key / 端点 / 模型 / SSE 通路。
  /// 走的是和真实运行完全相同的流式代码路径，所以它能验证的东西不止「key 对不对」。
  @Published var connectionTest = ""
  func testConnection() {
    connectionTest = "测试中…"
    let baseURL = baseURL, model = model, offline = offline
    let thread = Thread { [weak self] in
      let outcome: String
      do {
        if offline {
          outcome = "离线模式，不发网络请求"
        } else {
          guard let key = Credentials.resolvedAPIKey(), !key.isEmpty else { throw SessionError.missingAPIKey }
          guard let endpoint = OpenAICompatProvider.Config.endpoint(from: baseURL) else {
            throw SessionError.badEndpoint(baseURL)
          }
          let provider = OpenAICompatProvider(config: .init(endpoint: endpoint, apiKey: key, model: model),
                                              tools: [])
          let reply = try provider.complete(messages: [.user("只回复两个字：收到")], onTextDelta: { _ in })
          let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
          outcome = text.isEmpty ? "连接成功，但模型没有返回文本" : "连接成功：\(model) 回复「\(text.prefix(40))」"
        }
      } catch {
        outcome = "失败：\(error)"
      }
      DispatchQueue.main.async { self?.connectionTest = outcome }
    }
    thread.qualityOfService = .userInitiated
    thread.start()
  }

  func loadSession() {
    items.removeAll()
    do {
      let records = try EventLog.readWithoutLock(directory: runtimeRoot.appendingPathComponent("sessions"),
                                                sessionID: sessionID)
      for record in records { apply(record.event) }
      statusMessage = "载入 \(items.count) 条历史"
      // 顺带把 journal 也读出来；journal 用 SQLite，没有锁的问题
      if toolkit == nil {
        let workspace = try Workspace(root: URL(fileURLWithPath: workspacePath))
        toolkit = Toolkit(workspace: workspace,
                          journal: try Journal(path: runtimeRoot.appendingPathComponent("journals/\(sessionID).sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: sessionID,
                          budget: ContextBudget.fromEnvironment())
      }
      refreshJournal()
    } catch {
      statusMessage = "\(error)"
    }
  }

  // MARK: - 事件 -> 条目

  private func appendDelta(_ delta: String) {
    if case let .assistant(id, text, true)? = items.last {
      items[items.count - 1] = .assistant(id: id, text: text + delta, streaming: true)
    } else {
      items.append(.assistant(id: nextID(), text: delta, streaming: true))
    }
  }

  private func apply(_ event: SessionEvent) {
    switch event {
    case let .userPrompt(text):
      items.append(.user(id: nextID(), text: text, isSteer: false))
    case let .steer(text):
      items.append(.user(id: nextID(), text: text, isSteer: true))
    case let .modelTurn(text, _):
      // 流式条目在这里定稿；没有流式时直接追加
      if case let .assistant(id, _, true)? = items.last {
        items[items.count - 1] = .assistant(id: id, text: text, streaming: false)
      } else if !text.isEmpty {
        items.append(.assistant(id: nextID(), text: text, streaming: false))
      }
    case let .codeRun(requestID, source, outcome):
      items.append(.code(id: requestID, source: source, outcome: outcome))
    case let .effect(requestID, kind, _, outcome):
      items.append(.effect(id: requestID, kind: kind, outcome: outcome))
    case let .wait(requestID, seconds):
      items.append(.wait(id: requestID, seconds: seconds))
    case let .error(kind, message):
      items.append(.error(id: nextID(), kind: kind, message: message))
    case .summary, .approval:
      break
    }
  }

  private func finish(_ report: TurnLoop.Report) {
    running = false
    liveEffects = report.liveEffects
    replayedEffects = report.replayedEffects
    statusMessage = report.cancelled
      ? "已取消（轮次 \(report.turns)）"
      : report.turnsExhausted
        ? "未完成：达到轮次上限 \(report.turns) 轮，真执行 \(report.liveEffects)，重放命中 \(report.replayedEffects)"
        : "结束：\(report.turns) 轮，真执行 \(report.liveEffects)，重放命中 \(report.replayedEffects)"
    refreshJournal()
  }

  func refreshJournal() {
    journalEntries = (try? toolkit?.journal.entries(sessionID: sessionID)) ?? []
  }
}

enum SessionError: Error, CustomStringConvertible {
  case workspaceMissing(String)
  case missingAPIKey
  case badEndpoint(String)

  var description: String {
    switch self {
    case let .workspaceMissing(path): return "工作区不存在：\(path)"
    case .missingAPIKey: return "未配置 API key：在上方面板填入，或用 WEI_API_KEY / DEEPSEEK_API_KEY 环境变量"
    case let .badEndpoint(url): return "Base URL 不合法：\(url)"
    }
  }
}

extension SessionModel {
  /// 离线演示脚本：高扇出聚合 + 写入 + 验证，用来看整条链路（含流式与 journal）。
  ///
  /// 排除 SUMMARY.md 自己是刻意的：内容寻址身份下，把输出算进输入会让「重放」永远变成新工作。
  static func demoScript() -> [ModelReply] {
    let js = """
    (() => {
      const lines = grep('TODO', '.')
        .split('\\n')
        .filter(l => l.length > 0 && !l.startsWith('SUMMARY.md'))
      print('找到 ' + lines.length + ' 处 TODO')
      write('SUMMARY.md', '# TODO 统计\\n\\n' + lines.join('\\n') + '\\n')
      return lines.length + ' 处已写入 SUMMARY.md'
    })()
    """
    let runCode = (try? JSONSerialization.data(withJSONObject: ["source": js]))
      .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    let exec = (try? JSONSerialization.data(withJSONObject: ["command": "wc -l SUMMARY.md"]))
      .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    return [
      ModelReply(text: "我先扫一遍工作区里的 TODO，写进 SUMMARY.md。", requests: [
        PrimitiveRequest(id: "c1", primitive: .runCode, arguments: runCode)
      ]),
      ModelReply(text: "看一下产物行数。", requests: [
        PrimitiveRequest(id: "c2", primitive: .exec, arguments: exec)
      ]),
      ModelReply(text: "完成。SUMMARY.md 已经写好了。", requests: []),
    ]
  }
}
