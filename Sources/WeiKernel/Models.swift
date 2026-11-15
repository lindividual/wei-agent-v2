import Foundation

/// 一条落盘的事件记录。
///
/// 它是**纯数据**，所以定义在内核里：记录长什么样是内核的事，谁把它写进文件是外面那一层的事。
public struct SessionRecord: Sendable {
  public let seq: Int
  public let timestampMillis: Int64
  public let event: SessionEvent

  public init(seq: Int, timestampMillis: Int64, event: SessionEvent) {
    self.seq = seq; self.timestampMillis = timestampMillis; self.event = event
  }
}

/// 一张随提问一起发出去的图片。
///
/// 两个字段就是**线上格式**的两半：`mimeType` 拼出 `data:` URL 的前缀，`base64` 是载荷。
///
/// 为什么字节存在事件里，而不是存一个路径：图片的来源本来就是临时的 —— 截图落在临时目录、
/// 粘贴的图来自剪贴板，读者几天后翻回这条会话时那些文件早就不在了。而「我当时给它看的是哪张图」
/// 是这段对话的一部分，不是一段随时可以被清理掉的缓存。
public struct ImagePart: Codable, Equatable, Sendable {
  public let mimeType: String
  public let base64: String

  public init(mimeType: String, base64: String) {
    self.mimeType = mimeType
    self.base64 = base64
  }

  /// 模型请求里用的 data URL。
  public var dataURL: String { "data:\(mimeType);base64,\(base64)" }

  /// 图片自己的字节数。base64 每 4 个字符还原 3 字节，末尾的 `=` 是补齐，不算数。
  public var byteCount: Int {
    let padding = base64.hasSuffix("==") ? 2 : (base64.hasSuffix("=") ? 1 : 0)
    return base64.count / 4 * 3 - padding
  }
}

