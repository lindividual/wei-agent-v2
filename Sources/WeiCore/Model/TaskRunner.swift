import AgentCore
import Foundation

/// 任务的结束状态。和 TaskStatus 分开：这是 runner 层的「模型声明了什么」，
/// TaskBoard 再映射成持久化状态。
enum TaskOutcome: Sendable, Equatable {
  /// finish_task status=done，或自然结束且写出了 RESULT.md。
  case done
  /// finish_task status=partial，或步数用完没声明完成。
  case partial(String)
  /// finish_task status=blocked，或执行出错。
  case failed(String)
}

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
  /// 完成、部分完成或失败。失败/部分完成时 `text` 里是已经流出来的部分正文 ——
  /// 不能因为最后一次调用失败就把用户已经看到的文字清空。
  case finished(text: String, outcome: TaskOutcome)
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

/// 任务 prompt 里会变的那部分：最近对话 + 记忆锚点 + 相关记忆页 + 已发布产出。
///
/// TaskBoard 在主线程算好整段文本丢进来，runner 每步重建 system prompt 时取快照 ——
/// 任务跑起来后对话再变、记忆库再更新，它下一步就能看到，不用重启任务。
final class TaskContextFeed: @unchecked Sendable {
  private let lock = NSLock()
  private var text: String

  init(_ text: String) { self.text = text }

  func update(_ new: String) {
    lock.lock(); text = new; lock.unlock()
  }

