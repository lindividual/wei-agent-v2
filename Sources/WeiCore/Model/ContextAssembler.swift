import AgentCore
import Foundation

/// 「模型每一步能看到什么」的组装点。
///
/// 以前这件事散在三处：`Conversation.chatHistory`（前台窗口）、`TaskRunner.systemPrompt`
/// （任务窗口）、`TopicMemory.compactContent`（精炼输入），规则各写各的，
/// 于是出现「前台看不到失败任务」「任务看不到新对话」这类洞。这里收口：
/// 窗口规则、检索格式、记忆页相关性都只有一份实现，前后台只是参数不同。
///
/// 纯函数、不碰 IO —— 和 TopicMemory 同一层，测试直接调。
enum ContextAssembler {

  // MARK: - 历史窗口

  /// 最近 `limit` 条时间线 → 模型消息。
  ///
  /// - done 任务注入正文（模型要能引用任务结论）；
  /// - failed / partial / cancelled 注入一行状态说明 —— 前台要能解释「那个任务怎么了」，
  ///   以前失败任务在历史里完全隐形，用户问起只能猜；
  /// - running / queued 只给卡片标题（正文还在流式增长，注入会读到半成品）。
  static func recentMessages(items: [TimelineItem], tasks: [TaskRecord],
                             limit: Int = 12) -> [ChatMessage] {
    var result: [ChatMessage] = []
    for item in items.suffix(limit) {
      switch item.kind {
      case .user:
        result.append(.user(text: item.text, images: []))
      case .assistant:
        if !item.text.isEmpty {
          result.append(.assistant(text: item.text, toolCalls: []))
        }
      case .task:
        guard let task = tasks.first(where: { $0.id == item.taskID }) else { continue }
        switch task.status {
        case .done:
          if !task.text.isEmpty {
            result.append(.assistant(text: "[任务：" + task.title + "]\n" + task.text,
                                     toolCalls: []))
          }
        case .failed, .partial, .cancelled:
          let reason = task.error.map { "：" + $0 } ?? ""
          result.append(.assistant(text: "[任务：" + task.title + "（" + task.status.label + reason + "）]",
                                   toolCalls: []))
        case .queued, .running:
          break
        }
      }
    }
    return result
  }

  /// 任务 prompt 用的「最近对话」纯文本摘要。和 recentMessages 是同一份窗口规则的
  /// 文本形态 —— 任务不走 ChatMessage，它把这段嵌进自己的 system prompt。
  static func conversationDigest(items: [TimelineItem], limit: Int = 10) -> String {
    items.suffix(limit).map { item -> String in
      switch item.kind {
      case .user: return "用户：" + item.text
      case .assistant: return "Wei：" + item.text
      case .task: return "任务：" + item.text
      }
    }.joined(separator: "\n")
  }

  // MARK: - 检索结果格式

  /// `store.search` 的结果 → 工具返回文本。前台 `search_history` 和任务侧共用，
  /// 保证两边看到的是同一种「证据」形状。
  static func formatSearchResults(_ rows: [SQLiteStore.SearchRow], limit: Int = 8) -> String {
    guard !rows.isEmpty else { return "没有找到相关内容。可以换个关键词，或直接向用户确认。" }
    let shown = rows.prefix(limit)
    var lines: [String] = []
    for (index, row) in shown.enumerated() {
      let kind = Self.typeLabel(row.type)
      let body = row.body
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let clipped = body.count > 240 ? String(body.prefix(240)) + "…" : body
      lines.append("\(index + 1). [\(kind)] \(row.title) — \(clipped)")
    }
    if rows.count > shown.count {
      lines.append("…还有 \(rows.count - shown.count) 条，用更具体的关键词再查。")
    }
    return lines.joined(separator: "\n")
  }

  private static func typeLabel(_ type: String) -> String {
    switch type {
    case "message": return "对话"
    case "topic": return "话题"
    case "task": return "任务"
    case "output": return "产出"
    case "wiki": return "记忆"
    case "memory": return "记忆"
    default: return type
    }
  }

  // MARK: - 记忆页相关性

  /// 记忆页候选（path + 标题 + 摘要）。由调用方从 WikiCenter 取。
  struct MemoryCandidate: Sendable {
    let refID: String
    let title: String
    let excerpt: String
  }

  /// 按与 query 的词重叠打分，返回最相关的 refID（保持传入顺序返回 top-k）。
  /// 中文没有空格：词按「字母/数字连续段」切，整段匹配；标题命中权重高于正文。
  static func relevantIDs(query: String, candidates: [MemoryCandidate],
                          limit: Int = 3) -> [String] {
    let terms = query
      .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
      .map { String($0).lowercased() }
      .filter { !$0.isEmpty }
    guard !terms.isEmpty, !candidates.isEmpty else { return [] }

    var scored: [(id: String, score: Int, order: Int)] = []
    for (order, candidate) in candidates.enumerated() {
      let title = candidate.title.lowercased()
      let excerpt = candidate.excerpt.lowercased()
      var score = 0
      for term in terms {
        if title.contains(term) { score += 3 }
        if excerpt.contains(term) { score += 1 }
      }
      // 整句命中（比如任务标题就叫某个实体名）是最强信号
      if !query.isEmpty, title.contains(query.lowercased()) { score += 5 }
      if score > 0 { scored.append((candidate.refID, score, order)) }
    }
    return scored
      .sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
      .prefix(limit)
      .map { $0.id }
  }
}
