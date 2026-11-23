@testable import AgentCore
@testable import AgentHarness
@testable import WeiKernel
import XCTest

/// 压缩这一层的承重性质：切点安全、事实不丢、失败了不换掉历史。
final class CompactionTests: XCTestCase {
  private func makeRoot(_ name: String) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-comp-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private struct Stack {
    let loop: TurnLoop
    let toolkit: Toolkit
    let log: EventLog
    let provider: ScriptedProvider
  }

  private func makeStack(root: URL, replies: [ModelReply], sessionID: String,
                         budget: ContextBudget) throws -> Stack {
    let toolkit = Toolkit(workspace: try Workspace(root: root),
                          journal: try Journal(path: root.appendingPathComponent("j-\(sessionID).sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: sessionID,
                          budget: budget)
    let log = try EventLog(directory: root, sessionID: sessionID)
    let provider = ScriptedProvider(replies)
    return Stack(loop: TurnLoop(provider: provider, toolkit: toolkit, log: log),
                 toolkit: toolkit, log: log, provider: provider)
  }

  /// 造一段「模型要工具、工具给结果」的历史。每条结果都带一段长内容 ——
  /// 压缩要省的正是它。
  private func seed(_ log: EventLog, turns: Int) throws {
    for index in 0..<turns {
      try log.append(.userPrompt(text: "第 \(index) 步：找出 src/file\(index).swift 里的 TODO", images: []))
      let request = PrimitiveRequest(id: "seed-\(index)", primitive: .runCode,
                                     arguments: #"{"source":"grep('TODO','src')"}"#)
      try log.append(.modelTurn(text: "我来搜一下。", requests: [request]))
      try log.append(.codeRun(requestID: "seed-\(index)",
                              source: "grep('TODO', 'src')",
                              outcome: RunOutcome(status: .ok,
                                                  value: String(repeating: "x", count: 2_000) + " TURN-\(index)",
                                                  log: "找到 12 处\nsrc/file\(index).swift:3: // TODO 提取校验")))
    }
  }

  // MARK: - 切点

  /// **切点不许切开一次调用和它的结果。** 切开就会留下一条挂不上任何调用的 tool 结果，
  /// 而 provider 会因此拒掉整条请求。所以这里把保留窗口从 1 一直调到很大值，
  /// 逐个切点检查。
  func testAnyCutLeavesAProtocolLegalSuffix() throws {
    let root = try makeRoot("cut")
    let log = try EventLog(directory: root, sessionID: "cut")
    try seed(log, turns: 4)
    let records = try log.load()
    XCTAssertEqual(records.count, 12)

    var cuts = 0
    for keep in stride(from: 1, through: 3_000, by: 37) {
      guard let cut = Compaction.cutIndex(records: records, from: 0, keepRecentTokens: keep) else {
        continue
      }
      cuts += 1
      XCTAssertTrue(Compaction.isSafeCut(records[cut].event),
                    "切点落在了 \(records[cut].event) 之前")
      let kept = records[cut...].flatMap { Projection.project(event: $0.event) }
      if case .tool? = kept.first {
        XCTFail("保留的那一段以一条 tool 结果开头 —— 它挂不上任何调用（keep=\(keep)）")
      }
    }
    XCTAssertGreaterThan(cuts, 5, "这组参数下一个切点都没试到，测试本身没意义")
  }

  /// 切点往回挪，不往前：保留的原文更多，方向是安全的。
  func testPlanKeepsAtLeastTheRecentWindowAndCoversTheRest() throws {
    let root = try makeRoot("plan")
    let log = try EventLog(directory: root, sessionID: "plan")
    try seed(log, turns: 4)
    let records = try log.load()

    let plan = try XCTUnwrap(Compaction.plan(records: records, budget: ContextBudget(windowTokens: 1_200)))
    XCTAssertEqual(plan.fromSeq, records[0].seq, "从最早的一条开始压")
    XCTAssertLessThan(plan.toSeq, records[records.count - 1].seq, "最近的内容必须留着")
    XCTAssertFalse(plan.messages.isEmpty)
  }

  /// 全部内容都在保留窗口里时**不压** —— 硬压只会把刚做完的事也写成摘要。
  func testNothingToCompactWhenEverythingFits() throws {
    let root = try makeRoot("fits")
    let log = try EventLog(directory: root, sessionID: "fits")
    try seed(log, turns: 1)
    let records = try log.load()
    XCTAssertNil(Compaction.plan(records: records, budget: ContextBudget(windowTokens: 1_000_000)))
  }

  // MARK: - 事实

  /// **规则能读出来的东西不要再问模型。** 摘要写得再顺，写错一个路径就等于丢掉一次工具调用。
  func testPathsAndErrorLinesAreExtractedVerbatim() throws {
    let root = try makeRoot("facts")
    let log = try EventLog(directory: root, sessionID: "facts")
    try log.append(.userPrompt(text: "看看 src/main.swift", images: []))
    let request = PrimitiveRequest(id: "c1", primitive: .exec, arguments: #"{"command":"make"}"#)
    try log.append(.modelTurn(text: "跑一下构建", requests: [request]))
    try log.append(.codeRun(requestID: "c1", source: "print(1)",
                            outcome: RunOutcome(status: .runtimeError, value: "boom",
                                                log: "error: src/parser.swift:42: expected '}'\nv0.4.6 不应该被当成路径")))
    let records = try log.load()
    let facts = Compaction.extractFacts(from: records[0...])

    XCTAssertTrue(facts.contains { $0.contains("src/parser.swift") }, "路径必须逐字留住：\(facts)")
    XCTAssertTrue(facts.contains { $0.contains("expected") }, "错误行必须逐字留住：\(facts)")
    XCTAssertFalse(facts.contains { $0.contains("v0.4.6") }, "版本号不是路径：\(facts)")
  }

  func testAssembledSummaryCarriesTheFactsAfterTheProse() {
    let text = Compaction.assemble(prose: "做完了 A。", facts: ["路径 src/a.swift", "错误 boom"])
    XCTAssertTrue(text.hasPrefix("做完了 A。"))
    XCTAssertTrue(text.contains("- 路径 src/a.swift"))
    XCTAssertTrue(text.contains("- 错误 boom"))
    XCTAssertEqual(Compaction.assemble(prose: "只有正文", facts: []), "只有正文",
                   "没有事实时不要留一个空标题")
  }

  // MARK: - 端到端

  /// 顶到阈值 → 写成摘要 → 上下文真的变小 → 那一轮照常跑完。
  func testCompactionShrinksTheContextAndRecordsOneSummary() throws {
    let root = try makeRoot("e2e")
    // 窗口要留得下「系统提示 + 保留的那一段」，否则压缩完仍然超预算 ——
    // 那说明这个会话真的没救了，不是压缩没生效
    let budget = ContextBudget(windowTokens: 4_000)
    let stack = try makeStack(root: root, replies: [
      ModelReply(text: "早前的对话是在处理 src/file0.swift 的 TODO。", requests: []),
      ModelReply(text: "做完了", requests: []),
    ], sessionID: "e2e", budget: budget)
    try seed(stack.log, turns: 6)

    let log = PressureLog()
    stack.loop.observer.onPressure = { log.values.append($0) }
    let report = try stack.loop.run(goal: "接着做", limits: .init(maxTurns: 3))
    XCTAssertTrue(report.finished)

    let records = try stack.log.load()
    let summaries = records.compactMap { record -> String? in
      if case let .summary(_, _, text) = record.event { return text }
      return nil
    }
    XCTAssertEqual(summaries.count, 1, "一次压缩只留一条摘要")
    let summary = try XCTUnwrap(summaries.first)
    XCTAssertTrue(summary.contains("早前的对话"), "摘要正文要在：\(summary)")
    XCTAssertTrue(summary.contains("src/file0.swift"), "被压掉的路径要逐字附回来：\(summary)")

    // 真的一次变小了：压缩前 / 压缩后各一次读数
    XCTAssertGreaterThanOrEqual(log.values.count, 2)
    XCTAssertLessThan(log.values[1].tokens, log.values[0].tokens,
                      "压缩之后占用必须下降（\(log.values[0].tokens) → \(log.values[1].tokens)）")

    // 模型看到的是摘要，不是那 600 个 x
    let messages = Projection.messages(from: records, systemPrompt: "s")
    let rendered = messages.map { message -> String in
      switch message {
      case let .system(t): return t
      case let .user(t, _): return t
      case let .assistant(t, _): return t
      case let .tool(_, c): return c
      }
    }.joined(separator: "\n")
    XCTAssertTrue(rendered.contains("[早前对话的摘要]"), "摘要必须进模型可见的上下文")
    XCTAssertFalse(rendered.contains("TURN-0"), "被压掉那一轮的内容不该还在上下文里")
    XCTAssertTrue(rendered.contains("TURN-5"), "最近那一轮必须原样留着")

    // 第一次请求是摘要调用：它只吃被覆盖的那段，最后一条是指令
    let summarization = try XCTUnwrap(stack.provider.promptsSeen.first)
    if case let .user(text, _)? = summarization.last {
      XCTAssertTrue(text.contains("压缩成一份摘要"), "摘要调用要带上指令：\(text)")
    } else {
      XCTFail("摘要调用的最后一条应当是指令")
    }
  }

  /// 摘要调用失败**不换掉历史**：宁可带着大上下文继续，也不拿一次失败的调用换掉原文。
  func testAFailedSummaryKeepsTheHistory() throws {
    let root = try makeRoot("failed")
    let stack = try makeStack(root: root, replies: [ModelReply(text: "", requests: [])],
                              sessionID: "failed", budget: ContextBudget(windowTokens: 1_200))
    try seed(stack.log, turns: 3)
    _ = try stack.loop.run(goal: "接着做", limits: .init(maxTurns: 2))

    let records = try stack.log.load()
    XCTAssertFalse(records.contains { if case .summary = $0.event { return true }; return false },
                   "空摘要不得落盘")
    let kept = records.contains { if case .codeRun = $0.event { return true }; return false }
    XCTAssertTrue(kept, "原文必须还在")
  }


  // MARK: - 锚与压缩

  /// **压缩之后的读数不能还钉在压缩前的那次请求上。**
  ///
  /// 摘要在锚之后 = 锚描述的那份 prompt 已经被改写：它里面包着的那段历史，现在在模型眼前只剩
  /// 一行摘要，而锚本身减不掉。照旧算下去读数不会降，于是「压缩成功」看上去像「压缩没生效」，
  /// 而硬停会在发下一次请求之前把这一轮结束掉（拿不到新锚，再也出不去）。所以锚过期就退回估算。
  func testAPressureAnchorOlderThanTheSummaryIsNotTrusted() throws {
    let root = try makeRoot("stale-anchor")

    /// 一条锚定过的历史：最后是 modelTurn + usage，可选地再压一道摘要。
    func seed(_ log: EventLog, summary: Bool) throws {
      try log.append(.userPrompt(text: "看看 src/main.swift", images: []))
      let request = PrimitiveRequest(id: "c1", primitive: .runCode,
                                     arguments: #"{"source":"grep('TODO','src')"}"#)
      try log.append(.modelTurn(text: "搜一下", requests: [request]))
      try log.append(.codeRun(requestID: "c1", source: "grep('TODO', 'src')",
                              outcome: RunOutcome(status: .ok,
                                                  value: String(repeating: "x", count: 4_000),
                                                  log: "")))
      try log.append(.modelTurn(text: "接着做", requests: []))
      try log.append(.usage(Usage(promptTokens: 50_000, completionTokens: 10, cachedTokens: 0)))
      if summary {
        try log.append(.summary(fromSeq: 0, toSeq: 2, text: "早前在搜 TODO。"))
      }
    }

    let anchored = try EventLog(directory: root, sessionID: "anchored")
    try seed(anchored, summary: false)
    let anchoredRecords = try anchored.load()
    let anchoredPressure = Projection.pressure(
      from: anchoredRecords,
      messages: Projection.messages(from: anchoredRecords, systemPrompt: "s"),
      systemPrompt: "s", toolSchemaTokens: 0)
    XCTAssertTrue(anchoredPressure.measured, "有锚就该用锚")
    XCTAssertGreaterThanOrEqual(anchoredPressure.tokens, 50_000, "锚是下界")

    let compacted = try EventLog(directory: root, sessionID: "compacted")
    try seed(compacted, summary: true)
    let compactedRecords = try compacted.load()
    let compactedPressure = Projection.pressure(
      from: compactedRecords,
      messages: Projection.messages(from: compactedRecords, systemPrompt: "s"),
      systemPrompt: "s", toolSchemaTokens: 0)
    XCTAssertFalse(compactedPressure.measured, "锚比摘要旧 —— 它已经不是下界了，必须退回估算")
    XCTAssertLessThan(compactedPressure.tokens, 50_000, "压缩后读数必须真的降下来")
  }

  /// 端到端：锚比预算大时，压缩成功之后这一轮必须还能发出去。
  ///
  /// 否则硬停会把「已经压小的上下文」当成「太大的上下文」，人看到的是「请开新会话」——
  /// 而那个会话其实还有救。
  func testARunContinuesAfterCompactionInsteadOfStoppingOnTheStaleAnchor() throws {
    let root = try makeRoot("stale-run")
    let probe = try makeStack(root: root, replies: [], sessionID: "probe",
                              budget: .init(windowTokens: 65_536))
    let prompt = SystemPrompt.text(workspace: root,
                                   surfaceDoc: probe.toolkit.runtime.surfaceDoc,
                                   policy: probe.toolkit.policy)
    let fixed = Projection.estimatedTokens([.system(prompt)]) + probe.toolkit.toolSchemaTokens
    // 窗口要留得下「固定开销 + 压缩后逐字保留的那一段」，否则停下来是对的。
    // 取 4× 固定开销并压 8k 底：这条测试要证明的不是窗口够大，而是锚不挡路。
    let window = max(8_000, fixed * 4)
    let budget = ContextBudget(windowTokens: window, outputReserveTokens: window / 4)
    let stack = try makeStack(root: root, replies: [
      ModelReply(text: "早前的对话在找 src/file0.swift 的 TODO。", requests: []),
      ModelReply(text: "做完了", requests: []),
    ], sessionID: "stale-run", budget: budget)

    // 历史要够长，压缩才有东西可压
    try seed(stack.log, turns: budget.keepRecentTokens / 500 + 6)
    // 手工锚一次「provider 实报的用量」：它比预算大 —— 压缩之后读数若还钉在锚上，这一轮就发不出去
    try stack.log.append(.modelTurn(text: "继续", requests: []))
    try stack.log.append(.usage(Usage(promptTokens: window * 8 / 10, completionTokens: 1, cachedTokens: 0)))

    let readings = PressureLog()
    stack.loop.observer.onPressure = { readings.values.append($0) }
    let report = try stack.loop.run(goal: "接着做", limits: .init(maxTurns: 3))

    XCTAssertTrue(report.finished,
                  "压缩之后必须还能继续，读数：\(readings.values.map { $0.tokens })")
    let last = try XCTUnwrap(readings.values.last)
    XCTAssertLessThan(last.tokens, budget.inputBudgetTokens, "压缩后的读数必须落回预算内")
    XCTAssertGreaterThanOrEqual(stack.provider.promptsSeen.count, 1, "压缩后那一次请求必须真的发出去")
  }

  private final class PressureLog: @unchecked Sendable {
    var values: [Projection.Pressure] = []
  }
}
