@testable import AgentCore
@testable import AgentHarness
import Darwin
import XCTest

/// 一个只服务一次请求的本地 HTTP 服务。
///
/// OpenAICompatProvider.stream 只能用真的 URLSession 测。ProviderTests 里那条 SSE 测试
/// 把解帧逻辑在测试里抄了一遍，生产实现从未被调用 —— 两个实现必然漂移，所以这里起一个
/// 127.0.0.1 上的临时端口，让生产代码真的走一遍请求、解帧与报错。
final class LocalHTTPResponder: @unchecked Sendable {
  let port: UInt16
  private let listenFD: Int32
  private let status: String
  private let contentType: String
  private let body: Data
  private let lock = NSLock()
  private var storedBody = ""

  init(status: String = "200 OK",
       contentType: String = "text/event-stream",
       body: String) throws {
    self.status = status
    self.contentType = contentType
    self.body = Data(body.utf8)

    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw NSError(domain: "LocalHTTPResponder", code: 1) }
    var reuse: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    var actual = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &actual) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    guard bound == 0, named == 0, Darwin.listen(fd, 1) == 0 else {
      _ = Darwin.close(fd)
      throw NSError(domain: "LocalHTTPResponder", code: 2)
    }
    self.listenFD = fd
    self.port = UInt16(bigEndian: actual.sin_port)
  }

  /// 起后台线程接这一个请求；不 start 就不会有响应。
  func start() {
    Thread { [self] in serveOnce() }.start()
  }

  /// 服务端收到的请求体（JSON）。complete() 返回时请求一定已经读完。
  var requestBody: [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    guard let data = storedBody.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private func serveOnce() {
    let client = accept(listenFD, nil, nil)
    guard client >= 0 else { return }
    defer {
      _ = Darwin.close(client)
      _ = Darwin.close(listenFD)
    }
    let received = readBody(client)
    lock.lock(); storedBody = received; lock.unlock()

    var head = "HTTP/1.1 \(status)\r\n"
    head += "Content-Type: \(contentType)\r\n"
    head += "Cache-Control: no-cache\r\n"
    head += "Connection: close\r\n\r\n"
    var payload = Data(head.utf8)
    payload.append(body)
    var offset = 0
    payload.withUnsafeBytes { raw in
      while offset < raw.count {
        let written = Darwin.send(client, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
        if written <= 0 { return }
        offset += written
      }
    }
  }

  private func readBody(_ fd: Int32) -> String {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 8_192)
    let separator = Data("\r\n\r\n".utf8)
    while data.range(of: separator) == nil {
      let count = recv(fd, &buffer, buffer.count, 0)
      guard count > 0 else { return String(decoding: data, as: UTF8.self) }
      data.append(contentsOf: buffer[0..<count])
    }
    guard let range = data.range(of: separator) else { return "" }
    let headers = String(decoding: data[..<range.lowerBound], as: UTF8.self)
    let contentLength = headers.split(separator: "\r\n").compactMap { line -> Int? in
      let parts = line.split(separator: ":", maxSplits: 1)
      guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
      return Int(parts[1].trimmingCharacters(in: .whitespaces))
    }.first ?? 0
    while data.count - range.upperBound < contentLength {
      let count = recv(fd, &buffer, buffer.count, 0)
      guard count > 0 else { break }
      data.append(contentsOf: buffer[0..<count])
    }
    return String(decoding: data[range.upperBound...], as: UTF8.self)
  }
}

