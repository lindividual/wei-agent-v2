import AgentCore
import AgentHarness
import XCTest

final class EndToEndTests: XCTestCase {
  private struct Stack {
    let loop: TurnLoop
    let toolkit: Toolkit
    let journal: Journal
    let log: EventLog
    let workspace: Workspace
  }

  private func makeWorkspace() throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-e2e-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root.appendingPathComponent("src"),
                                            withIntermediateDirectories: true)
    try Data("// TODO: 提取校验\nlet a = 1\n".utf8)
      .write(to: root.appendingPathComponent("src/main.swift"))
    try Data("// TODO: 重命名\nfunc abc() {}\n".utf8)
      .write(to: root.appendingPathComponent("src/util.swift"))
    return root
  }

  private func makeStack(workspace: URL, journalPath: URL, sessionID: String = "e2e") throws -> Stack {
    let workspace = try Workspace(root: workspace)
    let journal = try Journal(path: journalPath)
    let toolkit = Toolkit(workspace: workspace, journal: journal,
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: sessionID)
    let log = try EventLog(directory: journalPath.deletingLastPathComponent(), sessionID: sessionID)
    let loop = TurnLoop(provider: ScriptedProvider(Self.todoScript()), toolkit: toolkit, log: log)
    return Stack(loop: loop, toolkit: toolkit, journal: journal, log: log, workspace: workspace)
  }

  /// 一轮高扇出聚合 + 一次写入，一轮验证，一轮收尾
  private static func todoScript() -> [ModelReply] {
    let js = """
    (() => {
      const hits = grep('TODO', 'src')
      print('找到 ' + hits.split('\\n').length + ' 处')
      write('SUMMARY.md', '# TODO\\n\\n' + hits + '\\n')
      return 'ok'
    })()
    """
    let runCode = try! JSONSerialization.data(withJSONObject: ["source": js])
    let exec = try! JSONSerialization.data(withJSONObject: ["command": "wc -l SUMMARY.md"])
    return [
      ModelReply(text: "统计 TODO。", requests: [
        PrimitiveRequest(id: "c1", primitive: .runCode, arguments: String(decoding: runCode, as: UTF8.self)),
      ]),
      ModelReply(text: "验证产物。", requests: [
        PrimitiveRequest(id: "c2", primitive: .exec, arguments: String(decoding: exec, as: UTF8.self)),
      ]),
      ModelReply(text: "完成。", requests: []),
    ]
  }

  func testRunProducesArtifactAndJournalThenReplaysWithZeroExecution() throws {
    let workspace = try makeWorkspace()
    let journalPath = workspace.appendingPathComponent("runtime/journal.sqlite")

    // 第一次：两个 effect 都真执行。用作用域保证 EventLog 的 flock 在重开前释放
    do {
      let first = try makeStack(workspace: workspace, journalPath: journalPath)
      let firstReport = try first.loop.run(goal: "统计 TODO 并写入 SUMMARY.md", limits: .init(maxTurns: 5))
      XCTAssertTrue(firstReport.finished)
      XCTAssertEqual(firstReport.turns, 3)
      XCTAssertEqual(first.journal.executions, 2, "write 与 exec 都应真执行")
      XCTAssertEqual(first.journal.replayHits, 0)
    }

    let summary = try String(contentsOf: workspace.appendingPathComponent("SUMMARY.md"), encoding: .utf8)
    XCTAssertTrue(summary.contains("TODO"))
    XCTAssertTrue(summary.contains("src/main.swift"), "grep 的相对路径不该带 /private 前缀: \(summary)")

    // 第二次：全新对象、同一个 journal 文件 —— 模拟进程重启后的重跑
    let resumed = try makeStack(workspace: workspace, journalPath: journalPath)
    let resumedReport = try resumed.loop.run(goal: "统计 TODO 并写入 SUMMARY.md", limits: .init(maxTurns: 5))
    XCTAssertTrue(resumedReport.finished)
    XCTAssertEqual(resumed.journal.executions, 0, "重放不得产生任何新执行")
    XCTAssertEqual(resumed.journal.replayHits, 2, "write 与 exec 都应命中记录")
    XCTAssertEqual(resumedReport.liveEffects, 0)

    // 日志把两次运行都留在事件流里（append-only，不重写）
    let records = try resumed.log.load()
    XCTAssertGreaterThanOrEqual(records.count, 6, "两轮运行的事件都在，历史不被覆盖")
  }

  func testFailedExecStaysRetryableInsteadOfBecomingPermanentFact() throws {
    let workspace = try makeWorkspace()
    let journal = try Journal(path: workspace.appendingPathComponent("runtime/journal.sqlite"))
    let toolkit = Toolkit(workspace: try Workspace(root: workspace), journal: journal,
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: "retry")

    // 一条必然失败的命令
    let failure = toolkit.invokeCapability(kind: "exec", arguments: ["exit 3"])
    XCTAssertEqual(failure.outcome.status, EffectOutcome.Status.failed)

    // 同一个命令再请求一次：必须重新执行，而不是把失败当成永久事实返回
    let before = journal.executions
    _ = toolkit.invokeCapability(kind: "exec", arguments: ["exit 3"])
    XCTAssertEqual(journal.executions, before + 1, "失败的 effect 必须可重试")

    // 成功的那次才应该被固化下来
    let success = toolkit.invokeCapability(kind: "exec", arguments: ["true"])
    XCTAssertEqual(success.outcome.status, EffectOutcome.Status.applied)
    let replay = toolkit.invokeCapability(kind: "exec", arguments: ["true"])
    XCTAssertEqual(replay.outcome.status, EffectOutcome.Status.replayed)
  }

  func testReadOnlyCapabilitiesBypassJournal() throws {
    let workspace = try makeWorkspace()
    let journal = try Journal(path: workspace.appendingPathComponent("runtime/journal.sqlite"))
    let toolkit = Toolkit(workspace: try Workspace(root: workspace), journal: journal,
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: "pure")

    _ = toolkit.invokeCapability(kind: "read", arguments: ["src/main.swift"])
    _ = toolkit.invokeCapability(kind: "read", arguments: ["src/main.swift"])
    XCTAssertEqual(journal.executions, 0, "读操作是 pure，不该进 journal")
    XCTAssertEqual(journal.replayHits, 0)
    XCTAssertTrue(try journal.entries(sessionID: "pure").isEmpty)
  }

  func testWriteOutsideWorkspaceIsRefused() throws {
    let workspace = try makeWorkspace()
    let guardrail = try Workspace(root: workspace)
    XCTAssertThrowsError(try guardrail.write("../escaped.txt", "x")) { error in
      XCTAssertTrue("\(error)".contains("越出工作区"), "实际: \(error)")
    }
    XCTAssertThrowsError(try guardrail.write("/etc/wei-escape.txt", "x")) { error in
      XCTAssertTrue("\(error)".contains("绝对路径"), "绝对路径必须响亮拒绝，而不是静默当相对路径。实际: \(error)")
    }
  }

  func testGrepReturnsEmptyStringWhenNothingMatches() throws {
    let workspace = try Workspace(root: try makeWorkspace())
    XCTAssertEqual(try workspace.grep("NO_SUCH_TOKEN_XYZ", "src"), "",
                   "空集必须用空串表示：占位文本会被模型当成命中内容计入统计（真实运行里踩过）")
    let hits = try workspace.grep("TODO", "src")
    XCTAssertEqual(hits.split(separator: "\n").count, 2)
    XCTAssertTrue(hits.contains("src/main.swift:1:"), "实际: \(hits)")
  }

  /// 模型按 grep 的常识传正则是必然的，字面量实现会静默返回空（真实运行里踩过）
  func testGrepAcceptsRegexPatterns() throws {
    let workspace = try Workspace(root: try makeWorkspace())
    let alternation = try workspace.grep("TODO|FIXME", "src")
    XCTAssertEqual(alternation.split(separator: "\n").count, 2, "交替式必须生效。实际: \(alternation)")

    let anchored = try workspace.grep("^// TODO", "src")
    XCTAssertEqual(anchored.split(separator: "\n").count, 2)

    // 非法正则不能整条失效，退回字面量
    let literal = try workspace.grep("TODO: 提取", "src")
    XCTAssertEqual(literal.split(separator: "\n").count, 1, "实际: \(literal)")
  }

  /// 能力说明是 prompt 契约的一部分，空集语义丢了模型就只能靠猜
  func testCapabilitySummariesCarryBoundarySemantics() {
    let grep = Toolkit.capabilities.first { $0.name == "grep" }
    XCTAssertNotNil(grep, "grep 必须在能力表里")
    XCTAssertTrue(grep?.summary.contains("空串") == true, "实际: \(grep?.summary ?? "nil")")
    for capability in Toolkit.capabilities {
      XCTAssertFalse(capability.summary.isEmpty, "\(capability.name) 缺少语义说明")
    }
  }

  func testEndpointNormalizationAcceptsFullEndpoints() {
    XCTAssertEqual(OpenAICompatProvider.Config.endpoint(from: "https://openrouter.ai/api/v1/chat/completions")?.absoluteString,
                   "https://openrouter.ai/api/v1/chat/completions")
    XCTAssertEqual(OpenAICompatProvider.Config.endpoint(from: "https://openrouter.ai/api/v1/chat/completions/")?.absoluteString,
                   "https://openrouter.ai/api/v1/chat/completions")
    XCTAssertEqual(OpenAICompatProvider.Config.endpoint(from: "https://api.deepseek.com")?.absoluteString,
                   "https://api.deepseek.com/chat/completions")
    XCTAssertEqual(OpenAICompatProvider.Config.endpoint(from: "https://api.deepseek.com/v1/")?.absoluteString,
                   "https://api.deepseek.com/v1/chat/completions")
    XCTAssertNil(OpenAICompatProvider.Config.endpoint(from: "   "))
  }

  /// 沙箱白名单漏掉 /dev/null 时，`cmd > /dev/null` 会直接失败 —— 真实运行中踩过
  func testSandboxAllowsStandardDeviceWrites() throws {
    let workspace = try makeWorkspace()
    let executor = Executor()
    let result = try executor.run(argv: ["/bin/sh", "-c", "echo hidden > /dev/null && echo ok"],
                                 policy: SandboxPolicy(level: .workspaceWrite), workspace: workspace)
    XCTAssertEqual(result.exitCode, 0, "输出: \(result.output)")
    XCTAssertTrue(result.output.contains("ok"))
  }

  func testSeatbeltSandboxBlocksWritesOutsideWorkspace() throws {
    let workspace = try makeWorkspace()
    let executor = Executor()
    let outside = URL(fileURLWithPath: "/tmp/wei-sandbox-escape-\(UUID().uuidString).txt")

    let result = try executor.run(argv: ["/bin/sh", "-c", "echo pwned > \(outside.path)"],
                                 policy: SandboxPolicy(level: .readOnly), workspace: workspace)
    XCTAssertNotEqual(result.exitCode, 0, "只读档必须拒绝工作区外的写入")
    XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path), "文件不该被创建")

    // 工作区内写入在 workspaceWrite 档下应当成功
    let inside = try executor.run(argv: ["/bin/sh", "-c", "echo ok > inside.txt"],
                                 policy: SandboxPolicy(level: .workspaceWrite), workspace: workspace)
    XCTAssertEqual(inside.exitCode, 0)
    XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("inside.txt").path))
  }
}
