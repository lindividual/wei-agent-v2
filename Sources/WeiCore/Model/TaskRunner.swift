import AgentCore
import Foundation

private final class StreamedText: @unchecked Sendable {
  private let lock = NSLock()
  private var text = ""

  func append(_ piece: String) {
    lock.withLock { text += piece }
  }

  func takeAndClear() -> String {
    lock.withLock {
      let current = text
      text = ""
      return current
    }
  }

  func clear() {
    lock.withLock { text = "" }
  }
}

enum TaskUpdate: Sendable {
  case delta(String)
  case step(String)
  /// 完成或失败。失败时 `text` 里是已经流出来的部分正文 —— 不能因为最后一次调用
  /// 失败就把用户已经看到的文字清空。
  case finished(text: String, error: String?)
  /// 用户取消。单独一个 case，不再用错误文案当哨兵。
  case cancelled(text: String)
}

/// 一个任务的取消开关。取消会停止当前模型请求，并在循环检查点退出；
/// 已经发生的事不撤回。
final class Cancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var flag = false

  var isCancelled: Bool {
    lock.withLock { flag }
  }

  func cancel() {
    lock.withLock { flag = true }
  }
}

/// 插话/补充要求队列。支持任务运行中被外部线程压入新说明，在 step 边界出队注入上下文。
final class SteerQueue: @unchecked Sendable {
  private let lock = NSLock()
  private var pending: [String] = []

  func push(_ text: String) {
    lock.lock()
    pending.append(text)
    lock.unlock()
  }

  func drain() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    let items = pending
    pending.removeAll()
    return items
  }

  var hasSteers: Bool {
    lock.lock()
    defer { lock.unlock() }
    return !pending.isEmpty
  }
}

/// 一个任务自己的模型循环：系统提示 + 工作集 + 少而明确的文件工具。
///
/// 它不共享任何可变状态：provider、Desk、任务文件夹都是这个任务自己的。
/// 因此多个 runner 可以并发跑，只有 UI 的更新需要回主线程。
final class TaskRunner: @unchecked Sendable {
  let taskID: String
  let title: String
  let brief: String
  let desk: Desk
  /// 工作集（Context）的权威存储。
  let store: SQLiteStore
  let provider: Provider
  let recentConversation: String
  let maxSteps: Int
  let cancellation = Cancellation()
  let steerQueue = SteerQueue()
  private let taskLock = NSLock()
  private var taskHandle: Task<Void, Never>?

  init(taskID: String, title: String, brief: String, desk: Desk, store: SQLiteStore,
       provider: Provider, recentConversation: String, maxSteps: Int = 10) {
    self.taskID = taskID
    self.title = title
    self.brief = brief
    self.desk = desk
    self.store = store
    self.provider = provider
    self.recentConversation = recentConversation
    self.maxSteps = maxSteps
  }

  func cancel() {
    cancellation.cancel()
    let handle = taskLock.withLock { taskHandle }
    handle?.cancel()
  }

  func steer(_ text: String) {
    steerQueue.push(text)
  }

  @discardableResult
  func launch(onUpdate: @escaping @Sendable (TaskUpdate) -> Void) -> Task<Void, Never> {
    let handle = Task.detached(priority: .userInitiated) {
      await self.run(onUpdate: onUpdate)
    }
    taskLock.withLock { taskHandle = handle }
    if cancellation.isCancelled { handle.cancel() }
    return handle
  }

