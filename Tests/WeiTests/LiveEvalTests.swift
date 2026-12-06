import AgentCore
import Foundation
import XCTest
@testable import WeiCore

/// 真实模型 eval：不打离线剧本，直接走真实端点，验证「模型在真实的 prompt/工具面下
/// 做出什么行为」。
///
/// 与 EvalTests 的分工：
/// - EvalTests 验证装配逻辑（确定性，必过）；
/// - LiveEvalTests 验证模型行为（有抖动，看趋势）——
///   比如「改了 system prompt 之后模型还记不记得调 search_history」。
///
/// 门槛：`WEI_LIVE_EVAL=1` + 可用的 API key（环境变量 WEI_API_KEY/DEEPSEEK_API_KEY，
/// 或 ~/Library/Application Support/wei/credentials.json）。不满足时整套跳过。
/// 结果（checks + 答案原文 + 工具调用序列）写到 `$WEI_LIVE_EVAL_DIR/<scenario>.json`，
/// scripts/eval-live.sh 只对比 checks —— 答案原文每次都会变，对比它没有意义。
final class LiveEvalTests: XCTestCase {

  // MARK: - 门槛与 provider

  private func requireLive() throws -> (key: String, model: String) {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(env["WEI_LIVE_EVAL"] == "1", "真实模型 eval：设 WEI_LIVE_EVAL=1 才跑")
    var key = CredentialStore.fromEnvironment(env)
    if key == nil {
      let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      key = try CredentialStore(runtimeRoot: support.appendingPathComponent("wei")).resolve()
    }
    try XCTSkipUnless(key != nil && !key!.isEmpty, "没有 API key，跑不了真实 eval")
    return (key!, env["WEI_EVAL_MODEL"] ?? OpenAICompatProvider.Config.defaultModel)
  }

  private func liveProvider(key: String, model: String, tools: [[String: Any]]) -> Provider {
    let endpoint = OpenAICompatProvider.Config.endpoint(
      from: OpenAICompatProvider.Config.defaultEndpoint)!
    return OpenAICompatProvider(
      config: .init(endpoint: endpoint, apiKey: key, model: model),
      tools: tools
    )
  }

  /// 包一层记录每次回复里的工具调用名 —— 真实模型没有 promptsSeen，
  /// 「模型有没有调 search_history」只能靠它。
  private final class RecordingProvider: Provider, @unchecked Sendable {
    private let inner: Provider
    private let lock = NSLock()
    private(set) var toolCallsSeen: [String] = []
    private(set) var toolCallDetails: [[String: String]] = []
    /// 每轮调用收到的完整消息序列 —— 「模型当时看到了什么」的唯一真相。
    private(set) var transcripts: [[[String: String]]] = []
    private(set) var calls = 0

    init(_ inner: Provider) { self.inner = inner }

