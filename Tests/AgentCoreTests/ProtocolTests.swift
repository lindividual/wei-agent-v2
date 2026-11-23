@testable import AgentCore
@testable import AgentHarness
import XCTest

/// 协议层的三条不变量。它们坏掉时**都不会当场报错** ——
/// 表现是下一次请求被 API 拒掉（HTTP 400），而日志里看起来一切正常，所以必须由测试钉住。
final class ProtocolTests: XCTestCase {
  private func makeRoot(_ name: String) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-proto-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private struct Stack { let loop: TurnLoop; let toolkit: Toolkit; let log: EventLog; let provider: ScriptedProvider }

  private func makeStack(root: URL, replies: [ModelReply], sessionID: String = "p") throws -> Stack {
    let toolkit = Toolkit(workspace: try Workspace(root: root),
                          journal: try Journal(path: root.appendingPathComponent("journal-\(sessionID).sqlite")),
                          policy: SandboxPolicy(level: .workspaceWrite), sessionID: sessionID)
    let log = try EventLog(directory: root, sessionID: sessionID)
    let provider = ScriptedProvider(replies)
    return Stack(loop: TurnLoop(provider: provider, toolkit: toolkit, log: log),
                 toolkit: toolkit, log: log, provider: provider)
  }

  private func render(_ messages: [ChatMessage]) -> [String] {
    messages.map { message in
      switch message {
      case let .system(text): return "system|\(text)"
      case let .user(text, _): return "user|\(text)"
      case let .assistant(text, calls):
        return "assistant|\(text)|" + calls.map { "\($0.id):\($0.name):\($0.arguments)" }.joined(separator: ",")
      case let .tool(id, content): return "tool|\(id)|\(content)"
      }
    }
  }

  /// provider 的硬规则：每条 tool 结果必须紧跟在要它的那条 assistant 消息后面，
  /// 顺序与 tool_calls 一致、id 对得上。检查的是**相邻**，不是存在。
  private func assertProtocolLegal(_ messages: [ChatMessage], context: String = "",
                                   file: StaticString = #filePath, line: UInt = #line) {
    let prefix = context.isEmpty ? "" : "[\(context)] "
    var pending: [String] = []
    for (index, message) in messages.enumerated() {
      switch message {
      case let .assistant(_, calls):
        XCTAssertTrue(pending.isEmpty, "\(prefix)第 \(index) 条之前还有没被满足的 tool_call：\(pending)",
                      file: file, line: line)
        pending = calls.map(\.id)
      case let .tool(id, _):
        XCTAssertEqual(pending.first, id,
                       "\(prefix)第 \(index) 条 tool 结果（\(id)）没有紧跟在要它的那条 assistant 消息后面",
                       file: file, line: line)
        if !pending.isEmpty { pending.removeFirst() }
      default:
        XCTAssertTrue(pending.isEmpty, "\(prefix)第 \(index) 条打断了 tool 结果序列：\(pending)",
                      file: file, line: line)
      }
    }
    XCTAssertTrue(pending.isEmpty, "\(prefix)有 tool_call 没有结果：\(pending)", file: file, line: line)
  }

  // MARK: - ② 未声明的工具名不得静默消失

  func testUnknownToolNameSurvivesDecoding() throws {
    let body = #"{"choices":[{"message":{"content":"","tool_calls":[{"id":"c1","function":{"name":"grep","arguments":"{}"}}]}}]}"#
    let reply = try OpenAICompatProvider.parse(Data(body.utf8))
    XCTAssertEqual(reply.requests.count, 1, "未知工具名不得被丢弃")
    XCTAssertEqual(reply.requests.first?.name, "grep")
    XCTAssertEqual(reply.requests.first?.primitive, .unrecognized)
  }

