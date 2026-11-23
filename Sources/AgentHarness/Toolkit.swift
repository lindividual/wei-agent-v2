import CryptoKit
import Foundation
import AgentCore

/// 能力面装配。三处共用同一份能力表，所以不可能漂移：
/// 1. 注入 QuickJS 的宿主函数（模型写代码时调用）
/// 2. 发给模型的 tool schema（`run_code` / `effect` / `exec` / `wait`）
/// 3. `effect` 原语的直接调用路径（模型不想写代码时）
public final class Toolkit {
  public let workspace: Workspace
  public let journal: Journal
  public let executor: Executor
  public var policy: SandboxPolicy
  public let sessionID: String
  public let limits: CodeRuntime.Limits
  /// 上下文预算：单次能力输出与 print 上限都由它派生，避免一次读取吃掉整个上下文。
  public let budget: ContextBudget
  /// 后台进程监管（job_*）。宿主退出前要 stopAll，否则留下孤儿进程。
  public let jobs: JobManager
  /// 越权申请的裁决入口。为 nil 时一律拒绝（默认不越权）。
  public var approver: Approver?
  /// 每次裁决的通知口，TurnLoop 用它把决定写进 Context Log（可审计）。
  public var approvalObserver: ((ApprovalRequest, ApprovalDecision) -> Void)?
  /// 这个工作目录的 MCP 服务器。
  ///
  /// 为 nil、或一台都没配时，网关既不在能力表里，也不在发给模型的 schema 里 ——
  /// 于是没有服务器的机器发出去的请求与这个功能出现之前逐字节相同。
  public var mcp: MCPHub?
  /// 这个工作目录里能看到的技能。为 nil、或一个都没有时，system prompt 一字节不变。
  public var skills: SkillLibrary?

  /// 能力表：改动这里会同时改掉注入面、schema 与投影。
  /// summary 里必须写清空集与边界，否则模型只能靠猜（真实运行中踩过 grep 哨兵串的坑）。
  public static let capabilities: [CodeRuntime.Capability] = [
    .init("grep", ["pattern", "path"],
          summary: "递归搜索，返回 `path:line: 内容`；pattern 按正则解析（无法解析时按字面量）；无匹配返回空串"),
    .init("read", ["path"], summary: "返回文件内容（UTF-8），超长会截断并标注；传目录会报错并提示改用 list"),
    .init("list", ["path"], summary: "返回该目录下的条目名，每行一个（不递归）；空目录返回空串"),
    .init("write", ["path", "content"], summary: "整文件覆写，返回写入字节数"),
    .init("edit", ["path", "find", "replace"], summary: "首次出现的文本替换；找不到 find 会失败且不修改文件"),
    .init("exec", ["command"], summary: "沙箱内执行 shell，返回 exit 码与输出"),
    .init("request_access", ["scope", "reason"],
          summary: "申请超出当前沙箱档位的权限。scope 取 network（允许联网）或 fullAccess（去掉沙箱）；"
            + "需用户批准，本会话内有效，被拒绝后不再询问。reason 用一句话说明为什么需要"),
    .init("job_start", ["command"], summary: "在沙箱里后台启动一条命令，立即返回 job id；用 job_output 取增量输出"),
    .init("job_output", ["id"], summary: "取某个后台 job 自上次读取以来的输出，并附带 running/exited 状态；未知 id 报错"),
    .init("job_wait", ["id", "seconds"], summary: "最多等若干秒直到 job 结束，返回状态与增量输出"),
    .init("job_stop", ["id"], summary: "终止某个后台 job，返回状态"),
  ]

  /// 这个实例真正拿在手上的能力表：内置的那些，加上（只在配置了 MCP 服务器时）MCP 网关。
  ///
  /// **有条件的只有网关**，理由见 `MCPProtocol`：一台服务器都没配的机器，不该在提示词里读到、
  /// 也不该在请求体里带上一个够不到任何地方的 mcp。其余能力一字不动。
  public var capabilities: [CodeRuntime.Capability] {
    Self.capabilities + (mcp?.hasConfiguredServers == true ? [MCPProtocol.capability()] : [])
  }

