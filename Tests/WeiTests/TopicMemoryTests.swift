import Foundation
import XCTest
@testable import WeiCore

/// 话题整理 / 长期记忆的规则测试。
/// 这些规则以前埋在 WeiModel.organizeTopics 里，坏一个分支就静默丢用户的话题标注。
final class TopicMemoryTests: XCTestCase {
  private let base = Date(timeIntervalSince1970: 1_700_000_000)

  private func item(_ id: String, _ kind: TimelineItem.Kind = .user, _ text: String = "内容") -> TimelineItem {
    TimelineItem(id: id, kind: kind, text: text, taskID: nil, date: base)
  }

  private func topic(
    _ id: String,
    _ title: String,
    ranges: [TopicRange] = [],
    archived: Bool = false,
    compacted: String = "",
    updated: Date? = nil
  ) -> TopicRecord {
    TopicRecord(id: id, title: title, summary: "摘要 " + title, ranges: ranges,
                createdAt: base, updatedAt: updated ?? base,
                isArchived: archived, compactedSummary: compacted)
  }

  private func task(_ id: String, topicID: String?) -> TaskRecord {
    TaskRecord(id: id, title: "任务 " + id, brief: "brief", status: .done, text: "结果",
               steps: [], error: nil, folderPath: "/tmp/" + id,
               createdAt: base, startedAt: nil, finishedAt: nil, topicID: topicID)
  }

  private func output(_ id: String, taskID: String, topicID: String?) -> OutputRecord {
    OutputRecord(id: id, taskID: taskID, topicID: topicID, title: "产出 " + id,
                 path: taskID + "/RESULT.md", kind: "markdown", createdAt: base)
  }

  // MARK: - 解析

  func testParseDraftsDistinguishesBadJSONFromEmptyArray() {
    XCTAssertNil(TopicMemory.parseDrafts("这不是 JSON"), "解析失败必须是 nil，否则会写空库")
    XCTAssertEqual(TopicMemory.parseDrafts("[]")?.count, 0)
    let json = "[{\"title\":\"合同\",\"summary\":\"聊了报价\",\"ranges\":[{\"start\":0,\"end\":2}]}]"
    XCTAssertEqual(TopicMemory.parseDrafts(json)?.first?.title, "合同")
    let fence = String(repeating: String(UnicodeScalar(96)!), count: 3)
    XCTAssertEqual(TopicMemory.parseDrafts(fence + "json\n" + json + "\n" + fence)?.count, 1)
  }

  func testResolveRangesMapsWindowIndexesToItemIDs() {
    let ids = ["a", "b", "c", "d"]
    let draft = TopicDraft(title: "t", summary: nil,
                           ranges: [.init(start: 0, end: 1), .init(start: 9, end: 12)],
                           taskIDs: nil, outputIDs: nil)
    let ranges = TopicMemory.resolveRanges(draft, itemIDs: ids, offset: 2)
    XCTAssertEqual(ranges.first, TopicRange(startID: "c", endID: "d"))
    XCTAssertEqual(ranges.count, 2, "越界的区间应被夹到末尾而不是丢弃")
    XCTAssertEqual(ranges.last, TopicRange(startID: "d", endID: "d"))
  }

  // MARK: - 合并

  func testMergeKeepsArchivedOnceAndReusesActiveID() {
    let archived = topic("tp_old", "旧话题", ranges: [TopicRange(startID: "a", endID: "a")],
                         archived: true, compacted: "旧记忆")
    let active = topic("tp_active", "合同")
    let draftSame = topic("tp_new1", "合同", ranges: [TopicRange(startID: "b", endID: "b")])
    let draftNew = topic("tp_new2", "出行", ranges: [TopicRange(startID: "c", endID: "c")])

    let merged = TopicMemory.mergeTopics(existing: [active, archived],
                                         drafts: [draftSame, draftNew], now: base)
    XCTAssertEqual(merged.map(\.title), ["合同", "出行", "旧话题"], "活跃在前、归档在后")
    XCTAssertEqual(merged.first?.id, "tp_active", "同名活跃话题要复用旧 id，打开中的详情页才不失效")
    XCTAssertEqual(merged.last?.compactedSummary, "旧记忆")
    XCTAssertEqual(Set(merged.map(\.id)).count, merged.count, "同一 id 不能出现两次")
  }

  func testMergeDropsDraftThatCollidesWithArchivedTitle() {
    let archived = topic("tp_old", "合同", archived: true, compacted: "旧")
    let draft = topic("tp_new", "合同")
    let merged = TopicMemory.mergeTopics(existing: [archived], drafts: [draft], now: base)
    XCTAssertEqual(merged.count, 1)
    XCTAssertEqual(merged.first?.id, "tp_old")
    XCTAssertTrue(merged.first?.isArchived == true)
  }

  // MARK: - 归属

