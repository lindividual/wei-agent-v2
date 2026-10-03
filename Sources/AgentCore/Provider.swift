import Foundation

/// 一次模型往返的原始产出。Provider 只负责「把上下文变成一个动作」，不碰循环与持久化。
public struct ModelReply: Sendable {
  public let text: String
  public let requests: [PrimitiveRequest]

  public init(text: String, requests: [PrimitiveRequest]) {
    self.text = text; self.requests = requests
  }
}

public protocol Provider: Sendable {
  /// `onTextDelta` 有值时走流式；nil 时一次性返回。UI 靠它显示实时文本。
  /// `onNotice` 用于把「正在重试」这类中间状态透出去，不影响动作语义。
  func complete(messages: [ChatMessage],
                onTextDelta: (@Sendable (String) -> Void)?,
                onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply
}

public extension Provider {
  func complete(messages: [ChatMessage]) throws -> ModelReply {
    try complete(messages: messages, onTextDelta: nil, onNotice: nil)
  }

  func complete(messages: [ChatMessage],
                onTextDelta: (@Sendable (String) -> Void)?) throws -> ModelReply {
    try complete(messages: messages, onTextDelta: onTextDelta, onNotice: nil)
  }
}

/// 限流与瞬时故障的重试策略。
///
/// 只在**还没吐出任何增量**时重试：一旦模型已经开始输出，重发会让 UI 出现重复文本，
/// 而且那意味着请求语义上已经成立了。429/5xx 发生在有副作用之前，重试安全。
enum RetryPolicy {
  static let maxAttempts = 3

  static func isRetryable(_ error: Error) -> Bool {
    guard case let ProviderError.badStatus(code, _) = error else {
      // 网络层错误（连接被重置、超时）同样值得重试
      let nsError = error as NSError
      return nsError.domain == NSURLErrorDomain
    }
    return [408, 409, 425, 429, 500, 502, 503, 504].contains(code)
  }

  static func delay(attempt: Int) -> TimeInterval {
    // 1s, 3s + 抖动，避免多个会话在同一时刻齐步重试
    let base = pow(3.0, Double(attempt - 1))
    return base + Double.random(in: 0...0.4)
  }

  static func describe(_ error: Error) -> String {
    guard case let ProviderError.badStatus(code, body) = error else { return "\(error)" }
    // 服务端把真正的原因塞在 metadata.raw 里，只报 "Provider returned error" 等于没说
    if let data = body.data(using: .utf8),
       let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let error = root["error"] as? [String: Any] {
      let message = error["message"] as? String ?? ""
      let raw = (error["metadata"] as? [String: Any])?["raw"] as? String
      return raw.map { "HTTP \(code): \(message) — \($0)" } ?? "HTTP \(code): \(message)"
    }
    return "HTTP \(code): \(body)"
  }
}

/// 增量是否已经吐出过。用来决定还能不能安全重试。
final class EmittedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var emitted = false
  var value: Bool {
    get { lock.lock(); defer { lock.unlock() }; return emitted }
    set { lock.lock(); emitted = newValue; lock.unlock() }
  }
}

/// 离线 provider：把预设的回合按顺序放出来。测试与「无 key 跑通全链路」都用它。
public final class ScriptedProvider: Provider, @unchecked Sendable {
  private var replies: [ModelReply]
  private let lock = NSLock()
  /// 离线时也逐字吐出文本，让 UI 的流式路径被真的走过一遍
  public var simulateStreaming = false
  public private(set) var promptsSeen: [[ChatMessage]] = []

  public init(_ replies: [ModelReply]) { self.replies = replies }

  public func complete(messages: [ChatMessage],
                       onTextDelta: (@Sendable (String) -> Void)?,
                       onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
    lock.lock()
    promptsSeen.append(messages)
    let reply = replies.isEmpty ? ModelReply(text: "done", requests: []) : replies.removeFirst()
    lock.unlock()

    if simulateStreaming, let onTextDelta {
      for chunk in reply.text.split(separator: " ") {
        onTextDelta(chunk + " ")
        Thread.sleep(forTimeInterval: 0.03)
      }
    } else {
      onTextDelta?(reply.text)
    }
    return reply
  }
}

