import AgentCore
import Foundation
import Observation

/// 话题中心：话题列表、整理、归档、精炼、自动触发水位。
/// 从 WeiModel 拆出 —— 合并/归属的纯逻辑在 TopicMemory，这里只负责
/// 「组提示词 → 调模型 → 落库 → 改内存镜像」的编排。
@MainActor
@Observable
final class TopicCenter {
  struct Deps {
    var items: @MainActor () -> [TimelineItem] = { [] }
    var tasks: @MainActor () -> [TaskRecord] = { [] }
    var outputs: @MainActor () -> [OutputRecord] = { [] }
    var settings: @MainActor () -> WeiSettings = { WeiSettings() }
    var provider: @MainActor () throws -> Provider = { throw WeiError.setupIncomplete }
    var persist: @MainActor (String, () throws -> Void) -> Void = { _, _ in }
    /// 把 Assignments 应用到 tasks/outputs 的内存镜像（不含写库，写库由调用方一次提交）。
    var applyAssignments: @MainActor (TopicMemory.Assignments) -> Void = { _ in }
    /// 话题变化后简报要重算。
    var briefDirty: @MainActor () -> Void = {}
  }

  private(set) var topics: [TopicRecord] = []
  private(set) var busy = false
  private(set) var error: String?

  @ObservationIgnored private let store: SQLiteStore
  @ObservationIgnored var deps = Deps()

  /// 话题整理的水位：上次整理尝试时最后一条 item 的 id。持久化，
  /// 否则每次启动后第一次对话都会把话题整组重算（review/app.md P0-1）。
  private static let organizedItemIDKey = "wei.mvp.topic.organizedItemID"

  init(store: SQLiteStore) {
    self.store = store
  }

  /// 启动装载：老库的 topic_range 存的是数组下标，由 store 按 itemIDs 换算；
  /// 是否需要写回由调用方决定（model.loadState 负责 persist）。
  func load(itemIDs: [String]) -> (topics: [TopicRecord], needsRewrite: Bool) {
    let loaded = (try? store.loadTopics(itemIDs: itemIDs)) ?? ([TopicRecord](), false)
    topics = loaded.0
    return loaded
  }

  var canOrganize: Bool {
    !busy && (!deps.settings().offline || !deps.items().isEmpty)
  }

  func organize(silent: Bool = false) {
    guard !busy else { return }
    busy = true
    if !silent { error = nil }
    // 先记水位：失败也不在同一批内容上每轮重试。
    markOrganized()

    if deps.settings().offline {
      organizeOffline()
      busy = false
      return
    }

    let provider: Provider
    do {
      provider = try deps.provider()
    } catch {
      if !silent { self.error = ErrorCopy.userFacing(error) }
      busy = false
      return
    }

    let items = deps.items()
    let recent = Array(items.suffix(30))
    let itemIDs = items.map(\.id)
    let offset = items.count - recent.count
    var lines: [String] = []
    for (index, item) in recent.enumerated() {
      switch item.kind {
      case .user: lines.append(String(index) + " 用户：" + item.text)
      case .assistant: lines.append(String(index) + " Wei：" + item.text)
      case .task:
        let title = deps.tasks().first(where: { $0.id == item.taskID })?.title ?? item.text
        lines.append(String(index) + " 任务：" + title)
      }
    }

    let taskLines = deps.tasks().map { task in
      task.id + " · " + task.title + " · " + task.status.label
    }
    let outputLines = deps.outputs().map { output in
      output.id + " · " + output.title + " · task=" + output.taskID
    }
    let conversation = lines.joined(separator: "\n")
    let tasksText = taskLines.isEmpty ? "（无）" : taskLines.joined(separator: "\n")
    let outputsText = outputLines.isEmpty ? "（无）" : outputLines.joined(separator: "\n")
    let prompt = [
      "你在整理一段对话的话题，并决定已有任务/产出归属哪个话题。",
      "话题是对话的语义分组，不是新会话；一个话题可以有多段连续的对话。",
      "",
      "对话（索引从 0 开始）：",
      conversation,
      "",
      "已有任务（id · 标题 · 状态）：",
      tasksText,
      "",
      "已有产出（id · 标题 · 所属任务）：",
      outputsText,
      "",
      "只输出 JSON 数组，不要解释，不要 markdown 围栏。格式：",
      "[{\"title\": \"话题名\", \"summary\": \"一句话摘要\",",
      "  \"ranges\": [{\"start\": 0, \"end\": 3}],",
      "  \"taskIDs\": [\"t_...\"], \"outputIDs\": [\"out_...\"]}]",
      "",
      "规则：",
      "- 1–5 个话题；ranges 用上面的索引，start/end 都包含；",
      "- 一个话题可以有多段 ranges；不要重叠；",
      "- **由你决定**每个已有任务/产出属于哪个话题；不确定就不填；",
      "- 一个任务只属于一个话题；产出优先跟任务，也可以单独放更合适的话题；",
      "- 标题短、具体；不要用「对话 1」这种占位名；",
      "- 如果内容不值得分组，返回空数组。"
    ].joined(separator: "\n")

    Task.detached(priority: .userInitiated) {
      do {
        let reply = try await provider.complete(
          messages: [.system("你是对话话题整理器，只输出 JSON。"), .user(text: prompt, images: [])],
          onTextDelta: { _ in },
          onReasoningDelta: nil,
          onNotice: nil
        )
        guard let drafts = TopicMemory.parseDrafts(reply.text) else {
          Task { @MainActor in
            if !silent { self.error = "话题整理返回的不是约定格式，已保留现有话题。" }
            self.busy = false
          }
          return
        }
        let now = Date()
        var newTopics: [TopicRecord] = []
        var draftByTitle: [String: TopicDraft] = [:]
        for draft in drafts.prefix(5) {
          let ranges = TopicMemory.resolveRanges(draft, itemIDs: itemIDs, offset: offset)
          guard !ranges.isEmpty else { continue }
          newTopics.append(TopicRecord(id: "tp_" + UUID().uuidString.prefix(8),
                                       title: draft.title, summary: draft.summary ?? "",
                                       ranges: ranges, createdAt: now, updatedAt: now))
          draftByTitle[draft.title] = draft
        }
        Task { @MainActor in
          self.applyOrganized(newTopics, draftByTitle: draftByTitle, now: now)
        }
      } catch {
        Task { @MainActor in
          if !silent { self.error = ErrorCopy.userFacing(error) }
          self.busy = false
        }
      }
    }
  }

