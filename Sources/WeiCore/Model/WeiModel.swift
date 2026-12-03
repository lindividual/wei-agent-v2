import AgentCore
import Foundation
import Observation
import os

// MARK: - 模型

@MainActor
@Observable
final class WeiModel {
  private(set) var settings: WeiSettings
  private(set) var setupComplete: Bool
  /// 对话状态已拆到 Conversation；下面是给视图的只读转发。
  let conversation: Conversation
  var items: [TimelineItem] { conversation.items }
  var chatBusy: Bool { conversation.chatBusy }
  var outputs: [OutputRecord] = []
  /// 任务运行时状态已拆到 TaskBoard；下面是给视图的只读转发。
  let board: TaskBoard
  var tasks: [TaskRecord] { board.tasks }
  /// 话题状态已拆到 TopicCenter；下面是给视图的只读转发。
  let topicCenter: TopicCenter
  /// 记忆库（remember 条目 → wiki 页面 → 检索/锚点）。
  let wiki: WikiCenter
  var topics: [TopicRecord] { topicCenter.topics }
  var topicsBusy: Bool { topicCenter.busy }
  var topicsError: String? { topicCenter.error }
  var deskEntries: [DeskEntry] = []
  var draft: String = ""
  var statusLine: String = ""
  var pendingContext: String? = nil

  @ObservationIgnored private let desk: Desk
  @ObservationIgnored private let credentials: CredentialStore
  @ObservationIgnored private let providers: ProviderFactory
  @ObservationIgnored private let runtimeRoot: URL
  /// 任务、对话、步骤、工作集的权威存储（SQLite）。
  @ObservationIgnored private let store: SQLiteStore
  /// 简报状态已拆到 BriefCenter；下面三个是给视图的只读转发。
  let brief: BriefCenter
  /// 简报 cell 的运行状态（渲染结果/错误/运行中）已拆到 BriefRunner。
  let briefRunner: BriefRunner
  var briefCells: [BriefDocumentCell] { brief.cells }
  var briefBusy: Bool { brief.busy }
  var briefError: String? { brief.error }
  var briefGeneratedAt: Date? { brief.generatedAt }
  @ObservationIgnored private var windowReady = false
  @ObservationIgnored private let settingsKey = "wei.mvp.settings"

  @ObservationIgnored private let storageLog = Logger(subsystem: "dev.wei.app", category: "storage")
  @ObservationIgnored private let deskLog = Logger(subsystem: "dev.wei.app", category: "desk")
  /// 写库失败时会亮起；以前这些失败被 40 处 try? 吞掉，内存与数据库悄悄分叉。
  private(set) var storageWarning: String?

  /// 写库的统一入口：失败要留下痕迹，也要让用户看见。
  private func persist(_ what: String, _ action: () throws -> Void) {
    do {
      try action()
    } catch {
      storageLog.error("\(what, privacy: .public) failed: \(String(describing: error), privacy: .public)")
      storageWarning = "有改动没能保存（" + what + "）。请检查磁盘空间；重开 App 前这些改动可能会丢。"
    }
  }

  func dismissStorageWarning() {
    storageWarning = nil
  }


  var runningCount: Int {
    board.runningCount
  }

  var queuedCount: Int {
    board.queuedCount
  }

