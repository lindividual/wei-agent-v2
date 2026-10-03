import CQuickJS
import Foundation

/// QuickJS 宿主。
///
/// 三条来自实测的硬约束直接写进了实现：
/// - 语法门用 `JS_EVAL_FLAG_COMPILE_ONLY`（约 0.015ms），先编后跑，编译错误回灌模型；
/// - 每次执行开全新 runtime+context（约 0.159ms），所以 code mode 天生无状态、可重放，
///   也顺带绕开了「同一 context 重复 evaluate 时 const 重复声明」的问题；
/// - 宿主回调必须是同步的（`@convention(c)`），因此 Handler 是 `([String]) -> String`，
///   Journal 只能放在锁后面而不是 actor 后面。
///
/// 能力模型：运行时里没有任何默认能力 —— 实测 `typeof fetch` / `setTimeout` 均为
/// `undefined`，也没有 fs。模型能用的一切都必须出现在注入的 surface 里。
public final class CodeRuntime {
  public struct Limits: Sendable {
    public var memoryBytes: Int
    public var timeoutMillis: Int
    public var stackBytes: Int
    /// 回灌给模型的输出上限。code mode 的上下文经济性主要靠这个：脚本算了一百万行，
    /// 只有被 print 且截断后的部分才进 context。
    public var maxOutputBytes: Int

    /// 默认值按「正常任务不撞限」定：实测模型写一个递归遍历 + 字符串拼接就会越过 8MB，
    /// 上限存在的意义是拦住失控，而不是拦住干活。真正的护栏靠的是「被拦住会回灌一条可行动的报错」。
    public init(memoryBytes: Int = 64 * 1024 * 1024, timeoutMillis: Int = 10_000,
                stackBytes: Int = 256 * 1024, maxOutputBytes: Int = 4_096) {
      self.memoryBytes = memoryBytes; self.timeoutMillis = timeoutMillis
      self.stackBytes = stackBytes; self.maxOutputBytes = maxOutputBytes
    }
  }

  /// 同步的宿主处理函数。返回给脚本的字符串就是这次调用的结果。
  public typealias Handler = ([String]) -> String

  /// 注入给模型的一个能力。参数名与一句话语义会出现在生成的 surface 文档里 ——
  /// 这就是「环境契约由类型生成、不手写进 system prompt」的落点。
  public struct Capability: Codable, Sendable, Equatable {
    public let name: String
    public let parameters: [String]
    /// 一句话说明返回值形态。必须写清空集怎么表示，否则模型会去猜。
    public let summary: String

    public init(_ name: String, _ parameters: [String], summary: String = "") {
      self.name = name; self.parameters = parameters; self.summary = summary
    }
  }

  public struct Outcome: Sendable {
    public let status: RunOutcome.Status
    public let value: String
    public let log: String
    /// 本次执行触发过的能力调用（规范化身份串），用于审计与 diff 展示
    public let invocations: [String]

    public init(status: RunOutcome.Status, value: String, log: String = "", invocations: [String] = []) {
      self.status = status; self.value = value; self.log = log; self.invocations = invocations
    }

    /// 落进 Context Log 的形态：print 输出与 effect 身份都要留住
    public var asRunOutcome: RunOutcome {
      RunOutcome(status: status, value: value, log: log, effects: invocations)
    }
  }

  public let limits: Limits
  /// 模型可见的能力名 -> 处理函数
  private let capabilities: [String: Handler]
  /// 生成 surface 用的声明顺序，保证跨进程稳定（身份串不能依赖字典顺序）
  private let order: [Capability]

  public init(limits: Limits = Limits(), capabilities: [Capability] = [], handlers: [String: Handler] = [:]) {
    self.limits = limits
    self.order = capabilities
    self.capabilities = handlers
  }

  /// 注入给模型的 surface 文档（人读的契约，不是 JS）。
  /// system prompt 用它，所以能力表一改，prompt 与运行时同时变，不可能不一致。
  public var surfaceDoc: String {
    order.map { capability in
      let signature = "\(capability.name)(\(capability.parameters.joined(separator: ", ")))"
      return capability.summary.isEmpty ? "- \(signature)" : "- \(signature)：\(capability.summary)"
    }.joined(separator: "\n")
  }

  /// 由能力表生成注入前的 JS 预lude。
  ///
  /// 参数用 `JSON.stringify` 打包：文件内容里出现分隔符就会撕裂参数，所以不用自造分隔符。
  public var surfaceSource: String {
    let print = "function print() { __log(Array.prototype.slice.call(arguments).join(\" \")); }"
    let wrappers = order.map { capability -> String in
      let args = capability.parameters.joined(separator: ", ")
      let packed = capability.parameters.map { "String(\($0))" }.joined(separator: ", ")
      return "function \(capability.name)(\(args)) { return __invoke(\"\(capability.name)\", JSON.stringify([\(packed)])); }"
    }
    return ([print] + wrappers).joined(separator: "\n")
  }

