import AgentCore
import Foundation
import XCTest
@testable import WeiCore

/// 任务 runner 的失败语义与完成协议：
/// - 已经流出的正文不能因为最后一次调用失败就消失；
/// - finish_task / 步数上限 / 自然结束映射到不同的 TaskOutcome。
final class TaskRunnerTests: XCTestCase {
  private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var updates: [TaskUpdate] = []
    func append(_ update: TaskUpdate) { lock.lock(); updates.append(update); lock.unlock() }
    var all: [TaskUpdate] { lock.lock(); defer { lock.unlock() }; return updates }
  }

  private enum TestFailure: Error { case boom }

  private final class FailAfterFirstProvider: Provider, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func complete(messages: [ChatMessage],
                  onTextDelta: (@Sendable (String) -> Void)?,
                  onReasoningDelta: (@Sendable (String) -> Void)?,
                  onNotice: (@Sendable (String) -> Void)?) async throws -> ModelReply {
      let n = lock.withLock {
        calls += 1
        return calls
      }
      if n == 1 {
        onTextDelta?("第一步结论。")
        return ModelReply(
          text: "第一步结论。",
          requests: [PrimitiveRequest(id: "c1", primitive: .unrecognized,
                                      arguments: "{\"markdown\":\"工作集\"}", name: "update_context")]
        )
      }
      throw TestFailure.boom
    }
  }

  private final class HugeResultProvider: Provider, @unchecked Sendable {
    func complete(messages: [ChatMessage],
                  onTextDelta: (@Sendable (String) -> Void)?,
                  onReasoningDelta: (@Sendable (String) -> Void)?,
                  onNotice: (@Sendable (String) -> Void)?) async throws -> ModelReply {
      ModelReply(text: String(repeating: "x", count: 600 * 1024), requests: [])
    }
  }

  /// 一直要工具、永远不收尾：用来验证步数上限 → partial 而不是 done。
  private final class EndlessToolProvider: Provider, @unchecked Sendable {
    func complete(messages: [ChatMessage],
                  onTextDelta: (@Sendable (String) -> Void)?,
                  onReasoningDelta: (@Sendable (String) -> Void)?,
                  onNotice: (@Sendable (String) -> Void)?) async throws -> ModelReply {
      ModelReply(text: "再查一步。", requests: [
        PrimitiveRequest(id: "c" + UUID().uuidString.prefix(4), primitive: .unrecognized,
                         arguments: "{\"query\":\"x\"}", name: "search_history")
      ])
    }
  }

  /// 第一步干活，第二步声明 partial。
  private final class PartialFinishProvider: Provider, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func complete(messages: [ChatMessage],
                  onTextDelta: (@Sendable (String) -> Void)?,
                  onReasoningDelta: (@Sendable (String) -> Void)?,
                  onNotice: (@Sendable (String) -> Void)?) async throws -> ModelReply {
      let n = lock.withLock { calls += 1; return calls }
      if n == 1 {
        return ModelReply(text: "", requests: [
          PrimitiveRequest(id: "c1", primitive: .unrecognized,
                           arguments: "{\"markdown\":\"工作集\"}", name: "update_context")
        ])
      }
      return ModelReply(text: "做了一半。", requests: [
        PrimitiveRequest(id: "c2", primitive: .unrecognized,
                         arguments: "{\"status\":\"partial\",\"note\":\"缺少报价单\"}",
                         name: "finish_task")
      ])
    }
  }

  private final class InFlightProvider: Provider, @unchecked Sendable {
    func complete(messages: [ChatMessage],
                  onTextDelta: (@Sendable (String) -> Void)?,
                  onReasoningDelta: (@Sendable (String) -> Void)?,
                  onNotice: (@Sendable (String) -> Void)?) async throws -> ModelReply {
      onTextDelta?("部分正文")
      try await Task.sleep(for: .seconds(30))
      return ModelReply(text: "部分正文", requests: [])
    }
  }

  private func makeFixture(provider: Provider, maxSteps: Int = 3) throws -> (TaskRunner, Desk, SQLiteStore, URL) {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-runner-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let desk = try Desk(root: dir.appendingPathComponent("Wei"))
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let runner = TaskRunner(taskID: "t1", title: "测试任务", brief: "做点事",
                            desk: desk, store: store, provider: provider,
                            feed: TaskContextFeed(""), maxSteps: maxSteps)
    return (runner, desk, store, dir)
  }

  private func lastFinished(_ recorder: Recorder) -> (text: String, outcome: TaskOutcome)? {
    for update in recorder.all.reversed() {
      if case let .finished(text, outcome) = update { return (text, outcome) }
      if case .cancelled = update { return nil }
    }
    return nil
  }

  func testFailureKeepsAlreadyStreamedText() async throws {
    let (runner, _, _, dir) = try makeFixture(provider: FailAfterFirstProvider())
    defer { try? FileManager.default.removeItem(at: dir) }
    let recorder = Recorder()
    await runner.run { recorder.append($0) }

    guard let result = lastFinished(recorder) else {
      return XCTFail("没有收到结束事件")
    }
    guard case .failed = result.outcome else {
      return XCTFail("第二次调用失败，任务应判失败，实际：\(result.outcome)")
    }
    XCTAssertTrue(result.text.contains("第一步结论"), "失败时也要保留已经流出的正文，实际：\(result.text)")
  }

  func testOversizedResultFailsInsteadOfSilentlyLosingOutput() async throws {
    let (runner, _, _, dir) = try makeFixture(provider: HugeResultProvider())
    defer { try? FileManager.default.removeItem(at: dir) }
    let recorder = Recorder()
    await runner.run { recorder.append($0) }

    guard let result = lastFinished(recorder) else {
      return XCTFail("没有收到结束事件")
    }
    guard case .failed(let reason) = result.outcome else {
      return XCTFail("RESULT.md 写失败不能算完成，实际：\(result.outcome)")
    }
    XCTAssertTrue(reason.contains("RESULT.md"), "错误要说清是 RESULT.md 没写进去：\(reason)")
    XCTAssertFalse(result.text.isEmpty, "写失败时正文仍要交给调用方")
  }

  /// 步数用完但模型一直没收尾：必须是 partial，不是 done ——
  /// 「跑满步数」和「交付结果」是两件事。
  func testStepLimitIsPartialNotDone() async throws {
    let (runner, _, _, dir) = try makeFixture(provider: EndlessToolProvider(), maxSteps: 3)
    defer { try? FileManager.default.removeItem(at: dir) }
    let recorder = Recorder()
    await runner.run { recorder.append($0) }

    guard let result = lastFinished(recorder) else {
      return XCTFail("没有收到结束事件")
    }
    guard case .partial = result.outcome else {
      return XCTFail("步数用完应判部分完成，实际：\(result.outcome)")
    }
  }

  /// finish_task status=partial → TaskOutcome.partial，正文保留。
  func testFinishTaskPartialMapsToPartial() async throws {
    let (runner, _, _, dir) = try makeFixture(provider: PartialFinishProvider())
    defer { try? FileManager.default.removeItem(at: dir) }
    let recorder = Recorder()
    await runner.run { recorder.append($0) }

    guard let result = lastFinished(recorder) else {
      return XCTFail("没有收到结束事件")
    }
    guard case .partial(let note) = result.outcome else {
      return XCTFail("finish_task partial 应映射为 partial，实际：\(result.outcome)")
    }
    XCTAssertTrue(note.contains("报价单"), "partial 的 note 要带上原因：\(note)")
    XCTAssertTrue(result.text.contains("做了一半"), "正文要保留")
  }

  /// 模型 write_file 写好 RESULT.md 后又用 finish_task 收尾：
  /// 收尾的流式旁白不能覆盖成品 —— live eval 抓到的真实覆盖 bug。
  func testWriteFileResultSurvivesFinishFallback() async throws {
    final class WriteThenFinishProvider: Provider, @unchecked Sendable {
      private let lock = NSLock()
      private var calls = 0
      func complete(messages: [ChatMessage],
                    onTextDelta: (@Sendable (String) -> Void)?,
                    onReasoningDelta: (@Sendable (String) -> Void)?,
                    onNotice: (@Sendable (String) -> Void)?) async throws -> ModelReply {
        let n = lock.withLock { calls += 1; return calls }
        if n == 1 {
          let args = "{\"path\":\"RESULT.md\",\"content\":\"# 成品报告\\n\\n这是认真写的内容\"}"
          return ModelReply(text: "我先写报告。", requests: [
            PrimitiveRequest(id: "w1", primitive: .unrecognized, arguments: args, name: "write_file")
          ])
        }
        return ModelReply(text: "收尾旁白。", requests: [
          PrimitiveRequest(id: "f1", primitive: .unrecognized,
                           arguments: "{\"status\":\"done\"}", name: "finish_task")
        ])
      }
    }

    let (runner, desk, _, dir) = try makeFixture(provider: WriteThenFinishProvider())
    defer { try? FileManager.default.removeItem(at: dir) }
    let recorder = Recorder()
    await runner.run { recorder.append($0) }

    guard let finished = lastFinished(recorder), case .done = finished.outcome else {
      return XCTFail("应判 done")
    }
    let result = try desk.read(taskID: runner.taskID, path: "RESULT.md")
    XCTAssertTrue(result.contains("认真写的内容"),
                  "write_file 的成品必须保住，实际 RESULT.md：\(result)")
    XCTAssertFalse(result.contains("收尾旁白"), "旁白不能覆盖成品")
  }

  /// 历史超限后旧 tool 结果折叠成 stub：结构不断（tool 配对完整）、
  /// 尾部新结果保持全文、总长度回落。
  func testFoldHistoryPreservesStructure() throws {
    // 造 11 条消息：system + user + 9 条大 tool 结果
    var messages: [ChatMessage] = [
      .system("sys"),
      .user(text: "brief", images: []),
    ]
    for i in 0..<9 {
      messages.append(.tool(id: "t\(i)", content: String(repeating: "长文本", count: 2000) + "\(i)"))
    }
    let folded = TaskRunner.foldHistory(&messages, keepTail: 3, maxChars: 1000)
    XCTAssertTrue(folded)
    // 前 6 条（除 system/user 外）应被折叠；末尾 3 条保持全文
    var stubCount = 0
    var fullCount = 0
    for m in messages {
      if case let .tool(_, content) = m {
        if content.hasPrefix("[已折叠") { stubCount += 1 }
        if content.count > 1000 { fullCount += 1 }
      }
    }
    XCTAssertEqual(stubCount, 6, "尾部 3 条之前的 tool 结果都要折叠，实际 \(stubCount)")
    XCTAssertEqual(fullCount, 3, "尾部 3 条保持全文")
    // 未超阈值不折叠
    var small: [ChatMessage] = [.system("s"), .tool(id: "x", content: "短")]
    XCTAssertFalse(TaskRunner.foldHistory(&small, keepTail: 3, maxChars: 1000))
  }

  func testCancelInterruptsInFlightRequest() async throws {
    let (runner, _, _, dir) = try makeFixture(provider: InFlightProvider())
    defer { try? FileManager.default.removeItem(at: dir) }
    let recorder = Recorder()
    let handle = runner.launch { recorder.append($0) }

    var receivedDelta = false
    for _ in 0..<100 {
      if recorder.all.contains(where: {
        if case .delta = $0 { return true }
        return false
      }) {
        receivedDelta = true
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }

    let cancelledAt = Date()
    runner.cancel()
    await handle.value
    let elapsed = Date().timeIntervalSince(cancelledAt)
    let updates = recorder.all
    let terminal = updates.last(where: {
      switch $0 {
      case .finished, .cancelled: return true
      case .delta, .step: return false
      }
    })

    XCTAssertTrue(receivedDelta, "应在取消前收到正文增量")
    XCTAssertLessThan(elapsed, 5, "取消应中断正在等待的 provider 请求")
    guard case let .cancelled(text)? = terminal else {
      return XCTFail("最后一条终止更新应为 cancelled，实际：\(String(describing: terminal))")
    }
    XCTAssertTrue(text.contains("部分正文"), "取消后应保留已经流出的正文：\(text)")
    XCTAssertFalse(updates.contains {
      if case .finished = $0 { return true }
      return false
    }, "取消不能发出 finished")
  }
}