  var snapshot: String {
    lock.lock(); defer { lock.unlock() }
    return text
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
  /// 动态上下文（最近对话/记忆/产出），TaskBoard 持续刷新。
  let feed: TaskContextFeed
  let maxSteps: Int
  let cancellation = Cancellation()
  let steerQueue = SteerQueue()
  private let taskLock = NSLock()
  private var taskHandle: Task<Void, Never>?

  init(taskID: String, title: String, brief: String, desk: Desk, store: SQLiteStore,
       provider: Provider, feed: TaskContextFeed, maxSteps: Int = 100) {
    self.taskID = taskID
    self.title = title
    self.brief = brief
    self.desk = desk
    self.store = store
    self.provider = provider
    self.feed = feed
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
    var outcome: TaskOutcome?
    var endedNaturally = false
    let streamedText = StreamedText()
    do {
      _ = try desk.ensureTask(taskID)
      try desk.writeBrief(taskID, "# " + title + "\n\n" + brief)
      store.appendTaskEvent(taskID: taskID, kind: "start", payload: title)

      var messages: [ChatMessage] = [
        .system(systemPrompt()),
        .user(text: brief, images: [])
      ]
      var step = 0
      var lastStateKey = ""

      while step < maxSteps && !cancellation.isCancelled {
        step += 1
        store.appendTaskEvent(taskID: taskID, kind: "model_call", payload: "第 \(step) 步")

        let steers = steerQueue.drain()
        for s in steers {
          onUpdate(.step("插话 · " + oneLine(s)))
          store.appendTaskEvent(taskID: taskID, kind: "steer", payload: oneLine(s))
          messages.append(.user(text: "[用户补充要求] " + s, images: []))
        }

        if Self.foldHistory(&messages) {
          store.appendTaskEvent(taskID: taskID, kind: "fold", payload: "历史超限，旧工具结果已折叠")
          onUpdate(.step("上下文超限，旧工具结果已折叠"))
        }

        let snap = stateSnapshot(step: step)
        var stateText = snap.header
        if snap.key != lastStateKey {
          stateText += "\n\n" + snap.body
          lastStateKey = snap.key
        }
        messages.append(.user(text: stateText, images: []))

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

        var finishRequest: PrimitiveRequest?
        for request in reply.requests {
          if cancellation.isCancelled { break }
          if request.name == "finish_task" {
            finishRequest = request
            onUpdate(.step("finish_task · 声明结束"))
            messages.append(.tool(id: request.id, content: "已记录结束状态"))
            continue
          }
          let result = WeiTools.execute(name: request.name,
                                        arguments: request.arguments,
                                        taskID: taskID,
                                        desk: desk,
                                        store: store)
          onUpdate(.step(request.name + " · " + oneLine(result)))
          store.appendTaskEvent(taskID: taskID, kind: "tool", payload: request.name)
          messages.append(.tool(id: request.id, content: clamp(result)))
        }

        if let finishRequest {
          outcome = Self.parseOutcome(finishRequest)
          break
        }
        if reply.requests.isEmpty {
          if steerQueue.hasSteers {
            continue
          }
          endedNaturally = true
          break
        }
      }

      if cancellation.isCancelled {
        store.appendTaskEvent(taskID: taskID, kind: "cancelled")
        onUpdate(.cancelled(text: fullText.trimmingCharacters(in: .whitespacesAndNewlines)))
        return
      }

      let final = fullText.trimmingCharacters(in: .whitespacesAndNewlines)

      // finish_task 优先；没有声明时：自然结束=完成，步数用完=部分完成。
      // 「跑满步数」和「交付结果」是两件事，不能混。
      let resolved: TaskOutcome
      if let outcome {
        resolved = outcome
      } else if endedNaturally {
        resolved = .done
      } else {
        resolved = .partial("达到第 \(maxSteps) 步上限，任务没有声明完成")
      }

      switch resolved {
      case .done:
        let text = final.isEmpty ? "任务结束，但没有返回文本。" : final
        // RESULT.md 优先用模型 write_file 写下的成品；它没写才拿流式正文兜底。
        // 反过来的话，收尾时会把精心写好的报告覆盖成「我先建立工作集」这种过程旁白。
        if !final.isEmpty && !hasWrittenResult() {
          do {
            try desk.writeResult(taskID, final)
          } catch {
            // 结果写不进去就是没交付：保留正文，但任务算失败，不能假装完成。
            onUpdate(.finished(text: text,
                               outcome: .failed("结果没能写进 RESULT.md：" + describe(error))))
            store.appendTaskEvent(taskID: taskID, kind: "error",
                                  payload: "RESULT.md 写入失败")
            return
          }
        }
        store.appendTaskEvent(taskID: taskID, kind: "finish", payload: "done")
        onUpdate(.finished(text: text, outcome: .done))

      case let .partial(note):
        // 部分完成也尽量留 RESULT.md：已有产出比没有强，但状态不装成 done。
        // 同样不覆盖模型自己写下的版本 —— partial 的成品也是成品。
        if !final.isEmpty && !hasWrittenResult() {
          try? desk.writeResult(taskID, final)
        }
        store.appendTaskEvent(taskID: taskID, kind: "finish", payload: "partial " + note)
        onUpdate(.finished(text: final.isEmpty ? note : final, outcome: .partial(note)))

      case let .failed(reason):
        store.appendTaskEvent(taskID: taskID, kind: "finish", payload: "failed " + reason)
        onUpdate(.finished(text: final, outcome: .failed(reason)))
      }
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
      store.appendTaskEvent(taskID: taskID, kind: "error", payload: String(describing: error))
      onUpdate(.finished(text: fullText.trimmingCharacters(in: .whitespacesAndNewlines),
                         outcome: .failed(describe(error))))
    }
  }

  /// finish_task 的参数 → TaskOutcome。解析不了按 done 处理：
  /// 模型既然声明结束，区别只在状态标注，不该让一次坏 JSON 卡住任务。
  private static func parseOutcome(_ request: PrimitiveRequest) -> TaskOutcome {
    guard let data = request.arguments.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let status = json["status"] as? String else { return .done }
    let note = (json["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    switch status {
    case "partial": return .partial(note.isEmpty ? "模型标记为部分完成" : note)
    case "blocked": return .failed(note.isEmpty ? "任务需要用户补充信息才能继续" : "需要补充：" + note)
    default: return .done
    }
  }

  // MARK: - 提示词

  /// system prompt 在一次任务里逐字节不变 —— 这是前缀缓存的命门：
  /// 每步都变的内容（步数、文件清单、工作集、动态背景）必须走消息流尾部的
  /// [状态] 快照；进这里等于每步把几万 token 的缓存全部作废（live eval 实测 4%）。
  private func systemPrompt() -> String {
    let folder = desk.taskFolder(taskID).path
    return [
      "你是 Wei 的一个后台任务 agent，独立完成一件交付物。",
      "",
      "当前任务：" + title,
      "用户的原话：" + brief,
      "任务文件夹：" + folder,
      "",
      "执行中你会不断收到 [状态] 消息：第几步、剩余预算、最新文件清单、你的工作集和动态背景。文件清单与工作集只在变化时重复给出，没看到更新就以上一次为准。",
      "",
      "规则：",
      "1. 任务开始时，先用 update_context 写下工作集：已知、假设、待查、来源。阶段切换或拿到重要信息后更新它。",
      "2. 需要材料时用 read_file / list_files；不要假装读过没读过的文件。",
      "3. 要引用历史对话、过去任务或已发布产出时，用 search_history 检索、read_output 读产出原文。",
      "4. 需要最新或外部信息时，用 web_search 找来源、用 fetch_url 抓原文；不要说无法联网。工具失败时写明失败原因，换关键词或来源再试。",
      "5. 产物写到任务文件夹里（write_file）；可以用 make_folder / move_file 整理目录。重要产出用 publish_output 发布。最终结果写到 RESULT.md。",
      "6. 每次回复先给结论，再给依据；不要客套。",
      "7. 结束时调用 finish_task 声明状态：done=完成，partial=做了一部分，blocked=需要用户补充信息。自然收尾（不再调工具）也算 done，但尽量显式声明。",
      "8. 如果用户在执行中途发来了补充要求（[用户补充要求]），必须在接下来的操作和最终结果中一并满足。"
    ].joined(separator: "\n")
  }

  /// 超长历史折叠。tool 结果是膨胀主力（一次 fetch 几万字），而模型本该
  /// 把要点消化进工作集 —— 旧结果留在原文里只是烧钱 + 加速撞上下文上限。
  /// 超过 maxChars 后，尾部 keepTail 条之前的 tool 结果折叠成 stub：
  /// 消息结构不动（tool_call 配对不能断），前缀缓存破一次，之后每步都受益。
  /// 这是 100 步任务能活到终点的生存机制，不是纯粹的成本优化。
  static func foldHistory(_ messages: inout [ChatMessage], keepTail: Int = 10, maxChars: Int = 60_000) -> Bool {
    let total = messages.reduce(0) { $0 + messageChars($1) }
    guard total > maxChars, messages.count > keepTail + 2 else { return false }
    let cutoff = messages.count - keepTail
    var folded = false
    for i in 1..<cutoff {
      if case let .tool(id, content) = messages[i], content.count > 400 {
        messages[i] = .tool(id: id, content: "[已折叠，要点应已进工作集] " + String(content.prefix(120)))
        folded = true
      }
    }
    return folded
  }

  private static func messageChars(_ message: ChatMessage) -> Int {
    switch message {
    case let .system(text): return text.count
    case let .user(text, _): return text.count
    case let .assistant(text, calls): return text.count + calls.count * 200
    case let .tool(_, content): return content.count
    }
  }

  /// 每步追加到消息流尾部的状态快照，拆两段：
  /// header 每步都发（步数+预算压力，几十 token）；
  /// body 是易变的大块（文件清单/工作集/动态背景）—— 内容没变就不重发，
  /// 它已经躺在历史消息里，重发只是白花未命中缓存的 token。
  private func stateSnapshot(step: Int) -> (key: String, header: String, body: String) {
    let saved = store.currentContext(taskID: taskID)
    let context = clampText(saved.isEmpty ? desk.readContext(taskID) : saved, limit: 8_000)
    let files = (try? desk.list(taskID: taskID, path: ""))?
      .prefix(60)
      .map { $0.relativePath + ($0.isDirectory ? "/" : "") }
      .joined(separator: "\n") ?? ""
    let dynamic = feed.snapshot
    var bodyParts = [
      "任务文件夹里的文件：",
      files.isEmpty ? "（空）" : files,
      "",
      "你的工作集：",
      context.isEmpty ? "（空。请先整理一次。）" : context,
    ]
    if !dynamic.isEmpty {
      bodyParts += ["", dynamic]
    }
    let body = bodyParts.joined(separator: "\n")
    let left = maxSteps - step
    var header = "[状态] 第 \(step) 步 / 共 \(maxSteps) 步。"
    if left <= 3 {
      header += "只剩 \(left) 步：停止继续检索，用已有材料写 RESULT.md 并调用 finish_task；信息不全就声明 partial 并写清缺什么。"
    } else {
      header += "检索够用就早点开始写产出，不要把步数全花在搜集上。"
    }
    return (body, header, body)
  }

  /// 模型有没有已经用 write_file 交出 RESULT.md。
  /// 有的话收尾不再用流式正文覆盖 —— 旁白不是交付物。
  private func hasWrittenResult() -> Bool {
    guard let content = try? desk.read(taskID: taskID, path: "RESULT.md") else { return false }
    return !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
    ErrorCopy.userFacing(error)
  }
}