/// OpenAI 兼容 /chat/completions。DeepSeek、OpenRouter 都是这个形状。
public struct OpenAICompatProvider: Provider {
  public struct Config: Sendable {
    public var endpoint: URL
    public var apiKey: String
    public var model: String
    public var temperature: Double

    public init(endpoint: URL, apiKey: String, model: String, temperature: Double = 0.2) {
      self.endpoint = endpoint; self.apiKey = apiKey
      self.model = model; self.temperature = temperature
    }

    /// 默认服务地址与模型名。界面、命令行、配置三处的兜底值都引用这里，避免各写一份。
    public static let defaultEndpoint = "https://api.deepseek.com"
    public static let defaultModel = "deepseek-chat"

    /// 宽容拼接：用户（和不少工具）习惯直接粘贴完整端点，
    /// 再拼一次 `/chat/completions` 会得到 404，而且 404 很难看出是拼接问题。
    public static func endpoint(from base: String) -> URL? {
      let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      guard !trimmed.isEmpty else { return nil }
      let full = trimmed.hasSuffix("/chat/completions") ? trimmed : trimmed + "/chat/completions"
      return URL(string: full)
    }

    /// 用户填的服务地址是否真的能用。比 `endpoint(from:)` 严：必须有 http/https 与主机名。
    /// 拼接本身是宽容的（`"abc"` 也能拼出一个相对 URL），拿它当校验会放过打错的地址，
    /// 于是错误只能等到真正发请求时才爆出来。
    public static func isUsableAddress(_ raw: String) -> Bool {
      guard let url = endpoint(from: raw),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host, !host.isEmpty else { return false }
      return true
    }
  }

  private let config: Config
  private let tools: [[String: Any]]

  public init(config: Config, tools: [[String: Any]]) {
    self.config = config; self.tools = tools
  }

  public func complete(messages: [ChatMessage],
                       onTextDelta: (@Sendable (String) -> Void)?,
                       onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
    var lastError: Error?
    for attempt in 1...RetryPolicy.maxAttempts {
      let emitted = EmittedFlag()
      let wrapped: (@Sendable (String) -> Void)? = onTextDelta.map { sink in
        { piece in
          emitted.value = true
          sink(piece)
        }
      }
      do {
        return try perform(messages: messages, onTextDelta: wrapped)
      } catch {
        lastError = error
        guard attempt < RetryPolicy.maxAttempts,
              RetryPolicy.isRetryable(error),
              !emitted.value          // 已经开始输出就不能重发，否则 UI 会看到重复文本
        else { throw error }
        let wait = RetryPolicy.delay(attempt: attempt)
        onNotice?("请求失败（\(RetryPolicy.describe(error))），\(String(format: "%.1f", wait))s 后进行第 \(attempt + 1) 次尝试")
        Thread.sleep(forTimeInterval: wait)
      }
    }
    throw lastError ?? ProviderError.malformed("no attempt was made")
  }

