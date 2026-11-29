import AgentCore
import Foundation
import Observation

/// 任务板：任务数组、排队、并发泵、runner 句柄、取消/插话、产出提升。
/// 从 WeiModel 拆出 —— 它拥有 tasks/queue/runners 这三份「任务运行时状态」，
/// 跨域读写（对话历史、话题归属、产出、简报失效）一律走 Deps 闭包。
@MainActor
@Observable
final class TaskBoard {
  struct Deps {
    var settings: @MainActor () -> WeiSettings = { WeiSettings() }
    var taskProvider: @MainActor (TaskRecord) throws -> Provider = { _ in throw WeiError.setupIncomplete }
    /// 最近对话摘要，注入任务 prompt。
    var recentConversation: @MainActor () -> String = { "" }
    /// 新任务挂到覆盖最新消息的话题；没有返回 nil。
    var topicForLatest: @MainActor () -> String? = { nil }
    var outputs: @MainActor () -> [OutputRecord] = { [] }
    /// 新建或更新一条产出（内存 + 写库）。
    var upsertOutput: @MainActor (OutputRecord) -> Void = { _ in }
    /// 任务结束后从库里重读产出列表。
    var reloadOutputs: @MainActor () -> Void = {}
    /// 桌面文件变了，刷新 deskEntries。
    var deskChanged: @MainActor () -> Void = {}
    /// 任务完成/产出变化后简报要重算。
    var briefDirty: @MainActor () -> Void = {}
    var persist: @MainActor (String, () throws -> Void) -> Void = { _, _ in }
  }

  private(set) var tasks: [TaskRecord] = []

  /// 启动装载：内存镜像整体换成库里的最终状态。
  func load(_ loaded: [TaskRecord]) {
    tasks = loaded
  }

  /// 话题整理改归属：只动内存镜像，写库由调用方用 applyTopicSnapshot 一次提交。
  func applyTaskTopics(_ changes: [String: String?]) {
    for index in tasks.indices {
      guard let boxed = changes[tasks[index].id] else { continue }
      tasks[index].topicID = boxed
    }
  }

  @ObservationIgnored private var queue: [String] = []
  @ObservationIgnored private var runners: [String: TaskRunner] = [:]
  @ObservationIgnored private let maxConcurrent = 3
  @ObservationIgnored let desk: Desk
  @ObservationIgnored let store: SQLiteStore
  @ObservationIgnored var deps = Deps()

  init(desk: Desk, store: SQLiteStore) {
    self.desk = desk
    self.store = store
  }

  var runningCount: Int {
    tasks.filter { $0.status == .running }.count
  }

  var queuedCount: Int {
    tasks.filter { $0.status == .queued }.count
  }

  func task(_ id: String?) -> TaskRecord? {
    guard let id else { return nil }
    return tasks.first { $0.id == id }
  }

  /// 建任务并入队。返回任务和它的卡片 item —— 卡片要 append 到 items
  /// （Conversation 的地盘），这里只负责任务侧的内存与写库。
  /// `store.createTask(task, card:)` 一次提交，和原来一样原子。
  @discardableResult
  func createAndEnqueue(title: String, brief: String, context: String?, now: Date = Date()) -> (task: TaskRecord, card: TimelineItem) {
    let id = "t_" + String(Int(now.timeIntervalSince1970)) + "_" + UUID().uuidString.prefix(6)
    let task = TaskRecord(id: String(id), title: title, brief: brief, status: .queued,
                          text: "", steps: [], error: nil,
                          folderPath: desk.taskFolder(String(id)).path,
                          createdAt: now, startedAt: nil, finishedAt: nil,
                          topicID: deps.topicForLatest())
    deps.persist("写入任务简报") { try desk.writeBrief(String(id), "# " + title + "\n\n" + brief) }
    tasks.append(task)
    queue.append(task.id)
    let card = TimelineItem(id: UUID().uuidString, kind: .task, text: title,
                            taskID: task.id, date: now, context: context)
    deps.persist("保存任务") { try store.createTask(task, card: card) }

    pump()
    return (task, card)
  }