  /// 幂等等级。读类不过门（重放它们没有代价），写类必须过门。
  /// `session` 表示「会话内的进程监管」：进程随宿主消失，重启后无从重放，
  /// 而且内容寻址去重会挡住合法的重复启动（同一命令起两个服务）。所以不进 journal。
  public static let idempotency: [String: Idempotency] = [
    "read": .pure, "list": .pure, "grep": .pure,
    "write": .idempotent, "edit": .idempotent, "exec": .needsKey,
    "request_access": .needsKey,
    // 网关：服务器那边的工具是任意代码，可能写、可能取、可能问人 —— 与 exec 同一档。
    "mcp": .needsKey,
    "job_start": .session, "job_output": .session, "job_wait": .session, "job_stop": .session,
  ]

  public init(workspace: Workspace, journal: Journal, policy: SandboxPolicy,
              sessionID: String, limits: CodeRuntime.Limits = .init(),
              budget: ContextBudget = .init(windowTokens: 65_536),
              executor: Executor = Executor(),
              mcp: MCPHub? = nil, skills: SkillLibrary? = nil) {
    self.mcp = mcp
    self.skills = skills
    self.workspace = workspace
    self.journal = journal
    self.policy = policy
    self.sessionID = sessionID
    self.budget = budget
    // print 上限永远不高于单次输出预算
    self.limits = CodeRuntime.Limits(memoryBytes: limits.memoryBytes,
                                     timeoutMillis: limits.timeoutMillis,
                                     stackBytes: limits.stackBytes,
                                     maxOutputBytes: min(limits.maxOutputBytes, budget.perCallOutputBytes))
    self.executor = executor
    self.jobs = JobManager(maxOutputBytes: budget.perCallOutputBytes)
  }

  /// 处理函数要引用 self，所以运行时是 lazy 的。
  /// 这个进程内实例现在只用于生成 surface 文档与测试；真正执行脚本走 `runScript`。
  public private(set) lazy var runtime: CodeRuntime = makeRuntime(limits: limits)

  /// 工具 schema 每个请求都进请求体，是每个请求的固定开销。缓存它：它只由能力表决定，
  /// 而能力表是 static let。
  public private(set) lazy var toolSchemaTokens = Projection.toolSchemaTokens(toolSchemas())

  /// 是否用 seatbelt 包住 helper。诊断时可关。
  public var sandboxHelper = true
  /// 显式指定 helper 路径（测试注入用）。nil 时按「与当前可执行文件同目录」查找。
  public var helperURL: URL?

  /// 独立进程执行器。helper 找不到时为 nil（那时退回进程内，并在结果里声明降级）。
  public private(set) lazy var outOfProcess: OutOfProcessRuntime? = {
    try? OutOfProcessRuntime(config: .init(limits: limits, sandbox: sandboxHelper,
                                           workspace: workspace.root),
                             helperURL: helperURL)
  }()

  /// 执行模型写的脚本。默认在独立进程 + seatbelt 里跑。
  public func runScript(_ source: String, shouldCancel: (() -> Bool)? = nil) -> CodeRuntime.Outcome {
    let outcome: CodeRuntime.Outcome
    if let runner = outOfProcess {
      outcome = runner.execute(source, capabilities: capabilities,
                               handlers: handlers(), shouldCancel: shouldCancel)
    } else {
      // 降级必须说出来：静默地在主进程里跑不可信代码是最糟的失败方式
      let inProcess = runtime.execute(source, shouldCancel: shouldCancel)
      outcome = CodeRuntime.Outcome(status: inProcess.status,
                                    value: inProcess.value
                                      + "\n⚠️ wei-runtime 不可用，本次在进程内执行（无进程隔离与 seatbelt）",
                                    log: inProcess.log, invocations: inProcess.invocations)
    }
    // 返回值与 print 同样过预算闸
    return CodeRuntime.Outcome(status: outcome.status, value: budgetClamp(outcome.value),
                               log: budgetClamp(outcome.log), invocations: outcome.invocations)
  }

  public func makeRuntime(limits: CodeRuntime.Limits) -> CodeRuntime {
    CodeRuntime(limits: limits, capabilities: capabilities, handlers: handlers())
  }

