import AgentCore
import Foundation

/// provider 工厂：按 settings 决定走演示脚本还是真实端点。
/// 从 WeiModel 拆出 —— 它只依赖 credentials 和传入的 settings，不碰任何 UI 状态。
@MainActor
final class ProviderFactory {
  private let credentials: CredentialStore

  init(credentials: CredentialStore) {
    self.credentials = credentials
  }

  /// 任务 runner 用的 provider：离线时回放 demoReplies 剧本。
  func taskProvider(settings: WeiSettings, brief: String, title: String) throws -> Provider {
    if settings.offline {
      let scripted = DemoProvider.task(brief: brief, title: title)
      if ProcessInfo.processInfo.arguments.contains("--demo-slow") {
        return SlowProvider(scripted)
      }
      return scripted
    }
    return try remoteProvider(settings: settings, tools: WeiTools.schemas)
  }

  /// 前台对话 / 简报 / 话题整理用的 provider。`prompt` 只在离线模式下用来猜用户意图。
  func chatProvider(settings: WeiSettings, tools: [[String: Any]] = [], prompt: String = "") throws -> Provider {
    if settings.offline {
      return DemoProvider.chat(prompt: prompt)
    }
    return try remoteProvider(settings: settings, tools: tools)
  }

  private func remoteProvider(settings: WeiSettings, tools: [[String: Any]]) throws -> Provider {
    guard let key = try credentials.resolve(), !key.isEmpty else {
      throw WeiError.missingKey
    }
    guard let endpoint = OpenAICompatProvider.Config.endpoint(from: settings.endpoint) else {
      throw WeiError.badEndpoint(settings.endpoint)
    }
    return OpenAICompatProvider(
      config: .init(endpoint: endpoint, apiKey: key, model: settings.model),
      tools: tools
    )
  }
}

/// 示例模式的假 provider：不发网络请求，按 prompt 猜用户意图回一段脚本化回复。
enum DemoProvider {
  /// 前台对话：看 prompt 里的关键词决定演哪出（派任务 / 取消 / 插话 / 寒暄）。
  static func chat(prompt: String) -> Provider {
    let isTaskPrompt = prompt.contains("帮我") || prompt.contains("整理") || prompt.contains("对比") || prompt.contains("任务") || prompt.contains("做") || ProcessInfo.processInfo.arguments.contains("--demo-chat-dispatch")
    let isCancelPrompt = prompt.contains("取消") || prompt.contains("停")
    let isSteerPrompt = prompt.contains("顺便") || prompt.contains("补充") || prompt.contains("改一下") || prompt.contains("改成")

    if isCancelPrompt {
      let call = demoCall("call_cancel", "cancel_task", ["task_id": ""])
      return scripted(ModelReply(text: "已为你取消后台任务。", requests: [call]))
    } else if isSteerPrompt {
      let call = demoCall("call_steer", "steer_task", ["task_id": "", "message": prompt])
      return scripted(ModelReply(text: "已向后台任务补充说明。", requests: [call]))
    } else if isTaskPrompt {
      let firstLine = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
      let title = firstLine.count > 20 ? String(firstLine.prefix(20)) + "…" : firstLine
      let call = demoCall("call_dispatch", "dispatch_task", ["title": title, "brief": prompt])
      return scripted(ModelReply(text: "已在后台为你创建任务「" + title + "」，开始处理。", requests: [call]))
    } else {
      return scripted(ModelReply(text: "这是示例模式下的对话回复。直接说你想做的事（例如「帮我对比合同」），我会自动在后台为你派发任务。",
                                requests: []))
    }
  }

  /// 后台任务：三轮回复 —— 记工作集、写计划和结果、收尾。
  static func task(brief: String, title: String) -> Provider {
    let calls = taskCalls(brief: brief, title: title)
    return scripted(ModelReply(text: "我先把任务记下来，整理工作集。", requests: Array(calls[0...2])),
                    ModelReply(text: "工作台整理好了，写一份结果。", requests: [calls[3]]),
                    ModelReply(text: "完成了。结果在任务文件夹的 RESULT.md 里，我的工作集记在任务里。", requests: []))
  }

  private static func scripted(_ replies: ModelReply...) -> ScriptedProvider {
    let provider = ScriptedProvider(replies)
    provider.simulateStreaming = true
    return provider
  }

  private static func taskCalls(brief: String, title: String) -> [PrimitiveRequest] {
    let context = [
      "# 工作集",
      "",
      "## 已知",
      "- 任务：" + brief,
      "",
      "## 假设",
      "- 还没有读到材料，先把任务记下来。",
      "",
      "## 待查",
      "- 需要用户提供具体的文件或链接。",
      "",
      "## 来源",
      "- 用户原话（" + title + "）"
    ].joined(separator: "\n")
    let plan = [
      "# 计划",
      "",
      "1. 确认目标",
      "2. 整理材料",
      "3. 产出结果"
    ].joined(separator: "\n")
    let result = [
      "# 结果",
      "",
      "这是示例模式下生成的结果文件。",
      "",
      "## 任务",
      brief,
      "",
      "## 下一步",
      "换成真实模型后，这里会是你这件事的实际产出。"
    ].joined(separator: "\n")

    return [
      demoCall("demo_ctx", "update_context", ["markdown": context]),
      demoCall("demo_plan", "write_file", ["path": "PLAN.md", "content": plan]),
      demoCall("demo_folder", "make_folder", ["path": "sources"]),
      demoCall("demo_result", "write_file", ["path": "RESULT.md", "content": result])
    ]
  }

  private static func demoCall(_ id: String, _ name: String, _ args: [String: Any]) -> PrimitiveRequest {
    let data = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
    return PrimitiveRequest(id: id, primitive: .unrecognized,
                            arguments: String(data: data, encoding: .utf8) ?? "{}",
                            name: name)
  }
}

/// 只给演示用：把示例模式的流式输出放慢，方便看到「多个任务同时跑」。
final class SlowProvider: Provider, @unchecked Sendable {
  private let inner: Provider

  init(_ inner: Provider) { self.inner = inner }

  func complete(messages: [ChatMessage],
                onTextDelta: (@Sendable (String) -> Void)?,
                onReasoningDelta: (@Sendable (String) -> Void)?,
                onNotice: (@Sendable (String) -> Void)?) async throws -> ModelReply {
    let slowed: (@Sendable (String) -> Void)? = onTextDelta.map { sink in
      let send: @Sendable (String) -> Void = { piece in
        Thread.sleep(forTimeInterval: 0.06)
        sink(piece)
      }
      return send
    }
    return try await inner.complete(messages: messages,
                                     onTextDelta: slowed,
                                     onReasoningDelta: onReasoningDelta,
                                     onNotice: onNotice)
  }
}
