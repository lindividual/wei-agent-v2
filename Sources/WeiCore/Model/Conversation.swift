import AgentCore
import Foundation
import Observation
import os

/// 对话中心：时间线 items、前台对话队列、流式渲染、工具调用分发。
/// 从 WeiModel 拆出 —— 它拥有 items/chatQueue/chatBusy，
/// 任务派发/取消/插话、话题记忆锚点、自动整理触发都走 Deps 闭包。
@MainActor
@Observable
final class Conversation {
  struct Deps {
    var settings: @MainActor () -> WeiSettings = { WeiSettings() }
    var chatProvider: @MainActor (_ tools: [[String: Any]], _ prompt: String) throws -> Provider = { _, _ in throw WeiError.setupIncomplete }
    var tasks: @MainActor () -> [TaskRecord] = { [] }
    var topics: @MainActor () -> [TopicRecord] = { [] }
    /// 建任务并返回 (task, card)；card 由这里 append 进 items。
    var enqueueTask: @MainActor (_ title: String, _ brief: String, _ context: String?, _ now: Date) -> (task: TaskRecord, card: TimelineItem) = { _, _, _, _ in fatalError("enqueueTask not wired") }
    var cancelTask: @MainActor (String) -> Void = { _ in }
    var steerTask: @MainActor (String, String) -> Void = { _, _ in }
    var organizeIfNeeded: @MainActor () -> Void = {}
    /// 与当前提问相关的记忆页正文（WikiCenter.relevantSection）。
    var relevantMemories: @MainActor (_ query: String) -> String = { _ in "" }
    /// 记忆库目录（WikiCenter.indexSection）。
    var wikiIndex: @MainActor () -> String = { "" }
    var persist: @MainActor (String, () throws -> Void) -> Void = { _, _ in }
  }

  private(set) var items: [TimelineItem] = []
  private(set) var chatBusy = false

  @ObservationIgnored private var chatQueue: [ChatJob] = []
  @ObservationIgnored private let store: SQLiteStore
  @ObservationIgnored private let log = Logger(subsystem: "dev.wei.app", category: "conversation")
  @ObservationIgnored var deps = Deps()

  private struct ChatJob: Sendable {
    let itemID: String
    let text: String
    let history: [ChatMessage]
  }

  init(store: SQLiteStore) {
    self.store = store
  }

  /// 启动装载：上次退出时正在等回复的空 assistant 占位不恢复。
  func load(_ loaded: [TimelineItem]) {
    items = loaded.filter { !($0.kind == .assistant && $0.text.isEmpty) }
  }

  // MARK: - 发送

  /// 默认是「说一句」；只有明确作为任务时才派活。
  func dispatchChat(_ text: String, context: String?) {
    // 长期记忆不放这里：伪造的 user/assistant 轮会被模型当成真实对话。
    // 它走 makeChatSystemPrompt 的 system prompt，并标注「可能过时」。
    let history = ContextAssembler.recentMessages(items: items, tasks: deps.tasks())
    let now = Date()
    let userItem = TimelineItem(id: UUID().uuidString, kind: .user, text: text,
                                taskID: nil, date: now, context: context)
    let assistantID = UUID().uuidString
    let assistantItem = TimelineItem(id: assistantID, kind: .assistant, text: "",
                                     taskID: nil, date: now, context: context)
    items.append(userItem)
    items.append(assistantItem)
    deps.persist("保存消息") { try store.appendExchange(user: userItem, assistant: assistantItem) }
    chatQueue.append(ChatJob(itemID: assistantID, text: text, history: history))
    startNextChat()
  }

  func dispatchTask(_ text: String, context: String?) {
    let now = Date()
    let userItem = TimelineItem(id: UUID().uuidString, kind: .user, text: text,
                                taskID: nil, date: now, context: context)
    items.append(userItem)
    deps.persist("保存消息") { try store.insertItem(userItem) }

    let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    let title = firstLine.count > 26 ? String(firstLine.prefix(26)) + "…" : firstLine

    _ = enqueueTask(title: title, brief: text, context: context, now: now)
  }