  public func handlers() -> [String: CodeRuntime.Handler] {
    var table: [String: CodeRuntime.Handler] = [:]
    for capability in capabilities {
      table[capability.name] = { [weak self] args in
        guard let self else { return "runtime 已释放" }
        guard args.count == capability.parameters.count else {
          return "\(capability.name)(\(capability.parameters.joined(separator: ", "))) 需要 \(capability.parameters.count) 个参数"
        }
        return invokeCapability(kind: capability.name, arguments: args).text
      }
    }
    return table
  }

  // MARK: - 唯一的过门点

  /// 所有能力调用都走这里。按幂等等级分流：
  /// - `pure`：直接执行，不进 journal（读操作没有重放代价）
  /// - `session`：会话内进程监管，同样不进 journal（见能力表注释）
  /// - 其他：claim -> 执行 -> settle。命中 resolved 零执行直接返回；命中 denied 永久拒绝；
  ///   停在 running 说明上次结果未知，绝不自动重跑（write 不幂等），交给模型确认现状。
  public func invokeCapability(kind: String, arguments: [String]) -> (text: String, outcome: EffectOutcome) {
    if kind == "request_access" { return handleAccessRequest(arguments) }
    let level = Self.idempotency[kind] ?? .needsKey
    guard level != .pure, level != .session else {
      let result = perform(kind: kind, arguments: arguments)
      return (result.text, EffectOutcome(status: result.ok ? .applied : .failed, detail: result.text))
    }

    let identity = kind == "mcp" && arguments.count == 3
      ? Self.mcpIdentity(server: arguments[0], tool: arguments[1], arguments: arguments[2])
      : Self.identity(kind: kind, arguments: arguments)
    switch journal.claim(kind: kind, identity: identity, sessionID: sessionID) {
    case let .execute(slot):
      let result = perform(kind: kind, arguments: arguments)
      guard result.ok else {
        // 失败必须保持可重试：记成 resolved 会让这次失败变成永久事实
        try? journal.markFailed(slot, reason: result.text)
        return (result.text, EffectOutcome(status: .failed, detail: result.text))
      }
      try? journal.settle(slot, outcome: result.text)
      return (result.text, EffectOutcome(status: .applied, detail: result.text))
    case let .replay(outcome):
      return ("已发生过，直接返回记录结果: \(outcome)",
              EffectOutcome(status: .replayed, detail: outcome))
    case .denied:
      let text = "被拒绝：该操作此前已被否决，本次不再执行"
      return (text, EffectOutcome(status: .deniedByHuman, detail: text))
    case let .error(reason):
      // 存储故障不是人的拒绝，也不是「已发生」——报成 failed 让模型可以稍后重试
      let text = "journal 暂时不可用，无法安全执行该操作：\(reason)。请稍后重试。"
      return (text, EffectOutcome(status: .failed, detail: text))
    case .uncertain:
      let text = "上次执行结果未知（进程中断）。先 read 或 exec 确认现状，再决定是否重试。"
      return (text, EffectOutcome(status: .failed, detail: text))
    }
  }

  /// 越权申请。复用 journal 的 claim，所以「批准」会重放、「拒绝」会永久粘住 ——
  /// 而不是每次重跑都重新问一遍。裁决通过 approvalObserver 落进 Context Log。
  private func handleAccessRequest(_ arguments: [String]) -> (text: String, outcome: EffectOutcome) {
    let scope = AccessScope(rawValue: arguments.first ?? "") ?? .fullAccess
    let reason = arguments.count > 1 ? arguments[1] : ""

    switch journal.claim(kind: "request_access", identity: scope.rawValue, sessionID: sessionID) {
    case let .execute(slot):
      let request = ApprovalRequest(requestID: slot.key, scope: scope, reason: reason)
      let decision = approver?(request) ?? .denied
      approvalObserver?(request, decision)
      switch decision {
      case .approved:
        grant(scope)
        try? journal.settle(slot, outcome: "approved")
        return ("已授权：\(Self.describe(scope))（本会话有效）",
                EffectOutcome(status: .applied, detail: "granted"))
      case .expired:
        try? journal.markFailed(slot, reason: "批准超时")
        return ("未在时限内确认，未授权", EffectOutcome(status: .failed, detail: "expired"))
      case .denied:
        try? journal.markDenied(slot, reason: reason)
        return ("已拒绝：\(Self.describe(scope)) 未授予，本次不再询问",
                EffectOutcome(status: .deniedByHuman, detail: "denied"))
      }
    case let .replay(outcome):
      if outcome == "approved" { grant(scope) }   // 上次批准过：恢复授权（幂等）
      return ("此前已授权：\(Self.describe(scope))", EffectOutcome(status: .replayed, detail: outcome))
    case .denied:
      let text = "已拒绝：\(Self.describe(scope)) 未授予，本次不再询问"
      return (text, EffectOutcome(status: .deniedByHuman, detail: text))
    case let .error(reason):
      let text = "权限记录暂时不可用，请稍后重试：\(reason)"
      return (text, EffectOutcome(status: .failed, detail: text))
    case .uncertain:
      let text = "上次授权结果未知，请重试"
      return (text, EffectOutcome(status: .failed, detail: text))
    }
  }