extension ImagePart {
  /// 从**字节**认出这是哪种图。
  ///
  /// 不按扩展名判：截图可以没有扩展名，粘贴来的图干脆没有名字，而一个猜错的 MIME
  /// 会让服务端拒掉整次请求 —— 「认不出来」比「猜一个」诚实，也比它便宜。
  public static func sniff(_ bytes: Data) -> String? {
    if matches(bytes, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
    if matches(bytes, [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
    if matches(bytes, [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
    if matches(bytes, [0x52, 0x49, 0x46, 0x46]), matches(bytes, [0x57, 0x45, 0x42, 0x50], at: 8) {
      return "image/webp"
    }
    if matches(bytes, [0x42, 0x4D]) { return "image/bmp" }
    return nil
  }

  private static func matches(_ bytes: Data, _ signature: [UInt8], at offset: Int = 0) -> Bool {
    guard bytes.count >= offset + signature.count else { return false }
    let start = bytes.startIndex + offset
    for (index, byte) in signature.enumerated() where bytes[start + index] != byte { return false }
    return true
  }
}

/// 会话事件。Context Log 的唯一单位：只追加，永不重写。
/// 压缩是 `summary` 事件（覆盖某个 seq 区间），而不是删除原事件。
///
/// **Codable 是手写的，理由和 `PrimitiveRequest.name` 一样：日志是审计凭据。**
/// 给 `userPrompt` 加 `images` 是一次加字段，而合成的枚举解码把每个标签都当**必填**键 ——
/// 那样所有旧会话会在下一次读的时候当场失效。手写之后两头都对：
/// 缺 `images` 的旧事件照读，空的 `images` 也不写进新日志（格式只在真有图片时才变）。
public enum SessionEvent: Codable, Equatable, Sendable {
  case userPrompt(text: String, images: [ImagePart])
  /// 模型一次可见的输出：文本 + 它请求执行的原语调用
  case modelTurn(text: String, requests: [PrimitiveRequest])
  case codeRun(requestID: String, source: String, outcome: RunOutcome)
  case effect(requestID: String, kind: String, identity: String, outcome: EffectOutcome)
  /// 模型请求了一个本轮不存在的工具。什么也没跑，但必须留一条结果给它 ——
  /// 否则那条 tool_call 在协议上就没有对应的结果。
  case refused(requestID: String, name: String, message: String)
  /// 一次模型调用实报的用量。**紧跟在它的 modelTurn 后面**（顺序由 TurnLoop 保证），
  /// 因为「这次请求看到了什么」要能反推出来，锚才有意义。不回放给模型。
  case usage(Usage)
  /// 模型一次调用的**思考**。它**不进模型可见的上下文** —— 那是模型自己的推理，
  /// 回传回去既不必要，也不是 provider 期望的形态。留在日志里是为了两件事：
  /// 屏幕在模型想事情时要有东西在动，以及事后能回答「它当时在想什么」。
  case reasoning(text: String)
  /// 这条会话是在哪个工作目录里开的。**写在日志最前面，且只在日志为空时写一次** ——
  /// 所以它是会话自己的事实，跟着会话文件走，而不是外面一张映射表里的一个条目。
  case sessionStarted(cwd: String)
  case summary(fromSeq: Int, toSeq: Int, text: String)
  case approval(requestID: String, kind: String, decision: ApprovalDecision)
  case wait(requestID: String, seconds: Double)
  case steer(text: String)
  case error(kind: String, message: String)
  /// 这次运行**撞上了某一项上限**而停。与 `error` 分开是因为它不是故障：
  /// 世界没坏、模型没说错话，只是这一条保险到顶了，人还有下一步可走。
  /// 落盘的理由和别的事件一样 —— 一条会话几天后翻回来，必须能看出当时为什么停在这里，
  /// 而不是只看到「没有收尾的那一句」。
  case stopped(reason: StopReason, message: String)
}

// MARK: - 事件的手写 Codable
//
// 格式就是**现在这个**：外面一层以事件名为键，里面一层以标签为键。
// 除了 `usage`（单个无标签值，直接就是值本身）。每个 case 的名字与标签都必须逐字对得上，
// 因为旧会话文件里写的就是它们 —— 这是读历史，不是设计 API。

extension SessionEvent {
  private enum Name: String, CodingKey {
    case userPrompt, modelTurn, codeRun, effect, refused, usage
    case reasoning, sessionStarted, summary, approval, wait, steer, error, stopped
  }

  private enum Prompt: String, CodingKey { case text, images }
  private enum ModelTurn: String, CodingKey { case text, requests }
  private enum CodeRun: String, CodingKey { case requestID, source, outcome }
  private enum Effect: String, CodingKey { case requestID, kind, identity, outcome }
  private enum Refused: String, CodingKey { case requestID, name, message }
  private enum Reasoning: String, CodingKey { case text }
  private enum SessionStarted: String, CodingKey { case cwd }
  private enum Summary: String, CodingKey { case fromSeq, toSeq, text }
  private enum Approval: String, CodingKey { case requestID, kind, decision }
  private enum Wait: String, CodingKey { case requestID, seconds }
  private enum Steer: String, CodingKey { case text }
  private enum Failure: String, CodingKey { case kind, message }
  private enum Stopped: String, CodingKey { case reason, message }

  public init(from decoder: Decoder) throws {
    let root = try decoder.container(keyedBy: Name.self)
    guard let name = root.allKeys.first else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "事件没有名字"))
    }
    switch name {
    case .userPrompt:
      let fields = try root.nestedContainer(keyedBy: Prompt.self, forKey: .userPrompt)
      let text = try fields.decode(String.self, forKey: .text)
      // 图片是后加的字段：旧事件里没有它，那不是损坏，是那时候还没有这个功能。
      let images = try fields.decodeIfPresent([ImagePart].self, forKey: .images) ?? []
      self = .userPrompt(text: text, images: images)
    case .modelTurn:
      let fields = try root.nestedContainer(keyedBy: ModelTurn.self, forKey: .modelTurn)
      self = .modelTurn(text: try fields.decode(String.self, forKey: .text),
                        requests: try fields.decode([PrimitiveRequest].self, forKey: .requests))
    case .codeRun:
      let fields = try root.nestedContainer(keyedBy: CodeRun.self, forKey: .codeRun)
      self = .codeRun(requestID: try fields.decode(String.self, forKey: .requestID),
                      source: try fields.decode(String.self, forKey: .source),
                      outcome: try fields.decode(RunOutcome.self, forKey: .outcome))
    case .effect:
      let fields = try root.nestedContainer(keyedBy: Effect.self, forKey: .effect)
      self = .effect(requestID: try fields.decode(String.self, forKey: .requestID),
                     kind: try fields.decode(String.self, forKey: .kind),
                     identity: try fields.decode(String.self, forKey: .identity),
                     outcome: try fields.decode(EffectOutcome.self, forKey: .outcome))
    case .refused:
      let fields = try root.nestedContainer(keyedBy: Refused.self, forKey: .refused)
      self = .refused(requestID: try fields.decode(String.self, forKey: .requestID),
                      name: try fields.decode(String.self, forKey: .name),
                      message: try fields.decode(String.self, forKey: .message))
    case .usage:
      self = .usage(try root.decode(Usage.self, forKey: .usage))
    case .reasoning:
      let fields = try root.nestedContainer(keyedBy: Reasoning.self, forKey: .reasoning)
      self = .reasoning(text: try fields.decode(String.self, forKey: .text))
    case .sessionStarted:
      let fields = try root.nestedContainer(keyedBy: SessionStarted.self, forKey: .sessionStarted)
      self = .sessionStarted(cwd: try fields.decode(String.self, forKey: .cwd))
    case .summary:
      let fields = try root.nestedContainer(keyedBy: Summary.self, forKey: .summary)
      self = .summary(fromSeq: try fields.decode(Int.self, forKey: .fromSeq),
                      toSeq: try fields.decode(Int.self, forKey: .toSeq),
                      text: try fields.decode(String.self, forKey: .text))
    case .approval:
      let fields = try root.nestedContainer(keyedBy: Approval.self, forKey: .approval)
      self = .approval(requestID: try fields.decode(String.self, forKey: .requestID),
                       kind: try fields.decode(String.self, forKey: .kind),
                       decision: try fields.decode(ApprovalDecision.self, forKey: .decision))
    case .wait:
      let fields = try root.nestedContainer(keyedBy: Wait.self, forKey: .wait)
      self = .wait(requestID: try fields.decode(String.self, forKey: .requestID),
                   seconds: try fields.decode(Double.self, forKey: .seconds))
    case .steer:
      let fields = try root.nestedContainer(keyedBy: Steer.self, forKey: .steer)
      self = .steer(text: try fields.decode(String.self, forKey: .text))
    case .error:
      let fields = try root.nestedContainer(keyedBy: Failure.self, forKey: .error)
      self = .error(kind: try fields.decode(String.self, forKey: .kind),
                    message: try fields.decode(String.self, forKey: .message))
    case .stopped:
      let fields = try root.nestedContainer(keyedBy: Stopped.self, forKey: .stopped)
      self = .stopped(reason: try fields.decode(StopReason.self, forKey: .reason),
                      message: try fields.decode(String.self, forKey: .message))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var root = encoder.container(keyedBy: Name.self)
    switch self {
    case let .userPrompt(text, images):
      var fields = root.nestedContainer(keyedBy: Prompt.self, forKey: .userPrompt)
      try fields.encode(text, forKey: .text)
      // 空的图片列表不写：一次没有图的提问，日志应该和从前一模一样。
      if !images.isEmpty { try fields.encode(images, forKey: .images) }
    case let .modelTurn(text, requests):
      var fields = root.nestedContainer(keyedBy: ModelTurn.self, forKey: .modelTurn)
      try fields.encode(text, forKey: .text)
      try fields.encode(requests, forKey: .requests)
    case let .codeRun(requestID, source, outcome):
      var fields = root.nestedContainer(keyedBy: CodeRun.self, forKey: .codeRun)
      try fields.encode(requestID, forKey: .requestID)
      try fields.encode(source, forKey: .source)
      try fields.encode(outcome, forKey: .outcome)
    case let .effect(requestID, kind, identity, outcome):
      var fields = root.nestedContainer(keyedBy: Effect.self, forKey: .effect)
      try fields.encode(requestID, forKey: .requestID)
      try fields.encode(kind, forKey: .kind)
      try fields.encode(identity, forKey: .identity)
      try fields.encode(outcome, forKey: .outcome)
    case let .refused(requestID, name, message):
      var fields = root.nestedContainer(keyedBy: Refused.self, forKey: .refused)
      try fields.encode(requestID, forKey: .requestID)
      try fields.encode(name, forKey: .name)
      try fields.encode(message, forKey: .message)
    case let .usage(usage):
      try root.encode(usage, forKey: .usage)
    case let .reasoning(text):
      var fields = root.nestedContainer(keyedBy: Reasoning.self, forKey: .reasoning)
      try fields.encode(text, forKey: .text)
    case let .sessionStarted(cwd):
      var fields = root.nestedContainer(keyedBy: SessionStarted.self, forKey: .sessionStarted)
      try fields.encode(cwd, forKey: .cwd)
    case let .summary(fromSeq, toSeq, text):
      var fields = root.nestedContainer(keyedBy: Summary.self, forKey: .summary)
      try fields.encode(fromSeq, forKey: .fromSeq)
      try fields.encode(toSeq, forKey: .toSeq)
      try fields.encode(text, forKey: .text)
    case let .approval(requestID, kind, decision):
      var fields = root.nestedContainer(keyedBy: Approval.self, forKey: .approval)
      try fields.encode(requestID, forKey: .requestID)
      try fields.encode(kind, forKey: .kind)
      try fields.encode(decision, forKey: .decision)
    case let .wait(requestID, seconds):
      var fields = root.nestedContainer(keyedBy: Wait.self, forKey: .wait)
      try fields.encode(requestID, forKey: .requestID)
      try fields.encode(seconds, forKey: .seconds)
    case let .steer(text):
      var fields = root.nestedContainer(keyedBy: Steer.self, forKey: .steer)
      try fields.encode(text, forKey: .text)
    case let .error(kind, message):
      var fields = root.nestedContainer(keyedBy: Failure.self, forKey: .error)
      try fields.encode(kind, forKey: .kind)
      try fields.encode(message, forKey: .message)
    case let .stopped(reason, message):
      var fields = root.nestedContainer(keyedBy: Stopped.self, forKey: .stopped)
      try fields.encode(reason, forKey: .reason)
      try fields.encode(message, forKey: .message)
    }
  }
}

/// 模型请求执行的原语。四个原语之外没有别的调用形式。
public struct PrimitiveRequest: Codable, Equatable, Sendable {
  public let id: String
  public let primitive: Primitive
  /// 原语参数：run_code 是脚本源码；effect 是 `kind` + 参数；exec 是 argv；wait 是 job id
  public let arguments: String
  /// 模型发来的原始工具名。已知原语时等于 primitive.rawValue；未知时保留原样 ——
  /// 回放给 API 的 assistant.tool_calls 必须与它当时发出的逐字一致，
  /// 拒绝文案里也要点名它到底写了个什么。
  public let name: String

  public init(id: String, primitive: Primitive, arguments: String, name: String? = nil) {
    self.id = id; self.primitive = primitive; self.arguments = arguments
    self.name = name ?? primitive.rawValue
  }

  /// 把模型发来的名字解成原语。**未知的名字不丢弃** —— 它变成一个 unrecognized 请求，
  /// 由驱动回一条可行动的拒绝。静默丢弃会让这次调用从历史里凭空消失。
  public static func decode(id: String, name: String, arguments: String) -> PrimitiveRequest {
    PrimitiveRequest(id: id, primitive: Primitive(rawValue: name) ?? .unrecognized,
                     arguments: arguments, name: name)
  }

  private enum CodingKeys: String, CodingKey { case id, primitive, arguments, name }

  /// 手写解码：name 是后加的字段，旧会话里没有它。
  /// 上下文日志是审计凭据，不能因为加字段就读不出来。
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    primitive = try container.decode(Primitive.self, forKey: .primitive)
    arguments = try container.decode(String.self, forKey: .arguments)
    name = try container.decodeIfPresent(String.self, forKey: .name) ?? primitive.rawValue
  }

  /// 已知原语不重复写 name，日志保持原样。
  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(primitive, forKey: .primitive)
    try container.encode(arguments, forKey: .arguments)
    if name != primitive.rawValue { try container.encode(name, forKey: .name) }
  }
}

public enum Primitive: String, Codable, Equatable, Sendable {
  case runCode = "run_code"
  case effect
  case exec
  case wait
  /// 够向一台 MCP 服务器上的工具（见 AgentCore 的 MCPProtocol）。
  ///
  /// 它**不总是**在声明的清单里：只有这个工作目录配置了服务器，网关才发给模型。
  /// 但它是原语之一而不是能力之一 —— 因为它的执行要过 journal（服务器那边的工具是任意代码，
  /// 可能写、可能取、可能问人），而走 `effect` 的 kind 也能到达同一个地方。
  case mcp
  /// 模型写了一个本轮不存在的工具名。**它不是一个原语**，只是让这个名字有地方落，
  /// 好让驱动回一条它能照着改的拒绝。
  case unrecognized

