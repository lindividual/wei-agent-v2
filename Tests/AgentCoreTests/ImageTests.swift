import XCTest

@testable import AgentCore
@testable import AgentHarness

/// 图片这条链路的两半：**写进日志**（旧会话还要能读）和**发上线**（模型看到的是图还是替代文字）。
///
/// 它值得一组自己的测试，因为这条链路上有两个「静默」的坏法：图没进上下文（模型答的是别的东西，
/// 谁都不知道中间少了什么），或者旧日志读不出来（历史会话当场失效，那是审计凭据的损失）。
final class ImageTests: XCTestCase {
  private func part(_ base64: String = "aGVsbG8=", _ mime: String = "image/png") -> ImagePart {
    ImagePart(mimeType: mime, base64: base64)
  }

  /// 会话文件的一行：`seq` / `ts` 在外面，`event` 在里面（`EventLog` 存的就是这个形状）。
  private struct Line: Decodable { let event: SessionEvent }

  // MARK: - 日志：旧事件照读，新事件不啰嗦

  /// **这次改动的底线。** 这些行是从真实会话文件里抄出来的（`~/Library/Application Support/wei/sessions`），
  /// 一个字都没改 —— 加字段之后它们仍然要能解码，否则读者的历史会话全部作废。
  func testEventsWrittenBeforePicturesExistedStillDecode() throws {
    let lines = [
      #"{"ts":1791027283646,"event":{"userPrompt":{"text":"帮我装个依赖，顺便统计待办"}},"seq":0}"#,
      #"{"event":{"approval":{"kind":"network","requestID":"request_access|network","decision":"approved"}},"seq":2,"ts":1791027291112}"#,
      #"{"event":{"effect":{"identity":"network|3b2eb9fd12b05ad3","kind":"request_access","outcome":{"status":"applied","detail":"已授权"},"requestID":"a1"}},"seq":3,"ts":1791027291114}"#,
      #"{"seq":12,"ts":1791009953772,"event":{"error":{"message":"HTTP 429","kind":"provider"}}}"#,
      #"{"seq":6,"ts":1791027291119,"event":{"summary":{"fromSeq":0,"toSeq":3,"text":"摘要"}}}"#,
      #"{"seq":7,"ts":1791027291120,"event":{"steer":{"text":"先别动这个"}}}"#,
      #"{"seq":8,"ts":1791027291121,"event":{"usage":{"promptTokens":1234,"completionTokens":56,"cachedTokens":7}}}"#,
      #"{"seq":9,"ts":1791027291122,"event":{"sessionStarted":{"cwd":"/tmp/project"}}}"#,
    ]
    for line in lines {
      let decoded = try JSONDecoder().decode(Line.self, from: Data(line.utf8)).event
      // 只是「能解码」还不够：那条提问要真的读出了文字，而不是读出一堆默认值
      if case let .userPrompt(text, images) = decoded {
        XCTAssertEqual(text, "帮我装个依赖，顺便统计待办")
        XCTAssertEqual(images, [], "旧事件没有图片字段，那不是损坏，是那时候还没有这个功能")
      }
    }
  }

