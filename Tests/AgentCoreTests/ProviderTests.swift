@testable import AgentCore
@testable import AgentHarness
import Foundation
import XCTest

final class ProviderTests: XCTestCase {
  func testOnlyTransientFailuresAreRetried() {
    XCTAssertTrue(RetryPolicy.isRetryable(ProviderError.badStatus(code: 429, body: "")))
    XCTAssertTrue(RetryPolicy.isRetryable(ProviderError.badStatus(code: 503, body: "")))
    XCTAssertTrue(RetryPolicy.isRetryable(ProviderError.badStatus(code: 408, body: "")))
    XCTAssertTrue(RetryPolicy.isRetryable(NSError(domain: NSURLErrorDomain,
                                                  code: NSURLErrorSecureConnectionFailed)))
    XCTAssertFalse(RetryPolicy.isRetryable(CancellationError()))
    XCTAssertFalse(RetryPolicy.isRetryable(URLError(.cancelled)))
    // 鉴权/路由错误重试再多次也没用，只会浪费用户的钱和时间
    XCTAssertFalse(RetryPolicy.isRetryable(ProviderError.badStatus(code: 401, body: "")))
    XCTAssertFalse(RetryPolicy.isRetryable(ProviderError.badStatus(code: 404, body: "")))
    XCTAssertFalse(RetryPolicy.isRetryable(ProviderError.badStatus(code: 400, body: "")))
  }

  func testBackoffGrows() {
    XCTAssertLessThan(RetryPolicy.delay(attempt: 1), RetryPolicy.delay(attempt: 2))
    XCTAssertLessThan(RetryPolicy.delay(attempt: 2), RetryPolicy.delay(attempt: 3))
  }

  /// 限流时服务端把真正的原因塞在 metadata.raw 里；只显示 "Provider returned error" 等于没提示
  func testDescribeSurfacesNestedProviderReason() {
    let body = #"{"error":{"message":"Provider returned error","code":429,"metadata":{"raw":"qwen/qwen3.8-27b:free is temporarily rate-limited upstream"}}}"#
    let described = RetryPolicy.describe(ProviderError.badStatus(code: 429, body: body))
    XCTAssertTrue(described.contains("temporarily rate-limited"), "实际: \(described)")
    XCTAssertTrue(described.contains("429"))
  }

  func testPrintOutputReachesTheModelAndSurvivesOldEvents() throws {
    // 1. print 输出必须出现在投影出的 tool 结果里（真实模型踩过：log 被丢掉导致它看不到脚本输出）
    let outcome = RunOutcome(status: .ok, value: "42", log: "找到 11 处\n", effects: ["grep|[...]"])
    let record = EventLog.Record(seq: 0, timestampMillis: 0,
                                 event: .codeRun(requestID: "c1", source: "print(1)", outcome: outcome))
    let messages = Projection.messages(from: [record], systemPrompt: "sys")
    // 这条记录是单独一条 codeRun，没有配对的 assistant tool_calls —— 真实日志里这种形状出现在
    // 压缩把一次调用和它的结果切开之后。它在协议上不能是 role=tool（provider 会拒掉整条请求），
    // 所以投影把它降级成一条 user 侧的事实；**内容一个字都不能丢**，这才是这条测试守的东西。
    let content: String
    switch messages.last {
    case let .tool(_, text)?: content = text
    case let .user(text, _)?: content = text
    default: return XCTFail("应投影出结果，实际最后一条是 \(String(describing: messages.last))")
    }
    XCTAssertTrue(content.contains("找到 11 处"), "print 输出必须回灌。实际: \(content)")
    XCTAssertTrue(content.contains("42"))
    XCTAssertTrue(content.contains("effect"))

    // 2. 早期事件没有 log 字段，加了字段之后旧会话仍要能读
    let legacy = #"{"status":"ok","value":"old","effects":[]}"#
    let decoded = try JSONDecoder().decode(RunOutcome.self, from: Data(legacy.utf8))
    XCTAssertEqual(decoded.log, "", "缺 log 的旧事件要能解码，否则历史会话直接失效")
    XCTAssertEqual(decoded.value, "old")
  }