  /// 离线/示例模式：只在还没有话题时建一条本地话题，绝不重写已有话题/归档。
  private func organizeOffline() {
    let items = deps.items()
    guard topics.isEmpty, let first = items.first, let last = items.last else { return }
    let now = Date()
    let rawTitle = deps.tasks().first?.title ?? (first.text.isEmpty ? "工作会话" : String(first.text.prefix(16)))
    let topic = TopicRecord(id: "tp_" + UUID().uuidString.prefix(8), title: rawTitle,
                            summary: "包含 \(items.count) 条交互记录与 \(deps.tasks().count) 项任务。",
                            ranges: [TopicRange(startID: first.id, endID: last.id)],
                            createdAt: now, updatedAt: now)
    topics = [topic]
    var assigned: [String: String?] = [:]
    for task in deps.tasks() where task.topicID == nil {
      assigned[task.id] = topic.id
    }
    deps.applyAssignments(.init(tasks: assigned, outputs: [:]))
    deps.persist("保存话题") {
      try store.applyTopicSnapshot(topics: [topic], taskTopics: assigned, outputTopics: [:])
    }
  }

  /// 合并 + 归属都走 TopicMemory 的纯函数；这里只负责落库和刷新。
  private func applyOrganized(_ newTopics: [TopicRecord], draftByTitle: [String: TopicDraft], now: Date) {
    defer { busy = false }
    // 模型明确说「不值得分组」：保留现有话题，不写库。
    guard !newTopics.isEmpty else {
      deps.briefDirty()
      return
    }
    let merged = TopicMemory.mergeTopics(existing: topics, drafts: newTopics, now: now)

    var namedTasks: [String: String] = [:]
    var namedOutputs: [String: String] = [:]
    for topic in merged where !topic.isArchived {
      guard let draft = draftByTitle[topic.title] else { continue }
      for id in draft.taskIDs ?? [] { namedTasks[id] = topic.id }
      for id in draft.outputIDs ?? [] { namedOutputs[id] = topic.id }
    }

    let assignment = TopicMemory.assignments(
      tasks: deps.tasks(), outputs: deps.outputs(),
      namedTasks: namedTasks, namedOutputs: namedOutputs,
      validTopicIDs: Set(merged.map { $0.id })
    )

    topics = merged
    deps.applyAssignments(assignment)
    // 快照和归属一次提交：中途失败不会留下指向已删话题的 topicID。
    deps.persist("保存话题") {
      try store.applyTopicSnapshot(topics: merged,
                                   taskTopics: assignment.tasks,
                                   outputTopics: assignment.outputs)
    }
    deps.briefDirty()
  }