  /// 没有图的提问，日志要**和从前逐字节一样**：每行多一个 `"images":[]` 是白噪音，
  /// 而审计日志里的白噪音会让「这次有什么不一样」更难回答。
  func testAPromptWithoutPicturesWritesTheOldShape() throws {
    let data = try JSONEncoder().encode(SessionEvent.userPrompt(text: "看看这个", images: []))
    let json = String(decoding: data, as: UTF8.self)
    XCTAssertFalse(json.contains("images"), "空的图片列表不该写进日志。实际: \(json)")
    XCTAssertTrue(json.contains(#""text":"看看这个""#), "实际: \(json)")
  }

  /// 有图的时候两个字段都要在，而且再读回来要是同一张图。
  func testAPromptWithAPictureRoundTrips() throws {
    let original = SessionEvent.userPrompt(text: "这张图里是什么", images: [part("aGVsbG8=")])
    let data = try JSONEncoder().encode(original)
    XCTAssertEqual(try JSONDecoder().decode(SessionEvent.self, from: data), original)
  }

  /// data URL 是线上格式，字节数是给「这张图有多大」用的 —— 两个都不该靠调用方拼。
  func testAPictureKnowsItsOwnDataURLAndSize() {
    let image = part("aGVsbG8=")   // "hello" 五个字节
    XCTAssertEqual(image.dataURL, "data:image/png;base64,aGVsbG8=")
    XCTAssertEqual(image.byteCount, 5)
    // 末尾的 '=' 是补齐，不该被算成一个字节
    XCTAssertEqual(ImagePart(mimeType: "image/png", base64: "YQ==").byteCount, 1)
  }

  /// 手写的 CodingKeys 里写错一个字母，只有这条测试会说话 —— 合成解码会替我们记住这些名字，
  /// 手写的不会。所以每一个 case 都要真的走一遍编码再读回来。
  func testEveryEventRoundTripsThroughTheLog() throws {
    let events: [SessionEvent] = [
      .userPrompt(text: "没有图", images: []),
      .userPrompt(text: "有图", images: [part()]),
      .modelTurn(text: "好的", requests: [PrimitiveRequest(id: "c1", primitive: .exec,
                                                          arguments: #"{"command":"ls"}"#)]),
      .codeRun(requestID: "c1", source: "print(1)",
               outcome: RunOutcome(status: .ok, value: "1", log: "1\n")),
      .effect(requestID: "c1", kind: "exec", identity: "exec|ls",
              outcome: EffectOutcome(status: .applied, detail: "done")),
      .refused(requestID: "c1", name: "nope", message: "没有这个工具"),
      .usage(Usage(promptTokens: 10, completionTokens: 2, cachedTokens: 1)),
      .reasoning(text: "先想一下"),
      .sessionStarted(cwd: "/tmp/project"),
      .summary(fromSeq: 0, toSeq: 1, text: "摘要"),
      .approval(requestID: "r1", kind: "network", decision: .approved),
      .wait(requestID: "w1", seconds: 1.5),
      .steer(text: "插一句"),
      .error(kind: "provider", message: "boom"),
      // 撞上限而停也有它自己的两个键（reason / message）：漏了它，那两个键写错也没人说话。
      .stopped(reason: .turns, message: "已停止：到了轮次上限"),
    ]
    for event in events {
      let data = try JSONEncoder().encode(event)
      XCTAssertEqual(try JSONDecoder().decode(SessionEvent.self, from: data), event,
                     "往返失败：\(String(decoding: data, as: UTF8.self))")
    }
  }

  // MARK: - 投影：图片走的是提问那条路

  func testAPictureIsProjectedOntoTheQuestionItCameWith() {
    let record = SessionRecord(seq: 0, timestampMillis: 0,
                               event: .userPrompt(text: "看这个", images: [part()]))
    let messages = Projection.messages(from: [record], systemPrompt: "sys")
    guard case let .user(text, images)? = messages.last else {
      return XCTFail("应投影出一条提问，实际: \(String(describing: messages.last))")
    }
    XCTAssertEqual(text, "看这个")
    XCTAssertEqual(images.count, 1, "图片必须挂在它属于的那条消息上")
  }

  /// 图片的 token 是**估**出来的（没有解码器就不知道画面多大），但**不能估成零** ——
  /// 一张截图被算成 0 token，压缩就永远不会因为图多而触发。
  func testAPictureIsNotFreeInTheBudget() {
    let small = ImagePart(mimeType: "image/png", base64: "aGVsbG8=")
    let huge = ImagePart(mimeType: "image/png", base64: String(repeating: "A", count: 4_000_000))
    XCTAssertGreaterThan(TokenEstimate.tokens(image: small), 0)
    // 上界：一张 4MB 的图不能把预算撑爆（服务端会把它缩小了再看）
    XCTAssertLessThanOrEqual(TokenEstimate.tokens(image: huge), 1400)
  }

  // MARK: - 线上：图怎么出去

  func testAPlainQuestionStaysAPlainString() {
    let encoded = OpenAICompatProvider.encode(.user(text: "你好", images: []), seesImages: true)
    XCTAssertEqual(encoded["content"] as? String, "你好",
                   "没有图时 content 是字符串，不是数组 —— 那是上游的默认形状")
    XCTAssertFalse(String(describing: encoded).contains("image_url"))
  }

  func testAPictureGoesOutAsADataURLPart() {
    let encoded = OpenAICompatProvider.encode(.user(text: "这是什么", images: [part()]),
                                              seesImages: true)
    guard let parts = encoded["content"] as? [[String: Any]] else {
      return XCTFail("有图时 content 应当是 parts 数组，实际: \(encoded)")
    }
    XCTAssertEqual(parts.count, 2, "先说要它做什么，再说看什么")
    XCTAssertEqual(parts[0]["type"] as? String, "text")
    XCTAssertEqual(parts[1]["type"] as? String, "image_url")
    let url = (parts[1]["image_url"] as? [String: Any])?["url"] as? String
    XCTAssertEqual(url, "data:image/png;base64,aGVsbG8=")
  }

  /// 只有图、没有字也成立：读者发一张截图不说话是常事，那时不能给模型一个空 content。
  func testAPictureAloneIsStillAValidQuestion() {
    let encoded = OpenAICompatProvider.encode(.user(text: "", images: [part()]), seesImages: true)
    let parts = encoded["content"] as? [[String: Any]]
    XCTAssertEqual(parts?.count, 1)
    XCTAssertEqual(parts?.first?["type"] as? String, "image_url")
  }

  /// **看不见图的模型不能静默丢图。** 丢掉的坏处不是「模型没看到」，
  /// 而是「读者以为它看到了」—— 所以那个位置要留下说明，模型至少有话可说。
  func testAModelThatCannotSeeGetsAPlaceholderNotSilence() {
    let encoded = OpenAICompatProvider.encode(.user(text: "看这个", images: [part()]),
                                              seesImages: false)
    let flat = String(describing: encoded)
    XCTAssertFalse(flat.contains("image_url"), "送出去就等于让服务端拒掉整次请求")
    let parts = encoded["content"] as? [[String: Any]]
    XCTAssertEqual(parts?.count, 2, "文字和说明都还在")
    XCTAssertEqual(parts?[1]["type"] as? String, "text")
    XCTAssertTrue((parts?[1]["text"] as? String ?? "").contains("附图已省略"), "实际: \(flat)")
  }

  func testWhetherAModelSeesPicturesComesFromItsName() {
    // DeepSeek 的文本模型会拒掉 image_url（400），这一族必须落在「看不见」里
    XCTAssertFalse(ImageSupport.seesImages(model: "deepseek-chat"))
    XCTAssertFalse(ImageSupport.seesImages(model: "deepseek-reasoner"))
    XCTAssertFalse(ImageSupport.seesImages(model: "deepseek-chat-0711"), "带版本号的名字也要认出来")
    // 其余一律按能看处理：误判成能看是服务端明说 400，误判成不能看是读者看不见的丢图
    XCTAssertTrue(ImageSupport.seesImages(model: "gpt-4o"))
    XCTAssertTrue(ImageSupport.seesImages(model: "qwen2.5-vl-72b"))
  }

  func testProviderConfigTakesTheRuleFromTheModelButCanBeTold() {
    let guessed = OpenAICompatProvider.Config(endpoint: URL(string: "https://x/y")!,
                                              apiKey: "k", model: "deepseek-chat")
    XCTAssertFalse(guessed.seesImages)
    let told = OpenAICompatProvider.Config(endpoint: URL(string: "https://x/y")!,
                                           apiKey: "k", model: "deepseek-chat", seesImages: true)
    XCTAssertTrue(told.seesImages, "明说的要盖过按名字猜的")
  }

  // MARK: - 截图：三种结局

  func testAWrittenPictureIsASuccessWhateverTheToolSaid() {
    let outcome = ScreenshotOutcome.of(bytes: Data([1, 2, 3]), said: "warning: something",
                                       status: 0, screenAccess: true)
    XCTAssertEqual(outcome, .taken(Data([1, 2, 3])), "文件才是全部答案，那句话不是第二意见")
  }

  /// 读者按 Escape 不该挨一个对话框。实测：取消是**安静的且退出 0**。
  func testACancelIsNotAFailure() {
    XCTAssertEqual(ScreenshotOutcome.of(bytes: nil, said: "", status: 0, screenAccess: true),
                   .cancelled)
    // 没有权限的读者按 Escape 也是安静且 0 —— 取消先于权限判断，否则会对着一次取消说权限
    XCTAssertEqual(ScreenshotOutcome.of(bytes: nil, said: "", status: 0, screenAccess: false),
                   .cancelled)
    XCTAssertEqual(ScreenshotOutcome.of(bytes: nil, said: "No selection to capture. Cancelling",
                                        status: 0, screenAccess: true), .cancelled)
  }

  func testARefusalSaysWhatItWas() {
    XCTAssertEqual(ScreenshotOutcome.of(bytes: nil, said: "could not create image from rect",
                                        status: 1, screenAccess: false),
                   .refused(.permission), "没有权限是这一刻唯一能解释失败的东西")
    XCTAssertEqual(ScreenshotOutcome.of(bytes: nil, said: "something else went wrong",
                                        status: 1, screenAccess: true),
                   .refused(.other("something else went wrong")),
                   "有权限时，工具那句话就是唯一能说的")
    XCTAssertEqual(ScreenshotOutcome.of(bytes: nil, said: "   ", status: -1, screenAccess: true),
                   .refused(.other("")), "工具不在时说不出话，那也是一种拒绝")
  }
}