  func cancel(_ taskID: String) {
    if let index = tasks.firstIndex(where: { $0.id == taskID }) {
      if tasks[index].status == .queued {
        queue.removeAll { $0 == taskID }
        tasks[index].status = .cancelled
        tasks[index].finishedAt = Date()
        tasks[index].error = "已取消"
        deps.persist("保存任务") { try store.updateTask(tasks[index]) }
        pump()
        return
      }
      if tasks[index].status == .running {
        runners[taskID]?.cancel()
        tasks[index].steps.append("正在取消…")
        deps.persist("保存任务步骤") { try store.appendStep(taskID: taskID, line: "正在取消…") }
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
        deps.persist("保存任务步骤") { try store.appendStep(taskID: taskID, line: stepLine) }
      }
    } else if let index = tasks.firstIndex(where: { $0.id == taskID }), tasks[index].status == .queued {
      tasks[index].brief += "\n\n[用户补充要求] " + trimmed
      let stepLine = "插话：" + (trimmed.count > 30 ? String(trimmed.prefix(30)) + "…" : trimmed)
      tasks[index].steps.append(stepLine)
      deps.persist("保存任务") { try store.updateTask(tasks[index]) }
      deps.persist("保存任务步骤") { try store.appendStep(taskID: taskID, line: stepLine) }
      deps.persist("写入任务简报") { try desk.writeBrief(taskID, "# " + tasks[index].title + "\n\n" + tasks[index].brief) }
    }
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
      provider = try deps.taskProvider(task)
    } catch {
      tasks[index].status = .failed
      tasks[index].error = String(describing: error)
      tasks[index].finishedAt = Date()
      deps.persist("保存任务") { try store.updateTask(tasks[index]) }
      return
    }

    tasks[index].status = .running
    tasks[index].startedAt = Date()
    tasks[index].steps.append("开始")
    deps.persist("保存任务") { try store.updateTask(tasks[index]) }
    deps.persist("保存任务步骤") { try store.appendStep(taskID: task.id, line: "开始") }

    let runner = TaskRunner(taskID: task.id, title: task.title, brief: task.brief,
                            desk: desk, store: store, provider: provider,
                            recentConversation: deps.recentConversation())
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
        deps.persist("保存任务步骤") { try store.appendStep(taskID: taskID, line: line) }
      }

    case let .finished(text, error):
      tasks[index].status = error == nil ? .done : .failed
      finishTask(at: index, text: text, error: error, stepLine: error.map { "失败：" + $0 } ?? "完成")

    case let .cancelled(text):
      tasks[index].status = .cancelled
      finishTask(at: index, text: text, error: nil, stepLine: "已取消")
    }
  }

  private func finishTask(at index: Int, text: String, error: String?, stepLine: String) {
    let taskID = tasks[index].id
    tasks[index].text = text
    tasks[index].error = error
    tasks[index].finishedAt = Date()
    runners.removeValue(forKey: taskID)
    tasks[index].steps.append(stepLine)
    deps.persist("保存任务") { try store.updateTask(tasks[index]) }
    deps.persist("保存任务步骤") { try store.appendStep(taskID: taskID, line: stepLine) }
    if tasks[index].status == .done {
      promoteResult(for: tasks[index])
      deps.reloadOutputs()
      deps.briefDirty()
    }
    deps.deskChanged()
    pump()
  }

  /// 任务完成时把 RESULT.md 显式提升为产出。
  private func promoteResult(for task: TaskRecord) {
    let relative = task.id + "/RESULT.md"
    let resultURL = desk.taskFolder(task.id).appendingPathComponent("RESULT.md")
    guard FileManager.default.fileExists(atPath: resultURL.path) else { return }
    if let existing = deps.outputs().first(where: { $0.path == relative }) {
      var updated = existing
      updated.title = task.title
      updated.topicID = task.topicID
      deps.upsertOutput(updated)
    } else {
      deps.upsertOutput(OutputRecord(id: "out_" + UUID().uuidString.prefix(8), taskID: task.id,
                                     topicID: task.topicID, title: task.title,
                                     path: relative, kind: "markdown", createdAt: Date()))
    }
  }
}
