import Foundation

/// 把消息重排成 provider 认得的形状。
///
/// provider 检查的是**相邻**，不是存在：一条 assistant 消息要了 3 个工具，就必须紧跟 3 条
/// tool 结果，顺序一致、id 对得上。「结果在，但离得远」和「结果根本不存在」都会被直接拒掉
/// （HTTP 400 "tool message must immediately follow the assistant message"），
/// 而且**拒在第一个条目写下去之前** —— 所以在日志里连「失败了」都看不出来。
///
/// 两种坏形状都来自同一件事：进程在结果落盘之前就没了。这里补的是**协议**要求的那一块，
/// 不是替读者决定要不要重跑那个工具。
///
/// 一份本来就合法的日志跑完这个函数**一个字节都不变**（有测试钉着）。
public enum Repair {
  public static func plan(_ messages: [ChatMessage]) -> [ChatMessage] {
    // 先按 id 收齐所有结果，再统一挂回请求它的那条 assistant 消息后面
    var results: [String: String] = [:]
    for message in messages {
      if case let .tool(id, content) = message, results[id] == nil { results[id] = content }
    }

    var planned: [ChatMessage] = []
    planned.reserveCapacity(messages.count + 1)
    for message in messages {
      switch message {
      case .system, .user:
        planned.append(message)
      case let .assistant(text, calls):
        planned.append(.assistant(text: text, toolCalls: calls))
        for call in calls {
          // 顺序必须与 tool_calls 一致；缺的补一条合成结果，而不是把它略过
          planned.append(.tool(id: call.id, content: results[call.id] ?? missing(call)))
        }
      case let .tool(id, content):
        // 已经挂到它的 assistant 消息后面了。剩下的都是挂不上任何 tool_call 的孤儿 ——
        // 真实日志里这种形状出现在压缩把一次调用和它的结果切开之后。role=tool 在协议上
        // 要求「紧跟在要它的那条 assistant 消息后面」，孤儿会让 provider 拒掉**整条**请求，
        // 但丢掉它就是丢掉内容（print 输出曾经就是这样丢的）。所以降级成一条 user 侧的事实：
        // 形状变了，内容一个字不丢。根治在切分点 —— 压缩不得切开一次调用和它的结果。
        if results[id] == content, !planned.contains(where: { if case let .tool(claimed, _) = $0 { return claimed == id }; return false }) {
          planned.append(.user(text: "[更早的工具结果，对应的请求已不在上下文里]\n" + content,
                               images: []))
        }
        continue
      }
    }
    return planned
  }

  /// 合成结果说的是「不知道」，不是「没发生」。turn 被中断时那个工具可能已经改了文件，
  /// 也可能还没开始 —— 冒充成功和冒充失败都会让模型据此做出错误的下一步。
  static func missing(_ call: ChatMessage.ToolCall) -> String {
    "[结果缺失] 这次 \(call.name) 调用在结果被记录之前就中断了，无法判断它是否已经生效。"
      + "先确认当前状态（读文件、看改动），再决定要不要重做；不要假定它没发生。"
  }
}