  /// 放宽本会话的沙箱档位。policy 是 var，exec / job_* 每次执行都读它。
  private func grant(_ scope: AccessScope) {
    switch scope {
    case .network: policy.allowNetwork = true
    case .fullAccess: policy.level = .fullAccess
    }
  }

  public static func describe(_ scope: AccessScope) -> String {
    switch scope {
    case .network: return "网络访问"
    case .fullAccess: return "取消沙箱"
    }
  }

  /// 纯执行，不过门。journal 的判决由 invokeCapability 负责。
  /// 输出统一过预算闸：不设上限的话，一次 read/grep 就能吃掉整个上下文。
  private func perform(kind: String, arguments: [String]) -> (text: String, ok: Bool) {
    let result = performRaw(kind: kind, arguments: arguments)
    return (budgetClamp(result.text), result.ok)
  }

  private func performRaw(kind: String, arguments: [String]) -> (text: String, ok: Bool) {
    switch (kind, arguments) {
    case ("read", let args) where args.count == 1:
      return attempt { try workspace.read(args[0]) }
    case ("list", let args) where args.count == 1:
      return attempt { try workspace.list(args[0]) }
    case ("grep", let args) where args.count == 2:
      return attempt { try workspace.grep(args[0], args[1]) }
    case ("write", let args) where args.count == 2:
      return attempt { try workspace.write(args[0], args[1]) }
    case ("edit", let args) where args.count == 3:
      return attempt { try workspace.edit(args[0], find: args[1], replace: args[2]) }
    case ("exec", let args) where args.count == 1:
      return runCommand(args[0])
    case ("mcp", let args) where args.count == 3:
      return mcpCall(server: args[0], tool: args[1], arguments: args[2])
    case ("job_start", let args) where args.count == 1:
      return attempt { try jobs.start(command: args[0], policy: policy, workspace: workspace.root) }
    case ("job_output", let args) where args.count == 1:
      return attempt { try jobs.output(id: args[0]) }
    case ("job_wait", let args) where args.count == 2:
      return attempt { try jobs.wait(id: args[0], seconds: Double(args[1]) ?? 0) }
    case ("job_stop", let args) where args.count == 1:
      return attempt { try jobs.stop(id: args[0]) }
    default:
      return ("错误: 未知能力或参数不匹配：\(kind)", false)
    }
  }

  /// 单次能力输出的统一上限。截一半并标注，让模型知道内容不完整、可缩小范围再取。
  public func budgetClamp(_ text: String) -> String {
    let limit = budget.perCallOutputBytes
    guard text.utf8.count > limit else { return text }
    return text.prefix(limit / 2) + "\n…[已截断：单次输出上限 \(limit) 字节，未显示的请缩小范围再取]"
  }

  /// 外部命令的退出码就是成败：exit 1 不是「已完成」。
  public func runCommand(_ command: String) -> (text: String, ok: Bool) {
    do {
      let result = try executor.run(argv: ["/bin/sh", "-c", command], policy: policy,
                                   workspace: workspace.root, maxOutputBytes: budget.perCallOutputBytes)
      var head = "exit \(result.exitCode)\(result.timedOut ? "（超时被杀）" : "")"
      if !result.sandboxed { head += "（无沙箱运行）" }
      return (result.output.isEmpty ? head : "\(head)\n\(result.output)",
              result.exitCode == 0 && !result.timedOut)
    } catch {
      return ("错误: \(error)", false)
    }
  }

