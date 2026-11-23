import Foundation

/// 一次模型往返的原始产出。Provider 只负责「把上下文变成一个动作」，不碰循环与持久化。
public struct ModelReply: Sendable {
  public let text: String
  public let requests: [PrimitiveRequest]
  /// provider 报的用量。不是所有 provider、所有传输都报（流式尤其），
  /// 读不到就是 nil —— 那时上下文占用退回纯估算，功能不因此失效。
  public let usage: Usage?
  /// 模型的**思考**。它不进上下文（见 `SessionEvent.reasoning`），
  /// 存在的理由是屏幕：一次提问可能跑十几次模型调用，只推流正文的话，
  /// 模型想事情的那几分钟里界面一片空白，看起来就是卡死。
  public let reasoning: String

  public init(text: String, requests: [PrimitiveRequest], usage: Usage? = nil,
              reasoning: String = "") {
    self.text = text; self.requests = requests; self.usage = usage; self.reasoning = reasoning
  }
}

public protocol Provider: Sendable {
  /// `onTextDelta` 有值时走流式；nil 时一次性返回。UI 靠它显示实时文本。
  /// `onReasoningDelta` 是思考增量，只喂界面、不进上下文。
  /// `onNotice` 用于把「正在重试」这类中间状态透出去，不影响动作语义。
  func complete(messages: [ChatMessage],
                onTextDelta: (@Sendable (String) -> Void)?,
                onReasoningDelta: (@Sendable (String) -> Void)?,
                onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply
}

public extension Provider {
  func complete(messages: [ChatMessage]) throws -> ModelReply {
    try complete(messages: messages, onTextDelta: nil, onReasoningDelta: nil, onNotice: nil)
  }

