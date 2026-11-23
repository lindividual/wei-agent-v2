import Foundation
import XCTest
@testable import WeiCore

/// topic_range 的存储契约：区间的端点是 item id，不是数组下标。
/// 老库只有 index，启动时要换算并写回（review/app.md P0-2）。
final class TopicStoreTests: XCTestCase {
  private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-topic-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func item(_ id: String) -> TimelineItem {
    TimelineItem(id: id, kind: .user, text: id, taskID: nil, date: Date(timeIntervalSince1970: 1))
  }

  private func topic(_ id: String, _ ranges: [TopicRange], archived: Bool = false) -> TopicRecord {
    TopicRecord(id: id, title: "话题 " + id, summary: "摘要", ranges: ranges,
                createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 2),
                isArchived: archived, compactedSummary: "记忆")
  }

  func testStoreRoundTripsRangesAsItemIDs() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    for id in ["a", "b", "c"] { try store.insertItem(item(id)) }

    let saved = [topic("tp1", [TopicRange(startID: "a", endID: "b")], archived: true),
                 topic("tp2", [TopicRange(startID: "b", endID: "c")])]
    try store.replaceTopics(saved)

    let (loaded, migrated) = try store.loadTopics(itemIDs: ["a", "b", "c"])
    XCTAssertFalse(migrated)
    XCTAssertEqual(loaded.count, 2)
    let byID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
    XCTAssertEqual(byID["tp1"]?.ranges, [TopicRange(startID: "a", endID: "b")])
    XCTAssertEqual(byID["tp1"]?.isArchived, true)
    XCTAssertEqual(byID["tp1"]?.compactedSummary, "记忆")
    XCTAssertEqual(byID["tp2"]?.ranges, [TopicRange(startID: "b", endID: "c")])
  }

  func testLegacyIndexRangesAreMigratedToItemIDs() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("wei.sqlite3")

    // 用 sqlite3 造一个「只有下标」的老库，再让 SQLiteStore 打开它。
    let sql = """
    CREATE TABLE topic(id TEXT PRIMARY KEY, title TEXT, summary TEXT, created_at REAL, updated_at REAL);
    CREATE TABLE topic_range(id INTEGER PRIMARY KEY AUTOINCREMENT, topic_id TEXT,
      start_index INTEGER, end_index INTEGER, position INTEGER);
    INSERT INTO topic VALUES('tp1','老话题','老摘要',1,2);
    INSERT INTO topic_range(topic_id,start_index,end_index,position) VALUES('tp1',1,2,0);
    """
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = [path.path, sql]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)

    let store = try SQLiteStore(path: path)
    for id in ["a", "b", "c"] { try store.insertItem(item(id)) }

    // items 里第 1、2 条现在是 b、c。
    let (loaded, migrated) = try store.loadTopics(itemIDs: ["a", "b", "c"])
    XCTAssertTrue(migrated, "老库要标记需要写回")
    XCTAssertEqual(loaded.first?.ranges, [TopicRange(startID: "b", endID: "c")])

    // 写回之后不该再标记迁移，且 id 保持稳定。
    try store.replaceTopics(loaded)
    let (reloaded, migratedAgain) = try store.loadTopics(itemIDs: ["a", "b", "c"])
    XCTAssertFalse(migratedAgain)
    XCTAssertEqual(reloaded.first?.ranges, [TopicRange(startID: "b", endID: "c")])
  }

  func testUpdatingMissingTopicThrows() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let ghost = topic("tp_missing", [])
    XCTAssertThrowsError(try store.updateTopic(ghost), "更新不存在的行不能算成功")
  }
}
