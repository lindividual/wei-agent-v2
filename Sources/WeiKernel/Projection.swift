import Foundation

/// 发给模型的消息。tool 结果必须挂在 assistant 的 tool_calls 上（OpenAI/DeepSeek 协议要求），
/// 所以这里保留 id 而不是把结果拍平成纯文本。
public enum ChatMessage: Sendable {
  case system(String)
  /// 读者的提问。图片随文字一起走 —— 它们是同一个动作的两半，
  /// 分开传会让「这条消息带了哪张图」变成两个地方要同意的一件事。
  case user(text: String, images: [ImagePart])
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
  public static func messages(from records: [SessionRecord], systemPrompt: String) -> [ChatMessage] {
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
        messages.append(.user(text: "[早前对话的摘要] \(text)", images: []))
      case .userPrompt, .steer, .modelTurn, .codeRun, .effect, .refused, .approval, .wait, .error,
           .usage, .reasoning, .sessionStarted, .stopped:
        if summarized.contains(record.seq) { continue }
        messages.append(contentsOf: project(event: record.event))
      }
    }
    // 投影出的形状未必是 provider 认得的形状（结果可能缺失或错位），统一在这里修一遍
    return Repair.plan(messages)
  }

  /// 单条记录进模型之后大约占多少 token。切点要按这个从后往前累加。
  public static func estimatedTokens(of event: SessionEvent) -> Int {
    estimatedTokens(project(event: event))
  }

  /// 单条事件投影成消息。压缩要按原样把一段区间交给摘要模型，所以这里是公开的。
  static func project(event: SessionEvent) -> [ChatMessage] {
    switch event {
    case let .userPrompt(text, images):
      // 图片原样进上下文：模型看到的就是读者当时给它看的东西。
      return [.user(text: text, images: images)]
    case let .steer(text):
      return [.user(text: "[用户插话] \(text)", images: [])]
    case let .modelTurn(text, requests):
      guard !requests.isEmpty else { return [.assistant(text: text, toolCalls: [])] }
      // 模型可见的历史里，它自己发出的请求以 tool_calls 形式回放，结果才有地方挂
      // name 用请求里存的原名而不是 primitive.rawValue：模型写了个不存在的工具时，
      // 回放的 tool_calls 必须与它当时发出的逐字一致，否则连拒绝都对不上号
      return [.assistant(text: text, toolCalls: requests.map {
        .init(id: $0.id, name: $0.name, arguments: $0.arguments)
      })]
    case let .codeRun(requestID, _, outcome):
      return [.tool(id: requestID, content: render(outcome))]
    case let .effect(requestID, kind, identity, outcome):
      return [.tool(id: requestID, content: "\(kind) \(identity.prefix(120)) -> \(outcome.status.rawValue): \(outcome.detail)")]
    case .approval:
      // **不投影给模型。** 它的 requestID 是 journal 的 key（或 "user-<scope>"），不是任何一条
      // tool_call 的 id —— 投成 role=tool 就是一条挂不上任何调用的结果，provider 会把整个
      // 请求拒掉。授权这件事模型从两处读得到：能力调用自己的返回值，以及跟着策略走的
      // system prompt。它留在日志里是为了审计。
      return []
    case let .refused(requestID, _, message):
      // 拒绝也是一条结果：它必须挂在那次 tool_call 上，模型才知道自己那次调用怎么了
      return [.tool(id: requestID, content: message)]
    case let .wait(requestID, seconds):
      return [.tool(id: requestID, content: "waited \(seconds)s")]
    case let .error(kind, message):
      return [.user(text: "[运行时错误] \(kind): \(message)", images: [])]
    case .summary, .usage, .reasoning, .sessionStarted:
      // 摘要上面已处理；用量是账单事实；思考是模型自己的推理，回传给它是错的。
      return []
    case .stopped:
      // **撞上限而停不进模型可见的上下文。** 它是「这次运行为什么停在这儿」——
      // 一个关于这条会话的事实，而不是模型说过或做过的事。把它回灌进去，
      // 模型会以为这是谁对它说的话。
      return []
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

  /// 上下文占用：**锚定**出来的，不是估出来的。
  ///
  /// 它是唯一会影响「接下来发生什么」的数字（要和压缩阈值比），而硬边界不能用偏低两成的
  /// 估算去比 —— 比错的方向是「压得太晚」，代价是请求直接超窗被拒。所以：
  ///
  ///     next ≈ 上次 provider 实报的 prompt_tokens + estimate(此后新增的内容)
  ///
  /// 锚点取最后一条 usage 事件，并要求它紧跟在它的 modelTurn 后面（TurnLoop 保证这个顺序）：
  /// 那次请求看到的就是「这条 modelTurn 之前」的全部内容。
  public struct Pressure: Sendable, Equatable {
    public let tokens: Int
    /// true = 锚 + 增量估算；false = 全是估算（还没有任何一次真实调用报过用量）
    public let measured: Bool

    public init(tokens: Int, measured: Bool) {
      self.tokens = tokens; self.measured = measured
    }
  }

  public static func pressure(from records: [SessionRecord],
                              messages: [ChatMessage],
                              systemPrompt: String,
                              toolSchemaTokens: Int) -> Pressure {
    let full = estimatedTokens(messages) + toolSchemaTokens
    guard let anchor = records.lastIndex(where: { if case .usage = $0.event { return true }; return false }),
          anchor >= 1,
          case let .usage(usage) = records[anchor].event,
          case .modelTurn = records[anchor - 1].event
    else { return Pressure(tokens: full, measured: false) }

    // **锚一旦过期就不再是下界。** 摘要在锚之后 = 锚描述的那份 prompt 已经被改写：它里面包着的
    // 那段历史，现在在模型眼前只剩一行摘要，而锚本身**减不掉**。照旧算下去，读数会一直钉在
    // 压缩前的那次请求上 —— 于是「压缩成功」看上去像「压缩没生效」，而硬停在发下一次请求之前
    // 就把这一轮结束了：拿不到新锚，再也出不去。宁可退回估算（口径偏高），也不拿一个已知过期的
    // 数字去停人。
    if let summary = records.lastIndex(where: { if case .summary = $0.event { return true }; return false }),
       summary > anchor {
      return Pressure(tokens: full, measured: false)
    }

    // 那次请求看到的内容 = 这条 modelTurn 之前的所有记录
    let before = Projection.messages(from: Array(records[0..<(anchor - 1)]),
                                     systemPrompt: systemPrompt)
    let beforeTokens = estimatedTokens(before) + toolSchemaTokens
    return Pressure(tokens: usage.promptTokens + max(0, full - beforeTokens), measured: true)
  }

  /// 请求里不在 messages 上的那一部分：工具 schema。每个请求都有，所以必须计入预算。
  public static func toolSchemaTokens(_ schemas: [[String: Any]]) -> Int {
    TokenEstimate.tokens(json: schemas)
  }

  /// 粗略 token 预算。口径偏高，理由见 TokenEstimate ——
  /// 精度不靠它，靠 provider 实报的 prompt_tokens 做锚。
  public static func estimatedTokens(_ messages: [ChatMessage]) -> Int {
    messages.reduce(0) { total, message in
      switch message {
      case let .system(text): return total + TokenEstimate.tokens(text) + 4
      case let .user(text, images):
        return total + TokenEstimate.tokens(text) + 4
          + images.reduce(0) { $0 + TokenEstimate.tokens(image: $1) }
      case let .assistant(text, calls):
        return total + TokenEstimate.tokens(text) + 4
          + calls.reduce(0) { $0 + TokenEstimate.tokens($1.arguments) }
      case let .tool(_, content): return total + TokenEstimate.tokens(content) + 4
      }
    }
  }
}