  /// 建任务 + 把卡片 item 落到时间线。dispatchTask 与 finishChat 的 dispatch_task 共用。
  @discardableResult
  private func enqueueTask(title: String, brief: String, context: String?, now: Date = Date()) -> TaskRecord {
    let result = deps.enqueueTask(title, brief, context, now)
    items.append(result.card)
    return result.task
  }

  // MARK: - 前台对话

  /// 前台可本地执行的工具：只读检索和记忆写入，不需要模型再跑一轮确认。
  /// dispatch/cancel/steer 仍是「动作工具」，走 finishChat 的分支处理。
  private nonisolated static func isLocalTool(_ name: String) -> Bool {
    name == "search_history" || name == "remember" || name == "web_search" || name == "fetch_url"
  }

  /// 本地工具的执行结果。store 自带锁，可以在后台线程直接调。
  private nonisolated func executeLocalTool(_ request: PrimitiveRequest) -> String {
    guard let data = request.arguments.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return "工具参数不是合法 JSON。"
    }
    switch request.name {
    case "search_history":
      let query = (json["query"] as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !query.isEmpty else { return "检索词是空的。" }
      do {
        return ContextAssembler.formatSearchResults(try store.search(query, limit: 8))
      } catch {
        return "搜索暂时不可用：" + String(describing: error)
      }
    case "web_search":
      let query = (json["query"] as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !query.isEmpty else { return "检索词是空的。" }
      do {
        return try WebTools.search(query: query, limit: 5)
      } catch {
        return "联网搜索失败：" + String(describing: error)
      }
    case "fetch_url":
      let url = (json["url"] as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !url.isEmpty else { return "链接是空的。" }
      do {
        return try WebTools.fetch(url: url)
      } catch {
        return "抓取网页失败：" + String(describing: error)
      }
    case "remember":
      let text = (json["text"] as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return "要记住的内容是空的。" }
      // 记忆失败不该打断对话：写库失败只回一句说明，不往上抛。
      do {
        _ = try store.addMemory(text: text, source: "user")
        return "已记住。"
      } catch {
        return "没能保存这条记忆：" + String(describing: error)
      }
    default:
      return "未知工具：" + request.name
    }
  }

  private func startNextChat() {
    guard !chatBusy, !chatQueue.isEmpty else { return }
    let job = chatQueue.removeFirst()
    chatBusy = true

    let provider: Provider
    do {
      provider = try deps.chatProvider(ForegroundTools.schemas, job.text)
    } catch {
      log.error("chat provider setup failed: \(String(describing: error), privacy: .public)")
      finishChat(job.itemID, error: ErrorCopy.userFacing(error))
      return
    }

    let prompt = makeChatSystemPrompt()
    let snapshot = contextMessage(query: job.text)
    let itemContext = items.first(where: { $0.id == job.itemID })?.context

    Task.detached(priority: .userInitiated) {
      await self.runChat(job: job, provider: provider, prompt: prompt,
                         contextSnapshot: snapshot, itemContext: itemContext)
    }
  }

  /// 前台对话循环：模型可以先用本地工具（查历史/记东西）再回答，
  /// 最多 4 轮；出现动作工具（派任务/取消/插话）或没有工具调用时收尾。
  /// 整个循环在后台线程跑 —— provider.complete 是同步阻塞的，不能进主线程。
  private nonisolated func runChat(job: ChatJob, provider: Provider, prompt: String,
                                   contextSnapshot: String, itemContext: String?) async {
    var messages: [ChatMessage] = [.system(prompt)]
    messages.append(contentsOf: job.history)
    if !contextSnapshot.isEmpty {
      messages.append(.user(text: contextSnapshot, images: []))
    }
    messages.append(.user(text: job.text, images: []))

    var finalReply: ModelReply?
    var failure: Error?
    let maxRounds = 4

    for round in 0..<maxRounds {
      // 新一轮开始清掉上一轮的「让我查一下」式过渡文本，只留最终回答的流式显示。
      if round > 0 {
        await MainActor.run { self.resetChatStream(job.itemID) }
      }
      do {
        let reply = try await provider.complete(
          messages: messages,
          onTextDelta: { piece in
            Task { @MainActor in self.appendChatDelta(job.itemID, piece) }
          },
          onReasoningDelta: nil,
          onNotice: nil
        )

        let local = reply.requests.filter { Self.isLocalTool($0.name) }
        let actions = reply.requests.filter { !Self.isLocalTool($0.name) }

        // 只有本地工具且还有轮次：执行后把结果喂回去继续。
        if !local.isEmpty && actions.isEmpty && round < maxRounds - 1 {
          let calls = reply.requests.map {
            ChatMessage.ToolCall(id: $0.id, name: $0.name, arguments: $0.arguments)
          }
          messages.append(.assistant(text: reply.text, toolCalls: calls))
          for request in local {
            let result = executeLocalTool(request)
            messages.append(.tool(id: request.id, content: result))
          }
          continue
        }

        // 收尾轮：本地工具照样执行（remember 的副作用要生效），
        // 但结果不再喂回 —— 动作工具由 finishChat 处理。
        for request in local {
          _ = executeLocalTool(request)
        }
        finalReply = reply
        break
      } catch {
        failure = error
        break
      }
    }

    if let failure {
      await MainActor.run {
        self.log.error("chat failed: \(String(describing: failure), privacy: .public)")
        self.finishChat(job.itemID, context: itemContext, error: ErrorCopy.userFacing(failure))
      }
    } else {
      await MainActor.run {
        self.finishChat(job.itemID, reply: finalReply, context: itemContext)
      }
    }
  }

  /// 新一轮对话开始前清空流式文本：多轮工具调用时只显示最后一轮的正文。
  @MainActor private func resetChatStream(_ id: String) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    items[index].text = ""
  }

  private func appendChatDelta(_ id: String, _ piece: String) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    items[index].text += piece
  }