  func complete(messages: [ChatMessage],
                onTextDelta: (@Sendable (String) -> Void)?) throws -> ModelReply {
    try complete(messages: messages, onTextDelta: onTextDelta, onReasoningDelta: nil, onNotice: nil)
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
                       onReasoningDelta: (@Sendable (String) -> Void)?,
                       onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
    lock.lock()
    promptsSeen.append(messages)
    let reply = replies.isEmpty ? ModelReply(text: "done", requests: []) : replies.removeFirst()
    lock.unlock()

    if simulateStreaming {
      if let onReasoningDelta, !reply.reasoning.isEmpty {
        for chunk in reply.reasoning.split(separator: " ") {
          onReasoningDelta(chunk + " ")
          Thread.sleep(forTimeInterval: 0.03)
        }
      }
      if let onTextDelta {
        for chunk in reply.text.split(separator: " ") {
          onTextDelta(chunk + " ")
          Thread.sleep(forTimeInterval: 0.03)
        }
      }
    } else {
      if let onReasoningDelta, !reply.reasoning.isEmpty { onReasoningDelta(reply.reasoning) }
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
    /// 这个模型能不能看图。默认由模型名推出来（`ImageSupport`），也可以明说 ——
    /// 测试要能分别构造「能看」和「不能看」两种，而不必真的去猜一个名字。
    public var seesImages: Bool

    public init(endpoint: URL, apiKey: String, model: String, temperature: Double = 0.2,
                seesImages: Bool? = nil) {
      self.endpoint = endpoint; self.apiKey = apiKey
      self.model = model; self.temperature = temperature
      self.seesImages = seesImages ?? ImageSupport.seesImages(model: model)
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
  /// 工具 schema。
  ///
  /// `nonisolated(unsafe)` 是**有意的逃生门**：`Any` 不是 Sendable，编译器查不了。
  /// 这里安全是因为它是 `let`、初始化后再不改动，而内容是 `Toolkit.toolSchemas()` 造的
  /// 纯值字面量（字符串与数组），没有一个引用类型。改这个字段之前先看这条。
  nonisolated(unsafe) private let tools: [[String: Any]]

  public init(config: Config, tools: [[String: Any]]) {
    self.config = config; self.tools = tools
  }

  public func complete(messages: [ChatMessage],
                       onTextDelta: (@Sendable (String) -> Void)?,
                       onReasoningDelta: (@Sendable (String) -> Void)?,
                       onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
    var lastError: Error?
    for attempt in 1...RetryPolicy.maxAttempts {
      let emitted = EmittedFlag()
      // 思考与正文共用同一个「已经吐过东西」的标记：思考推出去之后重发，
      // 屏幕上会出现两遍思考，那和正文重复是同一种坏。
      // 闭包类型写出来而不是让它推断：推断出来的那层是非 Sendable 的，
      // 再转成 @Sendable 会触发「may introduce data races」。
      func watch(_ sink: (@Sendable (String) -> Void)?) -> (@Sendable (String) -> Void)? {
        guard let sink else { return nil }
        let wrapped: @Sendable (String) -> Void = { piece in
          emitted.value = true
          sink(piece)
        }
        return wrapped
      }
      let wrapped = watch(onTextDelta)
      let wrappedReasoning = watch(onReasoningDelta)
      do {
        return try perform(messages: messages, onTextDelta: wrapped,
                           onReasoningDelta: wrappedReasoning)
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
                       onTextDelta: (@Sendable (String) -> Void)?,
                       onReasoningDelta: (@Sendable (String) -> Void)?) throws -> ModelReply {
    var body: [String: Any] = [
      "model": config.model,
      "temperature": config.temperature,
      "messages": messages.map { Self.encode($0, seesImages: config.seesImages) },
    ]
    if !tools.isEmpty {
      body["tools"] = tools
      body["tool_choice"] = "auto"
    }
    var request = URLRequest(url: config.endpoint)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 300

    if let onTextDelta {
      body["stream"] = true
      // 让服务端在流末尾补一条 usage。不带这个，OpenAI/vLLM 这类端点流式时根本不报用量，
      // 于是花费上限与上下文锚全部静默退化成估算 —— 用户在设置里看到的上限其实不起作用。
      body["stream_options"] = ["include_usage": true]
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      return try Self.stream(request, onTextDelta: onTextDelta, onReasoningDelta: onReasoningDelta)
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
                     onTextDelta: @escaping @Sendable (String) -> Void,
                     onReasoningDelta: (@Sendable (String) -> Void)? = nil) throws -> ModelReply {
    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var text = ""
    nonisolated(unsafe) var reasoning = ""
    nonisolated(unsafe) var calls: [Int: (id: String, name: String, arguments: String)] = [:]
    nonisolated(unsafe) var failure: Error?
    nonisolated(unsafe) var latestUsage: Usage?
    /// 200 却不是 SSE 时的原文。网关、内容过滤、限流都会用 200 回一个错误体；
    /// 不留下来，报错只能是一句「流结束了」，唯一能定位问题的信息就丢了。
    nonisolated(unsafe) var nonSSE = ""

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
          guard line.hasPrefix("data:") else {
            // 200 的响应体根本不是 SSE（网关把错误塞进了 200）。原文就是诊断信息。
            if nonSSE.count < 600 { nonSSE += line + "\n" }
            continue
          }
          let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
          if payload == "[DONE]" { break }
          guard let data = payload.data(using: .utf8),
                let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
          else { continue }
          // 服务端把错误当成一条事件发出来（内容过滤、限流、网关）。当空成功吞掉的话，
          // TurnLoop 看到 requests 为空就判定「完成」，状态栏写「完成」而用户什么都没看到。
          // `"error": null` 是部分网关每帧都带的字段，它不是错误。
          if let error = root["error"], !(error is NSNull) {
            let message = (error as? [String: Any])?["message"] as? String ?? "\(error)"
            throw ProviderError.malformed("stream reported an error: \(message)")
          }
          // usage 常常单独一条、没有 choices —— 先读它，否则会被下面那个 guard 跳过
          if let usage = root["usage"] as? [String: Any] { latestUsage = Self.usage(from: usage) }
          guard let delta = (root["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
          else { continue }

          // DeepSeek 叫 reasoning_content，别家叫 reasoning。先读它 ——
          // 思考不进上下文，但没有它，模型想事情的那几分钟里屏幕是空的。
          if let piece = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String),
             !piece.isEmpty {
            reasoning += piece
            onReasoningDelta?(piece)
          }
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
        // 一条正文/思考/工具调用都没有，却返回了 200：这不是「模型选择了沉默」，是错误没被识别。
        // 只带 usage 的尾帧（+ [DONE]）也算「什么都没发生」，同样必须响亮失败。
        if text.isEmpty, reasoning.isEmpty, calls.isEmpty {
          let body = nonSSE.trimmingCharacters(in: .whitespacesAndNewlines)
          throw ProviderError.malformed(body.isEmpty
            ? "stream ended without any content or tool calls"
            : "stream ended without any content or tool calls; body: \(body.prefix(300))")
        }
      } catch {
        failure = error
      }
      semaphore.signal()
    }
    semaphore.wait()

    if let failure { throw failure }
    let requests = calls.sorted { $0.key < $1.key }.map { _, call -> PrimitiveRequest in
      PrimitiveRequest.decode(id: call.id.isEmpty ? "call-\(UUID().uuidString.prefix(6))" : call.id,
                              name: call.name,
                              arguments: call.arguments.isEmpty ? "{}" : call.arguments)
    }
    return ModelReply(text: text, requests: requests, usage: latestUsage, reasoning: reasoning)
  }

  /// 一条消息 → 请求体里的一项。
  ///
  /// `seesImages` 只对提问有用，理由见 `ImageSupport`：图片是随提问走的，
  /// 而「这个模型看不看得见」是这一条消息要不要变成 content parts 的唯一理由。
  static func encode(_ message: ChatMessage, seesImages: Bool = true) -> [String: Any] {
    switch message {
    case let .system(text): return ["role": "system", "content": text]
    case let .user(text, images): return user(text: text, images: images, seesImages: seesImages)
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

  /// 读者的提问，带上它附的图。
  ///
  /// **没有图时 content 是一个字符串，不是数组。** 那是上游的默认形状，也是录制下来的请求
  /// 夹具的形状；数组只有图片这一件事需要它，为它把所有消息都改成数组是白改。
  ///
  /// 图按 `data:` URL 送出去 —— 这是 OpenAI 兼容family（DeepSeek 也在内）认的形状：
  /// `{"type":"image_url","image_url":{"url":"data:image/png;base64,…"}}`。
  ///
  /// 模型看不见图时，**图不会静默消失**：它在那个位置留下一句「附图已省略」。
  /// 静默丢掉是最坏的一种处理 —— 读者以为它看了，而模型答的是别的东西，
  /// 双方都没有任何线索说明中间少了什么。
  static func user(text: String, images: [ImagePart], seesImages: Bool) -> [String: Any] {
    guard !images.isEmpty else { return ["role": "user", "content": text] }
    var parts: [[String: Any]] = []
    // 文字在前：先说要它做什么，再说看什么 —— 和读者写下这句话的顺序一致。
    if !text.isEmpty { parts.append(["type": "text", "text": text]) }
    for image in images {
      if seesImages {
        parts.append(["type": "image_url", "image_url": ["url": image.dataURL]])
      } else {
        parts.append(["type": "text", "text": omittedImage])
      }
    }
    return ["role": "user", "content": parts]
  }

  /// 看不见图的模型读到的那一句话。它同时告诉模型「这里本来有张图」，
  /// 这样它至少可以说「我看不了图」，而不是对着空内容编。
  static let omittedImage = "（附图已省略：当前模型看不了图）"

  static func parse(_ data: Data) throws -> ModelReply {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let choices = root["choices"] as? [[String: Any]],
          let message = choices.first?["message"] as? [String: Any]
    else { throw ProviderError.malformed("no choices/message in response") }

    var requests: [PrimitiveRequest] = []
    for (index, call) in ((message["tool_calls"] as? [[String: Any]]) ?? []).enumerated() {
      guard let function = call["function"] as? [String: Any],
            let name = function["name"] as? String else { continue }
      requests.append(PrimitiveRequest.decode(id: call["id"] as? String ?? "call-\(index)",
                                              name: name,
                                              arguments: function["arguments"] as? String ?? "{}"))
    }
    return ModelReply(text: message["content"] as? String ?? "", requests: requests,
                      usage: (root["usage"] as? [String: Any]).map(Self.usage(from:)),
                      reasoning: (message["reasoning_content"] as? String)
                        ?? (message["reasoning"] as? String) ?? "")
  }

  /// 用量字段各家的名字不一样：DeepSeek 是 `prompt_cache_hit_tokens`，
  /// OpenAI 是 `prompt_tokens_details.cached_tokens`。两个都读，读不到就是 0。
  static func usage(from object: [String: Any]) -> Usage {
    let cached = (object["prompt_cache_hit_tokens"] as? Int)
      ?? ((object["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int)
      ?? 0
    return Usage(promptTokens: object["prompt_tokens"] as? Int ?? 0,
                 completionTokens: object["completion_tokens"] as? Int ?? 0,
                 cachedTokens: cached)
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