  /// 本轮向模型声明的原语。unrecognized 不在其中：它表示「没有这个东西」，不是声明。
  /// mcp 也不在：它的声明由 `Toolkit.toolSchemas()` 按「有没有配置服务器」单独决定。
  public static let declared: [Primitive] = [.runCode, .effect, .exec, .wait]
}

/// 幂等等级决定恢复与重试时能不能自动重跑（见 `Journal.claim`）。
public enum Idempotency: String, Codable, Sendable {
  case pure        // 无副作用，随便重放
  case idempotent  // 重复执行结果相同
  case needsKey    // 幂等需要外部 key
  case once        // 不可自动重试，崩溃后必须人裁决
  case session     // 会话内的进程监管：不进 journal，进程随宿主消失
}

public enum ApprovalDecision: String, Codable, Equatable, Sendable {
  case approved, denied, expired
}

/// 模型能申请的越权范围。只列需要人批准才能放开的两种。
public enum AccessScope: String, Codable, Equatable, Sendable {
  case network     // 允许 exec / 脚本联网
  case fullAccess  // 去掉 seatbelt（危险）
}

/// 一次越权申请。`reason` 是模型给的一句话理由，必须原样呈现给人。
public struct ApprovalRequest: Sendable {
  public let requestID: String
  public let scope: AccessScope
  public let reason: String

