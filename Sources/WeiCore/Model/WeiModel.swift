import AgentCore
import Foundation
import Observation

// MARK: - 数据

enum TaskStatus: String, Codable, Sendable {
  case queued, running, done, failed, cancelled

  var label: String {
    switch self {
    case .queued: return "排队"
    case .running: return "运行中"
    case .done: return "完成"
    case .failed: return "失败"
    case .cancelled: return "已取消"
    }
  }
}

struct TaskRecord: Identifiable, Codable, Sendable {
  let id: String
  let title: String
  var brief: String
  var status: TaskStatus
  var text: String
  var steps: [String]
  var error: String?
  let folderPath: String
  let createdAt: Date
  var startedAt: Date?
  var finishedAt: Date?
  var topicID: String? = nil
}

struct TopicRange: Codable, Hashable, Sendable {
  var start: Int
  var end: Int
}

struct TopicRecord: Identifiable, Codable, Sendable {
  let id: String
  var title: String
  var summary: String
  var ranges: [TopicRange]
  let createdAt: Date
  var updatedAt: Date
}

struct TimelineItem: Identifiable, Codable, Sendable {
  enum Kind: String, Codable, Sendable { case user, assistant, task }
  let id: String
  let kind: Kind
  var text: String
  let taskID: String?
  let date: Date
  var context: String? = nil
}

struct OutputRecord: Identifiable, Codable, Sendable {
  let id: String
  let taskID: String
  var topicID: String?
  var title: String
  let path: String
  let kind: String
  let createdAt: Date
}

struct WeiSettings: Codable, Sendable {
  var endpoint: String
  var model: String
  var offline: Bool

  init(endpoint: String = OpenAICompatProvider.Config.defaultEndpoint,
       model: String = OpenAICompatProvider.Config.defaultModel,
       offline: Bool = false) {
    self.endpoint = endpoint
    self.model = model
    self.offline = offline
  }
}

enum WeiError: Error, CustomStringConvertible {
  case missingKey
  case badEndpoint(String)
  case emptyModel
  case setupIncomplete

  var description: String {
    switch self {
    case .missingKey: return "还没有填 API key。点右上角设置填一个，或切到示例模式。"
    case let .badEndpoint(value): return "服务地址不可用：" + value
    case .emptyModel: return "模型名不能为空。"
    case .setupIncomplete: return "先完成设置，再开始。"
    }
  }
}

// MARK: - 模型

@MainActor
@Observable
final class WeiModel {
  private(set) var settings: WeiSettings
  private(set) var setupComplete: Bool
  var items: [TimelineItem] = []
  var tasks: [TaskRecord] = []
  var topics: [TopicRecord] = []
  var outputs: [OutputRecord] = []
  var deskEntries: [DeskEntry] = []
  var draft: String = ""
  var statusLine: String = ""
  var pendingContext: String? = nil

  @ObservationIgnored private let desk: Desk
  @ObservationIgnored private let credentials: CredentialStore
  @ObservationIgnored private let runtimeRoot: URL
  /// 任务、对话、步骤、工作集的权威存储（SQLite）。
  @ObservationIgnored private let store: SQLiteStore
  @ObservationIgnored private var queue: [String] = []
  @ObservationIgnored private var runners: [String: TaskRunner] = [:]
  @ObservationIgnored private var chatQueue: [ChatJob] = []
  private(set) var chatBusy = false
  private(set) var briefCells: [BriefDocumentCell] = BriefEngine.defaultCells
  private(set) var briefBusy = false
  private(set) var briefError: String?
  @ObservationIgnored private var briefJobTask: Task<Void, Never>?
  @ObservationIgnored private var windowReady = false
  private(set) var topicsBusy = false
  private(set) var topicsError: String?
  private(set) var briefGeneratedAt: Date?
  @ObservationIgnored private let maxConcurrent = 3
  @ObservationIgnored private let settingsKey = "wei.mvp.settings"
  @ObservationIgnored private let briefCellsKey = "wei.mvp.brief.cells"
  @ObservationIgnored private let legacyBriefCodeKey = "wei.mvp.brief.code"

  private struct ChatJob: Sendable {
    let itemID: String
    let text: String
    let history: [ChatMessage]
  }

  var runningCount: Int {
    tasks.filter { $0.status == .running }.count
  }

  var queuedCount: Int {
    tasks.filter { $0.status == .queued }.count
  }

