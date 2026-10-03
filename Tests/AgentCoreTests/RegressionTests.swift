@testable import AgentCore
import XCTest

/// 三个 P0 缺陷的回归测试。每条都对应一个「曾经的错误行为现在必须不成立」的断言。
final class RegressionTests: XCTestCase {
  private func scratch(_ name: String) -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-reg-\(name)-\(UUID().uuidString)")
  }

  private func makeRoot(_ name: String) throws -> URL {
    let root = scratch(name)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  // MARK: - P0-1：工作区内的软链不能成为越界写的通道

  /// write/edit 是父进程直接 FileManager，不经过 seatbelt；且新建文件时目标不存在。
  /// 旧实现只对「已存在」的 candidate 做 realpath 复查，于是「工作区内软链 -> 区外」能穿过。
  func testSymlinkInsideWorkspaceCannotSmuggleWriteOutside() throws {
    let base = scratch("symlink")
    let root = base.appendingPathComponent("ws")
    let outside = base.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

    let workspace = try Workspace(root: root)
    // 模型能用 exec 在工作区内造软链；这里直接复现出同样的文件系统状态
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"),
                                               withDestinationURL: outside)

    XCTAssertThrowsError(try workspace.write("escape/pwned.txt", "x")) { error in
      XCTAssertTrue("\(error)".contains("escapes the workspace"), "实际: \(error)")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("pwned.txt").path),
                   "软链不能成为越界写的通道")
  }

  func testSymlinkInsideWorkspaceCannotSmuggleReadOutside() throws {
    let base = scratch("symlink-read")
    let root = base.appendingPathComponent("ws")
    let outside = base.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data("secret".utf8).write(to: outside.appendingPathComponent("s.txt"))

    let workspace = try Workspace(root: root)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"),
                                               withDestinationURL: outside)

    XCTAssertThrowsError(try workspace.read("escape/s.txt"))
  }

  /// 修完越界后不能误伤正常路径：工作区内新建嵌套文件仍然可用。
  func testNormalNestedWriteStillWorks() throws {
    let workspace = try Workspace(root: try makeRoot("nested"))
    XCTAssertNoThrow(try workspace.write("src/deep/new.txt", "ok"))
    XCTAssertEqual(try workspace.read("src/deep/new.txt"), "ok")
  }

  // MARK: - 加固：exec 不得读到工作区外的私有凭据

  /// exec 一条 `cat ~/.ssh/id_rsa` 就能把私钥灌进 context 再发给模型 API。
  /// 用可注入的 home 指向一个临时目录来验证，避免碰用户真实的 ~/.ssh。
  func testExecCannotReadCredentialStores() throws {
    let root = try makeRoot("creds")
    let home = root.resolvingSymlinksInPath()
    let work = home.appendingPathComponent("work")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"),
                                            withIntermediateDirectories: true)
    try Data("PRIVATE-KEY".utf8).write(to: home.appendingPathComponent(".ssh/id_rsa"))
    try Data("public".utf8).write(to: work.appendingPathComponent("note.txt"))

    let policy = SandboxPolicy(level: .workspaceWrite)
    let profile = try XCTUnwrap(policy.profile(workspace: work, home: home.path))

    XCTAssertNotEqual(try sandboxedExit("cat '\(home.path)/.ssh/id_rsa'", profile: profile), 0,
                      "~/.ssh 必须读不到")
    XCTAssertEqual(try sandboxedExit("cat '\(work.path)/note.txt'", profile: profile), 0,
                   "工作区内文件必须读得到")
    XCTAssertEqual(try sandboxedExit("echo ok", profile: profile), 0, "普通命令必须不受影响")
  }

  private func sandboxedExit(_ command: String, profile: String) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    process.arguments = ["-p", profile, "/bin/sh", "-c", command]
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
  }

  // MARK: - P0-2：存储故障不得伪装成「人的拒绝」

  func testJournalStorageFailureIsReportedAsErrorNotDenial() throws {
    let journal = try Journal(path: scratch("journal-error").appendingPathComponent("j.sqlite"))
    journal.dropTableForTesting()

    let claim = journal.claim(kind: "write", identity: "f|abc", sessionID: "s1")
    guard case let .error(reason) = claim else {
      return XCTFail("存储故障必须以 error 暴露，而不是 denied（实际 \(claim)）")
    }
    XCTAssertFalse(reason.isEmpty)
  }

  func testStorageFailureSurfacesAsRetryableFailureNotDenial() throws {
    let root = try makeRoot("toolkit-error")
    let journal = try Journal(path: root.appendingPathComponent("j.sqlite"))
    journal.dropTableForTesting()
    let toolkit = Toolkit(workspace: try Workspace(root: root), journal: journal,
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: "s1")

    let (text, outcome) = toolkit.invokeCapability(kind: "write", arguments: ["a.txt", "x"])
    XCTAssertEqual(outcome.status, .failed, "存储故障应是可以重试的 failed，实际: \(text)")
    XCTAssertNotEqual(outcome.status, .deniedByHuman)
    XCTAssertFalse(text.contains("被拒绝"), "故障不能被说成人的否决：\(text)")
  }

  // MARK: - P0-3：跑满 maxTurns 不得报告为「完成」

  func testTurnsExhaustedIsNotReportedAsFinished() throws {
    let (loop, _) = try makeLoop(replies: alwaysRequesting(3))
    let report = try loop.run(goal: "永远还有下一步", maxTurns: 2)

    XCTAssertFalse(report.finished, "跑满上限不等于完成")
    XCTAssertTrue(report.turnsExhausted, "必须能与正常收尾区分")
    XCTAssertFalse(report.cancelled)
    XCTAssertEqual(report.turns, 2)
  }

  func testModelFinishingIsReportedAsFinishedNotExhausted() throws {
    let (loop, _) = try makeLoop(replies: [ModelReply(text: "做完了", requests: [])])
    let report = try loop.run(goal: "说句话就行", maxTurns: 5)

    XCTAssertTrue(report.finished)
    XCTAssertFalse(report.turnsExhausted)
    XCTAssertEqual(report.turns, 1)
  }

  func testCancellationIsNeitherFinishedNorExhausted() throws {
    let (loop, _) = try makeLoop(replies: alwaysRequesting(3))
    loop.cancel()
    let report = try loop.run(goal: "会被取消", maxTurns: 5)

    XCTAssertFalse(report.finished)
    XCTAssertFalse(report.turnsExhausted)
    XCTAssertTrue(report.cancelled)
  }

  // MARK: - 窗口感知与预算

  func testSingleOutputIsCappedByBudget() throws {
    let root = try makeRoot("budget")
    try Data(String(repeating: "x", count: 200_000).utf8)
      .write(to: root.appendingPathComponent("big.txt"))
    let budget = ContextBudget(windowTokens: 8_192)
    let toolkit = try makeToolkit(root: root, budget: budget)

    let (text, outcome) = toolkit.invokeCapability(kind: "read", arguments: ["big.txt"])
    XCTAssertEqual(outcome.status, .applied)
    XCTAssertLessThanOrEqual(text.utf8.count, budget.perCallOutputBytes, "单次输出必须过预算闸")
    XCTAssertTrue(text.contains("已截断"), "截断要标注，否则模型以为读完了")
  }

  /// 超预算时必须在调用 provider 之前响亮停下，而不是让 API 抛模型看不懂的 400。
  func testOversizedContextFailsLoudlyBeforeCallingProvider() throws {
    let root = try makeRoot("ctx")
    let toolkit = try makeToolkit(root: root, budget: ContextBudget(windowTokens: 200))
    let log = try EventLog(directory: root, sessionID: "ctx")
    let provider = ScriptedProvider([ModelReply(text: "hi", requests: [])])
    let loop = TurnLoop(provider: provider, toolkit: toolkit, log: log)

    let report = try loop.run(goal: "做点什么", maxTurns: 3)
    XCTAssertFalse(report.finished)
    XCTAssertFalse(report.turnsExhausted)
    XCTAssertTrue(provider.promptsSeen.isEmpty, "超预算时不得调用 provider")

    let kinds = try log.load().compactMap { record -> String? in
      if case let .error(kind, _) = record.event { return kind }
      return nil
    }
    XCTAssertEqual(kinds, ["context"])
  }

  // MARK: - 后台进程监管

  func testBackgroundJobRunsAndCollectedOutput() throws {
    let toolkit = try makeToolkit(root: try makeRoot("jobs"), budget: .init(windowTokens: 65_536))
    let (id, started) = toolkit.invokeCapability(kind: "job_start",
                                                 arguments: ["printf hello; sleep 0.2; echo done"])
    XCTAssertEqual(started.status, .applied)
    XCTAssertTrue(id.hasPrefix("job-"), "job_start 必须返回 id，实际: \(id)")

    let (text, outcome) = toolkit.invokeCapability(kind: "job_wait", arguments: [id, "5"])
    XCTAssertEqual(outcome.status, .applied, "job_wait 失败: \(text)")
    XCTAssertTrue(text.contains("hello") && text.contains("done"), "实际: \(text)")
    XCTAssertTrue(text.contains("exited 0"), "必须回报退出状态: \(text)")
    toolkit.jobs.stopAll()
  }

  func testBackgroundJobCanBeStopped() throws {
    let toolkit = try makeToolkit(root: try makeRoot("jobs-stop"), budget: .init(windowTokens: 65_536))
    let (id, _) = toolkit.invokeCapability(kind: "job_start", arguments: ["sleep 30"])

    let (text, outcome) = toolkit.invokeCapability(kind: "job_stop", arguments: [id])
    XCTAssertEqual(outcome.status, .applied)
    XCTAssertTrue(text.contains("stopped"), "实际: \(text)")
    let (after, _) = toolkit.invokeCapability(kind: "job_output", arguments: [id])
    XCTAssertTrue(after.contains("stopped"), "停掉之后状态必须还是 stopped: \(after)")
  }

  private func makeToolkit(root: URL, budget: ContextBudget) throws -> Toolkit {
    Toolkit(workspace: try Workspace(root: root),
            journal: try Journal(path: root.appendingPathComponent("journal.sqlite")),
            policy: SandboxPolicy(level: .workspaceWrite), sessionID: "reg", budget: budget)
  }

  // MARK: - helpers

  private func makeLoop(replies: [ModelReply]) throws -> (TurnLoop, URL) {
    let root = try makeRoot("loop")
    let toolkit = Toolkit(workspace: try Workspace(root: root),
                          journal: try Journal(path: root.appendingPathComponent("journal.sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: "reg")
    let log = try EventLog(directory: root, sessionID: "reg")
    return (TurnLoop(provider: ScriptedProvider(replies), toolkit: toolkit, log: log), root)
  }

  /// 每轮都请求一个动作，模型永远不会自己收尾 —— 只能靠 maxTurns 停下。
  private func alwaysRequesting(_ count: Int) -> [ModelReply] {
    (0..<count).map { index in
      ModelReply(text: "继续 \(index)", requests: [
        PrimitiveRequest(id: "call-\(index)", primitive: .wait, arguments: #"{"seconds":0}"#)
      ])
    }
  }
}
