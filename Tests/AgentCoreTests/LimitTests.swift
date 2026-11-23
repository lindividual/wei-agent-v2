import AgentCore
import AgentHarness
import XCTest

/// 一次运行的三条上限：各自能停、停在正确的地方、说得清为什么停。
///
/// 上限是**保险**，所以这里验的不是「正常任务跑得完」，而是三件在真实故障里才会发生的事：
/// 停在第二次调用之前（不是超支之后）、原因落盘（几天后翻回来还看得见）、
/// 以及一项没配置时**不会**变成静默失效的开关。
final class LimitTests: XCTestCase {
  private func makeRoot(_ name: String) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-limit-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  /// 一块会跳的钟：第一次问返回起点，之后一律返回一小时后。
  ///
  /// 用它而不是真的睡 20 分钟 —— 用时上限的判定是关于「现在几点」的，
  /// 把时间做成输入，就能在毫秒里验完。
  private final class JumpClock: @unchecked Sendable {
    private let lock = NSLock()
    private var first = true
    private let start: Date
    private let jump: TimeInterval

    init(start: Date, jump: TimeInterval) { self.start = start; self.jump = jump }

    func now() -> Date {
      lock.lock(); defer { lock.unlock() }
      if first { first = false; return start }
      return start.addingTimeInterval(jump)
    }
  }

  private struct Stack { let loop: TurnLoop; let provider: ScriptedProvider; let log: EventLog }

