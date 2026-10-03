import Foundation

/// 会话事件。Context Log 的唯一单位：只追加，永不重写。
/// 压缩是 `summary` 事件（覆盖某个 seq 区间），而不是删除原事件。
public enum SessionEvent: Codable, Equatable, Sendable {
  case userPrompt(text: String)
  /// 模型一次可见的输出：文本 + 它请求执行的原语调用
  case modelTurn(text: String, requests: [PrimitiveRequest])
  case codeRun(requestID: String, source: String, outcome: RunOutcome)
  case effect(requestID: String, kind: String, identity: String, outcome: EffectOutcome)
  case summary(fromSeq: Int, toSeq: Int, text: String)
  case approval(requestID: String, kind: String, decision: ApprovalDecision)
  case wait(requestID: String, seconds: Double)
  case steer(text: String)
  case error(kind: String, message: String)
}

/// 模型请求执行的原语。四个原语之外没有别的调用形式。
public struct PrimitiveRequest: Codable, Equatable, Sendable {
  public let id: String
  public let primitive: Primitive
  /// 原语参数：run_code 是脚本源码；effect 是 `kind` + 参数；exec 是 argv；wait 是 job id
  public let arguments: String

  public init(id: String, primitive: Primitive, arguments: String) {
    self.id = id; self.primitive = primitive; self.arguments = arguments
  }
}

public enum Primitive: String, Codable, Equatable, Sendable {
  case runCode = "run_code"
  case effect
  case exec
  case wait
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
  public enum Status: String, Codable, Equatable {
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
  public enum Status: String, Codable, Equatable {
    case applied, replayed, deniedByPolicy, deniedByHuman, failed
  }
  public let status: Status
  public let detail: String

  public init(status: Status, detail: String) {
    self.status = status; self.detail = detail
  }
}