  func run(onUpdate: @escaping @Sendable (TaskUpdate) -> Void) async {
    // 放在 do 外面：失败时要把已经流出来的正文交回去，不能因为最后一次调用出错就清空。
    var fullText = ""
    let streamedText = StreamedText()
    do {
      _ = try desk.ensureTask(taskID)
      try desk.writeBrief(taskID, "# " + title + "\n\n" + brief)

      var messages: [ChatMessage] = [
        .system(systemPrompt()),
        .user(text: brief, images: [])
      ]
      var step = 0

      while step < maxSteps && !cancellation.isCancelled {
        step += 1
        messages[0] = .system(systemPrompt())

        let steers = steerQueue.drain()
        for s in steers {
          onUpdate(.step("插话 · " + oneLine(s)))
          messages.append(.user(text: "[用户补充要求] " + s, images: []))
        }

        streamedText.clear()
        let reply = try await provider.complete(
          messages: messages,
          onTextDelta: { piece in
            streamedText.append(piece)
            onUpdate(.delta(piece))
          },
          onReasoningDelta: nil,
          onNotice: { note in onUpdate(.step(note)) }
        )

        if !reply.text.isEmpty {
          fullText += (fullText.isEmpty ? "" : "\n\n") + reply.text
        }
        streamedText.clear()

        let calls = reply.requests.map {
          ChatMessage.ToolCall(id: $0.id, name: $0.name, arguments: $0.arguments)
        }
        messages.append(.assistant(text: reply.text, toolCalls: calls))

        if reply.requests.isEmpty {
          if steerQueue.hasSteers {
            continue
          }
          break
        }

        for request in reply.requests {
          if cancellation.isCancelled { break }
          let result = WeiTools.execute(name: request.name,
                                        arguments: request.arguments,
                                        taskID: taskID,
                                        desk: desk,
                                        store: store)
          onUpdate(.step(request.name + " · " + oneLine(result)))
          messages.append(.tool(id: request.id, content: clamp(result)))
        }
      }

      if cancellation.isCancelled {
        onUpdate(.cancelled(text: fullText.trimmingCharacters(in: .whitespacesAndNewlines)))
        return
      }

      let final = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
      if !final.isEmpty {
        do {
          try desk.writeResult(taskID, final)
        } catch {
          // 结果写不进去就是没交付：保留正文，但任务算失败，不能假装完成。
          onUpdate(.finished(text: final, error: "结果没能写进 RESULT.md：" + describe(error)))
          return
        }
      }
      onUpdate(.finished(text: final.isEmpty ? "任务结束，但没有返回文本。" : final,
                         error: nil))
    } catch {
      let partial = streamedText.takeAndClear()
      if !partial.isEmpty {
        fullText += (fullText.isEmpty ? "" : "\n\n") + partial
      }
      let nsError = error as NSError
      let requestCancelled = (error as? URLError)?.code == .cancelled
        || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
      if cancellation.isCancelled || Task.isCancelled || error is CancellationError || requestCancelled {
        onUpdate(.cancelled(text: fullText.trimmingCharacters(in: .whitespacesAndNewlines)))
        return
      }
      // 保留已经流出的正文：跑了几步的中间结果比一片空白有用。
      onUpdate(.finished(text: fullText.trimmingCharacters(in: .whitespacesAndNewlines),
                         error: describe(error)))
    }
  }

  // MARK: - 提示词

  private func systemPrompt() -> String {
    // 数据库是最新工作集；老任务的库里没有 revision 时回退读任务文件夹里的 CONTEXT.md。
    let saved = store.currentContext(taskID: taskID)
    let context = clampText(saved.isEmpty ? desk.readContext(taskID) : saved, limit: 8_000)
    let files = (try? desk.list(taskID: taskID, path: ""))?
      .prefix(60)
      .map { $0.relativePath + ($0.isDirectory ? "/" : "") }
      .joined(separator: "\n") ?? ""
    let folder = desk.taskFolder(taskID).path
    return [
      "你是 Wei，一个会自己整理工作台和上下文的助理。",
      "",
      "当前任务：" + title,
      "用户的原话：" + brief,
      "任务文件夹：" + folder,
      "",
      "任务文件夹里的文件：",
      files.isEmpty ? "（空）" : files,
      "",
      "你自己的工作集（Context，可能为空）：",
      context.isEmpty ? "（空。请先整理一次。）" : context,
      "",
      "最近对话：",
      recentConversation.isEmpty ? "（这是第一个任务）" : recentConversation,
      "",
      "规则：",
      "1. 任务开始时，先用 update_context 写下工作集：已知、假设、待查、来源。阶段切换或拿到重要信息后更新它。",
      "2. 需要材料时用 read_file / list_files；不要假装读过没读过的文件。",
      "3. 产物写到任务文件夹里（write_file）；可以用 make_folder / move_file 整理目录。最终结果写到 RESULT.md。",
      "4. 每次回复先给结论，再给依据；不要客套。完成时不要再调用工具，用一段话总结结果和产物路径。",
      "5. 如果用户在执行中途发来了补充要求（[用户补充要求]），必须在接下来的操作和最终结果中一并满足。"
    ].joined(separator: "\n")
  }

  private func clamp(_ text: String) -> String {
    text.count > 24_000 ? String(text.prefix(24_000)) + "\n…[截断]" : text
  }

  private func clampText(_ text: String, limit: Int) -> String {
    text.count > limit ? String(text.prefix(limit)) + "\n…[截断]" : text
  }

  private func oneLine(_ text: String) -> String {
    let cleaned = text.replacingOccurrences(of: "\n", with: " ")
    return cleaned.count > 120 ? String(cleaned.prefix(120)) + "…" : cleaned
  }

  private func describe(_ error: Error) -> String {
    if let providerError = error as? ProviderError {
      return providerError.description
    }
    return String(describing: error)
  }
}