  private func makeStack(root: URL, replies: [ModelReply], sessionID: String = "limit",
                         now: @escaping @Sendable () -> Date = { Date() }) throws -> Stack {
    // 同一个 root 上只允许一个 EventLog 写者（flock），所以每个 stack 用自己的 sessionID
    let toolkit = Toolkit(workspace: try Workspace(root: root),
                          journal: try Journal(path: root.appendingPathComponent("journal-\(sessionID).sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: sessionID,
                          budget: .init(windowTokens: 65_536))
    let log = try EventLog(directory: root, sessionID: sessionID)
    let provider = ScriptedProvider(replies)
    return Stack(loop: TurnLoop(provider: provider, toolkit: toolkit, log: log, now: now),
                 provider: provider, log: log)
  }

  /// 每一轮都还要一个动作：模型永远不会自己收尾，只能靠上限停下。
  private func endless(usage: Usage? = nil) -> [ModelReply] {
    (0..<50).map { index in
      ModelReply(text: "第 \(index) 步", requests: [
        PrimitiveRequest(id: "c\(index)", primitive: .wait, arguments: #"{"seconds":0}"#)
      ], usage: usage)
    }
  }

  /// 一次真的调用要花钱的单价：一个 token 一块钱，好让算式看得见。
  private var oneDollarPerToken: ModelPricing {
    ModelPricing(inputPerMillion: 1_000_000, cachedInputPerMillion: 0, outputPerMillion: 0)
  }

  // MARK: - 轮次

  func testRoundLimitStopsAndSaysWhy() throws {
    let root = try makeRoot("turns")
    let stack = try makeStack(root: root, replies: endless())
    let limits = SessionLimits(maxTurns: 3)
    let report = try stack.loop.run(goal: "一直做下去", limits: limits)

    XCTAssertEqual(report.turns, 3)
    XCTAssertEqual(report.stop, .turns)
    XCTAssertTrue(report.turnsExhausted, "撞轮次上限必须能与「模型收尾」区分")
    XCTAssertFalse(report.finished)
    let note = try XCTUnwrap(report.stopNote)
    XCTAssertTrue(note.contains("3 轮"), "提示里要有具体的数，读者才知道该调哪一项：\(note)")
    XCTAssertTrue(note.contains("接着做"), "提示要给下一步：\(note)")
  }

  /// 停止原因要**落盘**：一条会话几天后翻回来，必须能看出当时为什么停在这儿，
  /// 而不是只看到少了一句收尾。
  func testStopReasonIsWrittenToTheLog() throws {
    let root = try makeRoot("logged")
    let stack = try makeStack(root: root, replies: endless())
    _ = try stack.loop.run(goal: "一直做下去", limits: SessionLimits(maxTurns: 2))

    let reasons = try stack.log.load().compactMap { record -> StopReason? in
      guard case let .stopped(reason, message) = record.event else { return nil }
      XCTAssertTrue(message.contains("2 轮"), message)
      return reason
    }
    XCTAssertEqual(reasons, [.turns])
  }

  /// **上限一定有界，而且关不掉。**
  ///
  /// 这个类型里没有「不限制」这个值：没填（nil）或不成数的输入（≤ 0）都落到出厂默认。
  /// 所以拿到的每一条上限都大于 0，`TurnLoop` 也就不可能被人要求跑一个没有边的循环。
  func testLimitsAlwaysHaveABound() {
    XCTAssertEqual(SessionLimits(), .builtIn)
    XCTAssertEqual(SessionLimits(maxTurns: 0, maxCostUSD: 0, maxSeconds: 0), .builtIn)
    XCTAssertEqual(SessionLimits(maxTurns: -5, maxCostUSD: -1, maxSeconds: -1), .builtIn)
    // 只填一项时，另外两项各自回到默认 —— 不是整份退回
    XCTAssertEqual(SessionLimits(maxTurns: 7),
                   SessionLimits(maxTurns: 7, maxCostUSD: SessionLimits.defaultCostUSD,
                                 maxSeconds: SessionLimits.defaultSeconds))
    let partial = SessionLimits(maxTurns: 0, maxCostUSD: 0.25, maxSeconds: 0)
    XCTAssertEqual(partial.maxTurns, SessionLimits.defaultTurns)
    XCTAssertEqual(partial.maxCostUSD, 0.25)
    XCTAssertEqual(partial.maxSeconds, SessionLimits.defaultSeconds)
    XCTAssertGreaterThan(partial.maxTurns, 0)
    XCTAssertGreaterThan(partial.maxCostUSD, 0)
    XCTAssertGreaterThan(partial.maxSeconds, 0)
  }

  // MARK: - 花费

  func testCostLimitStopsBeforeTheNextCall() throws {
    let root = try makeRoot("cost")
    let stack = try makeStack(root: root, replies: endless(usage: Usage(promptTokens: 1)))
    let limits = SessionLimits(maxCostUSD: 0.5)
    let report = try stack.loop.run(goal: "一直做下去", limits: limits,
                                    pricing: oneDollarPerToken)

    XCTAssertEqual(report.stop, .cost)
    // 每次调用 $1，上限 $0.5：第一次调用之后就该停，第二次不该发生。
    // 判定在**调用之前**，所以账单最多超出一次调用的量 —— 这是上限能做到的极限。
    XCTAssertEqual(report.turns, 1)
    XCTAssertEqual(stack.provider.promptsSeen.count, 1)
    XCTAssertEqual(report.costUSD, 1.0, accuracy: 1e-9)
    XCTAssertTrue(try XCTUnwrap(report.stopNote).contains("$1.00"),
                  "提示里要有花掉的数：\(report.stopNote ?? "")")
  }

  /// 认不出单价的模型：费用上限**不生效**，而且要说出来。
  /// 一个静默失效的开关比没有这个开关更坏 —— 读者会以为自己在被保护。
  func testCostLimitIsInertWhenThereIsNoPriceAndSaysSo() throws {
    let root = try makeRoot("noprice")
    let stack = try makeStack(root: root, replies: [
      ModelReply(text: "做完了", requests: [], usage: Usage(promptTokens: 1_000_000)),
    ])
    let notices = NoticeCollector()
    stack.loop.observer = TurnLoop.Observer(onNotice: { notices.append($0) })

    let report = try stack.loop.run(goal: "做点什么", limits: SessionLimits(maxCostUSD: 0.01),
                                    pricing: nil)

    XCTAssertNil(report.stop, "没有单价就不该按一个编出来的账停下")
    XCTAssertTrue(report.finished)
    XCTAssertEqual(report.costUSD, 0)
    XCTAssertTrue(notices.all.contains { $0.contains("花费上限这次不生效") },
                  "静默失效是最坏的一种：\(notices.all)")
  }

  // MARK: - 用时

  func testTimeLimitIsMeasuredFromTheMomentTheRunStarts() throws {
    let root = try makeRoot("time")
    let clock = JumpClock(start: Date(timeIntervalSince1970: 1_700_000_000), jump: 3600)
    let stack = try makeStack(root: root, replies: endless(), now: { clock.now() })
    let report = try stack.loop.run(goal: "一直做下去", limits: SessionLimits(maxSeconds: 60))

    XCTAssertEqual(report.stop, .time)
    XCTAssertEqual(report.turns, 0, "已经超时就不该再发请求")
    XCTAssertTrue(try XCTUnwrap(report.stopNote).contains("1 分钟"),
                  "秒数要说成人话：\(report.stopNote ?? "")")
  }

  // MARK: - 判定

  func testReachedReportsTheBoundThatRanOutFirst() {
    let limits = SessionLimits(maxTurns: 2, maxCostUSD: 1, maxSeconds: 10)
    // 同时到顶时报先耗尽的那条
    XCTAssertEqual(limits.reached(turns: 2, costUSD: 5, elapsed: 99), .turns)
    XCTAssertEqual(limits.reached(turns: 0, costUSD: 5, elapsed: 0), .cost)
    XCTAssertEqual(limits.reached(turns: 0, costUSD: 0, elapsed: 10), .time)
    XCTAssertNil(limits.reached(turns: 1, costUSD: 0.5, elapsed: 9))
    // 再大的读数也一定落在某一条上：这个类型里没有「跑不完」这一支
    XCTAssertNotNil(limits.reached(turns: 1_000_000, costUSD: 1e9, elapsed: 1e9))
    XCTAssertNotNil(SessionLimits().reached(turns: 1_000_000, costUSD: 1e9, elapsed: 1e9))
  }

  // MARK: - 单价

  func testPriceSplitsCachedInputFromFreshInput() {
    let pricing = ModelPricing(inputPerMillion: 1, cachedInputPerMillion: 0.1, outputPerMillion: 2)
    let cost = pricing.cost(of: Usage(promptTokens: 1000, completionTokens: 100, cachedTokens: 900))
    // 100 个新输入 × $1 + 900 个命中 × $0.1 + 100 个输出 × $2，再除以一百万
    XCTAssertEqual(cost, (100 * 1.0 + 900 * 0.1 + 100 * 2.0) / 1_000_000, accuracy: 1e-12)

    // 命中报得比总数还大（脏数据）时不能算出负数：夹回区间，宁可少算
    XCTAssertEqual(pricing.cost(of: Usage(promptTokens: 10, completionTokens: 0, cachedTokens: 999)),
                   10 * 0.1 / 1_000_000, accuracy: 1e-12)
  }

  /// **一分钱以下的真花费绝不写成 $0.00。** 一次调用花 $0.003 是真花了钱。
  func testRealCostBelowACentNeverPrintsAsZero() {
    XCTAssertEqual(ModelPricing.usdText(0), "$0.00")
    XCTAssertEqual(ModelPricing.usdText(0.003), "$0.0030")
    XCTAssertEqual(ModelPricing.usdText(0.4237), "$0.42")
    XCTAssertEqual(ModelPricing.usdText(1), "$1.00")
  }

  func testCatalogKnowsTheModelsItShipsWithAndRefusesToGuess() {
    XCTAssertEqual(ModelPricing.catalog(for: "deepseek-chat")?.inputPerMillion, 0.30)
    XCTAssertEqual(ModelPricing.catalog(for: "deepseek-flash")?.outputPerMillion, 1.20)
    XCTAssertEqual(ModelPricing.catalog(for: "deepseek-v4-pro")?.outputPerMillion, 3.96)
    // 认不出来就说认不出来 —— 猜一个价格是一个看不出来的错数
    XCTAssertNil(ModelPricing.catalog(for: "gpt-4o"))
    XCTAssertNil(ModelPricing.catalog(for: ""))
  }

  // MARK: - 事件

  func testStoppedEventSurvivesARoundTripThroughTheLog() throws {
    let event = SessionEvent.stopped(reason: .time,
                                     message: "已停止：这次运行已经 20 分钟，到了用时上限。")
    let data = try JSONEncoder().encode(event)
    XCTAssertEqual(try JSONDecoder().decode(SessionEvent.self, from: data), event)
  }
}

/// 把 observer 的提示收进一个线程安全的盒子。
private final class NoticeCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []

  func append(_ text: String) {
    lock.lock(); defer { lock.unlock() }
    items.append(text)
  }

  var all: [String] {
    lock.lock(); defer { lock.unlock() }
    return items
  }
}