  init() {
    LegacySettings.migrateIfNeeded()
    let support = Self.makeAppSupport()
    runtimeRoot = support
    credentials = CredentialStore(runtimeRoot: support)
    // 正常落在 Application Support；目录不可写时退回临时库，至少让 App 能起来（数据不持久）。
    if let opened = try? SQLiteStore(path: support.appendingPathComponent("wei.sqlite3")) {
      store = opened
    } else {
      let fallback = FileManager.default.temporaryDirectory
        .appendingPathComponent("wei-mvp-fallback.sqlite3")
      store = try! SQLiteStore(path: fallback)
    }

    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let deskRoot = documents.appendingPathComponent("Wei", isDirectory: true)
    do {
      desk = try Desk(root: deskRoot)
    } catch {
      // Documents 不可写时退回 Application Support，保证 app 能起来。
      desk = try! Desk(root: support.appendingPathComponent("Desk", isDirectory: true))
    }

    var loaded = Self.loadSettings()
    let demo = ProcessInfo.processInfo.arguments.contains("--demo")
    if demo { loaded.offline = true }
    settings = loaded

    let key = (try? credentials.resolve()) ?? nil
    setupComplete = loaded.offline || (key?.isEmpty == false)

    // 先把上次没跑完的任务标失败，再读，内存里就是最终状态。
    try? store.markUnfinishedFailed()
    loadState()
    statusLine = loaded.offline ? "示例模式 · 不发网络请求" : "模型：" + loaded.model
    if let data = UserDefaults.standard.data(forKey: briefCellsKey),
       let saved = try? JSONDecoder().decode([BriefDocumentCell].self, from: data),
       !saved.isEmpty {
      briefCells = saved
    } else if let legacy = UserDefaults.standard.string(forKey: legacyBriefCodeKey), !legacy.isEmpty {
      briefCells = [BriefDocumentCell(id: "main", title: "概览", code: legacy)]
    }

    if ProcessInfo.processInfo.arguments.contains("--demo-task") {
      draft = "下周去上海出差三天，周三见客户，周四回。帮我把行程和要带的东西理一下。"
      send(asTask: true)
    }
    if ProcessInfo.processInfo.arguments.contains("--demo-chat") {
      draft = "你好，先用一句话介绍一下你自己，不用派任务。"
      send(asTask: false)
    }
    if ProcessInfo.processInfo.arguments.contains("--demo-chat-dispatch") {
      draft = "帮我把三年期的合同报价对比一下，给一个建议。"
      send(asTask: false)
    }
    if ProcessInfo.processInfo.arguments.contains("--demo-mixed") {
      draft = "你好，先简单介绍一下你能做什么。"
      send(asTask: false)
      draft = "把三年期的合同报价对比一下，给一个建议。"
      send(asTask: true)
    }
    if ProcessInfo.processInfo.arguments.contains("--demo-multi") {
      let prompts = [
        "把三年期的合同报价对比一下，给一个建议。",
        "整理 9 月的报销发票，看看还缺哪几张。",
        "把周五评审的议程排一下，四个人。"
      ]
      for prompt in prompts {
        draft = prompt
        send(asTask: true)
      }
    }
  }

  // MARK: - 设置