/// 流式 provider 的失败语义：服务端报错必须抛出来，而不是变成一条空成功。
final class ProviderStreamTests: XCTestCase {
  /// complete 的增量闭包是 @Sendable，收集器必须自己带锁。
  private final class Deltas: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ text: String) { lock.lock(); items.append(text); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
  }

  private func provider(_ server: LocalHTTPResponder) -> OpenAICompatProvider {
    OpenAICompatProvider(config: .init(
      endpoint: URL(string: "http://127.0.0.1:\(server.port)/chat/completions")!,
      apiKey: "test-key", model: "test-model", temperature: 0, seesImages: false), tools: [])
  }

  private func sse(_ frames: [String]) -> String {
    frames.map { "data: \($0)\n\n" }.joined()
  }

  private func hi() -> [ChatMessage] { [.user(text: "hi", images: [])] }

  /// D5：流式请求必须显式要 usage。OpenAI/vLLM 这类端点没有 include_usage 就不回流
  /// usage，于是花费上限与上下文锚全部静默失效。
  /// 服务端没报时只能留 nil —— 编一个数会让上限按不存在的账单停人。
  func testStreamAsksForUsageAndNeverFabricatesIt() async throws {
    let server = try LocalHTTPResponder(body: sse([
      #"{"choices":[{"delta":{"content":"你好"}}]}"#,
      "[DONE]",
    ]))
    server.start()

    let deltas = Deltas()
    let reply = try await provider(server).complete(messages: hi()) { deltas.append($0) }

    XCTAssertEqual(reply.text, "你好")
    XCTAssertEqual(deltas.all, ["你好"], "增量必须真的推到界面")
    XCTAssertNil(reply.usage, "服务端没报用量时就该是 nil，不编一个数")

    let body = try XCTUnwrap(server.requestBody, "服务端必须收到请求体")
    XCTAssertEqual(body["stream"] as? Bool, true)
    let options = body["stream_options"] as? [String: Any]
    XCTAssertEqual(options?["include_usage"] as? Bool, true,
                   "流式请求必须带 stream_options.include_usage（旧实现没有这个字段）")
  }

  /// usage 常常是流末尾单独一帧、没有 choices。它必须被读到，而且不能打断正文。
  func testUsageInTheFinalFrameIsParsed() async throws {
    let server = try LocalHTTPResponder(body: sse([
      #"{"choices":[{"delta":{"content":"ok"}}]}"#,
      #"{"choices":[],"usage":{"prompt_tokens":11,"completion_tokens":5,"prompt_cache_hit_tokens":3}}"#,
      "[DONE]",
    ]))
    server.start()

    let reply = try await provider(server).complete(messages: hi()) { _ in }
    XCTAssertEqual(reply.text, "ok")
    XCTAssertEqual(reply.usage?.promptTokens, 11)
    XCTAssertEqual(reply.usage?.completionTokens, 5)
    XCTAssertEqual(reply.usage?.cachedTokens, 3)
  }

  /// D4：SSE 事件本身是 {"error":...}（网关/内容过滤/限流用 200 回错误体）。
  /// 旧实现被那句「没有 choices 就 continue」吞掉，返回空成功 —— 界面显示「完成」，
  /// 用户什么都没看到，日志里只有一条空 modelTurn。
  func testSSEErrorPayloadIsRaisedInsteadOfSucceedingEmpty() async throws {
    let server = try LocalHTTPResponder(body: sse([
      #"{"error":{"message":"content filtered by safety system","type":"invalid_request_error"}}"#,
      "[DONE]",
    ]))
    server.start()

    do {
      _ = try await provider(server).complete(messages: hi()) { _ in }
      XCTFail("应当抛错")
    } catch {
      guard let providerError = error as? ProviderError, case let .malformed(reason) = providerError else {
        return XCTFail("服务端报错必须抛 ProviderError.malformed，实际 \(error)")
      }
      XCTAssertTrue(reason.contains("content filtered"), "错误原因要能被人读懂。实际: \(reason)")
    }
  }

  /// D4：200 的响应体根本不是 SSE（网关把错误塞进 200）。旧实现返回空回复；
  /// 新实现必须抛错，并且带上响应体这条唯一的诊断线索。
  func testNonSSE200ErrorBodyIsRaised() async throws {
    let server = try LocalHTTPResponder(contentType: "application/json",
                                        body: #"{"error":{"message":"gateway exploded"}}"#)
    server.start()

    do {
      _ = try await provider(server).complete(messages: hi()) { _ in }
      XCTFail("应当抛错")
    } catch {
      guard let providerError = error as? ProviderError, case let .malformed(reason) = providerError else {
        return XCTFail("200 的错误体必须抛 ProviderError.malformed，实际 \(error)")
      }
      XCTAssertTrue(reason.contains("gateway exploded"), "要带上响应体，否则没法定位。实际: \(reason)")
    }
  }

  /// D4：整条流一条正文/思考/工具调用都没有，却回了 200。这不是「模型选择沉默」，
  /// 而是错误没被识别；不能当空成功让 TurnLoop 宣布完成。
  func testStreamWithoutAnyDeltaIsNotAnEmptySuccess() async throws {
    let server = try LocalHTTPResponder(body: sse(["[DONE]"]))
    server.start()

    do {
      _ = try await provider(server).complete(messages: hi()) { _ in }
      XCTFail("应当抛错")
    } catch {
      guard let providerError = error as? ProviderError, case let .malformed(reason) = providerError else {
        return XCTFail("没有任何增量的流必须抛 ProviderError.malformed，实际 \(error)")
      }
      XCTAssertTrue(reason.contains("without any content"), "实际: \(reason)")
    }
  }
}