  /// 网关的落地：问一台服务器有什么，或者调它的一个工具。
  ///
  /// 三种「够不到」都回一条**能照着改**的话，而不是一句错误：没有配置服务器、没有这台服务器、
  /// 这台服务器没有这个工具。这个方法的读者是模型 —— 一句点了「现在有什么」的拒绝，是它能行动的。
  private func mcpCall(server: String, tool: String, arguments: String) -> (text: String, ok: Bool) {
    guard let hub = mcp, hub.hasConfiguredServers else {
      return ("没有配置 MCP 服务器，什么也没做。在 ~/.wei/mcp.json 或工作区里的 .mcp.json 里写一台，再重试。",
              false)
    }
    // 起进程可能慢（一次握手有时限），但这一步得在这里兜一下：TOOLKIT 这一层不认识 TurnLoop
    // 在第一次请求之前做过什么，而 "配置是这一轮才改的" 是真实存在的。
    hub.startIfNeeded()
    guard let connection = hub.connection(named: server) else {
      return (MCPProtocol.unknownServerMessage(server, servers: hub.allServers), false)
    }
    // 只给 server 不给 tool = 先问它有什么。这一步是「按需」的落点：
    // 完整的参数 schema 只在这一刻才花出去。
    if tool.isEmpty { return (MCPProtocol.describeMessage(connection.server), true) }
    guard connection.tools.contains(where: { $0.name == tool }) else {
      return (MCPProtocol.unknownToolMessage(connection.server, name: tool), false)
    }
    do {
      let (text, isError) = try connection.call(tool: tool, argumentsJSON: arguments)
      return (budgetClamp(text), !isError)
    } catch {
      return ("调用 \(server) 的 \(tool) 没有成功：\(error)", false)
    }
  }

  private func attempt(_ work: () throws -> String) -> (text: String, ok: Bool) {
    do { return (try work(), true) } catch { return ("错误: \(error)", false) }
  }

  /// 网关调用的身份：服务器、工具名、以及参数的摘要。
  ///
  /// 它不走通用的那条（那条只保留第一个参数的原样，其余做摘要）：对网关来说第一个参数是服务器名，
  /// 第二个是工具名 —— 把工具名摘要掉，审计记录里就只剩一个哈希，读不出调的是谁。
  public static func mcpIdentity(server: String, tool: String, arguments: String) -> String {
    "\(server)|\(tool)|\(contentHash(arguments))"
  }

  /// 内容寻址身份必须跨进程稳定：Swift 的 `hashValue` 每进程随机加盐，用它做身份会让重放永远失效。
  static func identity(kind: String, arguments: [String]) -> String {
    arguments.enumerated().map { index, argument in
      // 只有真正的内容字段才做摘要，路径保留原样便于人读
      index == 0 && arguments.count > 1 ? argument : "\(contentHash(argument))"
    }.joined(separator: "|")
  }

