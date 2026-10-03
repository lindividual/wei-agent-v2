import AgentCore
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
  var handlers: [String: CodeRuntime.Handler] = [:]
  for capability in capabilities {
    handlers[capability.name] = { arguments in
      do {
        try channel.send(.invoke(name: capability.name, arguments: arguments))
        guard case let .invokeResult(text) = try channel.receive() else {
          return "父进程返回了意外的帧"
        }
        return text
      } catch {
        return "与父进程通信失败：\(error)"
      }
    }
  }

  let runtime = CodeRuntime(limits: limits.asLimits, capabilities: capabilities, handlers: handlers)
  // 取消由父进程 kill 本进程实现，所以这里不需要 shouldCancel
  let outcome = runtime.execute(source)
  try channel.send(.done(status: outcome.status, value: outcome.value,
                         log: outcome.log, invocations: outcome.invocations))
  exit(0)
} catch {
  try? channel.send(.failure(message: "\(error)"))
  exit(3)
}
