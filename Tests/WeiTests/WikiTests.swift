import AgentCore
import Foundation
import XCTest
@testable import WeiCore

/// 记忆库：路径安全、编译输出解析、编译全流程（ScriptedProvider 驱动）。
final class WikiTests: XCTestCase {
  private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-wiki-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  // MARK: - WikiStore 路径安全

  func testWikiStoreRejectsInvalidPaths() {
    XCTAssertTrue(WikiStore.isValidPagePath("entities/lin-yi.md"))
    XCTAssertTrue(WikiStore.isValidPagePath("open-loops/quote-check.md"))
    XCTAssertFalse(WikiStore.isValidPagePath("index.md"), "index 由系统维护")
    XCTAssertFalse(WikiStore.isValidPagePath("entities/../secret.md"))
    XCTAssertFalse(WikiStore.isValidPagePath("/etc/passwd.md"))
    XCTAssertFalse(WikiStore.isValidPagePath("entities/nested/deep.md"), "只允许一层分区")
    XCTAssertFalse(WikiStore.isValidPagePath("random/place.md"), "只允许规定分区")
    XCTAssertFalse(WikiStore.isValidPagePath("entities/bad name!.md"))
    XCTAssertFalse(WikiStore.isValidPagePath("entities/page.txt"))
  }

  func testWikiStoreWriteReadDeleteRoundTrip() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let wiki = WikiStore(root: dir.appendingPathComponent("memory"))

    _ = try wiki.write("entities/lin-yi.md",
                       content: "# 林一\n\n## 事实\n- 偏好银行转账\n")
    XCTAssertEqual(try wiki.read("entities/lin-yi.md").contains("银行转账"), true)

    let pages = wiki.list()
    XCTAssertEqual(pages.count, 1)
    XCTAssertEqual(pages[0].title, "林一")
    XCTAssertTrue(pages[0].excerpt.contains("银行转账"))

    try wiki.delete("entities/lin-yi.md")
    XCTAssertTrue(wiki.list().isEmpty)
    XCTAssertThrowsError(try wiki.read("entities/lin-yi.md"))
  }

  func testWikiStoreRejectsEscapeAtWriteTime() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let wiki = WikiStore(root: dir.appendingPathComponent("memory"))
    XCTAssertThrowsError(try wiki.write("entities/../../escape.md", content: "x"))
    XCTAssertFalse(FileManager.default.fileExists(
      atPath: dir.appendingPathComponent("escape.md").path))
  }

  // MARK: - 编译输出解析

  func testParseOpsAcceptsFenceAndFiltersBadPaths() {
    let fence = String(repeating: String(UnicodeScalar(96)!), count: 3)
    let json = """
    {"ops":[
      {"action":"write","path":"entities/a.md","title":"A","content":"# A"},
      {"action":"write","path":"../evil.md","content":"x"},
      {"action":"delete","path":"decisions/old.md"}
    ]}
    """
    let parsed = WikiMemory.parseOps(fence + "json\n" + json + "\n" + fence)
    XCTAssertEqual(parsed?.ops.count, 2, "非法路径的 op 要被丢弃")
    XCTAssertEqual(parsed?.ops.first?.path, "entities/a.md")
  }

  func testParseOpsDistinguishesBadJSONFromEmptyOps() {
    XCTAssertNil(WikiMemory.parseOps("这不是 JSON"), "解析失败必须是 nil")
    XCTAssertEqual(WikiMemory.parseOps("{\"ops\":[]}")?.ops.count, 0,
                   "空 ops 是合法结果：素材不值得建页")
  }

  // MARK: - 编译全流程

  /// ScriptedProvider 返回一组 write ops：验证文件落盘 + 搜索索引 + 记忆标记消费。
  @MainActor func testCompileWritesPagesIndexesAndConsumes() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let wiki = WikiStore(root: dir.appendingPathComponent("memory"))
    let center = WikiCenter(store: store, wiki: wiki)

    center.deps = WikiCenter.Deps(
      settings: { WeiSettings(offline: false) },
      provider: {
        let ops = """
        {"ops":[{"action":"write","path":"entities/lin-yi.md","title":"林一",
          "content":"# 林一\\n\\n## 事实\\n- 偏好银行转账\\n\\n来源: remember"}]}
        """
        return ScriptedProvider([ModelReply(text: ops, requests: [])])
      },
      persist: { _, action in try? action() },
      tasks: { [] }
    )

    _ = try store.addMemory(text: "林一偏好银行转账", source: "user")
    XCTAssertEqual(center.pendingCount, 0, "load 前 pendingCount 未刷新")
    center.load()
    XCTAssertEqual(center.pendingCount, 1)

    center.compile(silent: true)
    // compile 是异步的：等它落完
    try await Task.sleep(nanoseconds: 300_000_000)

    let content = try wiki.read("entities/lin-yi.md")
    XCTAssertTrue(content.contains("银行转账"))
    XCTAssertEqual(center.pages.count, 1)
    XCTAssertEqual(center.pendingCount, 0, "编译成功后记忆应标记已消费")

    // 搜索索引：wiki 页能被 store.search 命中
    let rows = try store.search("银行转账")
    XCTAssertTrue(rows.contains { $0.type == "wiki" && $0.refID == "entities/lin-yi.md" },
                  "wiki 页要进搜索索引，实际：\(rows.map(\.type))")
  }

  /// 解析失败时不写任何东西 —— 和 parseDrafts 同一条纪律。
  @MainActor func testCompileBadJSONWritesNothing() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: dir.appendingPathComponent("wei.sqlite3"))
    let wiki = WikiStore(root: dir.appendingPathComponent("memory"))
    let center = WikiCenter(store: store, wiki: wiki)

    center.deps = WikiCenter.Deps(
      settings: { WeiSettings(offline: false) },
      provider: { ScriptedProvider([ModelReply(text: "抱歉我无法完成", requests: [])]) },
      persist: { _, action in try? action() },
      tasks: { [] }
    )

    _ = try store.addMemory(text: "事实 A", source: "user")
    center.load()
    center.compile(silent: true)
    try await Task.sleep(nanoseconds: 300_000_000)

    XCTAssertTrue(wiki.list().isEmpty, "解析失败不能写页面")
    XCTAssertEqual(center.pendingCount, 1, "记忆保持未消费，下次还能编译")
  }

  /// 素材为空时不该发起编译调用。
  @MainActor func testCompileIfNeededRespectsThresholds() {
    let dir = FileManager.default.temporaryDirectory
    let store = try? SQLiteStore(path: dir.appendingPathComponent("wiki-noop-\(UUID().uuidString).sqlite3"))
    let wiki = WikiStore(root: dir.appendingPathComponent("wiki-noop-\(UUID().uuidString)"))
    let center = WikiCenter(store: store!, wiki: wiki)
    center.deps = WikiCenter.Deps(
      settings: { WeiSettings(offline: false) },
      provider: { throw WeiError.setupIncomplete },
      persist: { _, _ in },
      tasks: { [] }
    )
    center.load()
    center.compileIfNeeded() // 0 条记忆 0 个任务：不应调用 provider（否则抛 setupIncomplete）
  }
}
