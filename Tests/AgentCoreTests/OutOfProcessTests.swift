import AgentCore
import AgentHarness
import XCTest

/// 测试用的线程安全开关（AgentCore 里的 EmittedFlag 是 internal，测试模块看不到）
final class TestFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = false
  var raised: Bool {
    get { lock.lock(); defer { lock.unlock() }; return storage }
    set { lock.lock(); storage = newValue; lock.unlock() }
  }
}

/// 进程化执行：脚本在 helper 里跑，所有能力调用经管道回到父进程走 journal 门。
final class OutOfProcessTests: XCTestCase {
  private func locateHelper() throws -> URL {
    // 测试进程不在 .build/debug 下，按工作目录找
    let candidates = [".build/debug/wei-runtime", ".build/arm64-apple-macosx/debug/wei-runtime"]
    for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
      return URL(fileURLWithPath: candidate)
    }
    throw XCTSkip("wei-runtime 未构建，跳过进程化测试")
  }

  private func makeWorkspace() throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-oop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("// TODO: 一个待办\nlet a = 1\n".utf8).write(to: root.appendingPathComponent("a.swift"))
    return root
  }

  private func makeToolkit(workspace: URL, helper: URL) throws -> Toolkit {
    let toolkit = Toolkit(workspace: try Workspace(root: workspace),
                          journal: try Journal(path: workspace.appendingPathComponent("j.sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: "oop")
    toolkit.helperURL = helper          // 测试进程不在 .build/debug 下，显式注入
    XCTAssertNotNil(toolkit.outOfProcess, "helper 应该可用：\(helper.path)")
    return toolkit
  }

  func testCapabilityCallsRoundTripThroughTheParent() throws {
    let workspace = try makeWorkspace()
    let toolkit = try makeToolkit(workspace: workspace, helper: try locateHelper())

    // 脚本在子进程里跑，但它读文件、写文件都必须经过父进程的能力门
    let outcome = toolkit.runScript("""
      (() => {
        const hits = grep('TODO', '.')
        const count = hits.split('\\n').filter(l => l.length > 0).length
        write('OUT.md', 'found ' + count)
        print('count=' + count)
        return 'done'
      })()
      """)

    XCTAssertEqual(outcome.status, .ok, "实际: \(outcome.value)")
    XCTAssertEqual(outcome.value, "done")
    XCTAssertTrue(outcome.log.contains("count=1"), "print 要经父进程回灌。实际: \(outcome.log)")
    XCTAssertEqual(outcome.invocations.count, 2, "grep + write 两次调用。实际: \(outcome.invocations)")
    XCTAssertFalse(outcome.value.contains("无进程隔离"), "不该走降级路径")

    // 写入真的落在工作区里 —— 说明 effect 确实由父进程执行
    let written = try String(contentsOf: workspace.appendingPathComponent("OUT.md"), encoding: .utf8)
    XCTAssertEqual(written, "found 1")
  }

  /// 子进程死掉不能带走 agent —— 这正是搬到独立进程的目的
  func testHelperDeathIsContainedAndReported() throws {
    let workspace = try makeWorkspace()
    let toolkit = try makeToolkit(workspace: workspace, helper: try locateHelper())

    // 内存炸弹：子进程撞限后必须给出结论，父进程活着
    let outcome = toolkit.runScript("(() => { const a = []; while (true) { a.push({x:1,p:'padpadpadpadpad'}); } })()")
    XCTAssertNotEqual(outcome.status, .ok)
    XCTAssertTrue([RunOutcome.Status.outOfMemory, .timeout, .runtimeError].contains(outcome.status),
                  "实际: \(outcome.status) \(outcome.value)")

    // 紧接着再跑一段正常脚本，证明父进程与 toolkit 仍然可用
    let again = toolkit.runScript("(() => 1 + 1)()")
    XCTAssertEqual(again.status, .ok)
    XCTAssertEqual(again.value, "2")
  }

  func testInfiniteLoopIsKilledByParentBudget() throws {
    let workspace = try makeWorkspace()
    let toolkit = Toolkit(workspace: try Workspace(root: workspace),
                          journal: try Journal(path: workspace.appendingPathComponent("j.sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: "oop-timeout",
                          limits: .init(timeoutMillis: 300))
    toolkit.helperURL = try locateHelper()
    let started = Date()
    let outcome = toolkit.runScript("(() => { while (true) {} })()")
    XCTAssertEqual(outcome.status, .timeout)
    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "必须被杀掉，而不是挂住")
  }

  /// 取消要在脚本还在跑的时候生效，而不是等它自己超时。
  ///
  /// 取消由 handler 驱动（第一次能力调用就把标志立起来），于是「取消」与「脚本自己的超时」
  /// 不是赛跑关系 —— 早先用挂钟 0.3s 起标志，机器一忙就会输给超时，断言随负载偶发失败。
  func testCancelStopsARunningScript() throws {
    let workspace = try makeWorkspace()
    let flag = TestFlag()
    let runtime = try OutOfProcessRuntime(
      config: .init(limits: .init(), sandbox: true, workspace: workspace),
      helperURL: try locateHelper())

    let started = Date()
    let outcome = runtime.execute(
      "(() => { while (true) { ping('x') } })()",
      capabilities: [.init("ping", ["value"])],
      handlers: ["ping": { _ in flag.raised = true; return "pong" }],
      shouldCancel: { flag.raised })

    XCTAssertEqual(outcome.status, RunOutcome.Status.cancelled, "实际: \(outcome.status) \(outcome.value)")
    XCTAssertLessThan(Date().timeIntervalSince(started), 3, "必须很快停下来，而不是等超时")
  }

  /// 取消要带回脚本已 print 的日志 —— 否则取消会把脚本产生的证据丢掉。
  /// 进程内路径本来就保留 log，这条保证进程外路径一致（走协作取消，不是硬杀兜底）。
  ///
  /// 取消由 handler 驱动（第一次能力调用就把标志立起来），于是取消一定发生在 helper
  /// 正在做能力调用时 —— 协作路径必然生效。不依赖挂钟时间，避免负载下抖动。
  func testCooperativeCancelPreservesPrintedLog() throws {
    let workspace = try makeWorkspace()
    let flag = TestFlag()
    let runtime = try OutOfProcessRuntime(
      config: .init(limits: .init(), sandbox: true, workspace: workspace),
      helperURL: try locateHelper())

    let outcome = runtime.execute(
      "(() => { print('before-cancel'); while (true) { ping('x') } })()",
      capabilities: [.init("ping", ["value"])],
      handlers: ["ping": { _ in flag.raised = true; return "pong" }],
      shouldCancel: { flag.raised })

    XCTAssertEqual(outcome.status, RunOutcome.Status.cancelled, "实际: \(outcome.status) \(outcome.value)")
    XCTAssertTrue(outcome.log.contains("before-cancel"),
                  "取消也要保留已 print 的证据。实际 log: [\(outcome.log)]")
    XCTAssertFalse(outcome.value.contains("未响应"), "应当走协作路径，而非硬杀兜底。实际: \(outcome.value)")
  }

  /// helper 的那层 seatbelt 本身要能挡住文件系统写入 —— 否则「QuickJS 被攻破也拿不到东西」就是空话
  func testHelperSandboxProfileBlocksFilesystemWrites() throws {
    let profile = try XCTUnwrap(SandboxPolicy.helperProfile())
    func run(_ argv: [String]) throws -> Int32 {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
      process.arguments = ["-p", profile] + argv
      process.standardOutput = Pipe()
      process.standardError = Pipe()
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus
    }

    let escapeTarget = "/tmp/wei-helper-escape-\(UUID().uuidString).txt"
    XCTAssertNotEqual(try run(["/bin/sh", "-c", "echo pwned > \(escapeTarget)"]), 0,
                      "deny default 下写文件必须失败")
    XCTAssertFalse(FileManager.default.fileExists(atPath: escapeTarget), "文件不该被创建")

    // 读文件（dyld 需要）与写 /dev/null 仍然可用，确认不是把一切都禁掉了
    XCTAssertEqual(try run(["/bin/cat", "/etc/hosts"]), 0)
    XCTAssertEqual(try run(["/bin/sh", "-c", "echo x > /dev/null"]), 0)

    // 不给 process-fork 是刻意的：helper 是单进程，不需要派生；需要 fork 的构造归 exec 档
    XCTAssertNotEqual(try run(["/bin/sh", "-c", "cat /etc/hosts > /dev/null"]), 0,
                      "该 profile 下 fork 应当被拒")
  }

  /// helper 不存在时必须降级并**说明**，而不是静默在主进程里跑不可信代码
  func testMissingHelperFallsBackLoudly() throws {
    let workspace = try makeWorkspace()
    let toolkit = Toolkit(workspace: try Workspace(root: workspace),
                          journal: try Journal(path: workspace.appendingPathComponent("j.sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: "oop-fallback")
    // 断掉查找路径：让环境变量与同目录查找都失败
    let located = try? OutOfProcessRuntime.locateHelper(["WEI_RUNTIME_PATH": "/nonexistent/wei-runtime"])
    if located != nil { throw XCTSkip("测试环境里存在真实的 wei-runtime，无法构造缺失场景") }

    let outcome = toolkit.runScript("(() => 1 + 1)()")
    XCTAssertTrue(outcome.value.contains("无进程隔离"), "降级必须说出来。实际: \(outcome.value)")
  }
}
