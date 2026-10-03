import Foundation

/// Turn 循环 = 持久化状态机。
///
/// 边界：控制流留在 kernel（是否再来一轮、预算、记录），表达力交给 code（一个 step 内部）。
/// 模型写的代码永远拿不到循环本身，否则 checkpoint 就没有边界，崩溃后无从恢复。
public final class TurnLoop {
  public struct Report: Sendable {
    public let turns: Int
    /// 循环因模型不再请求动作而正常收尾。
    public let finished: Bool
    public let cancelled: Bool
    /// 因撞上 maxTurns 上限而停。既不是「模型收尾」也不是「被取消」，必须与两者区分 ——
    /// 否则「跑满了没做完」会被上游当成成功（CLI 拿 finished 当退出码）。
    public let turnsExhausted: Bool
    public let lastText: String
    public let liveEffects: Int
    public let replayedEffects: Int
  }

  /// UI 的观察点。全部在 agent 线程上调用，订阅方自己负责切回主线程。
  public struct Observer: Sendable {
    public var onTurnStarted: @Sendable (Int) -> Void
    public var onTextDelta: @Sendable (String) -> Void
    public var onNotice: @Sendable (String) -> Void
    public var onEvent: @Sendable (SessionEvent) -> Void
    public var onFinished: @Sendable (Report) -> Void

    public init(onTurnStarted: @escaping @Sendable (Int) -> Void = { _ in },
                onTextDelta: @escaping @Sendable (String) -> Void = { _ in },
                onNotice: @escaping @Sendable (String) -> Void = { _ in },
                onEvent: @escaping @Sendable (SessionEvent) -> Void = { _ in },
                onFinished: @escaping @Sendable (Report) -> Void = { _ in }) {
      self.onTurnStarted = onTurnStarted
      self.onTextDelta = onTextDelta
      self.onNotice = onNotice
      self.onEvent = onEvent
      self.onFinished = onFinished
    }
  }

  private let provider: Provider
  private let toolkit: Toolkit
  private let log: EventLog
  private let systemPrompt: String
  private var pendingSteers: [String] = []
  private let lock = NSLock()
  private var cancelled = false
  public var observer = Observer()

  public init(provider: Provider, toolkit: Toolkit, log: EventLog) {
    self.provider = provider
    self.toolkit = toolkit
    self.log = log
    self.systemPrompt = SystemPrompt.text(workspace: toolkit.workspace.root,
                                          surfaceDoc: toolkit.runtime.surfaceDoc,
                                          policy: toolkit.policy)
    // 越权裁决是 Context Log 里的事件：谁批的、批了什么，都留痕，续跑不可能静默越界
    toolkit.approvalObserver = { [weak self] request, decision in
      try? self?.record(.approval(requestID: request.requestID, kind: request.scope.rawValue,
                                  decision: decision))
    }
  }

  /// 人在 turn 之间插话。不是打断当前 step，而是下一轮开始时出现在上下文里 ——
  /// 与 DBOS 的 `recv` 同义：等待本身要落盘，人可以不在场。
  public func steer(_ text: String) {
    lock.lock(); defer { lock.unlock() }
    pendingSteers.append(text)
  }

  /// 取消：立刻停掉正在跑的脚本（走运行时中断钩子），并在本 step 后收尾。
  /// 已发生并写入 journal 的 effect 保持有效 —— 取消不能撤回已经改过的世界。
  public func cancel() {
    lock.lock(); defer { lock.unlock() }
    cancelled = true
  }

  public var isCancelled: Bool {
    lock.lock(); defer { lock.unlock() }
    return cancelled
  }