  /// 思考必须先被解析出来 —— 本地原来的实现只读 `content`，
  /// 于是模型想事情的那几分钟里推给界面的东西是空的，看起来就是卡死。
  func testReasoningContentIsParsed() throws {
    let deepseek = #"{"choices":[{"message":{"content":"答案","reasoning_content":"先想一下"}}]}"#
    let parsed = try OpenAICompatProvider.parse(Data(deepseek.utf8))
    XCTAssertEqual(parsed.text, "答案")
    XCTAssertEqual(parsed.reasoning, "先想一下")

    // 别家叫 reasoning；两个名字都要认
    let other = #"{"choices":[{"message":{"content":"答案","reasoning":"换个名字"}}]}"#
    XCTAssertEqual(try OpenAICompatProvider.parse(Data(other.utf8)).reasoning, "换个名字")

    // 没有思考的响应不能因此变成空
    let plain = #"{"choices":[{"message":{"content":"只有正文"}}]}"#
    let bare = try OpenAICompatProvider.parse(Data(plain.utf8))
    XCTAssertEqual(bare.text, "只有正文")
    XCTAssertEqual(bare.reasoning, "")
  }

  func testDescribeFallsBackToRawBody() {
    let described = RetryPolicy.describe(ProviderError.badStatus(code: 500, body: "gateway exploded"))
    XCTAssertTrue(described.contains("gateway exploded"))
  }

  func testStreamingFragmentsAssembleToolCalls() throws {
    // 复现 OpenAI 兼容的 SSE：文本分片 + tool_call 的 id/name/arguments 分多次到达
    let events = [
      #"data: {"choices":[{"delta":{"content":"我"}}]}"#,
      #"data: {"choices":[{"delta":{"content":"来统计"}}]}"#,
      #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-1","function":{"name":"run_"}}]}}]}"#,
      #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"code","arguments":"{\"source\":"}}]}}]}"#,
      #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"1+1\"}"}}]}}]}"#,
      "data: [DONE]",
    ]
    var text = ""
    var calls: [Int: (id: String, name: String, arguments: String)] = [:]
    for line in events {
      guard line.hasPrefix("data:") else { continue }
      let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
      if payload == "[DONE]" { break }
      guard let data = payload.data(using: .utf8),
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let delta = (root["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
      else { continue }
      if let piece = delta["content"] as? String { text += piece }
      for call in (delta["tool_calls"] as? [[String: Any]]) ?? [] {
        let index = call["index"] as? Int ?? 0
        var current = calls[index] ?? (id: "", name: "", arguments: "")
        if let id = call["id"] as? String { current.id = id }
        if let function = call["function"] as? [String: Any] {
          if let name = function["name"] as? String { current.name += name }
          if let arguments = function["arguments"] as? String { current.arguments += arguments }
        }
        calls[index] = current
      }
    }
    XCTAssertEqual(text, "我来统计")
    XCTAssertEqual(calls[0]?.name, "run_code", "名字分片要拼回完整原语名")
    XCTAssertEqual(calls[0]?.id, "call-1")
    XCTAssertEqual(calls[0]?.arguments, #"{"source":"1+1"}"#)
    XCTAssertEqual(Primitive(rawValue: calls[0]?.name ?? ""), .runCode)
  }

  func testForegroundTaskDispatchToolCallIsParsed() throws {
    let raw = """
    {
      "choices": [{
        "message": {
          "role": "assistant",
          "content": "好的，我来帮你处理。",
          "tool_calls": [{
            "id": "call-dispatch-1",
            "type": "function",
            "function": {
              "name": "dispatch_task",
              "arguments": "{\\"title\\":\\"对比三年期合同\\",\\"brief\\":\\"对比三年期合同报价，给出建议\\"}"
            }
          }]
        }
      }]
    }
    """
    let reply = try OpenAICompatProvider.parse(Data(raw.utf8))
    XCTAssertEqual(reply.text, "好的，我来帮你处理。")
    XCTAssertEqual(reply.requests.count, 1)
    XCTAssertEqual(reply.requests.first?.name, "dispatch_task")
    XCTAssertEqual(reply.requests.first?.id, "call-dispatch-1")
    XCTAssertTrue(reply.requests.first?.arguments.contains("对比三年期合同") == true)
  }

  func testForegroundTaskSteerToolCallIsParsed() throws {
    let raw = """
    {
      "choices": [{
        "message": {
          "role": "assistant",
          "content": "已转达补充说明。",
          "tool_calls": [{
            "id": "call-steer-1",
            "type": "function",
            "function": {
              "name": "steer_task",
              "arguments": "{\\"task_id\\":\\"task-123\\",\\"message\\":\\"先看总价，别漏了附加条款\\"}"
            }
          }]
        }
      }]
    }
    """
    let reply = try OpenAICompatProvider.parse(Data(raw.utf8))
    XCTAssertEqual(reply.text, "已转达补充说明。")
    XCTAssertEqual(reply.requests.count, 1)
    XCTAssertEqual(reply.requests.first?.name, "steer_task")
    XCTAssertEqual(reply.requests.first?.id, "call-steer-1")
    XCTAssertTrue(reply.requests.first?.arguments.contains("先看总价") == true)
  }
}
