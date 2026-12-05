import Foundation
import XCTest
@testable import WeiCore

/// 产品 target 的第一组测试：先证明「能测」和「存储能往返」。
/// 之后所有数据完整性修复的回归都挂在这里。
final class WeiCoreSmokeTests: XCTestCase {
  private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-tests-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  func testStoreRoundTripsItemsAndTasks() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))

    let item = TimelineItem(id: "i1", kind: .user, text: "你好", taskID: nil,
                             date: Date(timeIntervalSince1970: 1_000), context: "在话题里")
    try store.insertItem(item)
    let task = TaskRecord(id: "t1", title: "整理报价", brief: "把报价整理成表格",
                          status: .queued, text: "", steps: [], error: nil,
                          folderPath: dir.appendingPathComponent("tasks/t1").path,
                          createdAt: Date(timeIntervalSince1970: 2_000), startedAt: nil,
                          finishedAt: nil, topicID: nil)
    try store.insertTask(task)

    let loaded = try store.load()
    XCTAssertEqual(loaded.items.map(\.id), ["i1"])
    XCTAssertEqual(loaded.items.first?.text, "你好")
    XCTAssertEqual(loaded.tasks.map(\.id), ["t1"])
    XCTAssertEqual(loaded.tasks.first?.status, .queued)
  }

  func testDeskRefusesPathEscapingTaskFolder() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let desk = try Desk(root: dir.appendingPathComponent("Wei"))
    XCTAssertThrowsError(try desk.write(taskID: "t1", path: "../escape.txt", content: "x"))
    XCTAssertThrowsError(try desk.write(taskID: "t1", path: "/etc/passwd", content: "x"))
  }

  func testNetworkErrorCopyIsActionableAndHidesNSError() {
    let url = URL(string: "https://api.deepseek.com/chat/completions")!
    let error = NSError(domain: NSURLErrorDomain,
                        code: NSURLErrorSecureConnectionFailed,
                        userInfo: ["NSErrorFailingURLKey": url])
    let copy = ErrorCopy.userFacing(error)
    XCTAssertTrue(copy.contains("api.deepseek.com"), "实际: \(copy)")
    XCTAssertTrue(copy.contains("检查代理、VPN 或网络后重试"), "实际: \(copy)")
    XCTAssertFalse(copy.contains("NSURLErrorDomain"), "不能把系统错误对象直接给用户看: \(copy)")
    XCTAssertFalse(copy.contains("-1200"), "错误码不是用户可执行的下一步: \(copy)")
  }
}