  init() {
    LegacySettings.migrateIfNeeded()
    let support = Self.makeAppSupport()
    runtimeRoot = support
    credentials = CredentialStore(runtimeRoot: support)
    providers = ProviderFactory(credentials: credentials)
    // 正常落在 Application Support；打不开时退回临时库让 App 能起来，
    // 但**不能静默**：用户必须知道这次运行的数据不会保存。
    do {
      store = try SQLiteStore(path: support.appendingPathComponent("wei.sqlite3"))
    } catch {
      storageLog.error("open store failed: \(String(describing: error), privacy: .public)")
      let fallback = FileManager.default.temporaryDirectory
        .appendingPathComponent("wei-mvp-fallback.sqlite3")
      store = (try? SQLiteStore(path: fallback)) ?? (try! SQLiteStore(path: fallback.appendingPathExtension("retry")))
      storageWarning = "打不开数据库，这次运行的数据不会保存。请检查磁盘空间与权限后重开。"
    }
    brief = BriefCenter(store: store)
    // deps 里的闭包要捕获 self，必须等 stored properties 全部就位后再接线；
    // 先给一个占位，下面 setupComplete 之后会整体替换。
    briefRunner = BriefRunner(deps: BriefRunner.Deps(source: {
      fatalError("BriefRunner.deps not wired")
    }))
    topicCenter = TopicCenter(store: store)
    conversation = Conversation(store: store)

    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let deskRoot = documents.appendingPathComponent("Wei", isDirectory: true)
    do {
      desk = try Desk(root: deskRoot)
    } catch {
      // Documents 不可写时退回 Application Support，保证 app 能起来。
      desk = try! Desk(root: support.appendingPathComponent("Desk", isDirectory: true))
    }
    board = TaskBoard(desk: desk, store: store)
    let wikiStore = WikiStore(root: desk.root.appendingPathComponent("memory", isDirectory: true))
    wiki = WikiCenter(store: store, wiki: wikiStore)

    var loaded = Self.loadSettings()
    let demo = LaunchFlags.has("--demo")
    if demo { loaded.offline = true }
    settings = loaded

    let key = (try? credentials.resolve()) ?? nil
    setupComplete = loaded.offline || (key?.isEmpty == false)

    briefRunner.deps = BriefRunner.Deps(
      cells: { [weak self] in self?.briefCells ?? [] },
      snapshot: { [weak self] in
        self?.briefSnapshot() ?? BriefSnapshot(tasks: [], outputs: [],
          status: .init(running: 0, queued: 0, done: 0, total: 0, offline: true, model: ""))
      },
      source: { [desk, weak self] in
        BriefDataSource(desk: desk, entries: self?.deskEntries ?? [])
      },
      loadCache: { [weak self] in self?.loadBriefCache() ?? [:] },
      persistCache: { [weak self] entries in
        guard let self else { return }
        self.clearBriefCache()
        self.saveBriefCache(entries)
      }
    )

    // 只把上次还在 running 的任务标失败；queued 的保持排队，markReady 后重新泵起。
    persist("收尾上次中断的任务") { try store.failInterruptedTasks() }
    loadState()
    statusLine = loaded.offline ? "示例模式 · 不发网络请求" : "模型：" + loaded.model

    brief.deps = BriefCenter.Deps(
      settings: { [weak self] in self?.settings ?? WeiSettings() },
      provider: { [weak self] in
        guard let self else { throw WeiError.setupIncomplete }
        return try self.providers.chatProvider(settings: self.settings)
      },
      snapshot: { [weak self] in self?.briefSnapshot() ?? BriefSnapshot(tasks: [], outputs: [], status: .init(running: 0, queued: 0, done: 0, total: 0, offline: true, model: "")) }
    )
    topicCenter.deps = TopicCenter.Deps(
      items: { [weak self] in self?.items ?? [] },
      tasks: { [weak self] in self?.tasks ?? [] },
      outputs: { [weak self] in self?.outputs ?? [] },
      settings: { [weak self] in self?.settings ?? WeiSettings() },
      provider: { [weak self] in
        guard let self else { throw WeiError.setupIncomplete }
        return try self.providers.chatProvider(settings: self.settings)
      },
      persist: { [weak self] what, action in self?.persist(what, action) },
      applyAssignments: { [weak self] assignment in self?.applyTopicAssignments(assignment) },
      briefDirty: { [weak self] in self?.scheduleBriefRefresh() }
    )
    board.deps = TaskBoard.Deps(
      settings: { [weak self] in self?.settings ?? WeiSettings() },
      taskProvider: { [weak self] task in
        guard let self else { throw WeiError.setupIncomplete }
        return try self.providers.taskProvider(settings: self.settings, brief: task.brief, title: task.title)
      },
      taskContext: { [weak self] query in self?.taskContextBlock(query: query) ?? "" },
      topicForLatest: { [weak self] in self?.topicCenter.topicIDForLatestConversation() },
      outputs: { [weak self] in self?.outputs ?? [] },
      upsertOutput: { [weak self] output in self?.upsertOutputRecord(output) },
      reloadOutputs: { [weak self] in self?.reloadOutputsFromStore() },
      deskChanged: { [weak self] in self?.refreshDesk() },
      briefDirty: { [weak self] in self?.scheduleBriefRefresh() },
      wikiCompileIfNeeded: { [weak self] in self?.wiki.compileIfNeeded() },
      persist: { [weak self] what, action in self?.persist(what, action) }
    )
    conversation.deps = Conversation.Deps(
      settings: { [weak self] in self?.settings ?? WeiSettings() },
      chatProvider: { [weak self] tools, prompt in
        guard let self else { throw WeiError.setupIncomplete }
        return try self.providers.chatProvider(settings: self.settings, tools: tools, prompt: prompt)
      },
      tasks: { [weak self] in self?.tasks ?? [] },
      topics: { [weak self] in self?.topics ?? [] },
      enqueueTask: { [weak self] title, brief, context, now in
        guard let self else { fatalError("enqueueTask called before WeiModel init finished") }
        return self.board.createAndEnqueue(title: title, brief: brief, context: context, now: now)
      },
      cancelTask: { [weak self] id in self?.board.cancel(id) },
      steerTask: { [weak self] id, message in self?.board.steer(taskID: id, message: message) },
      organizeIfNeeded: { [weak self] in
        self?.topicCenter.organizeIfNeeded()
        self?.wiki.compileIfNeeded()
      },
      // 主动召回：wiki 页、memory 条目、原始对话历史在同一个 FTS 索引里，
      // 一次检索全覆盖。用户随口提过的实体（成本价、人名、项目）由此自动回到
      // 上下文 —— 不等模型想起要 search_history。这是「检索管想起」的那层。
      relevantMemories: { [weak self] query in
        guard let rows = try? self?.store.recall(query: query), !rows.isEmpty else { return "" }
        return "可能相关的历史与记忆（自动检索，仅供判断）：\n"
          + ContextAssembler.formatSearchResults(rows, limit: 5)
      },
      wikiIndex: { [weak self] in self?.wiki.indexSection() ?? "" },
      persist: { [weak self] what, action in self?.persist(what, action) }
    )

    // 记忆库页面清单 + 搜索索引回填；之后 prompt 才能看到 wiki 内容。
    wiki.load()
    // deps 全部接好、状态已发（同步路径）或会发（异步路径）：放行任务泵。
    // 异步装载晚到的 queued 任务由 board.load → pump 捞起。
    board.markReady()

    if LaunchFlags.has("--demo-task") {
      draft = "下周去上海出差三天，周三见客户，周四回。帮我把行程和要带的东西理一下。"
      send(asTask: true)
    }
    if LaunchFlags.has("--demo-chat") {
      draft = "你好，先用一句话介绍一下你自己，不用派任务。"
      send(asTask: false)
    }
    if LaunchFlags.has("--demo-chat-dispatch") {
      draft = "帮我把三年期的合同报价对比一下，给一个建议。"
      send(asTask: false)
    }
    if LaunchFlags.has("--demo-mixed") {
      draft = "你好，先简单介绍一下你能做什么。"
      send(asTask: false)
      draft = "把三年期的合同报价对比一下，给一个建议。"
      send(asTask: true)
    }
    if LaunchFlags.has("--demo-multi") {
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
    // stateLoaded 之前不清 draft：后台读库还没发布，先发出的消息会被 load 覆盖。
    guard !text.isEmpty, setupComplete, stateLoaded else { return }
    draft = ""
    let context = pendingContext
    pendingContext = nil
    if asTask {
      conversation.dispatchTask(text, context: context)
    } else {
      conversation.dispatchChat(text, context: context)
    }
  }

  func cancel(_ taskID: String) {
    board.cancel(taskID)
  }

  func steer(taskID: String, message: String) {
    board.steer(taskID: taskID, message: message)
  }

  /// 任务 prompt 的动态上下文块：最近对话 + 长期记忆锚点 + 记忆库目录/相关页 + 已发布产出。
  /// TaskBoard 在建任务和每个 step 边界调用；query 用任务标题+原话做相关性打分。
  private func taskContextBlock(query: String) -> String {
    var sections: [String] = []
    let conv = conversation.recentConversation()
    if !conv.isEmpty { sections.append("最近对话：\n" + conv) }
    let anchor = TopicMemory.memoryAnchor(topics: topics, items: items)
    if !anchor.isEmpty { sections.append(anchor) }
    let index = wiki.indexSection()
    if !index.isEmpty { sections.append(index) }
    let relevant = wiki.relevantSection(query: query)
    if !relevant.isEmpty { sections.append(relevant) }
    let outputLines = outputs.prefix(20).map { "- \($0.id) \($0.title) → \($0.path)" }
    if !outputLines.isEmpty {
      sections.append("已发布产出（用 read_output 读原文）：\n" + outputLines.joined(separator: "\n"))
    }
    return sections.joined(separator: "\n\n")
  }

  func task(_ id: String?) -> TaskRecord? {
    board.task(id)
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
    do {
      return try desk.read(taskID: String(parts[0]), path: String(parts[1]))
    } catch {
      deskLog.error("read desk file failed: \(entry.relativePath, privacy: .private) — \(String(describing: error), privacy: .public)")
      return nil
    }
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
    brief.saveCells(cells)
  }

  func resetBriefCells() {
    brief.resetCells()
  }

  var canGenerateBrief: Bool {
    brief.canGenerate
  }

  func loadBriefCache() -> [String: BriefCacheEntry] {
    brief.loadCache()
  }

  func saveBriefCache(_ entries: [BriefCacheEntry]) {
    brief.saveCache(entries, persist: persist)
  }

  func clearBriefCache() {
    brief.clearCache(persist: persist)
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


  /// 任务/产出变化后由 board 与 topicCenter 回调这里，合并成一次简报重算。
  func scheduleBriefRefresh() {
    brief.scheduleRefresh()
  }

  func generateBrief() {
    brief.generate()
  }



  // MARK: - 话题（实现在 TopicCenter，这里是给视图与旧调用点的转发）

  var canOrganizeTopics: Bool {
    topicCenter.canOrganize
  }

  func organizeTopics(silent: Bool = false) {
    topicCenter.organize(silent: silent)
  }

  /// 把 Assignments 应用到 tasks/outputs 的内存镜像；写库由调用方一次提交。
  private func applyTopicAssignments(_ assignment: TopicMemory.Assignments) {
    board.applyTaskTopics(assignment.tasks)
    for index in outputs.indices {
      guard let boxed = assignment.outputs[outputs[index].id] else { continue }
      outputs[index].topicID = boxed
    }
  }

  /// 把话题区间解析成当前 items 的下标范围。
  func indexRange(for range: TopicRange) -> ClosedRange<Int>? {
    topicCenter.indexRange(for: range)
  }

  func toggleTopicArchive(_ id: String) {
    topicCenter.toggleArchive(id)
  }

  func compactTopic(_ id: String) {
    topicCenter.compact(id)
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

  /// 只读搜索：索引在写入时增量维护，这里不再重建（review/app.md P1-5）。
  /// 索引不可用时退回内存扫描；命中结果按类型映射成 SearchHit，接口保持不变。
  func search(_ query: String) -> [SearchHit] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return [] }

    let indexedRows: [SQLiteStore.SearchRow]?
    do {
      indexedRows = try store.search(needle)
    } catch {
      // 索引坏了不阻塞搜索：退回内存扫描，但要留痕（否则慢查询查不出原因）。
      storageLog.error("search index failed, falling back to memory scan: \(String(describing: error), privacy: .public)")
      indexedRows = nil
    }
    if let rows = indexedRows, !rows.isEmpty {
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

    // 兜底：索引没有迁移成功，或确实没有命中时，退回内存全扫。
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

  func readOutput(_ output: OutputRecord) -> String? {
    let parts = output.path.split(separator: "/", maxSplits: 1)
    guard parts.count == 2 else { return nil }
    do {
      return try desk.read(taskID: String(parts[0]), path: String(parts[1]))
    } catch {
      deskLog.error("read output failed: \(output.path, privacy: .private) — \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  func revealOutput(_ output: OutputRecord) {
    desk.reveal(desk.tasksRoot.appendingPathComponent(output.path))
  }

  /// 产出写库的统一入口（board.promoteResult 经 Deps 调用）：
  /// 先按 id、再按 path 找已有记录更新，否则插到最前；写库走 insertOutput（upsert）。
  private func upsertOutputRecord(_ output: OutputRecord) {
    if let index = outputs.firstIndex(where: { $0.id == output.id }) {
      outputs[index] = output
    } else if let index = outputs.firstIndex(where: { $0.path == output.path }) {
      outputs[index] = output
    } else {
      outputs.insert(output, at: 0)
    }
    persist("保存产出") { try store.insertOutput(output) }
  }

  /// 读产出列表；失败记日志返回 nil，由调用方决定用空还是保留旧值。
  /// nonisolated：store 自带锁，后台 bootstrap 也要用。
  private nonisolated static func readOutputs(store: SQLiteStore, log: Logger) -> [OutputRecord]? {
    do {
      return try store.loadOutputs()
    } catch {
      log.error("load outputs failed: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  private func reloadOutputsFromStore() {
    outputs = Self.readOutputs(store: store, log: storageLog) ?? outputs
  }

  // MARK: - 持久化

  /// 数据库是权威；内存里的 items/tasks 是它的镜像，所有写库都在改动点精确发生。
  /// 正常启动把读库挪到后台（SQLiteStore 自带锁），读完回主线程一次性发布；
  /// stateLoaded 之前 send() 不清 draft，用户重按即可。带 -- 参数的截图/演示
  /// 启动保持同步：那些流程会在 init 里直接 dispatch，不能等异步装载。
  private(set) var stateLoaded = false

  private func loadState() {
    let scripted = LaunchFlags.arguments.contains { $0.hasPrefix("--") }
    if scripted {
      do {
        let loaded = try store.load()
        publishLoadedState(items: loaded.items, tasks: loaded.tasks,
                           outputs: Self.readOutputs(store: store, log: storageLog) ?? [])
      } catch {
        failLoad(error)
      }
      return
    }
    Task.detached(priority: .userInitiated) { [store, storageLog] in
      let result: Result<(items: [TimelineItem], tasks: [TaskRecord], outputs: [OutputRecord]), Error>
      do {
        let loaded = try store.load()
        result = .success((loaded.items, loaded.tasks,
                           Self.readOutputs(store: store, log: storageLog) ?? []))
      } catch {
        result = .failure(error)
      }
      await MainActor.run { [weak self] in
        guard let self else { return }
        switch result {
        case let .success(state):
          self.publishLoadedState(items: state.items, tasks: state.tasks, outputs: state.outputs)
        case let .failure(error):
          self.failLoad(error)
        }
      }
    }
  }

  private func failLoad(_ error: Error) {
    storageLog.error("load failed: \(String(describing: error), privacy: .public)")
    storageWarning = "读不出本地数据，界面可能是空的。请重开 App；若仍为空，检查磁盘空间。"
    // 读失败也要放行发送，否则用户永远发不出第一条消息。
    stateLoaded = true
  }

  /// 回主线程的一次性发布：conversation.load 会整体替换 items，
  /// 所以必须等后台读完再放行 send（见 stateLoaded）。
  private func publishLoadedState(items: [TimelineItem], tasks: [TaskRecord], outputs: [OutputRecord]) {
    conversation.load(items)
    board.load(tasks)
    // 旧库的 topic_range 存的是数组下标；按当前 items 换算成 item id 并立刻写回。
    let loadedTopics = topicCenter.load(itemIDs: self.items.map(\.id))
    if loadedTopics.needsRewrite, !loadedTopics.topics.isEmpty {
      persist("保存话题") { try store.replaceTopics(loadedTopics.topics) }
    }
    self.outputs = outputs
    syncOutputs()
    stateLoaded = true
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
      persist("保存产出") { try store.insertOutput(output) }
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

}