  @discardableResult
  public func run(goal: String, maxTurns: Int = 24) throws -> Report {
    try record(.userPrompt(text: goal))
    var turn = 0
    var lastText = ""
    /// 模型明确表示「不再需要动作」= 目标收尾。与「跑满上限」「被取消」区分开。
    var ended = false

    while turn < maxTurns {
      if isCancelled { break }
      turn += 1
      observer.onTurnStarted(turn)
      try drainSteers()

      let messages = Projection.messages(from: try log.load(), systemPrompt: systemPrompt)
      // 超预算就响亮停下：与其让 API 抛一个模型看不懂的 400，不如给一句可行动的话
      let estimated = Projection.estimatedTokens(messages)
      if estimated > toolkit.budget.inputBudgetTokens {
        let message = "上下文约 \(estimated) token，超过预算 \(toolkit.budget.inputBudgetTokens)"
          + "（窗口 \(toolkit.budget.windowTokens)，为回复预留 \(toolkit.budget.outputReserveTokens)）。"
          + "请开新会话，或把目标拆小。"
        try record(.error(kind: "context", message: message))
        observer.onNotice(message)
        let report = Report(turns: turn, finished: false, cancelled: isCancelled, turnsExhausted: false,
                            lastText: lastText, liveEffects: toolkit.journal.executions,
                            replayedEffects: toolkit.journal.replayHits)
        observer.onFinished(report)
        return report
      }
      let reply: ModelReply
      do {
        reply = try provider.complete(messages: messages,
                                      onTextDelta: observer.onTextDelta,
                                      onNotice: observer.onNotice)
      } catch {
        try record(.error(kind: "provider", message: "\(error)"))
        let report = Report(turns: turn, finished: false, cancelled: isCancelled, turnsExhausted: false,
                            lastText: lastText,
                            liveEffects: toolkit.journal.executions,
                            replayedEffects: toolkit.journal.replayHits)
        observer.onFinished(report)
        return report
      }

      try record(.modelTurn(text: reply.text, requests: reply.requests))
      lastText = reply.text
      if reply.requests.isEmpty { ended = true; break }   // 模型不再请求动作 = 这一轮结束

      for request in reply.requests {
        if isCancelled { break }
        try perform(request)
      }
    }

    let report = Report(turns: turn, finished: ended && !isCancelled, cancelled: isCancelled,
                        turnsExhausted: !ended && !isCancelled,
                        lastText: lastText,
                        liveEffects: toolkit.journal.executions,
                        replayedEffects: toolkit.journal.replayHits)
    observer.onFinished(report)
    return report
  }

  /// 落盘与通知 UI 走同一个入口，两者不可能不同步（"model-visible means logged"）。
  private func record(_ event: SessionEvent) throws {
    try log.append(event)
    observer.onEvent(event)
  }

  /// 用户主动放开权限（不是模型申请）时，把这次授权补记成 Context Log 事件 —— 审计要完整。
  public func noteApproval(scope: AccessScope, decision: ApprovalDecision) {
    try? record(.approval(requestID: "user-\(scope.rawValue)", kind: scope.rawValue, decision: decision))
  }

  private func drainSteers() throws {
    lock.lock()
    let queued = pendingSteers
    pendingSteers.removeAll()
    lock.unlock()
    for text in queued { try record(.steer(text: text)) }
  }

  private func perform(_ request: PrimitiveRequest) throws {
    let object = Self.parse(request.arguments)

    switch request.primitive {
    case .runCode:
      let source = object["source"] as? String ?? ""
      let outcome = toolkit.runScript(source, shouldCancel: { [weak self] in self?.isCancelled ?? false })
      try record(.codeRun(requestID: request.id, source: source, outcome: outcome.asRunOutcome))

    case .exec:
      let command = object["command"] as? String ?? ""
      let (text, outcome) = toolkit.invokeCapability(kind: "exec", arguments: [command])
      try record(.effect(requestID: request.id, kind: "exec",
                         identity: Toolkit.identity(kind: "exec", arguments: [command]),
                         outcome: EffectOutcome(status: outcome.status, detail: text)))

    case .effect:
      let kind = object["kind"] as? String ?? ""
      let arguments = object["arguments"] as? [String] ?? []
      let (text, outcome) = toolkit.invokeCapability(kind: kind, arguments: arguments)
      try record(.effect(requestID: request.id, kind: kind,
                         identity: Toolkit.identity(kind: kind, arguments: arguments),
                         outcome: EffectOutcome(status: outcome.status, detail: text)))

    case .wait:
      let seconds = min(max((object["seconds"] as? Double) ?? 1, 0), 30)
      let deadline = Date().addingTimeInterval(seconds)
      while Date() < deadline {
        if hasPendingSteer || isCancelled { break }   // 等待期间允许插话或取消
        Thread.sleep(forTimeInterval: min(0.5, deadline.timeIntervalSinceNow))
      }
      try record(.wait(requestID: request.id, seconds: seconds))
    }
  }

  private var hasPendingSteer: Bool {
    lock.lock(); defer { lock.unlock() }
    return !pendingSteers.isEmpty
  }

  static func parse(_ json: String) -> [String: Any] {
    guard let data = json.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return object
  }
}
