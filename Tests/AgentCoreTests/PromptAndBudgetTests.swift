import AgentCore
import AgentHarness
import XCTest

/// 两件事的回归：
/// 1. system prompt 里的沙箱档位必须跟着真实策略走（它曾经冻结在 init 那一刻）；
/// 2. 请求的 token 估算必须把中文和工具 schema 算进去（旧口径两处都偏低）。
final class PromptAndBudgetTests: XCTestCase {
  private func makeRoot(_ name: String) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-pb-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private struct Stack { let loop: TurnLoop; let toolkit: Toolkit; let log: EventLog; let provider: ScriptedProvider }

  private func makeStack(root: URL, replies: [ModelReply], sessionID: String = "pb",
                         budget: ContextBudget = .init(windowTokens: 65_536)) throws -> Stack {
    // 同一个 root 上只允许一个 EventLog 写者（flock），所以每个 stack 用自己的 sessionID
    let toolkit = Toolkit(workspace: try Workspace(root: root),
                          journal: try Journal(path: root.appendingPathComponent("journal-\(sessionID).sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: sessionID, budget: budget)
    let log = try EventLog(directory: root, sessionID: sessionID)
    let provider = ScriptedProvider(replies)
    return Stack(loop: TurnLoop(provider: provider, toolkit: toolkit, log: log),
                 toolkit: toolkit, log: log, provider: provider)
  }

  private func render(_ messages: [ChatMessage]) -> [String] {
    messages.map { message in
      switch message {
      case let .system(text): return "system|\(text)"
      case let .user(text, _): return "user|\(text)"
      case let .assistant(text, calls):
        return "assistant|\(text)|" + calls.map { "\($0.id):\($0.name):\($0.arguments)" }.joined(separator: ",")
      case let .tool(id, content): return "tool|\(id)|\(content)"
      }
    }
  }

  // MARK: - ① 提示词不得与现实漂移

  /// 策略没变时，system prompt 必须逐字节相同 —— 它是前缀的第一个字节，
  /// 每轮都变一次等于让整段对话按新输入重算。
  func testSystemPromptIsIdenticalAcrossTurnsWhenPolicyDoesNotChange() throws {
    let stack = try makeStack(root: try makeRoot("stable"), replies: [
      ModelReply(text: "先看一下", requests: [PrimitiveRequest(id: "c1", primitive: .wait, arguments: #"{"seconds":0}"#)]),
      ModelReply(text: "收尾", requests: []),
    ])
    _ = try stack.loop.run(goal: "随便做点事", limits: .init(maxTurns: 4))
    XCTAssertEqual(stack.provider.promptsSeen.count, 2)
    let first = render(stack.provider.promptsSeen[0]).first
    let second = render(stack.provider.promptsSeen[1]).first
    XCTAssertEqual(first, second, "策略没变，system prompt 就不能变")
  }

  /// 反过来：授权之后提示词必须变。它曾经被冻结在 init 里，于是模型读到「无网络」，
  /// 而 exec 其实已经能联网了 —— 一份说反了的提示词比一次前缀失效贵得多。
  func testSystemPromptFollowsALiveAccessGrant() throws {
    let stack = try makeStack(root: try makeRoot("drift"), replies: [
      ModelReply(text: "第一次", requests: []),
      ModelReply(text: "第二次", requests: []),
    ])
    stack.toolkit.approver = { _ in .approved }

    _ = try stack.loop.run(goal: "先跑一轮", limits: .init(maxTurns: 1))
    let before = render(stack.provider.promptsSeen[0]).first ?? ""
    XCTAssertTrue(before.contains("workspaceWrite"), "初始档位应写进提示词：\(before)")

    // 用户批准一次全权访问 —— 这是策略真的变了的那一刻
    let (_, outcome) = stack.toolkit.invokeCapability(kind: "request_access",
                                                      arguments: ["fullAccess", "需要写工作区外的文件"])
    XCTAssertEqual(outcome.status, .applied)

    _ = try stack.loop.run(goal: "再跑一轮", limits: .init(maxTurns: 1))
    let after = render(stack.provider.promptsSeen[1]).first ?? ""
    XCTAssertTrue(after.contains("fullAccess"), "授权之后提示词必须说真话：\(after)")
    XCTAssertNotEqual(before, after)
  }

  /// 缓存前缀不变量：每一轮发给模型的 messages 必须是上一轮的前缀扩展。
  /// 破坏它的改动在账单上表现为「整段对话按新输入重算」，而在测试里应该是红的。
  func testEachRequestExtendsThePreviousOneAsAPrefix() throws {
    let write = #"{"kind":"write","arguments":["a.txt","x"]}"#
    let stack = try makeStack(root: try makeRoot("prefix"), replies: [
      ModelReply(text: "写个文件", requests: [PrimitiveRequest(id: "c1", primitive: .effect, arguments: write)]),
      ModelReply(text: "再看看", requests: [PrimitiveRequest(id: "c2", primitive: .wait, arguments: #"{"seconds":0}"#)]),
      ModelReply(text: "完成", requests: []),
    ])
    _ = try stack.loop.run(goal: "做三件事", limits: .init(maxTurns: 5))

    let prompts = stack.provider.promptsSeen.map(render)
    XCTAssertEqual(prompts.count, 3)
    for index in 1..<prompts.count {
      let previous = prompts[index - 1]
      let current = prompts[index]
      XCTAssertGreaterThan(current.count, previous.count, "第 \(index + 1) 轮应当只增不减")
      XCTAssertEqual(Array(current.prefix(previous.count)), previous,
                     "第 \(index + 1) 轮改写了已发送的内容 —— 前缀缓存会从那里断掉")
    }
  }

  // MARK: - ④ 估算口径

  /// 中文按「字符数 ÷ 4」会低估 2–4 倍，而低估用量 = 更晚发现超窗。
  func testChineseIsNotEstimatedAtFourCharactersPerToken() {
    let chinese = String(repeating: "上下文预算", count: 100)   // 500 字
    XCTAssertGreaterThanOrEqual(TokenEstimate.tokens(chinese), 500,
                                "中文必须按 ≈1 token/字估，而不是 1/4")
    // 英文散文仍然按 4 字节/token，不被误伤
    let english = String(repeating: "a", count: 400)
    XCTAssertEqual(TokenEstimate.tokens(english), 100, "ASCII 的口径不变")
  }

  /// 工具 schema 每个请求都有，但它不在 messages 里 —— 不数它，一句「hi」会被算成 ~10 token。
  func testToolSchemasCountTowardsTheBudget() throws {
    let root = try makeRoot("schema")
    let goal = "做点什么"
    let probe = try makeStack(root: root, replies: [], sessionID: "probe")
    XCTAssertGreaterThan(probe.toolkit.toolSchemaTokens, 0, "工具 schema 的 token 必须被算出来")

    let prompt = SystemPrompt.text(workspace: root,
                                   surfaceDoc: probe.toolkit.runtime.surfaceDoc,
                                   policy: probe.toolkit.policy)
    let baseline = Projection.estimatedTokens([.system(prompt), .user(text: goal, images: [])])
    let schema = probe.toolkit.toolSchemaTokens

    // 预算卡在「只算 messages 过得去、算上 schema 过不去」的位置。
    // 预留取 30（窗口的 1/4 远大于它，所以不会被夹）。
    let tight = ContextBudget(windowTokens: baseline + schema - 1 + 30, outputReserveTokens: 30)
    let blocked = try makeStack(root: root, replies: [ModelReply(text: "不该被叫到", requests: [])],
                                sessionID: "blocked", budget: tight)
    _ = try blocked.loop.run(goal: goal, limits: .init(maxTurns: 1))
    XCTAssertTrue(blocked.provider.promptsSeen.isEmpty, "算上 schema 已超预算，就不该真的发请求")

    // 只松一格就该放行 —— 证明挡住的确实是 schema 那一份
    let loose = ContextBudget(windowTokens: baseline + schema + 30, outputReserveTokens: 30)
    let allowed = try makeStack(root: root, replies: [ModelReply(text: "正常", requests: [])],
                                sessionID: "allowed", budget: loose)
    _ = try allowed.loop.run(goal: goal, limits: .init(maxTurns: 1))
    XCTAssertEqual(allowed.provider.promptsSeen.count, 1, "松一格之后必须放行")
  }

  // MARK: - 项目归属

  /// 项目只在会话的**第一条记录**里写一次：它是会话自己的事实，不是每条消息都重复一遍的元数据。
  /// 而且必须在文件最前面 —— 索引为了不被长会话拖慢，只读开头那一段。
  func testTheProjectIsRecordedExactlyOnceAndFirst() throws {
    let stack = try makeStack(root: try makeRoot("project-log"), replies: [
      ModelReply(text: "第一次", requests: []),
      ModelReply(text: "第二次", requests: []),
    ], sessionID: "project-log")
    _ = try stack.loop.run(goal: "第一件事", limits: .init(maxTurns: 1))
    _ = try stack.loop.run(goal: "第二件事", limits: .init(maxTurns: 1))

    let records = try stack.log.load()
    let cwds = records.compactMap { record -> String? in
      if case let .sessionStarted(cwd) = record.event { return cwd }
      return nil
    }
    XCTAssertEqual(cwds.count, 1, "两次运行也只能有一条")
    XCTAssertEqual(cwds.first, stack.toolkit.workspace.root.path)
    if case .sessionStarted? = records.first?.event {} else {
      XCTFail("项目记录必须是日志的第一条 —— 索引只读文件开头")
    }
  }

  // MARK: - ⑤ 上下文占用是锚定出来的

  /// 收集每次请求前的占用读数。TurnLoop 在 agent 线程上回调，测试里顺序读取。
  private final class PressureLog: @unchecked Sendable {
    var values: [Projection.Pressure] = []
  }

  /// 第一次请求还没有任何实报用量，只能估；此后必须换成「实报 + 增量估算」。
  /// 这条测试用一个**远大于估算**的实报值，所以它只能靠锚才对得上 —— 估算永远给不出这个数。
  func testContextPressureIsAnchoredToTheProviderNumber() throws {
    let log = PressureLog()
    let stack = try makeStack(root: try makeRoot("anchor"), replies: [
      ModelReply(text: "先做一步",
                 requests: [PrimitiveRequest(id: "c1", primitive: .wait, arguments: #"{"seconds":0}"#)],
                 usage: Usage(promptTokens: 50_000, completionTokens: 12, cachedTokens: 40_000)),
      ModelReply(text: "收尾", requests: []),
    ], sessionID: "anchor")
    stack.loop.observer.onPressure = { pressure in log.values.append(pressure) }

    let report = try stack.loop.run(goal: "看看上下文占多少", limits: .init(maxTurns: 4))
    XCTAssertEqual(log.values.count, 2, "每次请求前报一次")
    XCTAssertFalse(log.values[0].measured, "第一次请求没有实报用量，只能是估算")
    XCTAssertTrue(log.values[1].measured, "第二次请求必须用上 provider 实报的数")
    XCTAssertGreaterThan(log.values[1].tokens, 50_000, "锚必须赢过估算：实际 \(log.values[1].tokens)")
    XCTAssertTrue(report.measured)
    XCTAssertEqual(report.inputTokens, log.values[1].tokens)
  }

  /// 读不到用量时功能不失效，只是退回纯估算 —— 不能因为 provider 不报就停下。
  func testPressureFallsBackToEstimationWhenUsageIsAbsent() throws {
    let log = PressureLog()
    let stack = try makeStack(root: try makeRoot("nousage"), replies: [
      ModelReply(text: "先做一步", requests: [PrimitiveRequest(id: "c1", primitive: .wait, arguments: #"{"seconds":0}"#)]),
      ModelReply(text: "收尾", requests: []),
    ], sessionID: "nousage")
    stack.loop.observer.onPressure = { pressure in log.values.append(pressure) }
    let report = try stack.loop.run(goal: "没有用量也能跑", limits: .init(maxTurns: 4))

    XCTAssertEqual(log.values.count, 2)
    XCTAssertTrue(log.values.allSatisfy { !$0.measured })
    XCTAssertTrue(log.values.allSatisfy { $0.tokens > 0 }, "估算也要给出一个能用的数")
    XCTAssertFalse(report.measured)
  }

  // MARK: - ⑥ 窗口从哪来

  /// **知道模型就按模型的窗口给预算。** 没有这一级，1M 窗口的模型会被当成 64K 用，
  /// 压缩在 4% 处就开始 —— 那看起来像「模型窗口很小」，不像「我们没去问」。
  func testKnownModelsGetTheirOwnWindow() {
    let flash = ContextBudget.fromEnvironment([:], model: "deepseek-flash")
    XCTAssertEqual(flash.windowTokens, 1_000_000)
    XCTAssertEqual(flash.inputBudgetTokens, 1_000_000 - 16_384, "为回复预留按 16k 封顶")
    XCTAssertEqual(ContextBudget.fromEnvironment([:], model: "deepseek-v4-pro").windowTokens, 1_000_000)
  }

  /// 认不出的模型仍然退到保守的 64K：猜大的窗口会让请求直接超窗被拒。
  func testUnknownModelsStayOnTheConservativeWindow() {
    let unknown = ContextBudget.fromEnvironment([:], model: "some-local-model")
    XCTAssertEqual(unknown.windowTokens, ContextBudget.conservativeWindowTokens)
  }

  /// 环境变量是显式覆盖，压过模型表 —— 它也是给「表里没有的部署」留的出口。
  func testTheEnvironmentVariableOverridesTheModelTable() {
    let overridden = ContextBudget.fromEnvironment(["WEI_CONTEXT_WINDOW": "131072"],
                                                    model: "deepseek-flash")
    XCTAssertEqual(overridden.windowTokens, 131_072)
  }
}
