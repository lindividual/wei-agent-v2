import AgentCore
import Foundation
import XCTest
@testable import WeiCore

/// 任务 runner 的失败语义：已经流出的正文不能因为最后一次调用失败就消失。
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
                  onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
      lock.lock(); calls += 1; let n = calls; lock.unlock()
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
                  onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
      ModelReply(text: String(repeating: "x", count: 600 * 1024), requests: [])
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
                            recentConversation: "", maxSteps: maxSteps)
    return (runner, desk, store, dir)
  }

  func testFailureKeepsAlreadyStreamedText() throws {
    let (runner, _, _, dir) = try makeFixture(provider: FailAfterFirstProvider())
    defer { try? FileManager.default.removeItem(at: dir) }
    let recorder = Recorder()
    runner.run { recorder.append($0) }

    guard case let .finished(text, error)? = recorder.all.last(where: {
      if case .finished = $0 { return true }
      if case .cancelled = $0 { return true }
      return false
    }) else {
      return XCTFail("没有收到结束事件")
    }
    XCTAssertNotNil(error, "第二次调用失败，任务应判失败")
    XCTAssertTrue(text.contains("第一步结论"), "失败时也要保留已经流出的正文，实际：\(text)")
  }

  func testOversizedResultFailsInsteadOfSilentlyLosingOutput() throws {
    let (runner, _, _, dir) = try makeFixture(provider: HugeResultProvider())
    defer { try? FileManager.default.removeItem(at: dir) }
    let recorder = Recorder()
    runner.run { recorder.append($0) }

    guard case let .finished(text, error)? = recorder.all.last(where: {
      if case .finished = $0 { return true }
      return false
    }) else {
      return XCTFail("没有收到结束事件")
    }
    XCTAssertNotNil(error, "RESULT.md 写失败不能算完成")
    XCTAssertTrue(error?.contains("RESULT.md") == true, "错误要说清是 RESULT.md 没写进去：\(error ?? "")")
    XCTAssertFalse(text.isEmpty, "写失败时正文仍要交给调用方")
  }
}