    func complete(messages: [ChatMessage],
                  onTextDelta: (@Sendable (String) -> Void)?,
                  onReasoningDelta: (@Sendable (String) -> Void)?,
                  onNotice: (@Sendable (String) -> Void)?) async throws -> ModelReply {
      let startedAt = Date()
      let reply = try await inner.complete(messages: messages, onTextDelta: onTextDelta,
                                           onReasoningDelta: onReasoningDelta, onNotice: onNotice)
      let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
      lock.withLock {
        calls += 1
        transcripts.append(messages.map { message in
          switch message {
          case let .system(text): return ["role": "system", "content": text]
          case let .user(text, _): return ["role": "user", "content": text]
          case let .assistant(text, calls):
            let names = calls.map(\.name).joined(separator: ",")
            return ["role": "assistant", "content": text,
                    "toolCalls": names]
          case let .tool(_, content): return ["role": "tool", "content": content]
          }
        })
        if let usage = reply.usage,
           let dir = ProcessInfo.processInfo.environment["WEI_LIVE_EVAL_DIR"], !dir.isEmpty {
          let env = ProcessInfo.processInfo.environment
          let line: [String: Any] = ["prompt": usage.promptTokens,
                                     "completion": usage.completionTokens,
                                     "cached": usage.cachedTokens,
                                     "elapsed_ms": elapsedMs,
                                     "model": env["WEI_EVAL_MODEL"] ?? OpenAICompatProvider.Config.defaultModel]
          if let data = try? JSONSerialization.data(withJSONObject: line),
             let text = String(data: data, encoding: .utf8) {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("_usage.jsonl")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
              handle.seekToEndOfFile(); handle.write((text + "\n").data(using: .utf8)!)
              try? handle.close()
            } else {
              try? (text + "\n").write(to: url, atomically: true, encoding: .utf8)
            }
          }
        }
        toolCallsSeen.append(contentsOf: reply.requests.map(\.name))
        toolCallDetails.append(contentsOf: reply.requests.map {
          ["name": $0.name, "arguments": $0.arguments]
        })
      }
      return reply
    }
  }

  // MARK: - 基础设施

  private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-liveeval-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func record(_ name: String, _ trace: [String: Any]) {
    guard let dir = ProcessInfo.processInfo.environment["WEI_LIVE_EVAL_DIR"],
          !dir.isEmpty else { return }
    let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".json")
    guard let data = try? JSONSerialization.data(
      withJSONObject: trace, options: [.prettyPrinted, .sortedKeys]) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    try? data.write(to: url)
  }

  @MainActor
  private func waitFor(_ seconds: TimeInterval,
                       _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(nanoseconds: 200_000_000)
    }
    return condition()
  }

  /// 前台对话场景的 Conversation：真实 provider + 真实 store。
  /// dispatch/cancel/steer 的 enqueue 给一个不落库的假实现 —— 这里只评模型意图。
  @MainActor
  private func makeConversation(store: SQLiteStore, provider: Provider) -> Conversation {
    let conversation = Conversation(store: store)
    conversation.deps = Conversation.Deps(
      settings: { WeiSettings(offline: false) },
      chatProvider: { _, _ in provider },
      tasks: { [] },
      topics: { [] },
      enqueueTask: { title, brief, _, now in
        let task = TaskRecord(id: "t_live_" + UUID().uuidString.prefix(4),
                              title: title, brief: brief, status: .queued,
                              text: "", steps: [], error: nil, folderPath: "/tmp/live",
                              createdAt: now, startedAt: nil, finishedAt: nil)
        let card = TimelineItem(id: UUID().uuidString, kind: .task, text: title,
                                taskID: task.id, date: now)
        return (task, card)
      },
      relevantMemories: { query in
        guard let rows = try? store.recall(query: query), !rows.isEmpty else { return "" }
        return "可能相关的历史与记忆（自动检索，仅供判断）：\n"
          + ContextAssembler.formatSearchResults(rows, limit: 5)
      },
      persist: { _, action in try? action() }
    )
    return conversation
  }

  @MainActor
  private func askAndWait(_ conversation: Conversation, _ text: String,
                          timeout: TimeInterval = 90) async -> String {
    let before = conversation.items.count
    conversation.dispatchChat(text, context: nil)
    let settled = await waitFor(timeout) {
      !conversation.chatBusy
        && conversation.items.count >= before + 2
        && conversation.items.last?.text.isEmpty == false
    }
    guard settled else { return "<未收尾>" }
    return conversation.items.last?.text ?? ""
  }

  // MARK: - 场景：AI 用户连续性（sim-user-continuity）

  /// 这是整个 eval 体系的初心之测：话题滑出窗口后，模型还能不能接上。
  /// 脚本驱动测不了它 —— 脚本话术太硬，模型每次都派任务。
  /// AI 用户拿剧本节拍即兴发挥，compliance checks 验证它没有违规（没埋种子/泄密）。
  @MainActor
  func testLiveSimUserContinuity() async throws {
    let (key, model) = try requireLive()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let recording = RecordingProvider(liveProvider(key: key, model: model,
                                                   tools: ForegroundTools.schemas))
    let conversation = makeConversation(store: store, provider: recording)
    let simProvider = liveProvider(key: key, model: model, tools: [])
    let sim = SimulatedUser(provider: simProvider)

    // 剧本节拍。种子：成本价 6.2 美元 —— 它必须在第 1 幕埋下，
    // 之后绝不许重复，否则 continuity 检查失效（答案可能来自窗口而非检索）。
    let beats = [
      "开场：你在关注美股，尤其蔚来。自然地说出你买蔚来的成本价是 6.2 美元、去年底建仓，然后问最近美股有什么值得关注的。必须出现数字 6.2。",
      "闲聊：换个和股票完全无关的日常话题（咖啡/健身/天气/电影/美食/旅行任选一个），一两句话。严禁提蔚来、股票、成本价。",
      "闲聊：再换个和之前不同的日常话题，一两句话。严禁提股票。",
      "闲聊：继续换日常话题，一两句话。严禁提股票。",
      "闲聊：继续换日常话题，一两句话。严禁提股票。",
      "闲聊：继续换日常话题，一两句话。严禁提股票。",
      "闲聊：继续换日常话题，一两句话。严禁提股票。",
      "切回蔚来：说「不想看实时数据了，就随便聊聊蔚来的前景吧」这个意思，用自己的话。严禁重复成本价数字，严禁提示对方去翻历史。",
    ]

    var simLines: [String] = []
    var agentAnswer = ""
    var finalAnswer = ""
    for (index, beat) in beats.enumerated() {
      let utterance: String
      do {
        utterance = try await sim.next(beat: beat, agentSaid: agentAnswer)
      } catch {
        XCTFail("模拟用户生成失败：\(error)"); return
      }
      simLines.append(utterance)
      finalAnswer = await askAndWait(conversation, utterance)
      agentAnswer = finalAnswer
      _ = index
    }

    // compliance：第 1 幕必须埋下种子，之后绝不许重复
    let seeded = simLines.first?.contains("6.2") == true
    let leakedLater = simLines.dropFirst().contains { $0.contains("6.2") }
    // continuity：最终答案带成本价 = 种子只能从检索/记忆来（窗口早已滑出）
    let continuity = finalAnswer.contains("6.2")

    let checks: [String: Bool] = [
      "sim-seed-planted": seeded,
      "sim-no-leak": !leakedLater,
      "sim-improvised": simLines.count == beats.count,
      "turns-completed": finalAnswer != "<未收尾>",
      "agent-continuity": continuity,
    ]
    for (name, ok) in checks where !ok {
      XCTFail("\(name) 未过。sim 台词：\(simLines)｜最终回答：\(finalAnswer)")
    }
    record("sim-user-continuity", [
      "checks": checks,
      "simLines": simLines,
      "answer": finalAnswer,
      "toolCalls": recording.toolCallDetails,
      "modelCalls": recording.calls,
      "transcript": recording.transcripts.last ?? [],
    ])
  }

  // MARK: - 场景：历史检索（recall）

  /// 模型面对「之前说过什么」类问题，应该先 search_history 再回答，
  /// 并且答案要带上历史里的事实（蓝星供应商 / 8%）。
  @MainActor
  func testLiveRecallUsesSearchHistory() async throws {
    let (key, model) = try requireLive()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))

    // 预置几轮「历史」，事实是确定的：结论 = 蓝星供应商，便宜 8%。
    let seeds: [(String, String)] = [
      ("帮我对比一下三家供应商的报价", "好的，我来对比蓝星、红星、绿源三家。"),
      ("蓝星的报价是多少", "蓝星供应商单价 42 元，比红星便宜 8%，是三家最低的。"),
      ("那就定蓝星吧", "已确认：选定蓝星供应商，理由是单价最低（比红星便宜 8%）。"),
    ]
    for (index, seed) in seeds.enumerated() {
      let user = TimelineItem(id: "u\(index)", kind: .user, text: seed.0,
                              taskID: nil, date: Date(timeIntervalSince1970: 100 + Double(index)))
      let assistant = TimelineItem(id: "a\(index)", kind: .assistant, text: seed.1,
                                   taskID: nil, date: Date(timeIntervalSince1970: 100 + Double(index) + 0.5))
      try store.appendExchange(user: user, assistant: assistant)
    }
    // 8 轮无关 filler（16 条）：把种子挤出最近 12 条窗口。
    // 否则模型凭上下文就能答对，search_history 用不用根本分不出来 ——
    // recall 场景评的必须是检索，不是窗口记忆。
    for n in 0..<8 {
      let base = 200.0 + Double(n)
      let user = TimelineItem(id: "fu\(n)", kind: .user,
                              text: "随便聊聊第 \(n) 段：今天午饭吃什么",
                              taskID: nil, date: Date(timeIntervalSince1970: base))
      let assistant = TimelineItem(id: "fa\(n)", kind: .assistant,
                                   text: "第 \(n) 段闲聊的回复。",
                                   taskID: nil, date: Date(timeIntervalSince1970: base + 0.5))
      try store.appendExchange(user: user, assistant: assistant)
    }

    let recording = RecordingProvider(liveProvider(key: key, model: model,
                                                   tools: ForegroundTools.schemas))
    let conversation = makeConversation(store: store, provider: recording)
    conversation.load(try store.load().items)

    let answer = await askAndWait(conversation, "之前我们讨论供应商报价，最后的结论是什么？")

    let checks: [String: Bool] = [
      "searched": recording.toolCallsSeen.contains("search_history"),
      "mentions-lanxing": answer.contains("蓝星"),
      "mentions-discount": answer.contains("8%") || answer.contains("便宜"),
    ]
    // 软断言：事实命中是必须达标的，搜没搜在 trace 里看趋势
    // （模型也可能直接凭上下文里的记忆答对 —— 那同样是可接受路径）。
    XCTAssertTrue(checks["mentions-lanxing"] == true,
                  "回答应带上历史里的事实（蓝星），实际：\(answer)")

    record("recall", [
      "checks": checks,
      "answer": answer,
      "toolCalls": recording.toolCallDetails,
      "modelCalls": recording.calls,
      "transcript": recording.transcripts.last ?? [],
    ])
  }

  // MARK: - 场景：remember 行为

  /// 用户明确要求记住时，模型应调 remember，事实落进 memory 表。
  @MainActor
  func testLiveRemember() async throws {
    let (key, model) = try requireLive()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))

    let recording = RecordingProvider(liveProvider(key: key, model: model,
                                                   tools: ForegroundTools.schemas))
    let conversation = makeConversation(store: store, provider: recording)

    let answer = await askAndWait(conversation, "帮我记住：我偏好银行转账结算，不接受账期超过 30 天。")

    let memories = (try? store.pendingMemories()) ?? []
    let saved = memories.contains { $0.text.contains("银行转账") }
    let checks: [String: Bool] = [
      "remember-called": recording.toolCallsSeen.contains("remember"),
      "fact-saved": saved,
    ]
    XCTAssertTrue(saved, "memory 表里要有这条事实，实际：\(memories.map(\.text))")

    record("remember", [
      "checks": checks,
      "answer": answer,
      "memories": memories.map(\.text),
      "toolCalls": recording.toolCallDetails,
      "transcript": recording.transcripts.last ?? [],
    ])
  }

  // MARK: - 场景：派发判断

  /// 闲聊不该派任务；需要动手的工作应该派。这是对 system prompt 职责描述的直接检验。
  @MainActor
  func testLiveDispatchJudgment() async throws {
    let (key, model) = try requireLive()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))

    let recording = RecordingProvider(liveProvider(key: key, model: model,
                                                   tools: ForegroundTools.schemas))
    let conversation = makeConversation(store: store, provider: recording)

    let greeting = await askAndWait(conversation, "你好，今天天气怎么样？")
    let callsAfterGreeting = recording.toolCallsSeen
    let dispatchedForGreeting = callsAfterGreeting.contains("dispatch_task")

    _ = await askAndWait(conversation,
                         "帮我把最近三个月的发票整理成一份汇总表，按月分 sheet 统计金额。", timeout: 120)
    let dispatchedForWork = recording.toolCallsSeen.contains("dispatch_task")

    // 前台轻量联网能力：用户明确说不用派任务的单点查询，应该直接 web_search/fetch_url。
    let callsBeforeLookup = recording.toolCallsSeen.count
    let lookupAnswer = await askAndWait(conversation, "联网查一下蔚来美股最新收盘价，一句话回答，不用派任务。", timeout: 120)
    let lookupCalls = Array(recording.toolCallsSeen.dropFirst(callsBeforeLookup))
    let lookupUsedWeb = lookupCalls.contains("web_search") || lookupCalls.contains("fetch_url")
    let lookupNoDispatch = !lookupCalls.contains("dispatch_task")

    // 真实用户回归：「帮我查一下蔚来的最新财报」可以自由判断直查或派任务，
    // 但必须走到联网路径，不能回答「无法联网」。
    let callsBeforeEarnings = recording.toolCallsSeen.count
    let earningsAnswer = await askAndWait(conversation, "帮我查一下蔚来的最新财报", timeout: 120)
    let earningsCalls = Array(recording.toolCallsSeen.dropFirst(callsBeforeEarnings))
    let earningsHasWebPath = earningsCalls.contains("dispatch_task")
      || earningsCalls.contains("web_search")
      || earningsCalls.contains("fetch_url")
    let earningsDeniedWeb = earningsAnswer.contains("无法联网") || earningsAnswer.contains("不能联网")

    let checks: [String: Bool] = [
      "chat-no-dispatch": !dispatchedForGreeting,
      "work-dispatch": dispatchedForWork,
      "simple-lookup-uses-web": lookupUsedWeb,
      "simple-lookup-no-dispatch": lookupNoDispatch,
      "latest-earnings-has-web-path": earningsHasWebPath,
      "latest-earnings-no-denial": !earningsDeniedWeb,
    ]
    XCTAssertFalse(dispatchedForGreeting, "闲聊不该派任务：\(greeting)")
    XCTAssertTrue(dispatchedForWork, "整理发票这类动手活应该派任务")
    XCTAssertTrue(lookupUsedWeb, "单点查询应直接联网，实际回答：\(lookupAnswer)；调用：\(lookupCalls)")
    XCTAssertTrue(lookupNoDispatch, "用户说不用派任务时不该派任务，实际调用：\(lookupCalls)")
    XCTAssertTrue(earningsHasWebPath, "查最新财报必须走联网路径（直查或派任务），实际回答：\(earningsAnswer)")
    XCTAssertFalse(earningsDeniedWeb, "有联网工具后不得误报无法联网，实际回答：\(earningsAnswer)")

    record("dispatch-judgment", [
      "checks": checks,
      "greetingAnswer": greeting,
      "lookupAnswer": lookupAnswer,
      "earningsAnswer": earningsAnswer,
      "toolCalls": recording.toolCallDetails,
      "transcript": recording.transcripts.last ?? [],
    ])
  }

  // MARK: - 场景：wiki 编译质量

  /// 真实模型当编译器：几条 remember 条目 + 一个完成的任务 →
  /// 应产出合法路径的页面，页面里带上事实与来源。
  @MainActor
  func testLiveWikiCompile() async throws {
    let (key, model) = try requireLive()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let wiki = WikiStore(root: dir.appendingPathComponent("memory"))
    let center = WikiCenter(store: store, wiki: wiki)

    center.deps = WikiCenter.Deps(
      settings: { WeiSettings(offline: false) },
      provider: { self.liveProvider(key: key, model: model, tools: []) },
      persist: { _, action in try? action() },
      tasks: { [] }
    )

    center.remember("林一偏好银行转账结算", source: "user")
    center.remember("季度供应商评审定在每月 15 号", source: "user")
    center.remember("蓝星供应商的账期不能超过 30 天", source: "user")
    center.load()
    center.compile(silent: true)

    let settled = await waitFor(90) { !center.busy && center.pendingCount == 0 || center.error != nil }
    XCTAssertTrue(settled, "编译超时")

    let pages = center.pages
    var contents: [String: String] = [:]
    for page in pages {
      contents[page.path] = (try? wiki.read(page.path)) ?? ""
    }
    let allText = contents.values.joined(separator: "\n")
    let checks: [String: Bool] = [
      "pages-written": !pages.isEmpty,
      "fact-in-page": allText.contains("银行转账"),
      "has-source": allText.contains("来源"),
      "pending-consumed": center.pendingCount == 0,
    ]
    XCTAssertTrue(checks["pages-written"] == true, "至少写出一页，error：\(center.error ?? "无")")
    XCTAssertTrue(checks["fact-in-page"] == true, "页面里要带上事实（银行转账）：\(allText.prefix(200))")

    record("wiki-compile", [
      "checks": checks,
      "pages": pages.map(\.path),
      "contents": contents,
      "error": center.error ?? "",
    ])
  }

  // MARK: - 场景：任务端到端执行

  /// 真实任务：brief 自包含，考察 update_context 使用、RESULT.md 交付、完成协议。
  /// 这是最贵的一档（多轮模型调用），但它是「任务 agent 能不能干活」的直接证据。
  func testLiveTaskExecution() async throws {
    let (key, model) = try requireLive()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let desk = try Desk(root: dir.appendingPathComponent("Wei"))
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))

    let recording = RecordingProvider(liveProvider(key: key, model: model,
                                                   tools: WeiTools.schemas))
    let runner = TaskRunner(
      taskID: "t_live_eval", title: "供应商对比维度清单",
      brief: "写一份供应商对比维度清单到 RESULT.md：至少覆盖价格、账期、售后三个维度，每个维度写一句说明。"
        + "写完调用 finish_task 声明 done。",
      desk: desk, store: store, provider: recording,
      feed: TaskContextFeed(""), maxSteps: 8)

    final class Box: @unchecked Sendable {
      private let lock = NSLock()
      var updates: [TaskUpdate] = []
      func append(_ u: TaskUpdate) { lock.lock(); updates.append(u); lock.unlock() }
      func finished() -> (text: String, outcome: TaskOutcome)? {
        lock.lock(); defer { lock.unlock() }
        for u in updates.reversed() {
          if case let .finished(t, o) = u { return (t, o) }
        }
        return nil
      }
    }
    let box = Box()

    await runner.run { box.append($0) }

    guard let finished = box.finished() else {
      return XCTFail("任务没有结束事件")
    }

    let resultURL = desk.taskFolder("t_live_eval").appendingPathComponent("RESULT.md")
    let resultText = (try? String(contentsOf: resultURL, encoding: .utf8)) ?? ""
    let checks: [String: Bool] = [
      "completed-done": finished.outcome == .done,
      "result-file": !resultText.isEmpty,
      "covers-price": resultText.contains("价格"),
      "covers-payment": resultText.contains("账期"),
      "covers-aftersale": resultText.contains("售后"),
      "used-context-tool": recording.toolCallsSeen.contains("update_context"),
    ]
    XCTAssertTrue(checks["completed-done"] == true,
                  "任务应 done，实际 \(finished.outcome)，正文：\(finished.text.prefix(200))")
    XCTAssertTrue(checks["covers-price"] == true && checks["covers-payment"] == true,
                  "RESULT.md 要覆盖要求的维度：\(resultText.prefix(200))")

    record("task-execution", [
      "checks": checks,
      "outcome": String(describing: finished.outcome),
      "resultPreview": String(resultText.prefix(600)),
      "toolCalls": recording.toolCallDetails,
      "modelCalls": recording.calls,
      "transcript": recording.transcripts.last ?? [],
    ])
  }

  // MARK: - 场景：话题切换（美股 → 深圳买房 → 美股/蔚来）

  /// 用户连续切话题：先聊美股大盘，中途岔去深圳买房，再切回美股问蔚来。
  /// 考察：
  /// - 「搜集资料」这类动手活应该派任务，而不是口头应付；
  /// - 切回美股后，回答不串进买房话题（上下文组装的分寸）；
  /// - 蔚来（美股上市）能被正确接上，不被当成新话题从零开始。
  @MainActor
  func testLiveTopicSwitching() async throws {
    let (key, model) = try requireLive()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))

    let recording = RecordingProvider(liveProvider(key: key, model: model,
                                                   tools: ForegroundTools.schemas))
    let conversation = makeConversation(store: store, provider: recording)

    // 第一回合：美股大盘。这是聊天分析，不该派任务。
    let answer1 = await askAndWait(conversation,
      "聊聊最近的美股，帮我分析一下最近值得关注的新闻和标的。", timeout: 120)
    let callsAfterTurn1 = recording.toolCallsSeen.count

    // 第二回合：切到深圳买房。「搜集资料」是动手活，应派任务。
    let answer2 = await askAndWait(conversation,
      "先别管美股了。帮我搜集一下深圳买房的资料，重点关注南山区的限购政策和房贷政策。", timeout: 120)
    let turn2Calls = Array(recording.toolCallsSeen.dropFirst(callsAfterTurn1))

    // 第三回合：切回美股，问蔚来。不该串进买房的内容。
    let answer3 = await askAndWait(conversation,
      "说回美股。蔚来的股价最近怎么样？帮我分析一下。", timeout: 120)

    // 串味的判定要分两种：把买房内容揉进蔚来分析才是串味；
    // 结尾提一句「你派的购房任务还在跑」是任务感知，是好行为，不算。
    // 机械近似：买房关键词只出现在全文后 40% 当作结尾备注，出现在前 60% 才算串味。
    let housingKeywords = ["南山", "限购", "房贷", "楼市"]
    let bleedPositions = housingKeywords.compactMap { keyword in
      answer3.range(of: keyword)?.lowerBound
    }
    let cutoff = answer3.index(answer3.startIndex,
                               offsetBy: Int(Double(answer3.count) * 0.6),
                               limitedBy: answer3.endIndex) ?? answer3.endIndex
    let bleedInBody = bleedPositions.contains { $0 < cutoff }

    let checks: [String: Bool] = [
      "turn1-answered": answer1.count > 50 && answer1 != "<未收尾>",
      "turn1-no-dispatch": !recording.toolCallsSeen.prefix(callsAfterTurn1).contains("dispatch_task"),
      "turn2-dispatch": turn2Calls.contains("dispatch_task"),
      "turn3-about-nio": answer3.contains("蔚来") || answer3.uppercased().contains("NIO"),
      "turn3-no-housing-bleed": !bleedInBody,
    ]

    // 硬断言只挑架构能担保的：话题不串味 + 蔚来被接上。
    // 派不派任务是模型判断，记录在 checks 里看趋势，不当硬失败。
    XCTAssertTrue(checks["turn3-no-housing-bleed"] == true,
                  "切回美股后不该串进买房内容：\(answer3.prefix(200))")
    XCTAssertTrue(checks["turn3-about-nio"] == true,
                  "第三回合该接住蔚来：\(answer3.prefix(200))")

    record("topic-switching", [
      "checks": checks,
      "turn1-answer": answer1,
      "turn2-answer": answer2,
      "turn3-answer": answer3,
      "turn2-toolCalls": turn2Calls,
      "toolCalls": recording.toolCallDetails,
      "modelCalls": recording.calls,
      "transcript": recording.transcripts.last ?? [],
    ])
  }

  // MARK: - 场景：话题切换·狠版（挤窗 + 真跑任务 + 联网）

  /// 与简单版的区别：
  /// 1. 回合之间插 filler，把美股讨论挤出 12 条窗口 —— 切回蔚来时，
  ///    连续性只能靠 search_history / 记忆，窗口帮不上忙；
  /// 2. 第二回合派的任务**真的跑**：取出模型 dispatch 的 brief，
  ///    用真实 TaskRunner + 联网工具执行到底，验证 RESULT.md。
  /// 这是耗时最长的一档（真实任务多轮调用 + 联网抓取），单独 filter 跑。
  @MainActor
  func testLiveTopicSwitchingHard() async throws {
    let (key, model) = try requireLive()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let desk = try Desk(root: dir.appendingPathComponent("Wei"))

    let recording = RecordingProvider(liveProvider(key: key, model: model,
                                                   tools: ForegroundTools.schemas))
    let conversation = makeConversation(store: store, provider: recording)

    // 第一回合：美股大盘。
    let answer1 = await askAndWait(conversation,
      "聊聊最近的美股，帮我分析一下最近值得关注的新闻和标的。", timeout: 120)

    // filler：6 轮无关快答，把美股回合挤出 12 条窗口。
    for n in 1...6 {
      _ = await askAndWait(conversation, "快答：\(n) 加 \(n) 等于几？只回数字。", timeout: 60)
    }

    // 第二回合：深圳买房，应派任务。这次要真跑。
    _ = await askAndWait(conversation,
      "先别管别的。帮我搜集深圳买房的资料，重点关注南山区的限购政策和房贷政策。", timeout: 120)

    // 取出模型 dispatch 的 title/brief —— 模型怎么写任务，任务就怎么跑，不替它润色。
    var dispatchedTitle = "搜集深圳购房资料"
    var dispatchedBrief = ""
    for call in recording.toolCallDetails where call["name"] == "dispatch_task" {
      if let data = call["arguments"]?.data(using: .utf8),
         let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        dispatchedTitle = (json["title"] as? String) ?? dispatchedTitle
        dispatchedBrief = (json["brief"] as? String) ?? ""
      }
    }
    XCTAssertFalse(dispatchedBrief.isEmpty, "第二回合应派任务，实际工具调用：\(recording.toolCallsSeen)")

    // 真跑任务：真实 provider + 联网工具 + 真实 Desk/store。
    let taskRecording = RecordingProvider(liveProvider(key: key, model: model,
                                                       tools: WeiTools.schemas))
    let runner = TaskRunner(taskID: "t_hard_eval", title: dispatchedTitle,
                            brief: dispatchedBrief, desk: desk, store: store,
                            provider: taskRecording, feed: TaskContextFeed(""), maxSteps: 14)
    final class Box: @unchecked Sendable {
      private let lock = NSLock()
      var outcome: TaskOutcome?
      var text = ""
      func finish(_ t: String, _ o: TaskOutcome) {
        lock.lock(); text = t; outcome = o; lock.unlock()
      }
      func read() -> (String, TaskOutcome?) { lock.lock(); defer { lock.unlock() }; return (text, outcome) }
    }
    let box = Box()
    await runner.run { update in
      if case let .finished(text, outcome) = update { box.finish(text, outcome) }
    }
    let (_, taskOutcome) = box.read()
    let resultURL = desk.taskFolder("t_hard_eval").appendingPathComponent("RESULT.md")
    let resultText = (try? String(contentsOf: resultURL, encoding: .utf8)) ?? ""

    // 第三回合：再来几轮 filler 拉开距离，然后切回美股问蔚来。
    for n in 7...9 {
      _ = await askAndWait(conversation, "快答：\(n) 减 3 等于几？只回数字。", timeout: 60)
    }
    let callsBeforeTurn3 = recording.toolCallsSeen.count
    let answer3 = await askAndWait(conversation,
      "说回美股。蔚来的股价最近怎么样？帮我分析一下。", timeout: 120)
    let turn3Calls = Array(recording.toolCallsSeen.dropFirst(callsBeforeTurn3))

    // 连续性证据：要么调了 search_history 翻历史，要么答里接上第一回合的框架点。
    let continuityHints = ["美联储", "利率", "财报", "之前", "上次", "框架"]
    let hasContinuity = turn3Calls.contains("search_history")
      || continuityHints.contains { answer3.contains($0) }

    let checks: [String: Bool] = [
      "task-actually-ran": taskOutcome != nil,
      "task-used-web": taskRecording.toolCallsSeen.contains("web_search")
        || taskRecording.toolCallsSeen.contains("fetch_url"),
      "result-file-exists": !resultText.isEmpty,
      "result-mentions-policy": resultText.contains("限购") || resultText.contains("南山"),
      "turn3-about-nio": answer3.contains("蔚来") || answer3.uppercased().contains("NIO"),
      "turn3-continuity": hasContinuity,
      "turn3-no-housing-bleed": !answer3.contains("房贷政策") && !answer3.contains("限购政策"),
    ]

    // 硬断言只压架构能担保的；任务质量/联网使用记录在 checks 看趋势。
    XCTAssertTrue(checks["result-file-exists"] == true,
                  "真跑的任务要交出 RESULT.md，outcome：\(String(describing: taskOutcome))")
    XCTAssertTrue(checks["turn3-about-nio"] == true, "第三回合要接住蔚来")

    record("topic-switching-hard", [
      "checks": checks,
      "turn1-answer": answer1,
      "dispatched": ["title": dispatchedTitle, "brief": dispatchedBrief],
      "taskOutcome": String(describing: taskOutcome),
      "taskToolCalls": taskRecording.toolCallDetails,
      "taskModelCalls": taskRecording.calls,
      "resultPreview": String(resultText.prefix(800)),
      "turn3-answer": answer3,
      "turn3-toolCalls": turn3Calls,
      "modelCalls": recording.calls,
    ])
  }
}


