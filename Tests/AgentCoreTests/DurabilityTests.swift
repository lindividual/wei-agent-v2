import AgentCore
import AgentHarness
import XCTest

final class DurabilityTests: XCTestCase {
  private func scratch(_ name: String) -> URL {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-tests-\(name)-\(UUID().uuidString)")
    return dir
  }

  // MARK: - Journal

  func testSameIdentityReplaysWithoutSecondExecution() throws {
    let journal = try Journal(path: scratch("replay").appendingPathComponent("journal.sqlite"))

    let first = journal.claim(kind: "edit", identity: "SUMMARY.md|total=39", sessionID: "s1")
    guard case let .execute(slot) = first else { return XCTFail("首次请求应当可执行，实际 \(first)") }
    XCTAssertEqual(journal.executions, 1)
    try journal.settle(slot, outcome: "wrote 8 bytes")

    let second = journal.claim(kind: "edit", identity: "SUMMARY.md|total=39", sessionID: "s1")
    guard case let .replay(outcome) = second else { return XCTFail("同身份应命中 replay，实际 \(second)") }
    XCTAssertEqual(outcome, "wrote 8 bytes")
    XCTAssertEqual(journal.executions, 1, "重放不得增加真执行次数")
    XCTAssertEqual(journal.replayHits, 1)
  }

  func testDifferentContentIsDifferentWork() throws {
    let journal = try Journal(path: scratch("identity").appendingPathComponent("journal.sqlite"))
    let a = journal.claim(kind: "edit", identity: "f|v1", sessionID: "s1")
    guard case let .execute(slot) = a else { return XCTFail("新身份应可执行") }
    try journal.settle(slot, outcome: "one")

    // 内容变了就是另一份工作 —— 不能命中旧结果
    let b = journal.claim(kind: "edit", identity: "f|v2", sessionID: "s1")
    guard case .execute = b else { return XCTFail("内容寻址身份变化后必须重新执行，实际 \(b)") }
  }

  func testDenialIsStickyAcrossReopen() throws {
    let path = scratch("denied").appendingPathComponent("journal.sqlite")
    let journal = try Journal(path: path)
    let slot = try XCTUnwrapSlot(journal.claim(kind: "send", identity: "mail|abc", sessionID: "s1"))
    try journal.markDenied(slot, reason: "human declined")

    // 换一个 Journal 实例（模拟进程重启），拒绝必须仍然生效
    let reopened = try Journal(path: path)
    guard case .denied = reopened.claim(kind: "send", identity: "mail|abc", sessionID: "s1") else {
      return XCTFail("人的拒绝必须永久生效，重放与重试都不得覆盖")
    }
  }

  func testCrashMidEffectSurfacesAsUncertain() throws {
    let path = scratch("crash").appendingPathComponent("journal.sqlite")
    let first = try Journal(path: path)
    guard case .execute = first.claim(kind: "deploy", identity: "prod|v1", sessionID: "s1") else {
      return XCTFail()
    }
    // 不 settle 就"崩溃"：连接关闭，状态停在 running

    let after = try Journal(path: path)
    guard case .uncertain = after.claim(kind: "deploy", identity: "prod|v1", sessionID: "s1") else {
      return XCTFail("结果未知的执行必须以 uncertain 暴露，交给幂等等级裁决")
    }
  }

  func testFailureStaysRetryable() throws {
    let journal = try Journal(path: scratch("failed").appendingPathComponent("journal.sqlite"))
    let slot = try XCTUnwrapSlot(journal.claim(kind: "exec", identity: "make|", sessionID: "s1"))
    try journal.markFailed(slot, reason: "exit 2")

    guard case .execute = journal.claim(kind: "exec", identity: "make|", sessionID: "s1") else {
      return XCTFail("failed 不等于 resolved，应当允许重试")
    }
  }

  /// D2：failed 行被重试时必须在同一事务里回到 running。否则重试执行到一半崩溃，
  /// 行仍是 failed，下次 claim 又把它当「可重试」自动重跑 —— 一次结果未知的 exec 会被悄悄做第二遍。
  func testCrashDuringRetrySurfacesAsUncertain() throws {
    let path = scratch("retry-crash").appendingPathComponent("journal.sqlite")
    let journal = try Journal(path: path)
    let slot = try XCTUnwrapSlot(journal.claim(kind: "exec", identity: "publish|prod", sessionID: "s1"))
    try journal.markFailed(slot, reason: "exit 2")

    // 重试开始：允许执行，但这一行必须同时被推回 running
    guard case .execute = journal.claim(kind: "exec", identity: "publish|prod", sessionID: "s1") else {
      return XCTFail("failed 不等于 resolved，应当允许重试")
    }
    // 重试执行中崩溃（不 settle）。换一个实例模拟进程重启后恢复：
    // 旧实现会再给一次 execute（自动重跑），新实现必须报 uncertain。
    let afterCrash = try Journal(path: path)
    guard case .uncertain = afterCrash.claim(kind: "exec", identity: "publish|prod", sessionID: "s1") else {
      return XCTFail("重试中崩溃后必须以 uncertain 暴露，绝不自动重跑非幂等操作")
    }
  }