  static func contentHash(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  // MARK: - 发给模型的 tool schema（由同一张能力表派生）

  public func toolSchemas() -> [[String: Any]] {
    let surface = capabilities
      .map { "\($0.name)(\($0.parameters.joined(separator: ", ")))" }
      .joined(separator: "; ")
    var schemas: [[String: Any]] = [
      [
        "type": "function",
        "function": [
          "name": Primitive.runCode.rawValue,
          "description": "在没有文件系统、网络、定时器的 JS 运行时里执行代码。可用：\(surface)"
            + "；print(...) 会回传。聚合与搜索请写在这里。",
          "parameters": [
            "type": "object",
            "properties": ["source": ["type": "string", "description": "JavaScript，最后一个表达式的值为返回值"]],
            "required": ["source"],
          ],
        ],
      ],
      [
        "type": "function",
        "function": [
          "name": Primitive.effect.rawValue,
          "description": "不写代码直接执行一次具名副作用（进 journal，可重放、可审计）。",
          "parameters": [
            "type": "object",
            "properties": [
              "kind": ["type": "string", "enum": capabilities.map(\.name)],
              "arguments": ["type": "array", "items": ["type": "string"]],
            ],
            "required": ["kind", "arguments"],
          ],
        ],
      ],
      [
        "type": "function",
        "function": [
          "name": Primitive.exec.rawValue,
          "description": "在沙箱里跑一条 shell 命令。默认只能写工作区，无网络。",
          "parameters": [
            "type": "object",
            "properties": ["command": ["type": "string"]],
            "required": ["command"],
          ],
        ],
      ],
      [
        "type": "function",
        "function": [
          "name": Primitive.wait.rawValue,
          "description": "等待若干秒后继续（等后台任务或用户插话）。",
          "parameters": [
            "type": "object",
            "properties": ["seconds": ["type": "number"]],
            "required": ["seconds"],
          ],
        ],
      ],
    ]
    // 网关只在真的有服务器可够时才声明。否则模型会拿到一个够不到任何地方的 mcp，
    // 而这个工作目录没配服务器却改变了请求字节 —— 「没用到就不欠一次前缀失效」的规矩就破了。
    if mcp?.hasConfiguredServers == true { schemas.append(MCPProtocol.schema()) }
    return schemas
  }
}

/// system prompt 走实测路线：Pi 约 400 token。这里只留不可推导的东西 ——
/// 环境契约由能力表生成，不写「什么时候用哪个工具」的判别性说明。
public enum SystemPrompt {
  /// 一次 system prompt 的拼装。
  ///
  /// 技能名单与 MCP 目录**只在非空时**追加，而且各自是纯函数：一个技能都没找到、一台服务器都没配的
  /// 机器，发出去的是与这两个功能出现之前逐字节相同的一段文字 —— 连一次前缀缓存失效都不欠。
  /// 反过来，它们的内容变了（读者加了一个技能、把一台服务器关了）提示词就该变，
  /// 那正是「提示词不许与现实漂移」这条规矩要的方向：一次前缀失效远比一份说错的话便宜。
  public static func text(workspace: URL, surfaceDoc: String, policy: SandboxPolicy,
                          skills: [Skill] = [],
                          mcpServers: [MCPProtocol.Server] = []) -> String {
    // 网关那一行跟着「有没有服务器」走：没有服务器却让模型读到第五个动作，
    // 是在教它去够一个不存在的东西。
    let mcpAction = mcpServers.isEmpty ? "" : """

    - mcp：够到本工作目录配置的 MCP 服务器上的工具。只给 server 就先问它有什么；    给 server + tool + arguments 就是调用。见下面的「MCP 服务器」一节。
    """
    var text = """
    你是在用户 macOS 机器上工作的编码 agent。工作区：\(workspace.path)

    可用能力（这些同时也是 run_code 里能调用的函数）：
    \(surfaceDoc)

    动作：
    - run_code：写 JavaScript 调用上面的能力做搜索、聚合、批处理。运行时没有文件系统、网络、定时器，也不能 import；print(...) 的输出会回传。
    - effect：不写代码直接执行一次具名能力（kind 取上面能力名之一，arguments 是参数数组）。
    - exec：沙箱内跑 shell（档位 \(policy.level.rawValue)\(policy.allowNetwork ? "，允许网络" : "，无网络")）。
    - wait：等待后台任务或用户插话。\(mcpAction)

    规则：
    1. 所有 path 都是工作区内的相对路径（如 `src/main.swift`）。绝对路径会被拒绝。
    2. 需要一次读很多文件、做聚合统计时才值得写 run_code；单次操作直接 effect 更省。
    3. 一次改动只表达一处意图，便于人读懂 diff。
    4. 不确定现状时先 read 或 exec 确认，不要凭记忆改文件。
    5. 返回值形态以能力说明为准（例如 grep 无匹配返回空串）。若某个结果看起来不可靠，用另一种方式核实后再下结论。
    6. 需要联网或取消沙箱时，先调用 request_access 征得同意；不要在被拒后反复重试同一件事。
    """
    let skillSection = SkillFile.catalog(skills)
    if !skillSection.isEmpty { text += "\n\n" + skillSection }
    let mcpSection = MCPProtocol.catalogPrompt(mcpServers)
    if !mcpSection.isEmpty { text += "\n\n" + mcpSection }
    return text
  }
}
