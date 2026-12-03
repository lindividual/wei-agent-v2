import AgentCore
import Foundation
import XCTest
@testable import WeiCore

/// ContextAssembler 的契约：前台和任务看到的是同一份窗口规则。
final class ContextAssemblerTests: XCTestCase {
  private let base = Date(timeIntervalSince1970: 1_700_000_000)

  private func item(_ id: String, _ kind: TimelineItem.Kind, _ text: String) -> TimelineItem {
    TimelineItem(id: id, kind: kind, text: text, taskID: nil, date: base)
  }

  private func task(_ id: String, title: String, status: TaskStatus,
                    text: String = "", error: String? = nil) -> TaskRecord {
    TaskRecord(id: id, title: title, brief: "brief", status: status, text: text,
               steps: [], error: error, folderPath: "/tmp/" + id,
               createdAt: base, startedAt: nil, finishedAt: nil, topicID: nil)
  }

  // MARK: - 历史窗口

  /// done 任务注入正文；failed/cancelled/partial 注入一行状态 —— 前台要能解释失败。
  func testRecentMessagesInjectsTaskOutcomes() {
    let items = [
      item("u1", .user, "做个报价对比"),
      item("c1", .task, "对比报价"),
      item("u2", .user, "那个任务怎么样了"),
    ]
    // task 卡片 item 的 taskID 在真实数据里有值；这里直接验证状态分支
    var card = item("c1", .task, "对比报价")
    card = TimelineItem(id: "c1", kind: .task, text: "对比报价", taskID: "t1",
                        date: base, context: nil)
    let items2 = [items[0], card, items[2]]
    let tasks = [
      task("t1", title: "对比报价", status: .done, text: "结论是选 B 供应商"),
      task("t2", title: "整理发票", status: .failed, text: "", error: "缺少 9 月发票"),
    ]
    // t2 没有卡片 item，不影响；再补一个 failed 卡片
    let failedCard = TimelineItem(id: "c2", kind: .task, text: "整理发票",
                                  taskID: "t2", date: base, context: nil)
    let all = items2 + [failedCard]

    let messages = ContextAssembler.recentMessages(items: all, tasks: tasks)
    let texts = messages.map { msg -> String in
      if case let .assistant(text, _) = msg { return text }
      if case let .user(text, _) = msg { return text }
      return ""
    }
    XCTAssertTrue(texts.contains { $0.contains("结论是选 B 供应商") },
                  "done 任务要注入正文")
    XCTAssertTrue(texts.contains { $0.contains("整理发票") && $0.contains("失败") },
                  "failed 任务要注入一行状态说明，不能隐形")
  }

  func testRecentMessagesSkipsEmptyAssistant() {
    let items = [
      item("a1", .assistant, ""),
      item("u1", .user, "你好"),
      item("a2", .assistant, "你好，有什么可以帮你"),
    ]
    let messages = ContextAssembler.recentMessages(items: items, tasks: [])
    XCTAssertEqual(messages.count, 2, "空 assistant 占位不进历史")
  }

  // MARK: - 检索格式

  func testFormatSearchResultsLabelsTypesAndClips() {
    let rows = [
      SQLiteStore.SearchRow(type: "message", refID: "i1", title: "用户：报价",
                            body: String(repeating: "长", count: 500)),
      SQLiteStore.SearchRow(type: "wiki", refID: "entities/a.md", title: "供应商A",
                            body: " prefers 银行转账"),
      SQLiteStore.SearchRow(type: "task", refID: "t1", title: "对比报价",
                            body: "对比报价 brief text"),
    ]
    let text = ContextAssembler.formatSearchResults(rows)
    XCTAssertTrue(text.contains("[对话]"))
    XCTAssertTrue(text.contains("[记忆]"), "wiki 页在工具结果里叫「记忆」")
    XCTAssertTrue(text.contains("[任务]"))
    XCTAssertTrue(text.contains("…"), "超长 body 要截断")
    XCTAssertFalse(text.contains(String(repeating: "长", count: 500)))
  }

  func testFormatSearchResultsEmptyIsActionable() {
    let text = ContextAssembler.formatSearchResults([])
    XCTAssertTrue(text.contains("没有找到"))
    XCTAssertTrue(text.contains("关键词"), "空结果要给下一步，不能只说没有")
  }

  // MARK: - 相关性

  func testRelevantIDsRanksByOverlap() {
    let candidates = [
      ContextAssembler.MemoryCandidate(refID: "entities/a.md", title: "供应商A",
                                       excerpt: "付款偏好银行转账"),
      ContextAssembler.MemoryCandidate(refID: "decisions/b.md", title: "报价规则",
                                       excerpt: "三年期签约折扣 8%"),
      ContextAssembler.MemoryCandidate(refID: "topics/c.md", title: "出差",
                                       excerpt: "上海行程"),
    ]
    let ids = ContextAssembler.relevantIDs(query: "供应商 报价", candidates: candidates)
    XCTAssertEqual(ids.first, "entities/a.md", "标题命中权重最高")
    XCTAssertTrue(ids.contains("decisions/b.md"))
    XCTAssertFalse(ids.contains("topics/c.md"), "无关页面不进 top-k")
  }

  func testRelevantIDsEmptyQueryReturnsNothing() {
    let candidates = [ContextAssembler.MemoryCandidate(refID: "a", title: "x", excerpt: "y")]
    XCTAssertTrue(ContextAssembler.relevantIDs(query: "", candidates: candidates).isEmpty)
    XCTAssertTrue(ContextAssembler.relevantIDs(query: "供应商", candidates: []).isEmpty)
  }
}
