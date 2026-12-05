import Foundation
import AgentCore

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
    /// 撞上某一项上限而停。为 nil 表示没撞上 —— 正常收尾、被取消、或中途出错都不算。
    public let stop: StopReason?
    /// 停下来时说的那句话，**与写进日志的那条逐字相同**：状态栏和转录读的是同一句话，
    /// 不会出现「上面说轮次到顶、下面说花费到顶」。
    public let stopNote: String?
    /// 这次运行累计的估算花费（美元）。没有单价时恒为 0。
    public let costUSD: Double
    public let lastText: String
    public let liveEffects: Int
    public let replayedEffects: Int
    /// 最后一轮发出去的请求大约占多少上下文 token
    public let inputTokens: Int
    /// true = 这个数是「provider 实报 + 增量估算」，false = 全是估算
    public let measured: Bool

    /// 因撞上轮次上限而停。既不是「模型收尾」也不是「被取消」，必须与两者区分 ——
    /// 否则「跑满了没做完」会被上游当成成功（CLI 拿 finished 当退出码）。
    public var turnsExhausted: Bool { stop == .turns }
  }

  /// UI 的观察点。全部在 agent 线程上调用，订阅方自己负责切回主线程。
  public struct Observer: Sendable {
    public var onTurnStarted: @Sendable (Int) -> Void
    public var onTextDelta: @Sendable (String) -> Void
    public var onNotice: @Sendable (String) -> Void
    public var onEvent: @Sendable (SessionEvent) -> Void
    public var onFinished: @Sendable (Report) -> Void
    /// 每次请求前报一次上下文占用。它按**每次模型调用**更新，不是按每轮 ——
    /// 一次 19 次调用的轮次里，读者否则一直盯着上一轮的旧数字。
    public var onPressure: @Sendable (Projection.Pressure) -> Void
    /// 思考增量。只喂界面 —— 一次提问可能跑十几次模型调用，只推流正文的话，
    /// 模型想事情的那几分钟里屏幕一片空白，看起来就是卡死。
    public var onReasoningDelta: @Sendable (String) -> Void

    public init(onTurnStarted: @escaping @Sendable (Int) -> Void = { _ in },
                onTextDelta: @escaping @Sendable (String) -> Void = { _ in },
                onNotice: @escaping @Sendable (String) -> Void = { _ in },
                onEvent: @escaping @Sendable (SessionEvent) -> Void = { _ in },
                onFinished: @escaping @Sendable (Report) -> Void = { _ in },
                onPressure: @escaping @Sendable (Projection.Pressure) -> Void = { _ in },
                onReasoningDelta: @escaping @Sendable (String) -> Void = { _ in }) {
      self.onTurnStarted = onTurnStarted
      self.onTextDelta = onTextDelta
      self.onNotice = onNotice
      self.onEvent = onEvent
      self.onFinished = onFinished
      self.onPressure = onPressure
      self.onReasoningDelta = onReasoningDelta
    }
  }

  private let provider: Provider
  private let toolkit: Toolkit
  private let log: EventLog
  private var pendingSteers: [String] = []
  /// system prompt **每轮重算**，因为里面有「当前沙箱档位」这个会变的事实：
  /// request_access 批准之后策略真的变了，而一份写着「无网络」的提示词会让模型
  /// 放弃它其实已经拿到的能力。策略没变时这个纯函数逐字节相同，所以不花前缀缓存的钱；
  /// 变了就是真的变了 —— 一次前缀失效远比一条撒谎的提示词便宜。
  private var systemPrompt: String {
    SystemPrompt.text(workspace: toolkit.workspace.root,
                      surfaceDoc: toolkit.runtime.surfaceDoc,
                      policy: toolkit.policy,
                      skills: toolkit.skills?.skills ?? [],
                      mcpServers: toolkit.mcp?.servers ?? [])
  }
  private let lock = NSLock()
  private var cancelled = false
  /// 用时上限的截止点。写在 `run` 开头，被脚本的中断钩子读 —— 一个卡住的脚本
  /// 不会自己回到循环顶部，那是「用时」这条上限唯一真正能生效的地方。
  /// 为 nil 只表示「这次运行还没开始」，不表示「不限时」：那是构造不出来的状态。
  private var deadline: Date?
  /// 读时钟。测试要能把 20 分钟压缩成两毫秒，所以时间不能直接去问系统。
  private let now: @Sendable () -> Date
  public var observer = Observer()

  public init(provider: Provider, toolkit: Toolkit, log: EventLog,
              now: @escaping @Sendable () -> Date = { Date() }) {
    self.provider = provider
    self.toolkit = toolkit
    self.log = log
    self.now = now
    // 越权裁决是 Context Log 里的事件：谁批的、批了什么，都留痕，续跑不可能静默越界
    toolkit.approvalObserver = { [weak self] request, decision in
      try? self?.record(.approval(requestID: request.requestID, kind: request.scope.rawValue,
                                  decision: decision))
    }
  }

  /// 把早前的一段对话写成摘要。
  ///
  /// 失败与空摘要一律**什么都不记**：一次失败的调用不该换掉历史，带着大上下文继续
  /// 是更小的坏事（真的超窗了，provider 会拒，那是可见的失败而不是静默丢失）。
  ///
  /// 返回「压成了没有」和「这次摘要调用实报的用量」两件事。用量要单独交出去，
  /// 因为**摘要也是一次模型调用，它花的钱同样进这次运行的账** —— 漏掉它，
  /// 花费上限就少算了压缩这一块，而压缩恰恰发生在上下文最大、单次最贵的时候。
  private func compact(_ plan: Compaction.Plan) throws -> (compacted: Bool, usage: Usage?) {
    let notice = "上下文接近上限，正在压缩早前的对话…"
    observer.onNotice(notice)
    let reply: ModelReply
    do {
      // 摘要调用不要思考：它的产出是摘要正文，思考既不给读者看也不进任何地方
      reply = try provider.completeBlocking(messages: plan.messages
                                              + [.user(text: Compaction.instruction, images: [])],
                                            onTextDelta: nil, onReasoningDelta: nil, onNotice: nil)
    } catch {
      try record(.error(kind: "compaction", message: "压缩失败，继续使用完整上下文：\(error)"))
      observer.onNotice("压缩失败，继续使用完整上下文")
      return (false, nil)
    }
    let prose = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prose.isEmpty else {
      try record(.error(kind: "compaction", message: "摘要为空，未压缩；继续使用完整上下文。"))
      observer.onNotice("摘要为空，继续使用完整上下文")
      return (false, nil)
    }
    // 只取正文：摘要模型即使被工具清单带着走了偏，那次调用也不进日志、不进对话
    try record(.summary(fromSeq: plan.fromSeq, toSeq: plan.toSeq,
                        text: Compaction.assemble(prose: prose, facts: plan.facts)))
    return (true, reply.usage)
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

  /// `images` 是这条目标附的图，随提问一起进日志、进上下文 —— 它属于**这一句话**，
  /// 所以它和 goal 走同一条路，而不是另开一条（那样「这条消息带了哪张图」会变成两处要同意的事）。
  @discardableResult
  public func run(goal: String, images: [ImagePart] = [],
                  limits: SessionLimits = .builtIn,
                  pricing: ModelPricing? = nil) throws -> Report {
    // 项目归属是**第一条记录**，而且只在日志为空时写一次。它必须排在任何别的记录之前 ——
    // 包括下面那条「技能没找到」。归属写在后面，一条落错项目的会话在侧边栏里就归不了位，
    // 而这个顺序错起来是静默的：日志照样能读，只是那条事实不在。
    if try log.load().isEmpty {
      try record(.sessionStarted(cwd: toolkit.workspace.root.path))
    }
    // 点名一个技能：把它展开成模型要读的那一段。读者点名与模型自己挑，最后落在同一个地方
    // （见 SkillCommand），区别只在谁选的。名字对不上时不调用模型 —— 那不是一次提问，
    // 是一条没找到出口的命令；让它走到模型那里，等于为一句打错的名字付一次请求。
    let effectiveGoal: String
    switch resolveSkillCommand(goal) {
    case .notACommand:
      effectiveGoal = goal
    case let .expanded(text):
      effectiveGoal = text
    case let .missing(message):
      try record(.error(kind: "skill", message: message))
      observer.onNotice(message)
      let report = Report(turns: 0, finished: false, cancelled: false,
                          stop: nil, stopNote: message, costUSD: 0, lastText: "",
                          liveEffects: toolkit.journal.executions,
                          replayedEffects: toolkit.journal.replayHits,
                          inputTokens: 0, measured: false)
      observer.onFinished(report)
      return report
    }
    try record(.userPrompt(text: effectiveGoal, images: images))
    // MCP 服务器在**第一轮请求之前**起来。晚一步，模型拿到的目录里没有它们，
    // 而网关工具已经发出去了 —— 「目录只写回答了的东西」这条规矩会在第一轮就破。
    // 放在提问**之后**：起服务器可能赔掉一次握手时限，而读者刚敲下的那句话该先落盘。
    startMCPServers()
    var turn = 0
    var lastText = ""
    /// 模型明确表示「不再需要动作」= 目标收尾。与「跑满上限」「被取消」区分开。
    var ended = false
    var pressure = Projection.Pressure(tokens: 0, measured: false)
    /// 累计估算花费。只有 provider 实报用量时才增长 —— 报不出来的那部分不算钱，
    /// 因为编一个数比缺一个数更坏（上限会按一个不存在的账单停人）。
    var spentUSD = 0.0
    /// 撞上了哪一条上限。nil = 没撞上。
    var stop: StopReason? = nil
    // 用时从这一刻算，而不是从调用者给的时间戳算：那个时间戳是事件的戳，
    // 一条续跑的会话可以带着更早的戳进来，而「人等了多久」只认现在。
    let started = now()
    let deadline = limits.deadline(from: started)
    lock.lock(); self.deadline = deadline; lock.unlock()
    // 单价认不出来时不猜。费用上限因此**不会生效**，这件事必须说出来，
    // 而不是让它变成一个静默失效的开关。
    let price = pricing?.isUsable == true ? pricing : nil
    if limits.maxCostUSD > 0, price == nil {
      observer.onNotice("这个模型还没有单价，花费上限这次不生效。到设置里填入单价后生效。")
    }

    while true {
      if isCancelled { break }
      // 三条上限都在**每次模型调用之前**判：已经发生的一次调用收不回来，上限只能在它之后生效。
      // 任意一条到顶都停，顺序即优先级（轮次 → 花费 → 用时）。
      if let hit = limits.reached(turns: turn, costUSD: spentUSD,
                                  elapsed: now().timeIntervalSince(started)) {
        stop = hit
        break
      }
      turn += 1
      observer.onTurnStarted(turn)
      try drainSteers()

      var records = try log.load()
      var messages = Projection.messages(from: records, systemPrompt: systemPrompt)
      // 上下文占用是**锚定**出来的：provider 实报的 prompt_tokens 是已知事实，
      // 只有锚之后新增的部分才估。工具 schema 不在 messages 里，但它每个请求都进请求体 ——
      // 不数它的话，一句「hi」会被算成 ~10 token，而真实请求是上千。
      pressure = Projection.pressure(from: records, messages: messages,
                                     systemPrompt: systemPrompt,
                                     toolSchemaTokens: toolkit.toolSchemaTokens)
      observer.onPressure(pressure)

      // 顶到阈值就先压缩，再拿压缩后的上下文去发请求。顺序是硬停之前 ——
      // 硬停是「什么也做不了」，压缩是「还有救」，所以阈值必须低于预算。
      if pressure.tokens > toolkit.budget.compactionThresholdTokens,
         let plan = Compaction.plan(records: records, budget: toolkit.budget) {
        let outcome = try compact(plan)
        // 摘要调用花的钱进这次运行的账，但**不记 `.usage` 事件**：那条事件是上下文占用的锚，
        // 锚的是主对话的请求；换成一条只见过摘要请求的用量，会把占用读数带偏。
        if let usage = outcome.usage, let price { spentUSD += price.cost(of: usage) }
        if outcome.compacted {
          records = try log.load()
          messages = Projection.messages(from: records, systemPrompt: systemPrompt)
          pressure = Projection.pressure(from: records, messages: messages,
                                         systemPrompt: systemPrompt,
                                         toolSchemaTokens: toolkit.toolSchemaTokens)
          observer.onPressure(pressure)
        }
      }

      if pressure.tokens > toolkit.budget.inputBudgetTokens {
        let message = "上下文约 \(pressure.tokens) token（\(pressure.measured ? "锚定" : "估算")）"
          + "，超过预算 \(toolkit.budget.inputBudgetTokens)"
          + "（窗口 \(toolkit.budget.windowTokens)，为回复预留 \(toolkit.budget.outputReserveTokens)）。"
          + "压缩没能把它降到预算内。请开新会话，或把目标拆小。"
        try record(.error(kind: "context", message: message))
        observer.onNotice(message)
        let report = Report(turns: turn, finished: false, cancelled: isCancelled,
                            stop: nil, stopNote: nil, costUSD: spentUSD,
                            lastText: lastText, liveEffects: toolkit.journal.executions,
                            replayedEffects: toolkit.journal.replayHits,
                            inputTokens: pressure.tokens, measured: pressure.measured)
        observer.onFinished(report)
        return report
      }
      let reply: ModelReply
      do {
        reply = try provider.completeBlocking(messages: messages,
                                              onTextDelta: observer.onTextDelta,
                                              onReasoningDelta: observer.onReasoningDelta,
                                              onNotice: observer.onNotice)
      } catch {
        try record(.error(kind: "provider", message: "\(error)"))
        let report = Report(turns: turn, finished: false, cancelled: isCancelled,
                            stop: nil, stopNote: nil, costUSD: spentUSD,
                            lastText: lastText,
                            liveEffects: toolkit.journal.executions,
                            replayedEffects: toolkit.journal.replayHits,
                            inputTokens: pressure.tokens, measured: pressure.measured)
        observer.onFinished(report)
        return report
      }

      // 思考先落：实时时它本来就先到（模型先想后说），回看时的顺序必须和当时一致，
      // 否则同一段对话在实时和回看里会画出两种排布。
      if !reply.reasoning.isEmpty { try record(.reasoning(text: reply.reasoning)) }
      try record(.modelTurn(text: reply.text, requests: reply.requests))
      // 用量紧跟它的 modelTurn：锚要能反推出「那次请求看到了什么」，
      // 所以要能确定锚覆盖到哪一条。这个顺序是承重的。
      if let usage = reply.usage {
        try record(.usage(usage))
        if let price { spentUSD += price.cost(of: usage) }
      }
      lastText = reply.text
      if reply.requests.isEmpty { ended = true; break }   // 模型不再请求动作 = 这一轮结束

      for request in reply.requests {
        if isCancelled { break }
        try perform(request)
      }
    }

    // 为什么停，写进日志。**撞上限不是一个故障**，所以它有自己的一条事件：
    // 用「出错了」那种措辞，会让读者去查一个并不存在的错。
    let note = stop.map { stopNote($0, limits: limits, spentUSD: spentUSD) }
    if let stop, let note { try record(.stopped(reason: stop, message: note)) }
    let report = Report(turns: turn, finished: ended && !isCancelled, cancelled: isCancelled,
                        stop: stop, stopNote: note, costUSD: spentUSD,
                        lastText: lastText,
                        liveEffects: toolkit.journal.executions,
                        replayedEffects: toolkit.journal.replayHits,
                        inputTokens: pressure.tokens, measured: pressure.measured)
    observer.onFinished(report)
    return report
  }

  /// 一条目标是不是 `/skill:<名字>`，以及它该展开成什么。
  enum SkillResolution {
    case notACommand
    case expanded(String)
    /// 名字对不上（或那个文件现在读不到）。带的是给读者的那句话。
    case missing(String)
  }

  func resolveSkillCommand(_ goal: String) -> SkillResolution {
    guard let command = SkillCommand.parts(goal) else { return .notACommand }
    let library = toolkit.skills ?? SkillLibrary.empty
    if let expanded = library.expansion(name: command.name, args: command.args) {
      return .expanded(expanded)
    }
    return .missing(Self.unknownSkillMessage(command.name, library: library))
  }

  /// 点名的技能不存在时说的那句话。**必须带上现在有什么** ——
  /// 只报一句「没有这个技能」，读者下一步只能去翻目录（AGENTS.md §2：错误要给可执行方案）。
  static func unknownSkillMessage(_ name: String, library: SkillLibrary) -> String {
    let known = library.listing.map(\.name)
    let tail = known.isEmpty
      ? "现在一个技能都没有。把技能放在 ~/.wei/skills/<名字>/SKILL.md，或工作区里的 .wei/skills/<名字>/SKILL.md。"
      : "现在有：\(known.map { "\($0)" }.joined(separator: "、"))。"
    return "没有名为「\(name)」的技能。\(tail)"
  }

  /// 起这个工作目录的 MCP 服务器，并把起不来的**说出来**。
  ///
  /// 失败不能只留在设置页里：这一轮模型拿到的目录里少了那台服务器，而读者唯一会问的问题
  /// 就是「我明明配了它」。一句话点出名字与原因，他才知道该去改哪个文件。
  private func startMCPServers() {
    guard let hub = toolkit.mcp, hub.hasConfiguredServers else { return }
    hub.startIfNeeded()
    for failure in hub.failureList {
      try? record(.error(kind: "mcp", message: "MCP 服务器「\(failure.name)」没有起来：\(failure.reason)"))
    }
  }

  /// 停下来的那句话：发生了什么 + 下一步能做什么（AGENTS.md §2：提示要给可执行方案）。
  ///
  /// 必须带上**具体的数**：只说「到了上限」，读者仍然不知道是 100 轮还是 $1 到顶了，
  /// 而调上限的第一步就是知道该调哪一项。
  private func stopNote(_ reason: StopReason, limits: SessionLimits, spentUSD: Double) -> String {
    switch reason {
    case .turns:
      return "已停止：这次运行到了 \(limits.maxTurns) 轮上限。可以再发一条消息接着做，"
        + "或到设置里调高上限。"
    case .cost:
      return "已停止：这次运行花到约 \(ModelPricing.usdText(spentUSD))，"
        + "到了 \(ModelPricing.usdText(limits.maxCostUSD)) 的花费上限。"
        + "再发一条消息会重新计数，或到设置里调高上限。"
    case .time:
      return "已停止：这次运行已经 \(Self.durationText(limits.maxSeconds))，到了用时上限。"
        + "再发一条消息会重新计数，或到设置里调高上限。"
    }
  }

  /// 秒数说成人话。整分钟就报分钟 —— 「1200 秒」要在脑子里除一次 60。
  /// 公开是因为设置页要显示同一句话：同一个数在两处写成两种样子（1200 秒 / 20 分钟），
  /// 读者会以为它们是两件事。
  public static func durationText(_ seconds: Int) -> String {
    seconds >= 60 && seconds % 60 == 0 ? "\(seconds / 60) 分钟" : "\(seconds) 秒"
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
      // 脚本里也能收手：这是「用时」这条上限唯一能伸进一个正在跑的脚本里的地方。
      // 只判取消的话，一个卡住的脚本会一直卡到它自己的超时 —— 而那可能比用时上限长得多。
      let outcome = toolkit.runScript(source, shouldCancel: { [weak self] in self?.shouldStopNow ?? false })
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

    case .mcp:
      // 网关。走到这里说明这一轮真的把它发出去了，所以参数按能力表的形状取，
      // 而 arguments 原样写成 JSON 文本 —— 能力表的参数是字符串数组，
      // 服务器的工具参数是一个对象（见 MCPProtocol.summary）。
      let server = object["server"] as? String ?? ""
      let tool = object["tool"] as? String ?? ""
      let arguments = Self.canonicalJSON(object["arguments"])
      let (text, outcome) = toolkit.invokeCapability(kind: "mcp", arguments: [server, tool, arguments])
      try record(.effect(requestID: request.id, kind: "mcp",
                         identity: Toolkit.mcpIdentity(server: server, tool: tool, arguments: arguments),
                         outcome: EffectOutcome(status: outcome.status, detail: text)))

    case .wait:
      let seconds = min(max((object["seconds"] as? Double) ?? 1, 0), 30)
      let until = now().addingTimeInterval(seconds)
      while now() < until {
        // 等待本身也是时间：插话、取消、或过了用时上限都要能立刻出来
        if hasPendingSteer || shouldStopNow { break }
        Thread.sleep(forTimeInterval: min(0.5, until.timeIntervalSinceNow))
      }
      try record(.wait(requestID: request.id, seconds: seconds))

    case .unrecognized:
      // 静默丢掉这条调用是最糟的处理：它会从历史里凭空消失，模型永远不知道自己错在哪。
      // 所以要回一条**它能照着改**的拒绝，并且照样记一条结果 —— 否则那条 tool_call
      // 在协议上就没有对应的结果，下一次请求会被 API 拒掉。
      try record(.refused(requestID: request.id, name: request.name,
                          message: Self.refusal(for: request.name)))
    }
  }

  /// 拒绝文案是提示文本，不是错误消息：它同时回答「这轮有什么」和「这事该怎么做」。
  static func refusal(for name: String) -> String {
    let declared = Primitive.declared.map(\.rawValue).joined(separator: "、")
    var text = "没有执行：本轮没有名为 \(name) 的工具。本轮的工具有 \(declared)。"
    if let capability = Toolkit.capabilities.first(where: { $0.name == name }) {
      text += "\(name) 是一个能力，不是工具：在 run_code 里直接调用它，"
        + "或用 effect 传 kind=\"\(name)\"、arguments=[\(capability.parameters.joined(separator: ", "))]。"
    }
    return text
  }

  private var hasPendingSteer: Bool {
    lock.lock(); defer { lock.unlock() }
    return !pendingSteers.isEmpty
  }

  /// 是否该立刻收手：被取消，或已过用时上限。
  ///
  /// 不只有循环顶部会问这个问题：脚本的中断钩子（每个 JS 语句之间）与 `wait` 的睡眠
  /// 都读它 —— 一个既不调用模型也不花钱的长命令，只有这条路径能把它停下来。
  private var shouldStopNow: Bool {
    if isCancelled { return true }
    lock.lock(); defer { lock.unlock() }
    guard let deadline else { return false }
    return now() >= deadline
  }

  /// 把网关参数里的 arguments 原样写成一段 JSON 文本。
  static func canonicalJSON(_ value: Any?) -> String {
    guard let value, JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value) else { return "{}" }
    return String(decoding: data, as: UTF8.self)
  }

  static func parse(_ json: String) -> [String: Any] {
    guard let data = json.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return object
  }
}
