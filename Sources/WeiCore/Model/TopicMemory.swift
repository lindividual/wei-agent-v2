import Foundation

/// 话题整理与长期记忆的纯逻辑：不碰 IO、不碰 SwiftUI，所以能在 WeiTests 里直接测。
///
/// 这些规则以前散在 `WeiModel.organizeTopics` 里，任何一个分支写错都会静默丢用户的
/// 话题标注与归档（见 review/app.md 的 P0-1/P0-4）。抽出来的目的不是好看，是让它们可测。
enum TopicMemory {
  // MARK: - 模型输出

  /// 解析话题整理 agent 返回的草稿。
  ///
  /// **nil 表示解析失败**，`[]` 表示模型明确说「不值得分组」。两者必须分开：
  /// 解析失败时绝不能写库，否则一次坏输出就会把用户的话题和归档清空。
  static func parseDrafts(_ text: String) -> [TopicDraft]? {
    let fence = String(repeating: String(UnicodeScalar(96)!), count: 3)
    var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let start = body.range(of: fence),
       let end = body.range(of: fence, range: start.upperBound..<body.endIndex) {
      body = String(body[start.upperBound..<end.lowerBound])
      if body.hasPrefix("json") { body.removeFirst(4) }
      body = body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let data = body.data(using: .utf8),
          let drafts = try? JSONDecoder().decode([TopicDraft].self, from: data) else {
      return nil
    }
    return drafts.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  /// 模型给的是「最近 N 条」窗口里的相对索引；这里换算成 item id 区间。
  /// 存 id 而不是下标：items 启动时会过滤空 assistant 占位，下标会永久漂移。
  static func resolveRanges(_ draft: TopicDraft, itemIDs: [String], offset: Int) -> [TopicRange] {
    guard !itemIDs.isEmpty else { return [] }
    return draft.ranges.compactMap { range -> TopicRange? in
      let start = max(0, min(range.start + offset, itemIDs.count - 1))
      let end = max(start, min(range.end + offset, itemIDs.count - 1))
      guard start < itemIDs.count, end < itemIDs.count else { return nil }
      return TopicRange(startID: itemIDs[start], endID: itemIDs[end])
    }
  }

  // MARK: - 合并

  /// 把这一轮的话题草稿合并进已有话题。
  ///
  /// - 归档话题原样保留，同一 id 只出现一次；
  /// - 与归档话题同名的草稿丢弃：否则每轮整理都会给归档话题再生一条同名活跃话题；
  /// - 与活跃话题同名的草稿复用旧 id：id 稳定，打开中的详情页不会突然失效；
  /// - 顺序固定「活跃在前、归档在后」，与 SQLite 的 `ORDER BY is_archived ASC` 一致，
  ///   避免重启前后同一份数据语义不同。
  static func mergeTopics(existing: [TopicRecord], drafts: [TopicRecord], now: Date) -> [TopicRecord] {
    let archived = dedupeByID(existing.filter { $0.isArchived })
    let archivedTitles = Set(archived.map { $0.title })
    let activeByTitle = Dictionary(
      existing.filter { !$0.isArchived }.map { ($0.title, $0) },
      uniquingKeysWith: { first, _ in first }
    )

    var actives: [TopicRecord] = []
    var seenTitles = Set<String>()
    for draft in drafts {
      guard !archivedTitles.contains(draft.title), !seenTitles.contains(draft.title) else { continue }
      seenTitles.insert(draft.title)
      if let old = activeByTitle[draft.title] {
        actives.append(TopicRecord(id: old.id, title: draft.title, summary: draft.summary,
                                   ranges: draft.ranges, createdAt: old.createdAt,
                                   updatedAt: now, isArchived: false,
                                   compactedSummary: old.compactedSummary))
      } else {
        actives.append(draft)
      }
    }

    let sortedActives = actives.sorted { $0.updatedAt > $1.updatedAt }
    let sortedArchived = archived.sorted { $0.updatedAt > $1.updatedAt }
    return sortedActives + sortedArchived
  }

  // MARK: - 归属

  /// 任务/产出的归属变更。只包含**需要改的**条目：`nil` 表示置回未归档。
  ///
  /// 规则（review/app.md P0-4）：只改模型点名的对象；当前 topicID 指向已不存在话题的
  /// 悬空引用清掉；其余保持不动 —— 尤其归档话题下面的任务不能因为「这轮没提它」就丢归属。
  struct Assignments: Equatable {
    var tasks: [String: String?] = [:]
    var outputs: [String: String?] = [:]
  }

  static func assignments(
    tasks: [TaskRecord],
    outputs: [OutputRecord],
    namedTasks: [String: String],
    namedOutputs: [String: String],
    validTopicIDs: Set<String>
  ) -> Assignments {
    var result = Assignments()
    var resolvedTaskTopic: [String: String?] = [:]

    for task in tasks {
      var current = task.topicID
      if let named = namedTasks[task.id] {
        current = named
      } else if let old = task.topicID, !validTopicIDs.contains(old) {
        current = nil
      }
      resolvedTaskTopic[task.id] = current
      if current != task.topicID { result.tasks[task.id] = current }
    }

    for output in outputs {
      var current = output.topicID
      if let named = namedOutputs[output.id] {
        current = named
      } else if let taskTopic = resolvedTaskTopic[output.taskID] {
        if taskTopic != output.topicID { current = taskTopic }
      }
      if let old = current, !validTopicIDs.contains(old) { current = nil }
      if current != output.topicID { result.outputs[output.id] = current }
    }

    return result
  }

  // MARK: - 长期记忆

  /// 进 system prompt 的「前期话题」锚点。
  ///
  /// 与最近窗口重叠的话题不取（那些内容本来就在上下文里）；其余话题都进，
  /// 但**已归档/已精炼的排在前面**：只有一句 summary 的话题是兜底 ——
  /// 不取它们会留下一段「滑出窗口、又没沉淀」的记忆空档，模型对那段历史完全失明。
  /// 明确告诉模型「可能过时」，并且它只是背景，不是用户原话。
  static func memoryAnchor(
    topics: [TopicRecord],
    items: [TimelineItem],
    recentWindow: Int = 12,
    limit: Int = 4,
    maxChars: Int = 1_200
  ) -> String {
    let recentIDs = Set(items.suffix(recentWindow).map { $0.id })
    let candidates = topics
      .filter { topic in
        !topic.ranges.contains { recentIDs.contains($0.startID) || recentIDs.contains($0.endID) }
      }
      .sorted { lhs, rhs in
        let lhsSettled = lhs.isArchived || !lhs.compactedSummary.isEmpty
        let rhsSettled = rhs.isArchived || !rhs.compactedSummary.isEmpty
        if lhsSettled != rhsSettled { return lhsSettled }
        return lhs.updatedAt > rhs.updatedAt
      }

    var lines: [String] = []
    var used = 0
    for topic in candidates.prefix(limit) {
      let text = topic.compactedSummary.isEmpty ? topic.summary : topic.compactedSummary
      guard !text.isEmpty else { continue }
      let oneLine = text
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !oneLine.isEmpty else { continue }
      let clipped = oneLine.count > 160 ? String(oneLine.prefix(160)) + "…" : oneLine
      let line = "- 「" + topic.title + "」" + clipped
      if used + line.count > maxChars { break }
      lines.append(line)
      used += line.count
    }
    guard !lines.isEmpty else { return "" }
    return "更早话题沉淀下来的背景（可能已过时；以当前对话为准，需要细节时向用户确认）：\n"
      + lines.joined(separator: "\n")
  }

  // MARK: - 精炼

  /// 话题级精炼的指令。和任务级的 `Compaction.instruction` 不是一回事：
  /// 那条是「在同一任务上继续工作」，这条是把整段历史压成可复用的长期事实。
  static func compactPrompt(title: String, content: String) -> String {
    return """
    把下面这个话题的对话与任务结果压缩成一份可复用的长期事实。

    要求：
    1. 只写结论、决定、数字、约定、未完成事项；不复述过程，不写「用户说」「我说」。
    2. 每条事实要能独立看懂，不用「上面」「刚才」这类指代。
    3. 不确定的内容标「待确认」；不要补出原文没有的事实。
    4. 不超过 400 字；直接输出正文，不要标题、不要 markdown 围栏。

    话题：\(title)
    """
    + "\n\n内容：\n" + content
  }

  /// 精炼的输入。超长时截断并留一句说明，避免把整段历史塞进一次请求。
  static func compactContent(
    title: String,
    messages: [TimelineItem],
    tasks: [TaskRecord],
    maxChars: Int = 20_000
  ) -> String {
    var lines: [String] = []
    for item in messages {
      let role: String
      switch item.kind {
      case .user: role = "用户"
      case .assistant: role = "Wei"
      case .task: role = "任务"
      }
      lines.append(role + "：" + item.text)
    }
    for task in tasks {
      let body = task.text.isEmpty ? task.brief : task.text
      lines.append("任务「\(task.title)」（\(task.status.label)）：" + body)
    }
    var content = lines.joined(separator: "\n")
    if content.count > maxChars {
      content = String(content.prefix(maxChars)) + "\n…[已截断，剩余内容未纳入本次精炼]"
    }
    return content
  }

  /// 离线/示例模式下的摘要：只陈述可验证的事实，不编造「已完成」。
  /// 也不写绝对路径 —— 那是给排障看的，不是给用户读的。
  static func offlineSummary(title: String, messages: [TimelineItem], tasks: [TaskRecord]) -> String {
    var lines = ["话题「" + title + "」有 \(messages.count) 条消息、\(tasks.count) 个任务。"]
    if !tasks.isEmpty {
      lines.append("任务：")
      lines.append(contentsOf: tasks.prefix(10).map { "- " + $0.title + "（" + $0.status.label + "）" })
    }
    if messages.isEmpty && tasks.isEmpty {
      lines.append("这个话题还没有内容可沉淀。")
    }
    return lines.joined(separator: "\n")
  }

  // MARK: - 工具

  private static func dedupeByID(_ topics: [TopicRecord]) -> [TopicRecord] {
    var seen = Set<String>()
    var result: [TopicRecord] = []
    for topic in topics where !seen.contains(topic.id) {
      seen.insert(topic.id)
      result.append(topic)
    }
    return result
  }
}

/// 话题整理 agent 的输出草稿。`ranges` 是它看到的「最近窗口」里的相对索引。
struct TopicDraft: Codable, Sendable {
  var title: String
  var summary: String?
  var ranges: [DraftRange]
  var taskIDs: [String]?
  var outputIDs: [String]?

  struct DraftRange: Codable, Sendable {
    var start: Int
    var end: Int
  }
}
