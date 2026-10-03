import Foundation

/// 发给模型的消息。tool 结果必须挂在 assistant 的 tool_calls 上（OpenAI/DeepSeek 协议要求），
/// 所以这里保留 id 而不是把结果拍平成纯文本。
public enum ChatMessage: Sendable {
  case system(String)
  case user(String)
  case assistant(text: String, toolCalls: [ToolCall])
  case tool(id: String, content: String)

  public struct ToolCall: Sendable {
    public let id: String
    public let name: String
    public let arguments: String

    public init(id: String, name: String, arguments: String) {
      self.id = id; self.name = name; self.arguments = arguments
    }
  }
}

/// Context Log -> 模型可见消息的投影。
///
/// 两个不变量：
/// - `summary` 事件覆盖一段 seq 区间，投影时用摘要的那一行替换整段原文，但原事件永不删除；
/// - 只有被记录的事件才会出现在模型眼前（"model-visible means logged"）。
public enum Projection {
  public static func messages(from records: [EventLog.Record], systemPrompt: String) -> [ChatMessage] {
    var messages: [ChatMessage] = [.system(systemPrompt)]

    // 先算出被摘要覆盖的 seq，再逐条投影
    var summarized = Set<Int>()
    for record in records {
      if case let .summary(fromSeq, toSeq, _) = record.event {
        summarized.formUnion(fromSeq...max(fromSeq, toSeq))
      }
    }

    for record in records {
      switch record.event {
      case let .summary(_, _, text):
        messages.append(.user("[早前对话的摘要] \(text)"))
      case .userPrompt, .steer, .modelTurn, .codeRun, .effect, .approval, .wait, .error:
        if summarized.contains(record.seq) { continue }
        messages.append(contentsOf: project(event: record.event))
      }
    }
    return messages
  }

  private static func project(event: SessionEvent) -> [ChatMessage] {
    switch event {
    case let .userPrompt(text):
      return [.user(text)]
    case let .steer(text):
      return [.user("[用户插话] \(text)")]
    case let .modelTurn(text, requests):
      guard !requests.isEmpty else { return [.assistant(text: text, toolCalls: [])] }
      // 模型可见的历史里，它自己发出的请求以 tool_calls 形式回放，结果才有地方挂
      return [.assistant(text: text, toolCalls: requests.map {
        .init(id: $0.id, name: $0.primitive.rawValue, arguments: $0.arguments)
      })]
    case let .codeRun(requestID, _, outcome):
      return [.tool(id: requestID, content: render(outcome))]
    case let .effect(requestID, kind, identity, outcome):
      return [.tool(id: requestID, content: "\(kind) \(identity.prefix(120)) -> \(outcome.status.rawValue): \(outcome.detail)")]
    case let .approval(requestID, kind, decision):
      return [.tool(id: requestID, content: "approval for \(kind): \(decision.rawValue)")]
    case let .wait(requestID, seconds):
      return [.tool(id: requestID, content: "waited \(seconds)s")]
    case let .error(kind, message):
      return [.user("[运行时错误] \(kind): \(message)")]
    case .summary:
      return []  // 上面已处理
    }
  }

  private static func render(_ outcome: RunOutcome) -> String {
    var lines: [String] = []
    switch outcome.status {
    case .ok: break
    case .syntaxError: lines.append("语法错误（脚本未执行）: \(outcome.value)")
    case .runtimeError: lines.append("运行时报错: \(outcome.value)")
    case .timeout: lines.append("执行超时: \(outcome.value)")
    case .outOfMemory: lines.append("超出内存上限: \(outcome.value)")
    case .cancelled: lines.append("执行被用户取消")
    }
    if !outcome.value.isEmpty, outcome.status == .ok { lines.append(outcome.value) }
    // print 输出是模型自己要求的信息，必须原样回传
    if !outcome.log.isEmpty { lines.append("[print]\n" + outcome.log) }
    if !outcome.effects.isEmpty { lines.append("已发生的 effect: \(outcome.effects.count) 次") }
    return lines.joined(separator: "\n")
  }

  /// 粗略 token 预算：没有 tokenizer，用 4 字符/token 估，宁可低估容量。
  public static func estimatedTokens(_ messages: [ChatMessage]) -> Int {
    messages.reduce(0) { total, message in
      switch message {
      case let .system(text), let .user(text): return total + text.count / 4 + 4
      case let .assistant(text, calls): return total + text.count / 4 + 4 + calls.reduce(0) { $0 + $1.arguments.count / 4 }
      case let .tool(_, content): return total + content.count / 4 + 4
      }
    }
  }
}
