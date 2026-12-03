import Foundation
import XCTest

@testable import WeiCore

/// 搜索索引的行为契约（review/app.md P1-5）：
/// - 中文子串能命中（unicode61 只能命中整段连续中文，实测 2 字查不到）；
/// - 索引在写入时增量维护，查询只读、不重建；
/// - 删掉的文档从索引里消失；
/// - 老库（unicode61 / 空索引）启动时一次性迁移。
final class SearchTests: XCTestCase {
  private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-search-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func databaseURL(_ dir: URL) -> URL {
    dir.appendingPathComponent("wei.sqlite3")
  }

  private func makeStore(_ dir: URL) throws -> SQLiteStore {
    try SQLiteStore(path: databaseURL(dir))
  }

  private func item(_ id: String, _ text: String, kind: TimelineItem.Kind = .user) -> TimelineItem {
    TimelineItem(id: id, kind: kind, text: text, taskID: nil,
                 date: Date(timeIntervalSince1970: 1_000))
  }

  private func task(_ id: String, _ title: String, brief: String = "任务简报", text: String = "") -> TaskRecord {
    TaskRecord(id: id, title: title, brief: brief, status: .queued, text: text, steps: [],
               error: nil, folderPath: "/tmp/" + id,
               createdAt: Date(timeIntervalSince1970: 1_000), startedAt: nil,
               finishedAt: nil, topicID: nil)
  }

  private func topic(_ id: String, _ title: String, summary: String = "话题摘要") -> TopicRecord {
    TopicRecord(id: id, title: title, summary: summary, ranges: [],
                createdAt: Date(timeIntervalSince1970: 1_000),
                updatedAt: Date(timeIntervalSince1970: 2_000))
  }

  private func output(_ id: String, _ title: String, taskID: String = "t1") -> OutputRecord {
    OutputRecord(id: id, taskID: taskID, topicID: nil, title: title,
                 path: taskID + "/RESULT.md", kind: "markdown",
                 createdAt: Date(timeIntervalSince1970: 1_000))
  }

  private func refIDs(_ rows: [SQLiteStore.SearchRow]) -> [String] {
    rows.map(\.refID)
  }

  /// 用 sqlite3 命令行直接读写数据库：模拟外部写入，绕开 store 的写入口。
  @discardableResult
  private func runSQLite(_ url: URL, _ sql: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = [url.path, sql]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    XCTAssertEqual(process.terminationStatus, 0,
                   "sqlite3 执行失败：" + String(decoding: data, as: UTF8.self))
    return String(decoding: data, as: UTF8.self)
  }

  // MARK: - 中文

