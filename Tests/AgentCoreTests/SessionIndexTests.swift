@testable import AgentCore
import XCTest

/// 会话索引的回归测试：列表内容、排序、标题来源，以及删除的三道闸
///（运行中不删、名字不安全不删、删就该把日志/锁/改动记录一起删掉）。
final class SessionIndexTests: XCTestCase {
  private func makeRoot(_ name: String) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-index-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  /// 建一个会话并写入事件。函数返回时 `EventLog` 已析构，写锁随之释放。
  @discardableResult
  private func makeSession(_ root: URL, id: String, events: [SessionEvent]) throws -> URL {
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: id)
    for event in events { try log.append(event) }
    return log.sessionFileURL
  }

  private func touch(_ url: URL, at date: Date) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
  }

  func testMissingDirectoryListsEmpty() throws {
    let index = SessionIndex(runtimeRoot: try makeRoot("missing"))
    XCTAssertEqual(try index.list().count, 0)
  }

  func testListsNewestFirstAndTitlesFromFirstGoal() throws {
    let root = try makeRoot("order")
    let older = try makeSession(root, id: "older", events: [
      .userPrompt(text: "把 README 里的错别字改掉"),
      .summary(fromSeq: 0, toSeq: 1, text: "改好了"),
    ])
    let newer = try makeSession(root, id: "newer", events: [
      .userPrompt(text: "给这个项目补一份安装说明"),
    ])
    try touch(older, at: Date(timeIntervalSince1970: 1_000))
    try touch(newer, at: Date(timeIntervalSince1970: 2_000))

    let listed = try SessionIndex(runtimeRoot: root).list()
    XCTAssertEqual(listed.map(\.id), ["newer", "older"])
    XCTAssertEqual(listed[0].title, "给这个项目补一份安装说明")
    XCTAssertEqual(listed[1].title, "把 README 里的错别字改掉")
    XCTAssertFalse(listed[0].isRunning)
  }

  /// 标题取的是第一条目标，不是最后一条 —— 会话跑了很多轮也要认得出来。
  func testTitleComesFromFirstGoalNotLatest() throws {
    let root = try makeRoot("first-goal")
    try makeSession(root, id: "multi", events: [
      .userPrompt(text: "第一个目标"),
      .userPrompt(text: "第二个目标"),
    ])
    XCTAssertEqual(try SessionIndex(runtimeRoot: root).list().first?.title, "第一个目标")
  }

  func testSessionWithoutGoalGetsPlaceholderTitle() throws {
    let root = try makeRoot("untitled")
    try makeSession(root, id: "silent", events: [
      .error(kind: "provider", message: "连接失败"),
    ])
    XCTAssertEqual(try SessionIndex(runtimeRoot: root).list().first?.title, SessionIndex.untitled)
  }

  func testLongTitleIsCollapsedAndTruncated() throws {
    let root = try makeRoot("long-title")
    try makeSession(root, id: "long", events: [
      .userPrompt(text: "第一行\n\n第二行   带很多空格" + String(repeating: "很长", count: 60)),
    ])
    let title = try XCTUnwrap(try SessionIndex(runtimeRoot: root).list().first?.title)
    XCTAssertFalse(title.contains("\n"), "标题不能带换行：\(title)")
    XCTAssertFalse(title.contains("  "), "标题不能留连续空格：\(title)")
    XCTAssertTrue(title.hasSuffix("…"), "超长标题要截断：\(title)")
  }

  func testDeleteRemovesLogLockAndJournal() throws {
    let root = try makeRoot("delete")
    let file = try makeSession(root, id: "doomed", events: [.userPrompt(text: "删我")])
    let journal = root.appendingPathComponent("journals/doomed.sqlite")
    try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data("x".utf8).write(to: journal)

    try SessionIndex(runtimeRoot: root).delete("doomed")

    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "事件日志要删掉")
    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path), "改动记录要一起删掉")
    XCTAssertEqual(try SessionIndex(runtimeRoot: root).list().count, 0)
  }

  /// 正在运行的会话不许删：写锁被占时删除会把它脚下的文件抽掉。
  func testDeleteRefusesSessionHeldByAWriter() throws {
    let root = try makeRoot("running")
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: "busy")
    try log.append(.userPrompt(text: "跑着呢"))
    let index = SessionIndex(runtimeRoot: root)

    XCTAssertTrue(try index.list().first?.isRunning == true, "持有写锁的会话应标为运行中")
    XCTAssertThrowsError(try index.delete("busy")) { error in
      XCTAssertTrue("\(error)".contains("正在运行"), "实际: \(error)")
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: log.sessionFileURL.path), "拒绝删除后文件必须还在")
  }

  func testDeleteRejectsPathTraversal() throws {
    let root = try makeRoot("unsafe")
    let index = SessionIndex(runtimeRoot: root)
    for bad in ["..", "../evil", "a/b", ""] {
      XCTAssertThrowsError(try index.delete(bad), "应拒绝：\(bad)")
    }
  }
}