  func testUnknownToolNameGetsAnActionableRefusal() throws {
    let unknown = PrimitiveRequest.decode(id: "c1", name: "grep", arguments: #"{"pattern":"TODO"}"#)
    let stack = try makeStack(root: try makeRoot("unknown"), replies: [
      ModelReply(text: "搜一下", requests: [unknown]),
      ModelReply(text: "算了", requests: []),
    ])
    _ = try stack.loop.run(goal: "找找 TODO", limits: .init(maxTurns: 4))

    let records = try stack.log.load()
    let refusals = records.compactMap { record -> (String, String)? in
      if case let .refused(_, name, message) = record.event { return (name, message) }
      return nil
    }
    XCTAssertEqual(refusals.count, 1, "拒绝必须落进日志，否则下次重放它就没了")
    XCTAssertEqual(refusals.first?.0, "grep")
    let message = refusals.first?.1 ?? ""
    XCTAssertTrue(message.contains("grep"), "拒绝要点名模型到底写了什么：\(message)")
    XCTAssertTrue(message.contains("run_code"), "拒绝要告诉模型这事该怎么做：\(message)")

    // 模型看到的形状：拒绝挂在它那次调用上，而且整段对话在协议上合法
    let messages = Projection.messages(from: records, systemPrompt: "s")
    assertProtocolLegal(messages)
    let toolText = messages.compactMap { item -> String? in
      if case let .tool(id, content) = item, id == "c1" { return content }
      return nil
    }
    XCTAssertEqual(toolText, [message], "拒绝必须作为那次调用的结果回给模型")
    let replayed = messages.compactMap { item -> [ChatMessage.ToolCall]? in
      if case let .assistant(_, calls) = item, !calls.isEmpty { return calls }
      return nil
    }.first
    XCTAssertEqual(replayed?.first?.name, "grep", "回放的名字必须与模型发出的逐字一致")
  }

  // MARK: - ③ 协议修复

  /// 本来就合法的日志跑完修复必须一个字节都不变 —— 否则每次请求都在改写已发送的内容。
  func testWellFormedMessagesAreUntouched() {
    let legal: [ChatMessage] = [
      .system("s"), .user(text: "u", images: []),
      .assistant(text: "a", toolCalls: [.init(id: "c1", name: "exec", arguments: "{}")]),
      .tool(id: "c1", content: "r"),
      .assistant(text: "b", toolCalls: []),
    ]
    XCTAssertEqual(render(Repair.plan(legal)), render(legal))
  }

  /// 结果根本不存在（进程死在落盘之前）：补一条说「不知道」的合成结果，而不是略过。
  func testMissingResultIsSynthesizedRightAfterItsCall() {
    let broken: [ChatMessage] = [
      .system("s"), .user(text: "u", images: []),
      .assistant(text: "a", toolCalls: [.init(id: "c1", name: "exec", arguments: "{}")]),
      .user(text: "继续", images: []),
    ]
    let planned = Repair.plan(broken)
    assertProtocolLegal(planned)
    XCTAssertEqual(planned.count, 5, "system / user / assistant / 合成结果 / user")
    guard case let .tool(id, content) = planned[3] else { return XCTFail("结果必须紧跟在那条调用后面") }
    XCTAssertEqual(id, "c1")
    XCTAssertTrue(content.contains("结果缺失"), "合成结果不能冒充成功也不能冒充失败：\(content)")
    XCTAssertEqual(render(planned)[4], "user|继续", "读者后来打的那句必须还在")
  }

  /// 结果在但离得远（读者插了一句话）：搬过去、用原来的 id、**不复制**。
  func testMisplacedResultIsMovedNotDuplicated() {
    let misplaced: [ChatMessage] = [
      .system("s"), .user(text: "u", images: []),
      .assistant(text: "a", toolCalls: [.init(id: "c1", name: "exec", arguments: "{}")]),
      .user(text: "插话", images: []),
      .tool(id: "c1", content: "真正的结果"),
    ]
    let planned = Repair.plan(misplaced)
    assertProtocolLegal(planned)
    XCTAssertEqual(render(planned)[3], "tool|c1|真正的结果")
    XCTAssertEqual(render(planned)[4], "user|插话")
    let toolCount = planned.filter { if case .tool = $0 { return true }; return false }.count
    XCTAssertEqual(toolCount, 1, "结果只能有一份 —— 重复的 tool_call_id 同样会被拒")
  }

  // MARK: - 语料回放：每一种日志形状都必须投影成协议合法的请求

  /// 单条形状各有测试，但缺陷出现在**组合**里，而组合是跑不完的 ——
  /// 所以这里按「会坏的那一类」拼：结果缺失 / 结果错位 / 摘要切开调用对 / 孤儿批准 /
  /// 重复 id / 只有拒绝没有结果。每一种都必须投影成 provider 认得的形状。
  func testEveryLogShapeProjectsToAProtocolLegalConversation() {
    let call = PrimitiveRequest(id: "c1", primitive: .runCode, arguments: "{}")
    let second = PrimitiveRequest(id: "c2", primitive: .exec, arguments: "{}")
    let turn = SessionEvent.modelTurn(text: "t", requests: [call])
    let result = SessionEvent.codeRun(requestID: "c1", source: "s",
                                      outcome: RunOutcome(status: .ok, value: "v"))
    let refusal = SessionEvent.refused(requestID: "c1", name: "grep", message: "没有执行")

    let shapes: [[SessionEvent]] = [
      [.userPrompt(text: "a", images: [])],
      [.userPrompt(text: "a", images: []), turn, result],
      [.userPrompt(text: "a", images: []), turn],
      [.userPrompt(text: "a", images: []), turn, .userPrompt(text: "插一句", images: []), result],
      [.userPrompt(text: "a", images: []), turn, result, .summary(fromSeq: 1, toSeq: 2, text: "摘要")],
      [.summary(fromSeq: 0, toSeq: 0, text: "摘要"), .userPrompt(text: "a", images: []), turn],
      [.userPrompt(text: "a", images: []), turn, refusal],
      [.refused(requestID: "c9", name: "grep", message: "没有执行")],
      [.userPrompt(text: "a", images: []), .approval(requestID: "request_access|network", kind: "network",
                                         decision: .approved)],
      [.userPrompt(text: "a", images: []), .steer(text: "插话"), .wait(requestID: "w1", seconds: 0)],
      [.usage(Usage(promptTokens: 10))],
      [.userPrompt(text: "a", images: []), turn, result,
       .modelTurn(text: "b", requests: [second]),
       .effect(requestID: "c2", kind: "write", identity: "i",
               outcome: EffectOutcome(status: .applied, detail: "d")),
       .summary(fromSeq: 0, toSeq: 3, text: "摘要")],
      [.userPrompt(text: "a", images: []), turn, result, turn, result],
      [.userPrompt(text: "a", images: []), turn, .error(kind: "provider", message: "boom"), result],
    ]

    for (index, events) in shapes.enumerated() {
      let records = events.enumerated().map {
        EventLog.Record(seq: $0.offset, timestampMillis: 0, event: $0.element)
      }
      let messages = Projection.messages(from: records, systemPrompt: "s")
      assertProtocolLegal(messages, context: "形状 #\(index)")
    }
  }

  // MARK: - 顺带查出来的第四个缺陷：批准不得投影成挂不上调用的 tool 消息

  func testApprovalNeverBecomesAnOrphanToolMessage() throws {
    let access = PrimitiveRequest(id: "c1", primitive: .effect,
                                  arguments: #"{"kind":"request_access","arguments":["network","要联网"]}"#)
    let stack = try makeStack(root: try makeRoot("approval"), replies: [
      ModelReply(text: "申请联网", requests: [access]),
      ModelReply(text: "好", requests: []),
    ])
    stack.toolkit.approver = { _ in .approved }
    _ = try stack.loop.run(goal: "联网", limits: .init(maxTurns: 4))

    let records = try stack.log.load()
    XCTAssertTrue(records.contains { if case .approval = $0.event { return true }; return false },
                  "批准必须留在日志里（审计）")

    let messages = Projection.messages(from: records, systemPrompt: "s")
    assertProtocolLegal(messages)
    for case let .tool(id, _) in messages {
      XCTAssertFalse(id.contains("|"),
                     "tool 结果的 id 必须是 tool_call 的 id，不是 journal key：\(id)")
    }
  }

  // MARK: - 思考：记下来、推出去、但不回传给模型

  private final class DeltaLog: @unchecked Sendable {
    var values: [String] = []
  }

  func testThinkingIsStreamedLiveAndNeverSentBack() throws {
    let log = DeltaLog()
    let stack = try makeStack(root: try makeRoot("think"), replies: [
      ModelReply(text: "答案", requests: [], reasoning: "先想一下\n再想一下"),
    ], sessionID: "think")
    stack.loop.observer.onReasoningDelta = { log.values.append($0) }
    _ = try stack.loop.run(goal: "问一句", limits: .init(maxTurns: 1))

    // 1) 实时推给了界面 —— 屏幕在模型想事情的时候必须有东西在动
    XCTAssertEqual(log.values.joined(), "先想一下\n再想一下")

    // 2) 记进了日志，而且排在它那条 modelTurn **前面**（模型先想后说）：
    //    否则同一段对话实时看和回看会画出两种排布
    let records = try stack.log.load()
    let thinking = records.firstIndex { if case .reasoning = $0.event { return true }; return false }
    let answer = records.firstIndex { if case .modelTurn = $0.event { return true }; return false }
    let thinkingIndex = try XCTUnwrap(thinking, "思考必须落盘")
    let answerIndex = try XCTUnwrap(answer)
    XCTAssertLessThan(thinkingIndex, answerIndex, "思考要排在回答前面")

    // 3) 但它**不回传**给模型：那是模型自己的推理，回传回去既不必要也不是 provider 期望的形态
    let messages = Projection.messages(from: records, systemPrompt: "s")
    let rendered = messages.map { message -> String in
      switch message {
      case let .system(t): return t
      case let .user(t, _): return t
      case let .assistant(t, _): return t
      case let .tool(_, c): return c
      }
    }.joined(separator: "\n")
    XCTAssertFalse(rendered.contains("先想一下"), "思考不得进模型可见的上下文：\(rendered)")
    XCTAssertTrue(rendered.contains("答案"), "正文必须在")
  }
}
