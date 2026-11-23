import XCTest
@testable import WeiClassic
import AgentCore
import AgentHarness

/// 一轮里「既想了又说」时，那两行各自**只能有一行**。
///
/// 事件顺序是固定的：思考增量先到、正文增量后到，然后 `TurnLoop` 依次记 `.reasoning` 与
/// `.modelTurn` 两条事件收尾。收尾要是靠「最后一行是不是还开着」来找自己那一行，正文就
/// 恰好夹在两次收尾中间：先收思考时最后一行是正文，后收正文时最后一行是刚补上的思考 ——
/// 两次都没找到，各自**新加**了一行。屏幕上于是同一段思考、同一段回答各出现两遍。
///
/// 这些断言守的是：**收尾按身份找那一行，不按位置猜。**
@MainActor
final class StreamingTranscriptTests: XCTestCase {
  private var root: URL!
  private var suiteName: String!

  override func setUp() async throws {
    try await super.setUp()
    root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-stream-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    suiteName = "wei-stream-tests-\(UUID().uuidString)"
    setenv("WEI_HOME", root.path, 1)
  }

  override func tearDown() async throws {
    if let suiteName { UserDefaults().removePersistentDomain(forName: suiteName) }
    if let root { try? FileManager.default.removeItem(at: root) }
    unsetenv("WEI_HOME")
    try await super.tearDown()
  }

  private func makeModel() -> SessionModel {
    let defaults = UserDefaults(suiteName: suiteName) ?? .standard
    let settings = AppSettings(defaults: defaults)
    return SessionModel(settings: settings)
  }

  private func items(_ session: SessionModel, _ id: String) throws -> [SessionModel.Item] {
    try XCTUnwrap(session.runs[id]?.items)
  }

  private func streaming(_ item: SessionModel.Item) -> Bool? {
    switch item {
    case let .assistant(_, _, _, streaming), let .thinking(_, _, _, streaming): return streaming
    default: return nil
    }
  }

  /// 想完又说的那一轮：思考一行、回答一行，多一行都是重复。
  func testReasoningThenReplyLeavesOneRowEach() throws {
    let session = makeModel()
    let id = "thought-then-spoken"
    let date = Date()

    // 流式期间：先想，后说。
    session.appendReasoningDelta("我先扫一遍工作区", to: id)
    session.appendDelta("扫完了，", to: id)
    session.appendDelta("有两处待办。", to: id)

    // 收尾：TurnLoop 先记 .reasoning，再记 .modelTurn。
    session.apply(.reasoning(text: "我先扫一遍工作区"), at: date, to: id)
    session.apply(.modelTurn(text: "扫完了，有两处待办。", requests: []), at: date, to: id)

    let rows = try items(session, id)
    let thinking = rows.compactMap { item -> String? in
      if case let .thinking(_, _, text, _) = item { return text }
      return nil
    }
    let replies = rows.compactMap { item -> String? in
      if case let .assistant(_, _, text, _) = item { return text }
      return nil
    }

    XCTAssertEqual(thinking, ["我先扫一遍工作区"], "思考只该有一行")
    XCTAssertEqual(replies, ["扫完了，有两处待办。"], "回答只该有一行")
    XCTAssertEqual(rows.count, 2, "这一轮总共两行：思考与回答")
    XCTAssertEqual(rows.compactMap(streaming), [false, false], "收尾之后没有一行还在「正在写」")
  }

  /// 只有正文、没有思考的那一轮 —— 它从前就是对的，别改坏。
  func testReplyWithoutReasoningStillReadsAsOneRow() throws {
    let session = makeModel()
    let id = "spoken-only"
    let date = Date()

    session.appendDelta("好的，", to: id)
    session.appendDelta("这就做。", to: id)
    session.apply(.modelTurn(text: "好的，这就做。", requests: []), at: date, to: id)

    let rows = try items(session, id)
    XCTAssertEqual(rows.count, 1)
    XCTAssertEqual(rows.compactMap(streaming), [false])
  }

  /// 有些端点先发正文、后发思考（`Provider` 两个字段名都读，就是为这类端点）。实时与回看
  /// 必须画成同一种排布：思考在正文**前面** —— 日志里就是这个顺序。
  func testThinkingArrivingAfterTheReplyStillLandsBeforeIt() throws {
    let session = makeModel()
    let id = "spoken-then-thought"
    let date = Date()

    session.appendDelta("结论是两处。", to: id)
    session.appendReasoningDelta("我先扫一遍", to: id)
    session.apply(.reasoning(text: "我先扫一遍"), at: date, to: id)
    session.apply(.modelTurn(text: "结论是两处。", requests: []), at: date, to: id)

    let kinds = try items(session, id).map { item -> String in
      switch item {
      case .thinking: return "思考"
      case .assistant: return "回答"
      default: return "别的"
      }
    }
    XCTAssertEqual(kinds, ["思考", "回答"])
  }

  /// 上一轮没收尾（请求出错、被取消）时留下的那半行，不能把下一轮的正文吸进去 ——
  /// 那会把两轮的话并成一行，看起来像模型自己重复了一遍。
  func testInterruptedTurnDoesNotAbsorbTheNextOne() throws {
    let session = makeModel()
    let id = "interrupted"
    let date = Date()

    session.appendReasoningDelta("想了一半", to: id)
    session.appendDelta("说到一半", to: id)
    session.apply(.error(kind: "provider", message: "连接断了"), at: date, to: id)

    // 读者重新发一句，模型重新回答。
    session.apply(.userPrompt(text: "再来一次", images: []), at: date, to: id)
    session.appendDelta("好的。", to: id)
    session.apply(.modelTurn(text: "好的。", requests: []), at: date, to: id)

    let replies = try items(session, id).compactMap { item -> String? in
      if case let .assistant(_, _, text, _) = item { return text }
      return nil
    }
    XCTAssertEqual(replies, ["说到一半", "好的。"], "上一轮那半行要留在原处，新一轮另起一行")
    let rows = try items(session, id)
    XCTAssertEqual(rows.prefix(2).compactMap(streaming), [false, false],
                   "没收尾的那两行也得收掉「正在写」")
  }
}