  private func finishChat(_ id: String, reply: ModelReply? = nil, context: String? = nil, error: String? = nil) {
    if let index = items.firstIndex(where: { $0.id == id }) {
      if let error {
        items[index].text = "出错了：" + error
      } else if let reply {
        var text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        for request in reply.requests {
          switch request.name {
          case "dispatch_task":
            let json = toolArguments(request)
            let brief = (json["brief"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawTitle = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? (brief.split(whereSeparator: \.isNewline).first.map(String.init) ?? "新任务") : rawTitle
            let safeTitle = title.count > 26 ? String(title.prefix(26)) + "…" : title
            _ = enqueueTask(title: safeTitle, brief: brief.isEmpty ? safeTitle : brief, context: context)
            if text.isEmpty {
              text = "已在后台为你创建任务「" + safeTitle + "」，开始处理。"
            }
          case "cancel_task":
            let json = toolArguments(request)
            let taskID = json["task_id"] as? String ?? ""
            if let task = findActiveTask(taskID: taskID) {
              deps.cancelTask(task.id)
              if text.isEmpty {
                text = "已取消任务「" + task.title + "」。"
              }
            } else if text.isEmpty {
              text = "现在没有在跑或排队的任务，没有什么可取消。"
            }
          case "steer_task":
            let json = toolArguments(request)
            let taskID = json["task_id"] as? String ?? ""
            let message = (json["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if message.isEmpty {
              if text.isEmpty { text = "补充说明是空的，没有转达。" }
            } else if let task = findActiveTask(taskID: taskID) {
              deps.steerTask(task.id, message)
              if text.isEmpty {
                text = "已向任务「" + task.title + "」转达补充说明：\(message)"
              }
            } else if text.isEmpty {
              text = "没找到正在执行的任务，插话没有送达。任务可能已经结束了。"
            }
          default:
            break
          }
        }
        items[index].text = text.isEmpty ? "（没有返回文本）" : text
      }
    }
    if let item = items.first(where: { $0.id == id }) {
      deps.persist("保存消息") { try store.updateItemText(id: item.id, text: item.text) }
    }
    chatBusy = false
    startNextChat()
    deps.organizeIfNeeded()
  }

  /// 模型给的工具参数是 JSON；解析失败时当空参数处理，但要留痕 ——
  /// 否则「取消/插话没生效」在日志里完全没有线索。
  private func toolArguments(_ request: PrimitiveRequest) -> [String: Any] {
    guard let data = request.arguments.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      log.error("tool \(request.name, privacy: .public) arguments are not valid JSON: \(request.arguments.prefix(160), privacy: .private)")
      return [:]
    }
    return json
  }

  private func findActiveTask(taskID: String) -> TaskRecord? {
    TaskTargeting.activeTask(in: deps.tasks(), matching: taskID)
  }

  /// 静态部分：角色 + 职责。一个会话期间逐字节不变 —— 前缀缓存纪律与任务循环一致：
  /// 任务列表/记忆锚点/记忆库这些会变的，全部走尾部上下文消息（见 contextMessage）。
  private func makeChatSystemPrompt() -> String {
    """
    你是 Wei，一个会自己整理工作台、调度任务与上下文的助理。

    每条用户消息前你会收到一条「上下文」消息：当前任务列表、记忆锚点、记忆库目录与相关记忆。它是每轮重算的快照，以最新一条为准。

    职责：
    1. 普通问答、简短解释、日常交流：直接回答；答案依赖最新或不确定的单点事实时，可用 web_search / fetch_url 联网核实。
    2. 需要实际动手、耗时、多来源整理、批量抓取，或涉及工作台文件读写/比对/汇总/产出的工作：调用 dispatch_task 工具派发后台任务，并在回复中告知用户。
    3. 如果用户要求停止或取消某个正在跑的任务：调用 cancel_task 工具。
    4. 如果用户对正在执行的任务补充细节、修改要求或追加指令：调用 steer_task 工具向该任务插话。
    5. 用户问「之前说过什么」「那个任务怎么样了」这类要翻历史的问题：先用 search_history 查，再回答；查不到就如实说。
    6. 用户明确要求记住某件事（偏好、约定、决定、待办）：用 remember 记一条，不要复述确认过程。
    7. 前台可以联网核实少量事实；不要在有联网工具时回答「无法联网」。是否派任务按工作量、来源数量与是否需要产出判断。
    8. 简洁，先结论后依据；主动语态，不要客套。
    """
  }

  /// 易变快照：任务列表 + 记忆锚点 + 记忆库。作为独立 user 消息放在用户新消息前面，
  /// 不进 system prompt —— 它每轮都可能变，进 system 等于每轮作废全部前缀缓存。
  private func contextMessage(query: String) -> String {
    let active = deps.tasks().filter { $0.status == .running || $0.status == .queued }
    var parts: [String] = []
    if !active.isEmpty {
      let lines = active.map { "- ID: \($0.id) · 标题：\($0.title)（\($0.status.label)）" }
      parts.append("当前正在排队或执行的后台任务：\n" + lines.joined(separator: "\n"))
    }
    let memory = TopicMemory.memoryAnchor(topics: deps.topics(), items: items)
    if !memory.isEmpty { parts.append(memory) }
    let wikiIndex = deps.wikiIndex()
    if !wikiIndex.isEmpty { parts.append(wikiIndex) }
    let relevant = query.isEmpty ? "" : deps.relevantMemories(query)
    if !relevant.isEmpty { parts.append(relevant) }
    if parts.isEmpty { return "" }
    return "[上下文]\n" + parts.joined(separator: "\n\n")
  }

  /// 最近对话摘要，给任务 runner 注入上下文。TaskBoard 经 Deps 调用。
  /// 窗口规则在 ContextAssembler —— 前台历史和任务看到的是同一份口径。
  func recentConversation() -> String {
    ContextAssembler.conversationDigest(items: items)
  }
}
