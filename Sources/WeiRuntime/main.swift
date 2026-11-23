import AgentCore
import AgentHarness
import Foundation

// wei-runtime —— 把模型写的脚本关进独立进程执行。
//
// 它自己**没有任何权限**：不碰文件系统、不碰网络，所有能力调用都通过管道回到父进程，
// 由父进程走 journal 门。所以即使 QuickJS 被攻破，能拿到的也只是「发一帧请求」。
//
// 阻塞读父进程回复这一点是刻意的：JS 侧的宿主调用因此仍是同步语义。

let channel = LineChannel(readFD: STDIN_FILENO, writeFD: STDOUT_FILENO)

do {
  guard case let .run(source, capabilities, limits) = try channel.receive() else {
    try channel.send(.failure(message: "第一帧必须是 run"))
    exit(2)
  }

  // 每个能力都是「发一帧、等一帧」。父进程不回答，脚本就停在这里。
  final class CancelFlag { var raised = false }
  let cancelled = CancelFlag()
  var handlers: [String: CodeRuntime.Handler] = [:]
  for capability in capabilities {
    handlers[capability.name] = { arguments in
      do {
        try channel.send(.invoke(name: capability.name, arguments: arguments))
        switch try channel.receive() {
        case let .invokeResult(text): return text
        case .cancel:
          // 优雅取消：置标志后让 JS 跑到下一个中断点，由 shouldCancel 收口
          cancelled.raised = true
          return "已取消"
        default: return "父进程返回了意外的帧"
        }
      } catch {
        return "与父进程通信失败：\(error)"
      }
    }
  }

  let runtime = CodeRuntime(limits: limits.asLimits, capabilities: capabilities, handlers: handlers)
  // 两条取消路径：能力调用期间收到 cancel 帧，或纯计算期间由中断钩子主动窥探 stdin。
  // 这样取消也能带回已 print 的日志；父进程的硬杀只是兜底。
  let outcome = runtime.execute(source, shouldCancel: { cancelled.raised || channel.pollCancel() })
  try channel.send(.done(status: outcome.status, value: outcome.value,
                         log: outcome.log, invocations: outcome.invocations))
  exit(0)
} catch {
  try? channel.send(.failure(message: "\(error)"))
  exit(3)
}