  public init(requestID: String, scope: AccessScope, reason: String) {
    self.requestID = requestID; self.scope = scope; self.reason = reason
  }
}

/// 同步的人裁决入口：在 agent 线程上调用，返回前人不应继续。
/// 没有批准者时一律按拒绝处理 —— 默认不会静默越权。
public typealias Approver = @Sendable (ApprovalRequest) -> ApprovalDecision

public struct RunOutcome: Codable, Equatable, Sendable {
  // 嵌套类型不继承外层的 `Sendable`，得自己声明 —— 这是个纯值枚举，声明是对的。
  public enum Status: String, Codable, Equatable, Sendable {
    case ok, syntaxError, runtimeError, timeout, outOfMemory, cancelled
  }
  public let status: Status
  public let value: String
  /// 脚本 print 的输出。必须回灌给模型 —— 丢掉它等于掐断 code mode 的主要信息通道。
  public let log: String
  /// 这次执行里发生过的具名 effect 身份，供审计与 diff 展示
  public let effects: [String]

  public init(status: Status, value: String, log: String = "", effects: [String] = []) {
    self.status = status; self.value = value; self.log = log; self.effects = effects
  }

  /// 手写解码：`log` 是后加的字段，早期事件里没有它。
  /// 用合成解码会让旧会话直接读不出来 —— 上下文日志是审计凭据，不能因为加字段就失效。
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    status = try container.decode(Status.self, forKey: .status)
    value = try container.decode(String.self, forKey: .value)
    log = try container.decodeIfPresent(String.self, forKey: .log) ?? ""
    effects = try container.decodeIfPresent([String].self, forKey: .effects) ?? []
  }
}

public struct EffectOutcome: Codable, Equatable, Sendable {
  public enum Status: String, Codable, Equatable, Sendable {
    case applied, replayed, deniedByPolicy, deniedByHuman, failed
  }
  public let status: Status
  public let detail: String

  public init(status: Status, detail: String) {
    self.status = status; self.detail = detail
  }
}

/// 一次模型调用**实际计费**的用量。
///
/// `promptTokens` 是已知事实，不是估算 —— 上下文占用拿它做锚，只有锚之后新增的部分才估。
/// 纯估算的偏差是量过的：参考项目在同一批会话上平均偏低 17%，锚定之后 0.2%。
public struct Usage: Codable, Equatable, Sendable {
  public let promptTokens: Int
  public let completionTokens: Int
  /// 命中前缀缓存的输入 token。它也是 token，只是便宜一个数量级 —— 算钱时不能漏。
  public let cachedTokens: Int

  public init(promptTokens: Int, completionTokens: Int = 0, cachedTokens: Int = 0) {
    self.promptTokens = promptTokens
    self.completionTokens = completionTokens
    self.cachedTokens = cachedTokens
  }
}
