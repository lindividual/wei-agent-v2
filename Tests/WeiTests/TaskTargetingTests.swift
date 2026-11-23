import Foundation
import XCTest
@testable import WeiCore

/// 取消/插话要作用到哪个任务：不明确就失败，绝不猜。
final class TaskTargetingTests: XCTestCase {
  private let base = Date(timeIntervalSince1970: 1)

  private func task(_ id: String, _ title: String, _ status: TaskStatus) -> TaskRecord {
    TaskRecord(id: id, title: title, brief: "b", status: status, text: "", steps: [],
               error: nil, folderPath: "/tmp/" + id,
               createdAt: base, startedAt: nil, finishedAt: nil, topicID: nil)
  }

  func testExactIDWins() {
    let tasks = [task("t1", "整理报价", .running), task("t2", "排行程", .running)]
    XCTAssertEqual(TaskTargeting.activeTask(in: tasks, matching: "t2")?.id, "t2")
  }

  func testMatchesByTitle() {
    let tasks = [task("t1", "整理三年期合同报价", .running), task("t2", "排行程", .running)]
    XCTAssertEqual(TaskTargeting.activeTask(in: tasks, matching: "行程")?.id, "t2")
  }

  func testAmbiguousWithoutIDReturnsNil() {
    let tasks = [task("t1", "A", .running), task("t2", "B", .running)]
    XCTAssertNil(TaskTargeting.activeTask(in: tasks, matching: ""), "多个任务在跑时不能兜底猜")
  }

  func testSingleActiveWithoutIDIsUnambiguous() {
    let tasks = [task("t1", "A", .done), task("t2", "B", .running)]
    XCTAssertEqual(TaskTargeting.activeTask(in: tasks, matching: "")?.id, "t2")
  }

  func testNoActiveTaskReturnsNil() {
    let tasks = [task("t1", "A", .done), task("t2", "B", .cancelled)]
    XCTAssertNil(TaskTargeting.activeTask(in: tasks, matching: "t1"))
  }
}