  func testChineseTwoCharacterQueryFindsSubstring() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "这是一段关于对比合同报价的对话内容"))

    XCTAssertEqual(refIDs(try store.search("合同")), ["i1"],
                   "2 字中文必须命中：trigram 不索引 2 字查询，走 LIKE 兜底")
    XCTAssertEqual(refIDs(try store.search("报价")), ["i1"])
  }

  func testChineseThreeCharacterQueryFindsSubstring() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "这是一段关于对比合同报价的对话内容"))

    // “比合同”是 3 字子串，落在正文中间：unicode61 分词查不到，trigram 必须能查。
    XCTAssertEqual(refIDs(try store.search("比合同")), ["i1"])
    XCTAssertEqual(refIDs(try store.search("合同报价")), ["i1"])
  }

  func testChineseQueryDoesNotMatchUnrelatedText() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "这是一段关于对比合同报价的对话内容"))

    XCTAssertTrue(try store.search("报销").isEmpty)
    XCTAssertTrue(try store.search("合同审批").isEmpty)
  }

  // MARK: - 自然语言查询的模糊召回（live eval recall 场景抓到的真实失败）

  /// 模型查「供应商报价 结论」，原文写的是「供应商的报价」——
  /// 连续子串 + AND 永远零命中，模型会如实回答「查不到」。
  /// bigram 扩展 + 命中数排序后，这种错位必须能召回。
  func testNaturalLanguageQueryMatchesNonContiguousText() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "帮我对比一下三家供应商的报价"))
    try store.insertItem(item("i2", "蓝星供应商单价 42 元，比红星便宜 8%"))

    let rows = try store.search("供应商报价 结论")
    XCTAssertTrue(rows.contains { $0.refID == "i1" }, "错位的自然查询要召回 i1：\(rows.map(\.refID))")
    XCTAssertTrue(rows.contains { $0.refID == "i2" }, "错位的自然查询要召回 i2：\(rows.map(\.refID))")
  }

  /// 宽进不等于乱放：只沾一个词边的文档不能进来。
  func testFuzzySearchStillFiltersBarelyRelatedText() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "这是一段关于对比合同报价的对话内容"))

    XCTAssertTrue(try store.search("合同审批流程").isEmpty,
                  "只命中一个 bigram 的文档要滤掉")
  }

  /// 命中更多 bigram 的文档排前面。
  func testFuzzySearchRanksByBigramHits() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("weak", "供应商资质一般"))
    try store.insertItem(item("strong", "三家供应商的报价对比，蓝星供应商最低"))

    let rows = try store.search("供应商报价对比")
    XCTAssertEqual(rows.first?.refID, "strong", "命中多的排前面：\(rows.map(\.refID))")
  }

  // MARK: - ASCII 与大小写

  func testASCIICaseFolding() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "Contract Price Comparison"))

    XCTAssertEqual(refIDs(try store.search("contract")), ["i1"])
    XCTAssertEqual(refIDs(try store.search("CONTRACT")), ["i1"])
    // 2 字查询走 LIKE，大小写同样不敏感。
    XCTAssertEqual(refIDs(try store.search("Co")), ["i1"])
    XCTAssertTrue(try store.search("invoice").isEmpty)
  }

  func testEmptyAndPunctuationOnlyQueriesReturnNothing() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "合同报价"))

    XCTAssertTrue(try store.search("").isEmpty)
    XCTAssertTrue(try store.search("   ").isEmpty)
    XCTAssertTrue(try store.search("，。！").isEmpty)
  }

  // MARK: - 索引本身

  func testSearchIndexUsesTrigramTokenizer() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try makeStore(dir)
    let sql = try runSQLite(databaseURL(dir),
                            "SELECT sql FROM sqlite_master WHERE name = 'search_fts';")
    XCTAssertTrue(sql.lowercased().contains("trigram"),
                  "中文子串依赖 trigram 分词器，unicode61 只能命中整段连续中文")
  }

  func testSourceTablesHaveIncrementalSearchTriggers() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try makeStore(dir)
    let names = try runSQLite(databaseURL(dir),
                              "SELECT name FROM sqlite_master WHERE type = 'trigger' ORDER BY name;")
    for expected in ["item_search_ai", "item_search_au", "item_search_ad",
                     "task_search_ai", "task_search_au", "task_search_ad",
                     "topic_search_ai", "topic_search_au", "topic_search_ad",
                     "output_search_ai", "output_search_au", "output_search_ad",
                     "search_doc_ai", "search_doc_au", "search_doc_ad"] {
      XCTAssertTrue(names.contains(expected), "缺触发器 " + expected)
    }
  }

  // MARK: - 增量维护

  func testWritesUpdateIndexIncrementally() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)

    // 消息：插入 / 更新。
    try store.insertItem(item("i1", "第一阶段：报价整理"))
    XCTAssertEqual(refIDs(try store.search("报价")), ["i1"])
    try store.updateItemText(id: "i1", text: "第二阶段：合同签署")
    XCTAssertTrue(try store.search("报价").isEmpty, "旧正文必须从索引里消失")
    XCTAssertEqual(refIDs(try store.search("合同")), ["i1"])

    // 任务：插入 / 更新（title 是 let，用 brief 验证更新路径）。
    var record = task("t1", "整理三年合同")
    try store.insertTask(record)
    XCTAssertEqual(refIDs(try store.search("整理三年")), ["t1"])
    record.brief = "改后的简报：合同归档"
    record.status = .done
    try store.updateTask(record)
    XCTAssertTrue(try store.search("任务简报").isEmpty, "旧简报必须从索引里消失")
    XCTAssertEqual(refIDs(try store.search("改后的简报")), ["t1"])

    // 产出：插入 / 同 id 覆盖（INSERT OR REPLACE）/ 删除。
    try store.insertOutput(output("o1", "合同对比表"))
    XCTAssertEqual(refIDs(try store.search("对比表")), ["o1"])
    try store.insertOutput(output("o1", "合同汇总表"))
    XCTAssertTrue(try store.search("对比表").isEmpty, "覆盖后的旧标题必须消失")
    XCTAssertEqual(refIDs(try store.search("汇总表")), ["o1"])
    try store.deleteOutputs(taskID: "t1")
    XCTAssertTrue(try store.search("汇总表").isEmpty, "删除产出后不能再被搜到")

    // 话题：插入 / 更新 / 整批替换（用只属于话题的词，避免撞上任务/消息）。
    var topicRecord = topic("tp1", "季度复盘", summary: "只属于话题的摘要词")
    try store.replaceTopics([topicRecord])
    XCTAssertEqual(refIDs(try store.search("只属于话题")), ["tp1"])
    topicRecord.title = "年度规划"
    try store.updateTopic(topicRecord)
    XCTAssertEqual(refIDs(try store.search("年度规划")), ["tp1"])
    try store.replaceTopics([])
    XCTAssertTrue(try store.search("只属于话题").isEmpty, "替换掉的话题要从索引里消失")
    XCTAssertTrue(try store.search("年度规划").isEmpty)
  }

  func testIndexesRowsWrittenByAnotherConnection() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)

    // 直接写源表，不经过 store 的写入口：触发器必须把新行同步进索引。
    try runSQLite(databaseURL(dir), """
      INSERT INTO item(id, kind, text, task_id, created_at, position, context)
      VALUES('i2', 'user', '直接写入源表的行', NULL, 5000, 8, NULL);
      """)
    XCTAssertEqual(refIDs(try store.search("直接写入")), ["i2"])
  }

  func testDeletesRemoveDocumentsFromIndex() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "待删除的对话内容"))
    XCTAssertEqual(refIDs(try store.search("待删除")), ["i1"])

    try runSQLite(databaseURL(dir), "DELETE FROM item WHERE id = 'i1';")
    XCTAssertTrue(try store.search("待删除").isEmpty, "删掉的消息必须从索引里消失")
  }

  // MARK: - 查询只读，不重建索引

  func testQueryIsReadOnlyAndNeverRebuilds() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    try store.insertItem(item("i1", "写时索引"))

    // 手工往 search_doc 写一行（真实数据源里没有这条）：旧实现每次查询都 rebuild，
    // 这一行会被 DELETE 掉；新实现只读，查询后必须仍在。
    try runSQLite(databaseURL(dir), """
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
      VALUES('message', 'manual', '手工索引行', '手工索引行', 0);
      """)
    XCTAssertEqual(refIDs(try store.search("手工索引")), ["manual"])
    XCTAssertEqual(refIDs(try store.search("手工索引")), ["manual"], "第二次查询不能把索引重建掉")
    let remaining = try runSQLite(databaseURL(dir),
                                  "SELECT COUNT(*) FROM search_doc WHERE ref_id = 'manual';")
    XCTAssertEqual(remaining.trimmingCharacters(in: .whitespacesAndNewlines), "1")
  }

  // MARK: - 一次性迁移

  /// 老库：search_fts 用 unicode61，search_doc 里已有内容。打开时必须换成 trigram 并重建，
  /// 否则 4 字中文子串仍然查不到。
  func testLegacyUnicode61IndexIsMigratedToTrigram() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = databaseURL(dir)
    try runSQLite(url, """
      CREATE TABLE item(id TEXT PRIMARY KEY, kind TEXT, text TEXT, task_id TEXT,
                        created_at REAL, position INTEGER);
      CREATE TABLE task(id TEXT PRIMARY KEY, title TEXT, brief TEXT, status TEXT,
                        text TEXT DEFAULT '', error TEXT, folder_path TEXT,
                        created_at REAL, started_at REAL, finished_at REAL, position INTEGER);
      CREATE TABLE topic(id TEXT PRIMARY KEY, title TEXT, summary TEXT,
                         created_at REAL, updated_at REAL);
      CREATE TABLE output(id TEXT PRIMARY KEY, task_id TEXT, topic_id TEXT, title TEXT,
                          path TEXT, kind TEXT, created_at REAL);
      CREATE TABLE search_doc(id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT, ref_id TEXT,
                              title TEXT, body TEXT, created_at REAL, UNIQUE(type, ref_id));
      CREATE VIRTUAL TABLE search_fts USING fts5(title, body, type UNINDEXED, ref_id UNINDEXED,
                              content='search_doc', content_rowid='id');
      INSERT INTO item VALUES('i1', 'user', '这是一段关于对比合同报价的对话内容', NULL, 1000, 0);
      INSERT INTO search_doc(type, ref_id, title, body, created_at)
        VALUES('message', 'i1', '这是一段关于对比合同报价的对话内容',
               '这是一段关于对比合同报价的对话内容', 1000);
      INSERT INTO search_fts(search_fts) VALUES('rebuild');
      """)

    let store = try SQLiteStore(path: url)
    XCTAssertEqual(refIDs(try store.search("合同报价")), ["i1"],
                   "迁移后 trigram 必须能查到 4 字子串")
    XCTAssertEqual(refIDs(try store.search("合同")), ["i1"])
  }

  /// 老库里 source 表有数据但索引为空（例如用户从没搜过）：打开时必须补一次重建。
  func testEmptyIndexIsRebuiltOnOpen() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = databaseURL(dir)
    try runSQLite(url, """
      CREATE TABLE item(id TEXT PRIMARY KEY, kind TEXT, text TEXT, task_id TEXT,
                        created_at REAL, position INTEGER);
      INSERT INTO item VALUES('i1', 'user', '这是一段关于对比合同报价的对话内容', NULL, 1000, 0);
      CREATE TABLE search_doc(id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT, ref_id TEXT,
                              title TEXT, body TEXT, created_at REAL, UNIQUE(type, ref_id));
      """)

    let store = try SQLiteStore(path: url)
    XCTAssertEqual(refIDs(try store.search("合同报价")), ["i1"])
  }

  func testReopenDoesNotRebuildOrLoseDocuments() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = databaseURL(dir)

    do {
      let store = try SQLiteStore(path: url)
      try store.insertItem(item("i1", "跨启动保留的搜索内容"))
    }
    // 第二次打开：索引已存在且版本正确，不需要重建也能查到。
    let reopened = try SQLiteStore(path: url)
    XCTAssertEqual(refIDs(try reopened.search("搜索内容")), ["i1"])
  }

  /// 主动召回契约：整句口语长查询必须召回埋过的种子（search() 做不到，
  /// 这是 recall 存在的理由）；纯闲聊查询不该召回任何东西。
  func testRecallFindsSeedThroughLongQuery() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-repro-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)
    let seed = "我蔚来成本价6.2美元，去年底建的仓，最近美股有啥值得关注的？"
    try store.appendExchange(
      user: TimelineItem(id: "u1", kind: .user, text: seed, taskID: nil,
                         date: Date(timeIntervalSince1970: 1000)),
      assistant: TimelineItem(id: "a1", kind: .assistant, text: "最近美股可以关注这些方向",
                              taskID: nil, date: Date(timeIntervalSince1970: 1001)))
    let longQuery = "行，那数据就不看了，随便聊聊蔚来前景吧。你觉得它这换电路线还能撑多久，还是说以后也得往超充那边靠"
    XCTAssertTrue(try store.search(longQuery).isEmpty, "对照组：search 对长查询零命中（阈值稀释）")
    let recalled = try store.recall(query: longQuery)
    XCTAssertTrue(recalled.contains { $0.body.contains("成本价") },
                  "recall 必须召回种子，实际：\(recalled.map(\.body))")
    // 自命中过滤：拿种子原文当查询，不该召回种子自己
    let selfHit = try store.recall(query: seed)
    XCTAssertFalse(selfHit.contains { $0.body == seed }, "提问本身不是召回，是复读")
  }

  /// 长度偏置回归：长文档靠几个偶然撞上的 bigram 攒出高原始分，
  /// 把短而密的种子压下去（sim-user-continuity 的召回 trace 里真实出现）。
  /// recall 的分数必须按文档长度归一：同样一个稀有命中，短文档的信息密度更高。
  func testRecallLengthNormalizationKeepsShortSeedAheadOfLongNoise() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try makeStore(dir)

    let seed = "我蔚来成本价6.2美元，去年底建的仓。"
    try store.insertItem(item("seed", seed))

    let filler = String(repeating: "阳台植物的浇水记录里只有绿萝、薄荷和光照方向。", count: 8)
    let longNoise = "泡面只在开头出现。" + filler
      + "随便两个字夹在中间。" + filler
      + "觉得这个词落在末尾。"
    try store.insertItem(item("long-noise", longNoise))

    let query = "泡面那套回头再聊，先说蔚来。实时数据我懒得盯了，就想随便聊聊它前景，你觉得它这盘棋能走通吗"
    let rows = try store.recall(query: query, limit: 2)
    XCTAssertEqual(rows.first?.refID, "seed",
                   "短种子的信息密度必须压过长文档的偶然命中：\(rows.map(\.refID))")
  }

}
