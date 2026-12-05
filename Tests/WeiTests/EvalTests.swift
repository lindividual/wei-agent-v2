import AgentCore
import Foundation
import XCTest
@testable import WeiCore

/// Eval 场景套件：每个用例断言一条行为契约，并把确定性 trace 写到
/// `$WEI_EVAL_DIR/<scenario>.json`。
///
/// `scripts/eval.sh` 负责跑这套测试并和 `eval/baseline/` 对比：
/// 断言失败 = 行为坏了；trace 变化 = 行为变了（可能是有意的 prompt/窗口调整，
/// 也可能是回归 —— 对比 diff 后用 `--update` 刷新 baseline）。
///
/// trace 必须确定性：不写 UUID、时间戳、临时路径（路径统一归一成 <TMP>）。
final class EvalTests: XCTestCase {

  // MARK: - 基础设施

  private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-eval-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// trace 落盘。WEI_EVAL_DIR 没设时静默跳过 —— `swift test` 裸跑也照常工作。
  private func record(_ name: String, _ trace: [String: Any]) {
    guard let dir = ProcessInfo.processInfo.environment["WEI_EVAL_DIR"],
          !dir.isEmpty else { return }
    let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".json")
    guard let data = try? JSONSerialization.data(
      withJSONObject: trace, options: [.prettyPrinted, .sortedKeys]) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    try? data.write(to: url)
  }

  /// 等异步链路（前台对话循环、任务 runner）落定。超时返回 false 由断言兜底。
  @MainActor
  private func waitFor(_ seconds: TimeInterval = 8,
                       _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
  }

  /// 临时路径归一：系统 prompt 里的任务文件夹是真路径，trace 里换成占位符。
  private func normalize(_ text: String, dir: URL) -> String {
    var result = text
    for variant in [dir.path, dir.resolvingSymlinksInPath().path,
                    dir.standardizedFileURL.path] {
      result = result.replacingOccurrences(of: variant, with: "<TMP>")
    }
    return result
  }

  private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var updates: [TaskUpdate] = []
    func append(_ update: TaskUpdate) { lock.lock(); updates.append(update); lock.unlock() }
    var all: [TaskUpdate] { lock.lock(); defer { lock.unlock() }; return updates }
  }

  private func lastOutcome(_ recorder: Recorder) -> TaskOutcome? {
    for update in recorder.all.reversed() {
      if case let .finished(_, outcome) = update { return outcome }
      if case .cancelled = update { return nil }
    }
    return nil
  }

  // MARK: - 场景 1：前台上下文窗口 + 记忆锚点

  /// 契约：
  /// - 最近 12 条窗口里 done 任务注入正文、failed/partial 注入状态行、running 不注入；
  /// - 滑出窗口且未沉淀的话题仍以一句摘要进 memoryAnchor（记忆空档修复）。
  func testScenarioChatContextAssembly() {
    let base = Date(timeIntervalSince1970: 1_000)
    func item(_ n: Int, _ kind: TimelineItem.Kind, _ text: String? = nil,
              taskID: String? = nil) -> TimelineItem {
      TimelineItem(id: String(format: "i%02d", n), kind: kind,
                   text: text ?? "内容\(n)",
                   taskID: taskID, date: base.addingTimeInterval(Double(n)))
    }

    // 16 条时间线：窗口只看最后 12 条（i05–i16）。
    var items: [TimelineItem] = []
    for n in 1...16 {
      switch n {
      case 13: items.append(item(n, .task, "对比报价", taskID: "t_done"))
      case 14: items.append(item(n, .task, "整理发票", taskID: "t_failed"))
      case 15: items.append(item(n, .task, "半成品任务", taskID: "t_partial"))
      case 16: items.append(item(n, .task, "在跑的任务", taskID: "t_running"))
      default: items.append(item(n, n % 2 == 1 ? .user : .assistant))
      }
    }

    func task(_ id: String, _ title: String, _ status: TaskStatus,
              text: String = "", error: String? = nil) -> TaskRecord {
      TaskRecord(id: id, title: title, brief: "brief", status: status, text: text,
                 steps: [], error: error, folderPath: "/tmp/" + id,
                 createdAt: base, startedAt: nil, finishedAt: nil, topicID: nil)
    }
    let tasks = [
      task("t_done", "对比三家供应商报价", .done, text: "结论：选蓝星供应商，便宜 8%。"),
      task("t_failed", "整理九月发票", .failed, error: "缺少 9 月发票扫描件"),
      task("t_partial", "汇总季度数据", .partial, error: "只拿到 Q3"),
      task("t_running", "在跑的任务", .running),
    ]

    // i01–i02 在窗口外：未归档、无精炼摘要 —— 正是曾经的记忆空档。
    // i10–i12 在窗口内：不该进锚点。
    let topics = [
      TopicRecord(id: "tp_gap", title: "早期供应商调研",
                  summary: "比过三家供应商，倾向蓝星但没定",
                  ranges: [TopicRange(startID: "i01", endID: "i02")],
                  createdAt: base, updatedAt: base),
      TopicRecord(id: "tp_settled", title: "合同条款确认",
                  summary: "略",
                  ranges: [TopicRange(startID: "i03", endID: "i04")],
                  createdAt: base, updatedAt: base,
                  isArchived: true, compactedSummary: "已确认违约金按日 0.5% 计。"),
      TopicRecord(id: "tp_recent", title: "当前话题",
                  summary: "窗口内的话题不进锚点",
                  ranges: [TopicRange(startID: "i10", endID: "i12")],
                  createdAt: base, updatedAt: base),
    ]

    let window = ContextAssembler.recentMessages(items: items, tasks: tasks)
    let anchor = TopicMemory.memoryAnchor(topics: topics, items: items)

    // 行为断言
    let texts = window.map { message -> String in
      switch message {
      case let .assistant(text, _): return text
      case let .user(text, _): return text
      case .system: return ""
      case .tool: return ""
      }
    }
    XCTAssertTrue(texts.contains { $0.contains("选蓝星供应商，便宜 8%") },
                  "done 任务要注入正文")
    XCTAssertTrue(texts.contains { $0.contains("整理九月发票") && $0.contains("失败") },
                  "failed 任务要注入状态行，前台才能解释「那个任务怎么了」")
    XCTAssertTrue(texts.contains { $0.contains("部分完成") },
                  "partial 任务要注入状态行")
    XCTAssertFalse(texts.contains { $0.contains("在跑的任务") },
                   "running 任务只给卡片标题，不注入正文")
    XCTAssertTrue(anchor.contains("早期供应商调研"),
                  "滑出窗口但未沉淀的话题必须进锚点（记忆空档）")
    XCTAssertTrue(anchor.contains("违约金按日 0.5%"), "已精炼话题用 compactedSummary")
    XCTAssertFalse(anchor.contains("当前话题"), "窗口内的话题不进锚点")

    record("chat-context", [
      "window": window.map { message in
        switch message {
        case let .system(text): return ["system", text]
        case let .user(text, _): return ["user", text]
        case let .assistant(text, _): return ["assistant", text]
        case let .tool(_, content): return ["tool", content]
        }
      },
      "memoryAnchor": anchor,
    ])
  }

  // MARK: - 场景 2：前台工具循环（search_history → remember）

  /// 契约：模型先 search_history 拿到检索结果再回答；remember 落进 memory 表。
  /// 两轮模型调用都要真实发生 —— 工具结果要作为 .tool 消息喂回去。
  @MainActor
  func testScenarioForegroundToolLoop() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    // 预置一条历史：FTS/trigram 索引由 insertItem 的触发器维护。
    try store.insertItem(TimelineItem(
      id: "seed1", kind: .user,
      text: "上次对比报价，结论是选蓝星供应商，单价低 8%。",
      taskID: nil, date: Date(timeIntervalSince1970: 500)))

    let provider = ScriptedProvider([
      ModelReply(text: "", requests: [
        PrimitiveRequest(id: "c1", primitive: .unrecognized,
                         arguments: "{\"query\":\"蓝星供应商\"}", name: "search_history"),
      ]),
      ModelReply(text: "查到了：选蓝星供应商，单价低 8%。", requests: []),
      // 第二个提问走 remember。
      ModelReply(text: "", requests: [
        PrimitiveRequest(id: "c2", primitive: .unrecognized,
                         arguments: "{\"text\":\"用户偏好银行转账结算\"}", name: "remember"),
      ]),
      ModelReply(text: "记住了。", requests: []),
    ])

    let conversation = Conversation(store: store)
    conversation.deps = Conversation.Deps(
      settings: { WeiSettings(offline: true) },
      chatProvider: { _, _ in provider },
      persist: { _, action in try? action() }
    )

    conversation.dispatchChat("之前报价的结论是什么", context: nil)
    let settled = await waitFor {
      !conversation.chatBusy && conversation.items.last?.text.isEmpty == false
    }
    XCTAssertTrue(settled, "前台对话没有收尾")

    XCTAssertEqual(provider.promptsSeen.count, 2, "search_history 应触发第二轮模型调用")
    var toolResults: [String] = []
    for message in provider.promptsSeen[1] {
      if case let .tool(_, content) = message { toolResults.append(content) }
    }
    XCTAssertEqual(toolResults.count, 1, "第二轮应带回一条工具结果")
    XCTAssertTrue(toolResults.first?.contains("蓝星供应商") == true,
                  "检索结果要命中预置的历史，实际：\(toolResults)")

    let lastItem = conversation.items.last
    XCTAssertEqual(lastItem?.text, "查到了：选蓝星供应商，单价低 8%。")

    // remember：第二轮对话走完后 memory 表里要有一条未消费条目。
    conversation.dispatchChat("记住我偏好银行转账", context: nil)
    let settled2 = await waitFor {
      !conversation.chatBusy && conversation.items.last?.text == "记住了。"
    }
    XCTAssertTrue(settled2, "remember 对话没有收尾")
    XCTAssertEqual(try store.pendingMemories().count, 1, "remember 要落进 memory 表")

    record("foreground-tool-loop", [
      "toolResult": toolResults.first ?? "",
      "finalAnswer": lastItem?.text ?? "",
      "memoryPending": (try? store.pendingMemories().count) ?? -1,
      "providerCalls": provider.promptsSeen.count,
    ])
  }

  // MARK: - 场景 3：任务 system prompt 的动态上下文

  /// 契约：system prompt 必须逐字节稳定（前缀缓存），feed 动态段
  /// （对话摘要 + 记忆锚点 + 相关记忆页 + 已发布产出）走尾部 [状态] 快照。
  func testScenarioTaskContextPrompt() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let desk = try Desk(root: dir.appendingPathComponent("Wei"))
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let provider = ScriptedProvider([
      ModelReply(text: "完成。", requests: []),
    ])
    let feedText = """
    ## 相关背景
    - 用户最近在问蓝星供应商的报价
    - 记忆库命中：entities/lanxing.md —— 蓝星供应商，倾向银行转账
    """
    let runner = TaskRunner(taskID: "t_eval", title: "对比供应商报价", brief: "对比三家",
                            desk: desk, store: store, provider: provider,
                            feed: TaskContextFeed(feedText))
    let recorder = Recorder()
    await runner.run { recorder.append($0) }

    guard case .done = lastOutcome(recorder) else {
      return XCTFail("自然结束应判 done，实际：\(String(describing: lastOutcome(recorder)))")
    }
    XCTAssertEqual(provider.promptsSeen.count, 1)
    guard case let .system(prompt)? = provider.promptsSeen[0].first else {
      return XCTFail("第一条消息必须是 system prompt")
    }
    // 缓存纪律：动态内容不许进 system prompt（它要逐字节稳定），
    // 必须走消息流尾部的 [状态] 快照。
    XCTAssertFalse(prompt.contains("蓝星供应商的报价"), "feed 动态段不许进 system prompt —— 前缀缓存杀手")
    XCTAssertFalse(prompt.contains("步 / 共"), "步数计数不许进 system prompt")
    XCTAssertTrue(prompt.contains("finish_task"), "完成协议要在规则里")
    XCTAssertTrue(prompt.contains("t_eval"), "任务 ID/文件夹信息要在")

    let stateMessages = provider.promptsSeen[0].compactMap { message -> String? in
      guard case let .user(text, _) = message, text.contains("[状态]") else { return nil }
      return text
    }
    guard let state = stateMessages.first else {
      return XCTFail("每步必须追加 [状态] 快照消息")
    }
    XCTAssertTrue(state.contains("蓝星供应商的报价"), "feed 动态段要在状态快照里")
    XCTAssertTrue(state.contains("第 1 步"), "状态快照要含步数")

    record("task-context-prompt", [
      "systemPrompt": normalize(prompt, dir: dir),
      "stateMessage": normalize(state, dir: dir),
    ])
  }

  // MARK: - 场景 4：完成协议三态

  /// 契约：自然结束=done；finish_task partial=partial（带 note）；
  /// 步数用完没声明=partial（不是 done）。
  func testScenarioCompletionProtocol() async throws {
    func makeRunner(_ provider: Provider, maxSteps: Int = 5) throws
      -> (TaskRunner, Desk, SQLiteStore, URL) {
      let dir = try makeTempDir()
      let desk = try Desk(root: dir.appendingPathComponent("Wei"))
      let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
      let runner = TaskRunner(taskID: "t_" + UUID().uuidString.prefix(4),
                              title: "协议测试", brief: "做点事",
                              desk: desk, store: store, provider: provider,
                              feed: TaskContextFeed(""), maxSteps: maxSteps)
      return (runner, desk, store, dir)
    }

    var trace: [String: String] = [:]
    var tempDirs: [URL] = []
    defer { for d in tempDirs { try? FileManager.default.removeItem(at: d) } }

    // 自然结束 → done，RESULT.md 落盘。
    do {
      let (runner, desk, _, dir) = try makeRunner(ScriptedProvider([
        ModelReply(text: "交付完成。", requests: []),
      ]))
      tempDirs.append(dir)
      let recorder = Recorder()
      await runner.run { recorder.append($0) }
      guard case .done = lastOutcome(recorder) else {
        return XCTFail("自然结束应判 done")
      }
      XCTAssertTrue(FileManager.default.fileExists(
        atPath: desk.taskFolder(runner.taskID).appendingPathComponent("RESULT.md").path))
      trace["naturalEnd"] = "done"
    }

    // finish_task partial → partial，note 保留。
    do {
      let (runner, _, _, dir) = try makeRunner(ScriptedProvider([
        ModelReply(text: "做了一半。", requests: [
          PrimitiveRequest(id: "f1", primitive: .unrecognized,
                           arguments: "{\"status\":\"partial\",\"note\":\"缺报价单\"}",
                           name: "finish_task"),
        ]),
      ]))
      tempDirs.append(dir)
      let recorder = Recorder()
      await runner.run { recorder.append($0) }
      guard case let .partial(note) = lastOutcome(recorder) else {
        return XCTFail("finish_task partial 应映射 partial")
      }
      XCTAssertTrue(note.contains("报价单"))
      trace["declaredPartial"] = "partial:" + note
    }

    // 步数用完 → partial，不是 done。
    do {
      let provider = RepeatToolProvider()
      let (runner, _, _, dir) = try makeRunner(provider, maxSteps: 3)
      tempDirs.append(dir)
      let recorder = Recorder()
      await runner.run { recorder.append($0) }
      guard case .partial = lastOutcome(recorder) else {
        return XCTFail("步数用完应判 partial，实际：\(String(describing: lastOutcome(recorder)))")
      }
      trace["stepLimit"] = "partial"
    }

    record("completion-protocol", trace)
  }

  /// 一直返回工具调用、永不收尾的 provider：ScriptedProvider 的 replies 用完会
  /// 回落成无请求回复，模拟不了「死循环到上限」。
  private final class RepeatToolProvider: Provider, @unchecked Sendable {
    func complete(messages: [ChatMessage],
                  onTextDelta: (@Sendable (String) -> Void)?,
                  onReasoningDelta: (@Sendable (String) -> Void)?,
                  onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
      ModelReply(text: "再查一步。", requests: [
        PrimitiveRequest(id: "r" + UUID().uuidString.prefix(4), primitive: .unrecognized,
                         arguments: "{\"path\":\"\"}", name: "list_files"),
      ])
    }
  }

  // MARK: - 场景 5：remember → 编译 → wiki 页面 → 搜索

  /// 契约：remember 落 memory 表 → 编译器产出 wiki 页面 + index.md +
  /// search_doc 索引 → pending 归零。解析失败什么都不写（由 WikiTests 覆盖，这里走通流程）。
  @MainActor
  func testScenarioRememberToWiki() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let wiki = WikiStore(root: dir.appendingPathComponent("memory"))
    let center = WikiCenter(store: store, wiki: wiki)

    center.deps = WikiCenter.Deps(
      settings: { WeiSettings(offline: false) },
      provider: {
        let ops = """
        {"ops":[{"action":"write","path":"entities/lin-yi.md","title":"林一",
          "content":"# 林一\\n\\n## 事实\\n- 偏好银行转账\\n\\n来源: remember"}]}
        """
        return ScriptedProvider([ModelReply(text: ops, requests: [])])
      },
      persist: { _, action in try? action() },
      tasks: { [] }
    )

    // 走真实入口：remember()，不是直接 addMemory。
    center.remember("林一偏好银行转账", source: "user")
    center.load()
    center.compile(silent: true)
    let settled = await waitFor { center.pendingCount == 0 && !center.pages.isEmpty }
    XCTAssertTrue(settled, "编译没有落定：pages=\(center.pages.count) pending=\(center.pendingCount)")

    let hits = try store.search("银行转账")
    let wikiHit = hits.contains { $0.type == "wiki" && $0.refID == "entities/lin-yi.md" }
    XCTAssertTrue(wikiHit, "wiki 页要能被 search_history 命中，实际：\(hits.map(\.type))")
    XCTAssertTrue(FileManager.default.fileExists(
      atPath: wiki.root.appendingPathComponent("index.md").path), "index.md 要重建")

    record("remember-to-wiki", [
      "pages": center.pages.map(\.path),
      "pending": center.pendingCount,
      "searchHitTypes": hits.map(\.type),
      "indexSection": center.indexSection(),
    ])
  }

  // MARK: - 场景 6：重启后 queued 任务重新入队

  /// 契约：库里 status=queued 的任务，重启（新 TaskBoard + load + markReady）
  /// 后必须被重新调度执行，而不是丢在队列外。
  @MainActor
  func testScenarioQueuedTaskReenqueuesAfterRestart() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let desk = try Desk(root: dir.appendingPathComponent("Wei"))
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))

    // 「上一次运行」：建了任务但还没 markReady —— 模拟崩溃/退出时 queued 状态落库。
    let board1 = TaskBoard(desk: desk, store: store)
    var persistError: Error?
    board1.deps.persist = { _, action in
      do { try action() } catch { persistError = error }
    }
    let created = board1.createAndEnqueue(title: "重启测试任务", brief: "做点事", context: nil)
    XCTAssertNil(persistError, "任务要先落库：\(String(describing: persistError))")
    XCTAssertEqual(created.task.status, .queued)

    // 「重启」：新 TaskBoard 从库里装载，queue 是空的 —— 靠 pump 从 tasks 捞回 queued。
    let loaded = try store.load()
    XCTAssertEqual(loaded.tasks.first?.status, .queued)

    let board2 = TaskBoard(desk: desk, store: store)
    board2.deps.taskProvider = { _ in
      ScriptedProvider([ModelReply(text: "重启后跑完了。", requests: [])])
    }
    board2.deps.persist = { _, action in try? action() }
    board2.load(loaded.tasks)
    board2.markReady()

    let settled = await waitFor {
      board2.tasks.first?.status == .done
    }
    XCTAssertTrue(settled, "queued 任务重启后没有被重新调度，状态：\(board2.tasks.first?.status.label ?? "无")")
    XCTAssertEqual(board2.tasks.first?.text, "重启后跑完了。")

    record("queued-restart", [
      "statusAfterRestart": board2.tasks.first?.status.rawValue ?? "missing",
    ])
  }
}