  func completeSetup(endpoint: String, model: String, key: String, offline: Bool) throws {
    let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw WeiError.emptyModel }
    if !offline {
      guard OpenAICompatProvider.Config.isUsableAddress(address) else {
        throw WeiError.badEndpoint(address)
      }
      let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedKey.isEmpty else { throw WeiError.missingKey }
      try credentials.save(trimmedKey)
    }
    settings = WeiSettings(endpoint: address, model: name, offline: offline)
    Self.saveSettings(settings)
    setupComplete = true
    statusLine = offline ? "示例模式 · 不发网络请求" : "模型：" + name
  }

  func updateSettings(endpoint: String, model: String, key: String, offline: Bool) throws {
    try completeSetup(endpoint: endpoint, model: model, key: key, offline: offline)
  }

  func currentKey() -> String {
    (try? credentials.load()) ?? ""
  }

  // MARK: - 对话

  /// 默认是「说一句」；只有明确作为任务时才派活。
  func send(asTask: Bool = false) {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, setupComplete else { return }
    draft = ""
    let context = pendingContext
    pendingContext = nil
    if asTask {
      dispatchTask(text, context: context)
    } else {
      dispatchChat(text, context: context)
    }
  }

  private func dispatchChat(_ text: String, context: String?) {
    let history = chatHistory()
    let now = Date()
    let userItem = TimelineItem(id: UUID().uuidString, kind: .user, text: text,
                                taskID: nil, date: now, context: context)
    let assistantID = UUID().uuidString
    let assistantItem = TimelineItem(id: assistantID, kind: .assistant, text: "",
                                     taskID: nil, date: now, context: context)
    items.append(userItem)
    items.append(assistantItem)
    try? store.insertItem(userItem)
    try? store.insertItem(assistantItem)
    chatQueue.append(ChatJob(itemID: assistantID, text: text, history: history))
    startNextChat()
  }

  private func dispatchTask(_ text: String, context: String?) {
    let now = Date()
    let userItem = TimelineItem(id: UUID().uuidString, kind: .user, text: text,
                                taskID: nil, date: now, context: context)
    items.append(userItem)
    try? store.insertItem(userItem)

    let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    let title = firstLine.count > 26 ? String(firstLine.prefix(26)) + "…" : firstLine

    _ = createAndEnqueueTask(title: title, brief: text, context: context, now: now)
  }

  @discardableResult
  private func createAndEnqueueTask(title: String, brief: String, context: String?, now: Date = Date()) -> TaskRecord {
    let id = "t_" + String(Int(now.timeIntervalSince1970)) + "_" + UUID().uuidString.prefix(6)
    let task = TaskRecord(id: String(id), title: title, brief: brief, status: .queued,
                          text: "", steps: [], error: nil,
                          folderPath: desk.taskFolder(String(id)).path,
                          createdAt: now, startedAt: nil, finishedAt: nil,
                          topicID: topicIDForLatestConversation())
    try? desk.writeBrief(String(id), "# " + title + "\n\n" + brief)
    tasks.append(task)
    try? store.insertTask(task)
    queue.append(task.id)
    let card = TimelineItem(id: UUID().uuidString, kind: .task, text: title,
                            taskID: task.id, date: now, context: context)
    items.append(card)
    try? store.insertItem(card)

    pump()
    return task
  }

  // MARK: - 前台对话

  private func chatHistory(limit: Int = 12) -> [ChatMessage] {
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
        if let task = task(item.taskID), task.status == .done, !task.text.isEmpty {
          result.append(.assistant(text: "[任务：" + task.title + "]\n" + task.text,
                                   toolCalls: []))
        }
      }
    }
    return result
  }

  private func startNextChat() {
    guard !chatBusy, !chatQueue.isEmpty else { return }
    let job = chatQueue.removeFirst()
    chatBusy = true

    let provider: Provider
    do {
      provider = try makeChatProvider(tools: ForegroundTools.schemas, prompt: job.text)
    } catch {
      finishChat(job.itemID, error: String(describing: error))
      return
    }

    let prompt = makeChatSystemPrompt()
    let itemContext = items.first(where: { $0.id == job.itemID })?.context

    Task.detached(priority: .userInitiated) {
      var messages: [ChatMessage] = [.system(prompt)]
      messages.append(contentsOf: job.history)
      messages.append(.user(text: job.text, images: []))
      do {
        let reply = try provider.complete(
          messages: messages,
          onTextDelta: { piece in
            Task { @MainActor in self.appendChatDelta(job.itemID, piece) }
          },
          onReasoningDelta: nil,
          onNotice: nil
        )
        Task { @MainActor in self.finishChat(job.itemID, reply: reply, context: itemContext) }
      } catch {
        Task { @MainActor in self.finishChat(job.itemID, error: String(describing: error)) }
      }
    }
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
            let json = (try? JSONSerialization.jsonObject(with: Data(request.arguments.utf8))) as? [String: Any] ?? [:]
            let brief = (json["brief"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawTitle = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? (brief.split(whereSeparator: \.isNewline).first.map(String.init) ?? "新任务") : rawTitle
            let safeTitle = title.count > 26 ? String(title.prefix(26)) + "…" : title
            _ = createAndEnqueueTask(title: safeTitle, brief: brief.isEmpty ? safeTitle : brief, context: context)
            if text.isEmpty {
              text = "已在后台为你创建任务「" + safeTitle + "」，开始处理。"
            }
          case "cancel_task":
            let json = (try? JSONSerialization.jsonObject(with: Data(request.arguments.utf8))) as? [String: Any] ?? [:]
            let taskID = json["task_id"] as? String ?? ""
            if let task = findTaskToCancel(taskID: taskID) {
              cancel(task.id)
              if text.isEmpty {
                text = "已取消任务「" + task.title + "」。"
              }
            }
          case "steer_task":
            let json = (try? JSONSerialization.jsonObject(with: Data(request.arguments.utf8))) as? [String: Any] ?? [:]
            let taskID = json["task_id"] as? String ?? ""
            let message = (json["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !message.isEmpty, let task = findTaskToCancel(taskID: taskID) {
              steer(taskID: task.id, message: message)
              if text.isEmpty {
                text = "已向任务「" + task.title + "」转达补充说明：\(message)"
              }
            }
          default:
            break
          }
        }
        items[index].text = text.isEmpty ? "（没有返回文本）" : text
      }
    }
    if let item = items.first(where: { $0.id == id }) {
      try? store.updateItemText(id: item.id, text: item.text)
    }
    chatBusy = false
    startNextChat()
  }

  private func findTaskToCancel(taskID: String) -> TaskRecord? {
    let active = tasks.filter { $0.status == .running || $0.status == .queued }
    guard !active.isEmpty else { return nil }
    if !taskID.isEmpty {
      if let exact = active.first(where: { $0.id == taskID }) {
        return exact
      }
      if let match = active.last(where: { $0.title.contains(taskID) || taskID.contains($0.title) }) {
        return match
      }
    }
    return active.last
  }

  private func makeChatSystemPrompt() -> String {
    let active = tasks.filter { $0.status == .running || $0.status == .queued }
    var taskSection = ""
    if !active.isEmpty {
      let lines = active.map { "- ID: \($0.id) · 标题：\($0.title)（\($0.status.label)）" }
      taskSection = "\n当前正在排队或执行的后台任务：\n" + lines.joined(separator: "\n") + "\n"
    }
    return """
    你是 Wei，一个会自己整理工作台、调度任务与上下文的助理。
    \(taskSection)
    职责：
    1. 普通问答、简短解释、日常交流：直接回答，不要调用任何工具。
    2. 需要实际动手、耗时、涉及工作台文件读写/比对/汇总/产出的工作：调用 dispatch_task 工具派发后台任务，并在回复中告知用户。
    3. 如果用户要求停止或取消某个正在跑的任务：调用 cancel_task 工具。
    4. 如果用户对正在执行的任务补充细节、修改要求或追加指令：调用 steer_task 工具向该任务插话。
    5. 简洁，先结论后依据；主动语态，不要客套。
    """
  }

  func cancel(_ taskID: String) {
    if let index = tasks.firstIndex(where: { $0.id == taskID }) {
      if tasks[index].status == .queued {
        queue.removeAll { $0 == taskID }
        tasks[index].status = .cancelled
        tasks[index].finishedAt = Date()
        tasks[index].error = "已取消"
        try? store.updateTask(tasks[index])
        pump()
        return
      }
      if tasks[index].status == .running {
        runners[taskID]?.cancel()
        tasks[index].steps.append("正在取消…")
      }
    }
  }

  func steer(taskID: String, message: String) {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if let runner = runners[taskID] {
      runner.steer(trimmed)
      if let index = tasks.firstIndex(where: { $0.id == taskID }) {
        let stepLine = "插话：" + (trimmed.count > 30 ? String(trimmed.prefix(30)) + "…" : trimmed)
        tasks[index].steps.append(stepLine)
        try? store.appendStep(taskID: taskID, line: stepLine)
      }
    } else if let index = tasks.firstIndex(where: { $0.id == taskID }), tasks[index].status == .queued {
      tasks[index].brief += "\n\n[用户补充要求] " + trimmed
      let stepLine = "插话：" + (trimmed.count > 30 ? String(trimmed.prefix(30)) + "…" : trimmed)
      tasks[index].steps.append(stepLine)
      try? store.updateTask(tasks[index])
      try? store.appendStep(taskID: taskID, line: stepLine)
      try? desk.writeBrief(taskID, "# " + tasks[index].title + "\n\n" + tasks[index].brief)
    }
  }

  func task(_ id: String?) -> TaskRecord? {
    guard let id else { return nil }
    return tasks.first { $0.id == id }
  }

  func reveal(_ taskID: String) {
    guard let task = task(taskID) else { return }
    desk.reveal(URL(fileURLWithPath: task.folderPath))
  }

  func openDesk() {
    desk.reveal(desk.root)
  }

  /// 窗口出现前不要动 @Observable 的桌面列表；否则会卡在 SwiftUI 的 AttributeGraph 更新循环里。
  func markWindowReady() {
    guard !windowReady else { return }
    windowReady = true
    refreshDesk()
  }

  func refreshDesk() {
    guard windowReady else { return }
    deskEntries = desk.tree()
  }

  func revealDeskEntry(_ entry: DeskEntry) {
    let url = desk.tasksRoot.appendingPathComponent(entry.relativePath)
    desk.reveal(url)
  }

  /// 给产出预览读一个文件。entry 来自 desk.tree()，relativePath 形如 <taskID>/RESULT.md；
  /// 路径安全仍由 Desk.resolve 守（绝对路径、越界、软链一律拒绝）。
  func readDeskFile(_ entry: DeskEntry) -> String? {
    guard !entry.isDirectory else { return nil }
    let parts = entry.relativePath.split(separator: "/", maxSplits: 1,
                                         omittingEmptySubsequences: true)
    guard parts.count == 2 else { return nil }
    return try? desk.read(taskID: String(parts[0]), path: String(parts[1]))
  }

  // MARK: - 工作集（Context）

  func context(for taskID: String) -> String {
    store.currentContext(taskID: taskID)
  }

  func contextRevisionCount(for taskID: String) -> Int {
    store.contextRevisionCount(taskID: taskID)
  }

  func saveContext(taskID: String, markdown: String) throws {
    try store.saveContext(taskID: taskID, markdown: markdown)
  }

  // MARK: - 简报（沙箱 JS cell）

  func saveBriefCells(_ cells: [BriefDocumentCell]) {
    let cleaned = cells
      .filter { !$0.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .prefix(8)
      .map { cell -> BriefDocumentCell in
        var copy = cell
        copy.code = cell.code.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { copy.title = "简报" }
        return copy
      }
    briefCells = cleaned.isEmpty ? BriefEngine.defaultCells : Array(cleaned)
    if let data = try? JSONEncoder().encode(briefCells) {
      UserDefaults.standard.set(data, forKey: briefCellsKey)
    }
  }

  func resetBriefCells() {
    saveBriefCells(BriefEngine.defaultCells)
  }

  var canGenerateBrief: Bool {
    !settings.offline && !briefBusy
  }

  func loadBriefCache() -> [String: BriefCacheEntry] {
    (try? store.loadBriefCache()) ?? [:]
  }

  func saveBriefCache(_ entries: [BriefCacheEntry]) {
    try? store.saveBriefCache(entries)
  }

  func clearBriefCache() {
    try? store.clearBriefCache()
  }

  /// 只读数据面：cell 可以通过它列文件、读文本、解析表格。
  func briefDataSource() -> BriefDataSource {
    BriefDataSource(desk: desk, entries: deskEntries)
  }

  /// 只读快照：任务摘要 + 产出 + 总状态。cell 只能看到这些。
  func briefSnapshot() -> BriefSnapshot {
    let outputs = outputs.map { output in
      BriefSnapshot.Output(taskID: output.taskID, title: output.title,
                           name: output.path.split(separator: "/").last.map(String.init) ?? output.kind)
    }

    let taskSnaps = tasks.suffix(20).map { task in
      BriefSnapshot.Task(
        id: task.id,
        title: task.title,
        status: task.status.rawValue,
        statusLabel: task.status.label,
        text: String(task.text.prefix(500)),
        steps: Array(task.steps.suffix(6)),
        createdAt: task.createdAt.timeIntervalSince1970
      )
    }

    return BriefSnapshot(
      tasks: taskSnaps,
      outputs: outputs,
      status: .init(running: runningCount, queued: queuedCount,
                    done: tasks.filter { $0.status == .done }.count,
                    total: tasks.count, offline: settings.offline,
                    model: settings.model)
    )
  }


  /// 简报 agent 的防抖队列：任务/话题变化后合并成一次请求。
  func scheduleBriefRefresh() {
    guard !settings.offline else { return }
    briefJobTask?.cancel()
    briefJobTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      guard !Task.isCancelled, let self else { return }
      self.generateBrief()
    }
  }

  func generateBrief() {
    guard !briefBusy, !settings.offline else { return }
    briefBusy = true
    briefError = nil

    let provider: Provider
    do {
      provider = try makeChatProvider()
    } catch {
      briefError = String(describing: error)
      briefBusy = false
      return
    }

    let prompt = BriefEngine.writerPrompt(snapshot: briefSnapshot())
    Task.detached(priority: .userInitiated) {
      do {
        let reply = try provider.complete(
          messages: [.system(prompt), .user(text: "组织这一屏。", images: [])],
          onTextDelta: { _ in },
          onReasoningDelta: nil,
          onNotice: nil
        )
        let cells = BriefEngine.extractCells(reply.text)
        Task { @MainActor in
          self.saveBriefCells(cells)
          self.briefBusy = false
          self.briefGeneratedAt = Date()
        }
      } catch {
        Task { @MainActor in
          self.briefError = String(describing: error)
          self.briefBusy = false
        }
      }
    }
  }



  // MARK: - 话题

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

  var canOrganizeTopics: Bool {
    !settings.offline && !topicsBusy
  }

  func organizeTopics() {
    guard !topicsBusy, !settings.offline else { return }
    topicsBusy = true
    topicsError = nil

    let provider: Provider
    do {
      provider = try makeChatProvider()
    } catch {
      topicsError = String(describing: error)
      topicsBusy = false
      return
    }

    let recent = Array(items.suffix(30))
    let itemCount = items.count
    let offset = itemCount - recent.count
    var lines: [String] = []
    for (index, item) in recent.enumerated() {
      switch item.kind {
      case .user: lines.append(String(index) + " 用户：" + item.text)
      case .assistant: lines.append(String(index) + " Wei：" + item.text)
      case .task:
        let title = task(item.taskID)?.title ?? item.text
        lines.append(String(index) + " 任务：" + title)
      }
    }

    let taskLines = tasks.map { task in
      task.id + " · " + task.title + " · " + task.status.label
    }
    let outputLines = outputs.map { output in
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
      "- 如果内容不值得分组，返回一个话题，或空数组。"
    ].joined(separator: "\n")

    Task.detached(priority: .userInitiated) {
      do {
        let reply = try provider.complete(
          messages: [.system("你是对话话题整理器，只输出 JSON。"), .user(text: prompt, images: [])],
          onTextDelta: { _ in },
          onReasoningDelta: nil,
          onNotice: nil
        )
        let drafts = Self.extractTopicDrafts(reply.text)
        let now = Date()
        var pairs: [(TopicRecord, TopicDraft)] = []
        for draft in drafts.prefix(5) {
          let ranges = draft.ranges.compactMap { range -> TopicRange? in
            let start = max(0, min(range.start + offset, itemCount - 1))
            let end = max(start, min(range.end + offset, itemCount - 1))
            guard itemCount > 0, start < itemCount, end < itemCount else { return nil }
            return TopicRange(start: start, end: end)
          }
          guard !ranges.isEmpty else { continue }
          let record = TopicRecord(id: "tp_" + UUID().uuidString.prefix(8),
                                   title: draft.title, summary: draft.summary ?? "",
                                   ranges: ranges, createdAt: now, updatedAt: now)
          pairs.append((record, draft))
        }
        Task { @MainActor in
          let records = pairs.map { $0.0 }
          self.topics = records
          try? self.store.replaceTopics(records)
          self.applyAgentTopicAssignments(pairs)
          self.scheduleBriefRefresh()
          self.topicsBusy = false
        }
      } catch {
        Task { @MainActor in
          self.topicsError = String(describing: error)
          self.topicsBusy = false
        }
      }
    }
  }


  private func topicIDForLatestConversation() -> String? {
    let index = items.count - 1
    guard index >= 0 else { return nil }
    return topics.first { topic in
      topic.ranges.contains { $0.start <= index && index <= $0.end }
    }?.id
  }


  /// 由话题整理 agent 决定任务/产出归属；没提到的就回到未归档。
  private func applyAgentTopicAssignments(_ pairs: [(TopicRecord, TopicDraft)]) {
    var taskTopic: [String: String] = [:]
    var outputTopic: [String: String] = [:]
    for (topic, draft) in pairs {
      for id in draft.taskIDs ?? [] { taskTopic[id] = topic.id }
      for id in draft.outputIDs ?? [] { outputTopic[id] = topic.id }
    }

    for index in tasks.indices {
      let topic = taskTopic[tasks[index].id]
      if tasks[index].topicID != topic {
        tasks[index].topicID = topic
        try? store.updateTask(tasks[index])
      }
    }
    for index in outputs.indices {
      let inherited = tasks.first(where: { $0.id == outputs[index].taskID })?.topicID
      let topic = outputTopic[outputs[index].id] ?? inherited
      if outputs[index].topicID != topic {
        outputs[index].topicID = topic
        try? store.insertOutput(outputs[index])
      }
    }
  }

  nonisolated private static func extractTopicDrafts(_ text: String) -> [TopicDraft] {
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
      return []
    }
    return drafts.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }


  // MARK: - 搜索

  struct SearchHit: Identifiable, Sendable {
    enum Kind: String, Sendable { case message, topic, task, output }
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let refID: String
    let itemIndex: Int?
  }

  func search(_ query: String) -> [SearchHit] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return [] }

    // 先走 SQLite FTS5；FTS 不可用或没命中时退回内存扫描。
    if (try? store.rebuildSearch(items: items, topics: topics, tasks: tasks, outputs: outputs)) != nil,
       let rows = try? store.searchFTS(needle), !rows.isEmpty {
      return rows.compactMap { row -> SearchHit? in
        switch row.type {
        case "message":
          let index = items.firstIndex(where: { $0.id == row.refID })
          return SearchHit(id: "message:" + row.refID, kind: .message,
                           title: row.title,
                           subtitle: "对话",
                           refID: row.refID, itemIndex: index)
        case "topic":
          return SearchHit(id: "topic:" + row.refID, kind: .topic,
                           title: row.title, subtitle: "话题", refID: row.refID, itemIndex: nil)
        case "task":
          return SearchHit(id: "task:" + row.refID, kind: .task,
                           title: row.title, subtitle: "任务", refID: row.refID, itemIndex: nil)
        case "output":
          return SearchHit(id: "output:" + row.refID, kind: .output,
                           title: row.title, subtitle: "产出", refID: row.refID, itemIndex: nil)
        default:
          return nil
        }
      }
    }

    var hits: [SearchHit] = []

    for (index, item) in items.enumerated() {
      guard item.text.localizedCaseInsensitiveContains(needle) else { continue }
      let speaker = item.kind == .user ? "你" : item.kind == .task ? "任务" : "Wei"
      hits.append(SearchHit(id: "message:" + item.id, kind: .message,
                            title: speaker + "：" + item.text,
                            subtitle: "对话 · " + item.date.formatted(date: .abbreviated, time: .shortened),
                            refID: item.id, itemIndex: index))
    }

    for topic in topics {
      let body = topic.title + " " + topic.summary
      guard body.localizedCaseInsensitiveContains(needle) else { continue }
      hits.append(SearchHit(id: "topic:" + topic.id, kind: .topic,
                            title: topic.title, subtitle: "话题 · " + topic.summary,
                            refID: topic.id, itemIndex: nil))
    }

    for task in tasks {
      let body = task.title + " " + task.brief + " " + task.text
      guard body.localizedCaseInsensitiveContains(needle) else { continue }
      hits.append(SearchHit(id: "task:" + task.id, kind: .task,
                            title: task.title, subtitle: "任务 · " + task.status.label,
                            refID: task.id, itemIndex: nil))
    }

    for output in outputs {
      guard output.title.localizedCaseInsensitiveContains(needle) else { continue }
      hits.append(SearchHit(id: "output:" + output.id, kind: .output,
                            title: output.title, subtitle: "产出 · " + output.kind,
                            refID: output.id, itemIndex: nil))
    }

    return Array(hits.prefix(60))
  }

  // MARK: - 运行

  private func pump() {
    while runningCount < maxConcurrent, !queue.isEmpty {
      let id = queue.removeFirst()
      guard let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].status == .queued
      else { continue }
      start(id, at: index)
    }
  }

  private func start(_ id: String, at index: Int) {
    let task = tasks[index]
    let provider: Provider
    do {
      provider = try makeTaskProvider(for: task)
    } catch {
      tasks[index].status = .failed
      tasks[index].error = String(describing: error)
      tasks[index].finishedAt = Date()
      try? store.updateTask(tasks[index])
      return
    }

    tasks[index].status = .running
    tasks[index].startedAt = Date()
    tasks[index].steps.append("开始")
    try? store.updateTask(tasks[index])
    try? store.appendStep(taskID: task.id, line: "开始")

    let runner = TaskRunner(taskID: task.id, title: task.title, brief: task.brief,
                            desk: desk, store: store, provider: provider,
                            recentConversation: recentConversation())
    runners[task.id] = runner

    let onUpdate: @Sendable (TaskUpdate) -> Void = { [weak self] update in
      Task { @MainActor [weak self] in
        self?.apply(update, taskID: id)
      }
    }
    Task.detached(priority: .userInitiated) {
      runner.run(onUpdate: onUpdate)
    }

  }

  private func apply(_ update: TaskUpdate, taskID: String) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
    switch update {
    case let .delta(piece):
      tasks[index].text += piece

    case let .step(line):
      if tasks[index].steps.last != line {
        tasks[index].steps.append(line)
        try? store.appendStep(taskID: taskID, line: line)
      }

    case let .finished(text, error):
      let cancelled = error == "已取消"
      tasks[index].status = cancelled ? .cancelled : (error == nil ? .done : .failed)
      tasks[index].text = text
      tasks[index].error = error
      tasks[index].finishedAt = Date()
      runners.removeValue(forKey: taskID)
      let stepLine: String
      if let error, !cancelled {
        stepLine = "失败：" + error
      } else if cancelled {
        stepLine = "已取消"
      } else {
        stepLine = "完成"
      }
      tasks[index].steps.append(stepLine)
      try? store.updateTask(tasks[index])
      try? store.appendStep(taskID: taskID, line: stepLine)
      if tasks[index].status == .done {
        promoteResult(for: tasks[index])
        outputs = (try? store.loadOutputs()) ?? outputs
        scheduleBriefRefresh()
      }
      refreshDesk()
      pump()
    }
  }


  /// 任务完成时把 RESULT.md 显式提升为产出。
  private func promoteResult(for task: TaskRecord) {
    let relative = task.id + "/RESULT.md"
    let resultURL = desk.taskFolder(task.id).appendingPathComponent("RESULT.md")
    guard FileManager.default.fileExists(atPath: resultURL.path) else { return }
    if let index = outputs.firstIndex(where: { $0.path == relative }) {
      outputs[index].title = task.title
      outputs[index].topicID = task.topicID
      try? store.insertOutput(outputs[index])
    } else {
      let output = OutputRecord(id: "out_" + UUID().uuidString.prefix(8), taskID: task.id,
                                topicID: task.topicID, title: task.title,
                                path: relative, kind: "markdown", createdAt: Date())
      outputs.insert(output, at: 0)
      try? store.insertOutput(output)
    }
  }

  func readOutput(_ output: OutputRecord) -> String? {
    let parts = output.path.split(separator: "/", maxSplits: 1)
    guard parts.count == 2 else { return nil }
    return try? desk.read(taskID: String(parts[0]), path: String(parts[1]))
  }

  func revealOutput(_ output: OutputRecord) {
    desk.reveal(desk.tasksRoot.appendingPathComponent(output.path))
  }

  private func makeTaskProvider(for task: TaskRecord) throws -> Provider {
    if settings.offline {
      let scripted = ScriptedProvider(Self.demoReplies(brief: task.brief, title: task.title))
      scripted.simulateStreaming = true
      if ProcessInfo.processInfo.arguments.contains("--demo-slow") {
        return SlowProvider(scripted)
      }
      return scripted
    }
    return try makeRemoteProvider(tools: WeiTools.schemas)
  }

  private func makeChatProvider(tools: [[String: Any]] = [], prompt: String = "") throws -> Provider {
    if settings.offline {
      let isTaskPrompt = prompt.contains("帮我") || prompt.contains("整理") || prompt.contains("对比") || prompt.contains("任务") || prompt.contains("做") || ProcessInfo.processInfo.arguments.contains("--demo-chat-dispatch")
      let isCancelPrompt = prompt.contains("取消") || prompt.contains("停")
      let isSteerPrompt = prompt.contains("顺便") || prompt.contains("补充") || prompt.contains("改一下") || prompt.contains("改成")

      if isCancelPrompt {
        let call = Self.demoCall("call_cancel", "cancel_task", ["task_id": ""])
        let scripted = ScriptedProvider([
          ModelReply(text: "已为你取消后台任务。", requests: [call])
        ])
        scripted.simulateStreaming = true
        return scripted
      } else if isSteerPrompt {
        let call = Self.demoCall("call_steer", "steer_task", ["task_id": "", "message": prompt])
        let scripted = ScriptedProvider([
          ModelReply(text: "已向后台任务补充说明。", requests: [call])
        ])
        scripted.simulateStreaming = true
        return scripted
      } else if isTaskPrompt {
        let firstLine = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let title = firstLine.count > 20 ? String(firstLine.prefix(20)) + "…" : firstLine
        let call = Self.demoCall("call_dispatch", "dispatch_task", ["title": title, "brief": prompt])
        let scripted = ScriptedProvider([
          ModelReply(text: "已在后台为你创建任务「" + title + "」，开始处理。", requests: [call])
        ])
        scripted.simulateStreaming = true
        return scripted
      } else {
        let scripted = ScriptedProvider([
          ModelReply(text: "这是示例模式下的对话回复。直接说你想做的事（例如「帮我对比合同」），我会自动在后台为你派发任务。",
                     requests: [])
        ])
        scripted.simulateStreaming = true
        return scripted
      }
    }
    return try makeRemoteProvider(tools: tools)
  }

  private func makeRemoteProvider(tools: [[String: Any]]) throws -> Provider {
    guard let key = try credentials.resolve(), !key.isEmpty else {
      throw WeiError.missingKey
    }
    guard let endpoint = OpenAICompatProvider.Config.endpoint(from: settings.endpoint) else {
      throw WeiError.badEndpoint(settings.endpoint)
    }
    return OpenAICompatProvider(
      config: .init(endpoint: endpoint, apiKey: key, model: settings.model),
      tools: tools
    )
  }

  private func recentConversation() -> String {
    let recent = items.suffix(10).map { item -> String in
      switch item.kind {
      case .user: return "用户：" + item.text
      case .assistant: return "你：" + item.text
      case .task: return "任务：" + item.text
      }
    }
    return recent.joined(separator: "\n")
  }

  // MARK: - 持久化

  /// 数据库是权威；内存里的 items/tasks 是它的镜像，所有写库都在改动点精确发生。
  private func loadState() {
    guard let loaded = try? store.load() else { return }
    // 上次退出时正在等回复的那条 assistant 占位不恢复（和旧 JSON 版行为一致）。
    items = loaded.items.filter { !($0.kind == .assistant && $0.text.isEmpty) }
    tasks = loaded.tasks
    topics = (try? store.loadTopics()) ?? []
    outputs = (try? store.loadOutputs()) ?? []
    syncOutputs()
  }

  /// 老数据里已有 RESULT.md、但 outputs 表还是空的，启动时补一遍。
  private func syncOutputs() {
    for task in tasks where task.status == .done {
      let resultURL = desk.taskFolder(task.id).appendingPathComponent("RESULT.md")
      guard FileManager.default.fileExists(atPath: resultURL.path) else { continue }
      guard !outputs.contains(where: { $0.taskID == task.id && $0.path == task.id + "/RESULT.md" }) else { continue }
      let output = OutputRecord(id: "out_" + UUID().uuidString.prefix(8), taskID: task.id,
                                topicID: task.topicID, title: task.title,
                                path: task.id + "/RESULT.md", kind: "markdown", createdAt: Date())
      outputs.append(output)
      try? store.insertOutput(output)
    }
  }

  private static func makeAppSupport() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let url = base.appendingPathComponent("Wei", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private static func loadSettings() -> WeiSettings {
    guard let data = UserDefaults.standard.data(forKey: "wei.mvp.settings"),
          let settings = try? JSONDecoder().decode(WeiSettings.self, from: data) else {
      return WeiSettings()
    }
    return settings
  }

  private static func saveSettings(_ settings: WeiSettings) {
    guard let data = try? JSONEncoder().encode(settings) else { return }
    UserDefaults.standard.set(data, forKey: "wei.mvp.settings")
  }

  // MARK: - 示例模式

  private static func demoReplies(brief: String, title: String) -> [ModelReply] {
    let context = [
      "# 工作集",
      "",
      "## 已知",
      "- 任务：" + brief,
      "",
      "## 假设",
      "- 还没有读到材料，先把任务记下来。",
      "",
      "## 待查",
      "- 需要用户提供具体的文件或链接。",
      "",
      "## 来源",
      "- 用户原话（" + title + "）"
    ].joined(separator: "\n")
    let plan = [
      "# 计划",
      "",
      "1. 确认目标",
      "2. 整理材料",
      "3. 产出结果"
    ].joined(separator: "\n")
    let result = [
      "# 结果",
      "",
      "这是示例模式下生成的结果文件。",
      "",
      "## 任务",
      brief,
      "",
      "## 下一步",
      "换成真实模型后，这里会是你这件事的实际产出。"
    ].joined(separator: "\n")

    let calls = [
      demoCall("demo_ctx", "update_context", ["markdown": context]),
      demoCall("demo_plan", "write_file", ["path": "PLAN.md", "content": plan]),
      demoCall("demo_folder", "make_folder", ["path": "sources"]),
      demoCall("demo_result", "write_file", ["path": "RESULT.md", "content": result])
    ]

    return [
      ModelReply(text: "我先把任务记下来，整理工作集。", requests: Array(calls[0...2])),
      ModelReply(text: "工作台整理好了，写一份结果。", requests: [calls[3]]),
      ModelReply(text: "完成了。结果在任务文件夹的 RESULT.md 里，我的工作集记在任务里。", requests: [])
    ]
  }

  private static func demoCall(_ id: String, _ name: String, _ args: [String: Any]) -> PrimitiveRequest {
    let data = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
    return PrimitiveRequest(id: id, primitive: .unrecognized,
                            arguments: String(data: data, encoding: .utf8) ?? "{}",
                            name: name)
  }
}


/// 只给演示用：把示例模式的流式输出放慢，方便看到「多个任务同时跑」。
final class SlowProvider: Provider, @unchecked Sendable {
  private let inner: Provider

  init(_ inner: Provider) { self.inner = inner }

  func complete(messages: [ChatMessage],
                onTextDelta: (@Sendable (String) -> Void)?,
                onReasoningDelta: (@Sendable (String) -> Void)?,
                onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
    let slowed: (@Sendable (String) -> Void)? = onTextDelta.map { sink in
      let send: @Sendable (String) -> Void = { piece in
        Thread.sleep(forTimeInterval: 0.06)
        sink(piece)
      }
      return send
    }
    return try inner.complete(messages: messages,
                              onTextDelta: slowed,
                              onReasoningDelta: onReasoningDelta,
                              onNotice: onNotice)
  }
}