  // MARK: - Context Log

  func testEventLogAppendsAndReloadsInOrder() throws {
    let dir = scratch("log")
    let id = "sess"
    do {
      let log = try EventLog(directory: dir, sessionID: id)
      try log.append(.userPrompt(text: "数一下仓库里的 TODO", images: []))
      try log.append(.modelTurn(text: "好的", requests: [
        PrimitiveRequest(id: "r1", primitive: .runCode, arguments: "(() => 1 + 1)()")
      ]))
      try log.append(.summary(fromSeq: 0, toSeq: 0, text: "用户要求统计 TODO"))
    }  // 离开作用域释放 flock，才能重新打开同一个 session

    let reopened = try EventLog(directory: dir, sessionID: id)
    let records = try reopened.load()
    XCTAssertEqual(records.count, 3)
    XCTAssertEqual(records.map(\.seq), [0, 1, 2])
    XCTAssertEqual(records.first?.event, .userPrompt(text: "数一下仓库里的 TODO", images: []))
    XCTAssertEqual(records[2].event, .summary(fromSeq: 0, toSeq: 0, text: "用户要求统计 TODO"))
  }

  func testSecondWriterOnSameSessionFailsLoudly() throws {
    let dir = scratch("lock")
    // 必须用命名变量持有：`_ =` 会立刻释放实例，锁随 deinit 一起没了
    let holder = try EventLog(directory: dir, sessionID: "busy")
    do {
      let second = try EventLog(directory: dir, sessionID: "busy")
      _ = second  // 触发 deinit 前先断言
      XCTFail("同一 session 的第二个写者必须被拒绝")
    } catch is EventLogError {
      // 期望路径
    }
    withExtendedLifetime(holder) {}
  }

  func testTruncatedTailIsIgnoredButReported() throws {
    let dir = scratch("tail")
    var fileURL: URL!
    do {
      let log = try EventLog(directory: dir, sessionID: "s")
      fileURL = log.sessionFileURL
      try log.append(.userPrompt(text: "hello", images: []))
    }
    // 模拟崩溃留下的半行
    let handle = try FileHandle(forWritingTo: fileURL)
    handle.seekToEndOfFile()
    handle.write(Data(#"{"seq":1,"ts":1,"event":"#.utf8))
    try handle.close()

    let reopened = try EventLog(directory: dir, sessionID: "s")
    XCTAssertEqual(try reopened.load().count, 1, "半行不该被当成事件")
    XCTAssertTrue(reopened.ignoredTrailingLine, "必须把「上次崩在写入中途」暴露给调用方")
  }

  /// D1：崩溃留下的半行必须在下次打开时截掉，而不是只在读的时候容忍。
  /// 旧实现从文件尾接着 append：半行 + 新行被拼成一条中间坏行，第二次 append 之后
  /// load() 直接抛 corrupt —— 整条会话永久打不开。
  func testAppendAfterCrashedTrailingLineRepairsTheFile() throws {
    let dir = scratch("repair")
    var fileURL: URL!
    do {
      let log = try EventLog(directory: dir, sessionID: "s")
      fileURL = log.sessionFileURL
      try log.append(.userPrompt(text: "before", images: []))
    }
    // 模拟崩在「写正文」和「写换行」之间：文件尾是一条没有换行的半行
    let handle = try FileHandle(forWritingTo: fileURL)
    handle.seekToEndOfFile()
    handle.write(Data(#"{"seq":1,"ts":1,"event":"#.utf8))
    try handle.close()

    let reopened = try EventLog(directory: dir, sessionID: "s")
    XCTAssertTrue(reopened.ignoredTrailingLine, "崩溃信号仍然要暴露给调用方")
    XCTAssertEqual(try reopened.load().count, 1, "半行不该被当成事件")

    // 崩溃之后的写入必须从最后一个完整行开始，而不是接在半行后面
    try reopened.append(.modelTurn(text: "after", requests: []))
    try reopened.append(.reasoning(text: "still fine"))
    let records = try reopened.load()   // 旧实现：第二次 append 之后这里抛 EventLogError.corrupt
    XCTAssertEqual(records.count, 3, "崩溃后追加的事件不能被半行吞掉")
    XCTAssertEqual(records.map(\.seq), [0, 1, 2], "seq 必须从最后一个完整事件接着排")
    XCTAssertEqual(records.last?.event, .reasoning(text: "still fine"))
  }

  private func XCTUnwrapSlot(_ claim: Journal.Claim) throws -> Journal.Slot {
    guard case let .execute(slot) = claim else { throw NSError(domain: "test", code: 1) }
    return slot
  }
}