  private func perform(messages: [ChatMessage],
                       onTextDelta: (@Sendable (String) -> Void)?) throws -> ModelReply {
    var body: [String: Any] = [
      "model": config.model,
      "temperature": config.temperature,
      "messages": messages.map(Self.encode),
      "tools": tools,
      "tool_choice": "auto",
    ]
    var request = URLRequest(url: config.endpoint)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 300

    if let onTextDelta {
      body["stream"] = true
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      return try Self.stream(request, onTextDelta: onTextDelta)
    }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try Self.send(request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
    guard (200..<300).contains(status) else {
      throw ProviderError.badStatus(code: status, body: String((String(data: data, encoding: .utf8) ?? "").prefix(500)))
    }
    return try Self.parse(data)
  }

  /// SSE 流式：文本增量直接抛给 UI，工具调用参数分片累积后重组。
  ///
  /// 这里用 Task + 信号量把异步的 URLSession.bytes 桥回同步函数 —— 调用方是 agent 线程而不是主线程，
  /// 所以阻塞它是安全的（主线程绝不能进来）。
  static func stream(_ request: URLRequest,
                     onTextDelta: @escaping @Sendable (String) -> Void) throws -> ModelReply {
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var text = ""
    nonisolated(unsafe) var calls: [Int: (id: String, name: String, arguments: String)] = [:]
    nonisolated(unsafe) var failure: Error?

    Task {
      do {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
          // 失败时把响应体读出来：只报 "stream rejected" 等于把唯一的诊断信息丢掉
          var body = ""
          for try await line in bytes.lines {
            body += line + "\n"
            if body.count > 600 { break }
          }
          throw ProviderError.badStatus(code: status, body: body.isEmpty ? "(empty body)" : body)
        }
        for try await line in bytes.lines {
          guard line.hasPrefix("data:") else { continue }
          let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
          if payload == "[DONE]" { break }
          guard let data = payload.data(using: .utf8),
                let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let delta = (root["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
          else { continue }

          if let piece = delta["content"] as? String, !piece.isEmpty {
            text += piece
            onTextDelta(piece)
          }
          for call in (delta["tool_calls"] as? [[String: Any]]) ?? [] {
            let index = call["index"] as? Int ?? 0
            var current = calls[index] ?? (id: "", name: "", arguments: "")
            if let id = call["id"] as? String { current.id = id }
            if let function = call["function"] as? [String: Any] {
              if let name = function["name"] as? String { current.name += name }
              if let arguments = function["arguments"] as? String { current.arguments += arguments }
            }
            calls[index] = current
          }
        }
      } catch {
        failure = error
      }
      semaphore.signal()
    }
    semaphore.wait()

    if let failure { throw failure }
    let requests = calls.sorted { $0.key < $1.key }.compactMap { _, call -> PrimitiveRequest? in
      guard let primitive = Primitive(rawValue: call.name) else { return nil }
      return PrimitiveRequest(id: call.id.isEmpty ? "call-\(UUID().uuidString.prefix(6))" : call.id,
                              primitive: primitive,
                              arguments: call.arguments.isEmpty ? "{}" : call.arguments)
    }
    return ModelReply(text: text, requests: requests)
  }

  static func encode(_ message: ChatMessage) -> [String: Any] {
    switch message {
    case let .system(text): return ["role": "system", "content": text]
    case let .user(text): return ["role": "user", "content": text]
    case let .assistant(text, calls):
      guard !calls.isEmpty else { return ["role": "assistant", "content": text] }
      return [
        "role": "assistant",
        "content": text,
        "tool_calls": calls.map { call in
          ["id": call.id, "type": "function",
           "function": ["name": call.name, "arguments": call.arguments]]
        },
      ]
    case let .tool(id, content): return ["role": "tool", "tool_call_id": id, "content": content]
    }
  }

  static func parse(_ data: Data) throws -> ModelReply {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let choices = root["choices"] as? [[String: Any]],
          let message = choices.first?["message"] as? [String: Any]
    else { throw ProviderError.malformed("no choices/message in response") }

    var requests: [PrimitiveRequest] = []
    for (index, call) in ((message["tool_calls"] as? [[String: Any]]) ?? []).enumerated() {
      guard let function = call["function"] as? [String: Any],
            let name = function["name"] as? String,
            let primitive = Primitive(rawValue: name) else { continue }
      let arguments = function["arguments"] as? String ?? "{}"
      requests.append(PrimitiveRequest(id: call["id"] as? String ?? "call-\(index)",
                                       primitive: primitive, arguments: arguments))
    }
    return ModelReply(text: message["content"] as? String ?? "", requests: requests)
  }

  /// URLSession 的同步桥：turn 循环自身是同步的，唯一长时间阻塞的点在这里。
  /// 将来换流式只改这一个函数。
  private static func send(_ request: URLRequest) throws -> (Data, URLResponse) {
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: Result<(Data, URLResponse), Error>?
    URLSession.shared.dataTask(with: request) { data, response, error in
      if let error { result = .failure(error) }
      else if let data, let response { result = .success((data, response)) }
      else { result = .failure(ProviderError.malformed("empty response")) }
      semaphore.signal()
    }.resume()
    semaphore.wait()
    switch result {
    case let .success(pair): return pair
    case let .failure(error): throw error
    case nil: throw ProviderError.malformed("no result")
    }
  }
}

public enum ProviderError: Error, CustomStringConvertible {
  case badStatus(code: Int, body: String)
  case malformed(String)

  public var description: String {
    switch self {
    case let .badStatus(code, body): return "provider returned HTTP \(code): \(body)"
    case let .malformed(why): return "provider response malformed: \(why)"
    }
  }
}