  private func markOrganized() {
    if let id = deps.items().last?.id {
      UserDefaults.standard.set(id, forKey: Self.organizedItemIDKey)
    }
  }

  /// 上次整理之后又攒了 8 条、或者还没有话题，才自动整理一次。
  func organizeIfNeeded() {
    let items = deps.items()
    guard !busy, items.count >= 8 else { return }
    let watermark = UserDefaults.standard.string(forKey: Self.organizedItemIDKey)
    let newCount: Int
    if let watermark, let index = items.firstIndex(where: { $0.id == watermark }) {
      newCount = items.count - 1 - index
    } else {
      newCount = items.count
    }
    guard newCount >= 8 || topics.isEmpty else { return }
    organize(silent: true)
  }

  /// 把话题区间解析成当前 items 的下标范围。端点找不到（消息被清过）就跳过这一段。
  func indexRange(for range: TopicRange) -> ClosedRange<Int>? {
    let items = deps.items()
    guard let start = items.firstIndex(where: { $0.id == range.startID }),
          let end = items.firstIndex(where: { $0.id == range.endID }),
          start <= end else { return nil }
    return start...end
  }

  /// 新任务挂到「覆盖最新一条消息」的话题；没有就不挂。
  func topicIDForLatestConversation() -> String? {
    let items = deps.items()
    guard !items.isEmpty else { return nil }
    let lastIndex = items.count - 1
    return topics.first { topic in
      topic.ranges.contains { range in
        guard let span = indexRange(for: range) else { return false }
        return span.contains(lastIndex)
      }
    }?.id
  }

  func toggleArchive(_ id: String) {
    guard let index = topics.firstIndex(where: { $0.id == id }) else { return }
    topics[index].isArchived.toggle()
    topics[index].updatedAt = Date()
    do {
      try store.updateTopic(topics[index])
    } catch {
      topics[index].isArchived.toggle()
      self.error = "没能保存归档状态，请再试一次。"
    }
  }

  func compact(_ id: String) {
    guard !busy else { return }
    guard let index = topics.firstIndex(where: { $0.id == id }) else {
      error = "这个话题已经不在列表里，可能刚被重新整理过。"
      return
    }
    let target = topics[index]
    var topicMessages: [TimelineItem] = []
    for range in target.ranges {
      guard let span = indexRange(for: range) else { continue }
      let items = deps.items()
      topicMessages.append(contentsOf: items[span])
    }
    let relatedTasks = deps.tasks().filter { $0.topicID == target.id }
    guard !topicMessages.isEmpty || !relatedTasks.isEmpty else {
      error = "这个话题还没有能精炼的内容。"
      return
    }

    busy = true
    error = nil
    let content = TopicMemory.compactContent(title: target.title, messages: topicMessages, tasks: relatedTasks)

    if deps.settings().offline {
      saveCompactedSummary(
        TopicMemory.offlineSummary(title: target.title, messages: topicMessages, tasks: relatedTasks),
        id: id
      )
      busy = false
      return
    }

    let provider: Provider
    do {
      provider = try deps.provider()
    } catch {
      self.error = ErrorCopy.userFacing(error)
      busy = false
      return
    }

    let prompt = TopicMemory.compactPrompt(title: target.title, content: content)
    Task.detached(priority: .userInitiated) {
      do {
        let reply = try await provider.complete(
          messages: [.system("你是长期记忆整理器：只记录可复用的事实，不编造。"), .user(text: prompt, images: [])],
          onTextDelta: { _ in },
          onReasoningDelta: nil,
          onNotice: nil
        )
        let summary = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
          if summary.isEmpty {
            self.error = "模型没有返回摘要，原记忆已保留。"
          } else {
            self.saveCompactedSummary(summary, id: id)
          }
          self.busy = false
        }
      } catch {
        Task { @MainActor in
          self.error = ErrorCopy.userFacing(error)
          self.busy = false
        }
      }
    }
  }

  private func saveCompactedSummary(_ summary: String, id: String) {
    guard let index = topics.firstIndex(where: { $0.id == id }) else { return }
    topics[index].compactedSummary = summary
    topics[index].updatedAt = Date()
    deps.persist("保存话题") { try store.updateTopic(topics[index]) }
  }
}
