import Foundation
import AgentCore

/// 把脚本执行搬出主进程。
///
/// 为什么要多一个进程：QuickJS 的隔离是「无能力 + 资源上限」，不是内存安全沙箱 ——
/// 引擎自身的漏洞就是主进程里的任意代码执行。搬到子进程后，最坏情况是子进程死掉；
/// 再给它套一层 seatbelt，它连文件系统和网络都碰不到，能做的只有「给父进程发一帧请求」。
///
/// 代价是每次能力调用一次 IPC 往返（几十微秒）。JS 侧仍是同步语义，所以 journal 的
/// 同步 claim 约束没有被破坏。
public final class OutOfProcessRuntime {
  public struct Config {
    public var limits: CodeRuntime.Limits
    /// 用 seatbelt 包住 helper（默认开）。关掉只用于诊断。
    public var sandbox: Bool
    public var workspace: URL

    public init(limits: CodeRuntime.Limits = .init(), sandbox: Bool = true, workspace: URL) {
      self.limits = limits; self.sandbox = sandbox; self.workspace = workspace
    }
  }

  private let helperURL: URL
  private let config: Config

  public init(config: Config, helperURL: URL? = nil) throws {
    self.config = config
    self.helperURL = try helperURL ?? Self.locateHelper()
  }

  /// helper 的查找顺序：显式环境变量 -> 与当前可执行文件同目录（.app 里就是 Contents/MacOS）
  public static func locateHelper(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URL {
    var searched: [String] = []
    if let path = environment["WEI_RUNTIME_PATH"] {
      searched.append(path)
      if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
    }
    var directories: [URL] = []
    if let executable = Bundle.main.executableURL { directories.append(executable.deletingLastPathComponent()) }
    if let argv0 = CommandLine.arguments.first {
      directories.append(URL(fileURLWithPath: argv0).deletingLastPathComponent())
    }
    for directory in directories {
      let candidate = directory.appendingPathComponent("wei-runtime")
      searched.append(candidate.path)
      if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
    }
    throw RuntimeChannelError.helperNotFound(searched)
  }

  public func execute(_ source: String,
                      capabilities: [CodeRuntime.Capability],
                      handlers: [String: CodeRuntime.Handler],
                      shouldCancel: (() -> Bool)? = nil) -> CodeRuntime.Outcome {
    let process = Process()
    if config.sandbox, let profile = SandboxPolicy.helperProfile() {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
      process.arguments = ["-p", profile, helperURL.path]
    } else {
      process.executableURL = helperURL
      process.arguments = []
    }
    process.currentDirectoryURL = config.workspace
    let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    do {
      try process.run()
    } catch {
      return CodeRuntime.Outcome(status: .runtimeError, value: "无法启动 wei-runtime：\(error)")
    }
    let channel = LineChannel(readFD: stdoutPipe.fileHandleForReading.fileDescriptor,
                              writeFD: stdinPipe.fileHandleForWriting.fileDescriptor)

    // 外层预算：JS 内部的中断先起作用，这里是兜住「helper 自己卡住」的那张网。
    // 每发生一次能力调用就续期 —— 脚本的诚实计算时间不该被 effect 的 IO 拖累。
    let budget = Double(config.limits.timeoutMillis) / 1000 + 1.5
    var deadline = Date().addingTimeInterval(budget)
    var invocations = 0

    func finish(_ outcome: CodeRuntime.Outcome) -> CodeRuntime.Outcome {
      terminate(process)
      let errors = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
      let text = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return outcome }
      return CodeRuntime.Outcome(status: outcome.status,
                                 value: outcome.value + "\n[helper stderr] " + text,
                                 log: outcome.log, invocations: outcome.invocations)
    }

    var cancelSentAt: Date?
    let cancelGrace: TimeInterval = 1.0
    do {
      try channel.send(.run(source: source, capabilities: capabilities,
                            limits: RuntimeLimits(config.limits)))
      while true {
        if cancelSentAt == nil, shouldCancel?() == true {
          // 先请它优雅收尾：脚本在能力边界或下一个中断点看到 cancel 会中止，
          // 并回传一条带 print 日志的 .done(cancelled)。
          try? channel.send(.cancel)
          cancelSentAt = Date()
        }
        if let sent = cancelSentAt, Date().timeIntervalSince(sent) > cancelGrace {
          // helper 没在宽限期内响应（多半卡在没有能力调用的纯计算里）——硬杀兜底
          return finish(CodeRuntime.Outcome(status: .cancelled, value: "被用户取消（helper 未响应，已强制终止）"))
        }
        let remaining = Int(deadline.timeIntervalSinceNow * 1000)
        if remaining <= 0 {
          return finish(CodeRuntime.Outcome(status: .timeout,
                                            value: "脚本运行超过 \(config.limits.timeoutMillis)ms 上限被中断"))
        }
        let frame: RuntimeFrame
        do {
          // 切片轮询，好让取消能在 200ms 内生效
          frame = try channel.receive(timeoutMillis: min(remaining, 200))
        } catch RuntimeChannelError.timedOut {
          continue
        }

        switch frame {
        case let .invoke(name, arguments):
          invocations += 1
          let text = handlers[name]?(arguments) ?? "能力 \(name) 在本运行时里不存在"
          try channel.send(.invokeResult(text: text))
          deadline = Date().addingTimeInterval(budget)
        case let .done(status, value, log, childInvocations):
          process.waitUntilExit()
          return finish(CodeRuntime.Outcome(status: status, value: value, log: log,
                                           invocations: childInvocations))
        case let .failure(message):
          return finish(CodeRuntime.Outcome(status: .runtimeError, value: message))
        case .cancel, .run, .invokeResult:
          return finish(CodeRuntime.Outcome(status: .runtimeError, value: "helper 发来了意外的帧"))
        }
      }
    } catch {
      return finish(CodeRuntime.Outcome(status: .runtimeError, value: "helper 通信中断：\(error)"))
    }
  }

  /// 先 SIGTERM 再 SIGKILL：helper 里可能卡在 JS 循环里，不会理睬信号。
  private func terminate(_ process: Process) {
    guard process.isRunning else { process.waitUntilExit(); return }
    process.terminate()
    let deadline = Date().addingTimeInterval(1.0)
    while process.isRunning, Date() < deadline { usleep(20_000) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    process.waitUntilExit()
  }
}