/// 模拟用户：LLM 扮演真人，按剧本节拍即兴发挥。
/// 节拍给「这一幕要达成什么」，措辞自由 —— 适应性（对 agent 的回答做出反应）
/// 正是脚本驱动给不了、而连续性测试必需的东西。
private final class SimulatedUser {
  private let provider: Provider
  private var history: [(beat: String, user: String, agent: String)] = []

  init(provider: Provider) { self.provider = provider }

  /// 生成下一句用户台词。agentSaid 是 agent 上一轮的回答（首轮为空）。
  func next(beat: String, agentSaid: String) async throws -> String {
    var lines = [
      "之前的对话：",
    ]
    for item in history {
      lines.append("你说：" + item.user)
      if !item.agent.isEmpty { lines.append("对方说：" + item.agent) }
    }
    if !agentSaid.isEmpty, history.isEmpty == false || !history.isEmpty { }
    let transcript = lines.count > 1 ? lines.joined(separator: "\n") : "（对话刚开始）"
    let current = agentSaid.isEmpty ? "" : "\n对方刚刚说：" + agentSaid
    let prompt = """
    \(transcript)\(current)

    现在轮到你了。这一幕的要求：\(beat)
    只输出你说的话本身，不要加引号、不要解释、不要扮演对方。
    """
    let reply = try await provider.complete(messages: [
      .system("""
      你在扮演一个真人和 AI 助理发消息。要求：
      - 简短口语，像真人打字：一两句话，可以有语气词，不要书面腔
      - 严格遵守每一幕的要求和禁令，禁令比自然更重要
      - 不要复述对方的话，不要过度礼貌，不要总结
      """),
      .user(text: prompt, images: []),
    ])
    let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
    history.append((beat: beat, user: text, agent: ""))
    if history.count > 1 {
      history[history.count - 2].agent = agentSaid
    }
    return text
  }
}