  func testAssignmentsOnlyTouchNamedObjectsAndKeepArchivedTasks() {
    let tasks = [
      task("t1", topicID: nil),
      task("t2", topicID: "tp_old"),
      task("t3", topicID: "tp_gone")
    ]
    let outputs = [output("o1", taskID: "t2", topicID: "tp_old")]
    let assignment = TopicMemory.assignments(
      tasks: tasks, outputs: outputs,
      namedTasks: ["t1": "tp_new"],
      namedOutputs: [:],
      validTopicIDs: ["tp_new", "tp_old"]
    )
    XCTAssertEqual(assignment.tasks["t1"]!, "tp_new")
    XCTAssertFalse(assignment.tasks.keys.contains("t2"), "没点名的任务（尤其归档话题下的）不能被动")
    XCTAssertNil(assignment.tasks["t3"]!, "悬空引用要清掉")
    XCTAssertFalse(assignment.outputs.keys.contains("o1"), "产出跟任务，不必逐条写")
  }

  func testOutputInheritsTaskTopicWhenTaskMoves() {
    let tasks = [task("t1", topicID: nil)]
    let outputs = [output("o1", taskID: "t1", topicID: nil)]
    let assignment = TopicMemory.assignments(
      tasks: tasks, outputs: outputs,
      namedTasks: ["t1": "tp_new"], namedOutputs: [:],
      validTopicIDs: ["tp_new"]
    )
    XCTAssertEqual(assignment.outputs["o1"]!, "tp_new")
  }

  // MARK: - 长期记忆

  /// 记忆空档修复后的契约：滑出窗口但未沉淀的话题用 summary 兜底进锚点，
  /// 已归档/已精炼的排在前面；与最近窗口重叠的仍然不进。
  func testMemoryAnchorIncludesUnsettledTopicsAsFallback() {
    let recent = (0..<12).map { item("r\($0)") }
    let old = (0..<3).map { item("o\($0)") }
    let all = old + recent
    let topics = [
      topic("tp1", "归档话题", ranges: [TopicRange(startID: "o0", endID: "o1")],
            archived: true, compacted: "结论 A"),
      topic("tp2", "精炼话题", ranges: [TopicRange(startID: "o2", endID: "o2")],
            compacted: "结论 B"),
      topic("tp3", "还在聊", ranges: [TopicRange(startID: "r10", endID: "r11")]),
      topic("tp4", "普通摘要", ranges: [TopicRange(startID: "o0", endID: "o0")])
    ]
    let anchor = TopicMemory.memoryAnchor(topics: topics, items: all)
    XCTAssertTrue(anchor.contains("结论 A"))
    XCTAssertTrue(anchor.contains("结论 B"))
    XCTAssertFalse(anchor.contains("还在聊"), "与最近窗口重叠的话题不进记忆")
    // 空档修复：只有 summary 的话题也进锚点 —— 它滑出窗口后不再隐形。
    XCTAssertTrue(anchor.contains("普通摘要"), "未沉淀的话题要用 summary 兜底，不能留记忆空档")
    XCTAssertTrue(anchor.contains("可能已过时"))
    // 已沉淀的排在前面：结论 A/B 应该出现在普通摘要之前。
    XCTAssertLessThan(anchor.range(of: "结论 A")!.lowerBound,
                      anchor.range(of: "普通摘要")!.lowerBound)
  }

  func testMemoryAnchorRespectsCharBudget() {
    let old = [item("o0"), item("o1")]
    let long = String(repeating: "事实", count: 200)
    let topics = [topic("tp1", "长", ranges: [TopicRange(startID: "o0", endID: "o1")],
                       archived: true, compacted: long)]
    let anchor = TopicMemory.memoryAnchor(topics: topics, items: old, maxChars: 100)
    XCTAssertLessThanOrEqual(anchor.count, 400)
  }

  // MARK: - 精炼与离线摘要

  func testCompactContentLabelsRolesAndTruncates() {
    let messages = [item("a", .user, "问题"), item("b", .assistant, "回答")]
    let content = TopicMemory.compactContent(
      title: "话题", messages: messages, tasks: [task("t1", topicID: nil)], maxChars: 10
    )
    XCTAssertTrue(content.contains("用户：问题"))
    XCTAssertTrue(content.contains("已截断"))
  }

  func testOfflineSummaryStatesFactsWithoutLeakingPaths() {
    let summary = TopicMemory.offlineSummary(
      title: "合同",
      messages: [item("a")],
      tasks: [task("t1", topicID: nil)]
    )
    XCTAssertTrue(summary.contains("1 条消息"))
    XCTAssertFalse(summary.contains("/tmp/t1"), "用户可见摘要里不能出现工程路径")
    XCTAssertFalse(summary.contains("已完成"), "没有证据就不能说已完成")
  }
}