  public func execute(_ source: String, shouldCancel: (() -> Bool)? = nil) -> Outcome {
    let box = Box(limits: limits, capabilities: capabilities)
    box.shouldCancel = shouldCancel
    let runtime = JS_NewRuntime()
    guard let runtime else {
      return Outcome(status: .runtimeError, value: "cannot create JS runtime")
    }
    JS_SetMemoryLimit(runtime, limits.memoryBytes)
    JS_SetMaxStackSize(runtime, limits.stackBytes)
    let context = JS_NewContext(runtime)
    guard let context else {
      JS_FreeRuntime(runtime)
      return Outcome(status: .runtimeError, value: "cannot create JS context")
    }
    defer { JS_FreeContext(context); JS_FreeRuntime(runtime) }

    JS_SetContextOpaque(context, Unmanaged.passUnretained(box).toOpaque())
    box.deadlineMillis = Self.monotonicMillis() + Int64(limits.timeoutMillis)
    JS_SetInterruptHandler(runtime, Self.interruptTrampoline, Unmanaged.passUnretained(box).toOpaque())

    // 1) 注入能力面：两个 C 函数 + 由能力表生成的 JS 包装
    let global = JS_GetGlobalObject(context)
    JS_SetPropertyStr(context, global, "__invoke",
                      JS_NewCFunction2(context, Self.invokeTrampoline, "__invoke", 2, JS_CFUNC_generic, 0))
    JS_SetPropertyStr(context, global, "__log",
                      JS_NewCFunction2(context, Self.logTrampoline, "__log", 1, JS_CFUNC_generic, 0))
    JS_FreeValue(context, global)
    if case let .failure(message) = evaluate(context, surfaceSource, filename: "<surface>") {
      return Outcome(status: .runtimeError, value: "surface bootstrap failed: \(message)")
    }

    // 2) 语法门：只编译不执行
    if let message = compileOnly(context, source) {
      return Outcome(status: .syntaxError, value: message, log: box.log, invocations: box.invoked)
    }

    // 3) 真执行
    switch evaluate(context, source, filename: "<script>") {
    case let .failure(failure):
      if box.cancelled {
        return Outcome(status: .cancelled, value: "被用户取消",
                       log: box.log, invocations: box.invoked)
      }
      if box.interrupted {
        return Outcome(status: .timeout,
                       value: "脚本运行超过 \(limits.timeoutMillis)ms 上限被中断。"
                         + "把大循环拆小，或改用一次 grep/exec 让外部工具做重活。",
                       log: box.log, invocations: box.invoked)
      }
      // OOM 时引擎抛的是 null（拿不到内存去构造消息对象），实测文案为 "null"。
      // 宿主必须自己兜文案，否则回灌给模型的是个无从修改的 null。
      if failure.isNullish {
        // 文案要可行动：模型看到「撞了 64MB」才知道该换更省的做法，而不是盲试
        return Outcome(status: .outOfMemory,
                       value: "脚本超出 \(limits.memoryBytes / (1024 * 1024))MB 内存上限。"
                         + "改用一次递归 grep 代替手写遍历，或分块处理，避免大规模字符串拼接。",
                       log: box.log, invocations: box.invoked)
      }
      return Outcome(status: .runtimeError, value: failure.message,
                     log: box.log, invocations: box.invoked)
    case let .success(value):
      _ = drainPendingJobs(runtime, context)
      let rendered = jsToString(context, value)
      JS_FreeValue(context, value)
      return Outcome(status: .ok, value: rendered, log: box.log, invocations: box.invoked)
    }
  }

  private struct Failure {
    let message: String
    /// 异常值是 null/undefined —— 引擎没能构造出错误对象（OOM 的特征）
    let isNullish: Bool
  }

  private enum EvalResult { case success(JSValue), failure(Failure) }

  private func compileOnly(_ context: OpaquePointer, _ source: String) -> String? {
    let bytecode = source.withCString {
      JS_Eval(context, $0, strlen($0), "<gate>", JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY)
    }
    if JS_IsException(bytecode) { return exceptionMessage(context) }
    JS_FreeValue(context, bytecode)
    return nil
  }

  private func evaluate(_ context: OpaquePointer, _ source: String, filename: String) -> EvalResult {
    let value = source.withCString { JS_Eval(context, $0, strlen($0), filename, JS_EVAL_TYPE_GLOBAL) }
    if JS_IsException(value) { return .failure(currentFailure(context)) }
    return .success(value)
  }

  private func currentFailure(_ context: OpaquePointer) -> Failure {
    let exception = JS_GetException(context)
    defer { JS_FreeValue(context, exception) }
    let nullish = JS_IsNull(exception) || JS_IsUndefined(exception)
    let message = jsToString(context, exception)
    return Failure(message: (message.isEmpty || message == "null") ? "" : message, isNullish: nullish)
  }

  private func drainPendingJobs(_ runtime: OpaquePointer,
                                _ context: OpaquePointer) -> Int {
    var executed = 0
    var pctx: OpaquePointer? = context
    // 没有宿主事件循环，只有这条微任务队列；模型 await 的只能是宿主注入的原语
    while JS_ExecutePendingJob(runtime, &pctx) > 0 { executed += 1 }
    return executed
  }

  private func exceptionMessage(_ context: OpaquePointer) -> String {
    let exception = JS_GetException(context)
    defer { JS_FreeValue(context, exception) }
    return jsToString(context, exception)
  }

  private func jsToString(_ context: OpaquePointer, _ value: JSValue) -> String {
    guard let raw = JS_ToCString(context, value) else { return "" }
    defer { JS_FreeCString(context, raw) }
    return String(cString: raw)
  }

  static func monotonicMillis() -> Int64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return Int64(ts.tv_sec) * 1000 + Int64(ts.tv_nsec) / 1_000_000
  }

  // MARK: - C trampolines（必须是裸函数指针，不能捕获环境）

  private static let interruptTrampoline: @convention(c) (
    OpaquePointer?, UnsafeMutableRawPointer?
  ) -> Int32 = { _, opaque in
    guard let opaque else { return 0 }
    let box = Unmanaged<Box>.fromOpaque(opaque).takeUnretainedValue()
    if box.shouldCancel?() == true {
      box.cancelled = true
      return 1
    }
    guard CodeRuntime.monotonicMillis() > box.deadlineMillis else { return 0 }
    box.interrupted = true
    return 1
  }

  /// 唯一的能力入口。模型能做什么，完全由 `capabilities` 决定。
  private static let invokeTrampoline: @convention(c) (
    OpaquePointer?, JSValue, Int32, UnsafeMutablePointer<JSValue>?
  ) -> JSValue = { context, _, argc, argv in
    guard let context, argc >= 2,
          let namePtr = JS_ToCString(context, argv![0]),
          let packedPtr = JS_ToCString(context, argv![1])
    else { return JS_NewString(context, "") }
    let name = String(cString: namePtr)
    let packed = String(cString: packedPtr)
    JS_FreeCString(context, namePtr)
    JS_FreeCString(context, packedPtr)

    let box = Unmanaged<Box>.fromOpaque(JS_GetContextOpaque(context)!).takeUnretainedValue()
    guard let handler = box.capabilities[name] else {
      box.noteUnknownCapability(name)
      return JS_NewString(context, "capability \(name) is not available in this runtime")
    }
    // 参数解码失败必须响亮失败，绝不能让 effect 拿空参数去改世界
    guard let data = packed.data(using: .utf8),
          let arguments = try? JSONDecoder().decode([String].self, from: data) else {
      return JS_NewString(context, "argument decode failed for capability \(name)")
    }
    box.recordInvocation("\(name)|\(packed)")
    return JS_NewString(context, handler(arguments))
  }

  private static let logTrampoline: @convention(c) (
    OpaquePointer?, JSValue, Int32, UnsafeMutablePointer<JSValue>?
  ) -> JSValue = { context, _, argc, argv in
    guard let context, argc >= 1, let raw = JS_ToCString(context, argv![0]) else {
      // JS_UNDEFINED 是 C 宏（复合字面量），Swift 拿不到；__log 的返回值本就无人使用
      return JS_NewString(context, "")
    }
    let text = String(cString: raw)
    JS_FreeCString(context, raw)
    let box = Unmanaged<Box>.fromOpaque(JS_GetContextOpaque(context)!).takeUnretainedValue()
    box.appendLog(text)
    return JS_NewString(context, "")
  }

  /// 一次执行的宿主状态。用 class 而不是 struct：C 回调要拿到同一份可变状态。
  final class Box {
    var deadlineMillis: Int64 = 0
    var interrupted = false
    var cancelled = false
    var shouldCancel: (() -> Bool)?
    var invoked: [String] = []
    var log = ""
    let limits: CodeRuntime.Limits
    let capabilities: [String: CodeRuntime.Handler]

    init(limits: CodeRuntime.Limits, capabilities: [String: CodeRuntime.Handler]) {
      self.limits = limits; self.capabilities = capabilities
    }

    func recordInvocation(_ identity: String) { invoked.append(identity) }
    func noteUnknownCapability(_ name: String) { appendLog("unknown capability: \(name)") }

    /// 输出必须有上限，否则 code mode 省下的 token 会被 print 重新吃掉。
    func appendLog(_ text: String) {
      guard log.utf8.count < limits.maxOutputBytes else { return }
      log += text + "\n"
      if log.utf8.count > limits.maxOutputBytes {
        log = String(log.prefix(max(0, limits.maxOutputBytes / 2))) + "…[truncated]"
      }
    }
  }
}
