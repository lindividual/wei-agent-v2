import AgentCore
import AgentHarness
import XCTest

/// 越权申请接缝：默认拒绝、批准放宽本会话、拒绝粘住不再问、裁决留痕。
final class ApprovalTests: XCTestCase {
  private func scratch(_ name: String) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-approve-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func makeToolkit(root: URL) throws -> Toolkit {
    Toolkit(workspace: try Workspace(root: root),
            journal: try Journal(path: root.appendingPathComponent("j.sqlite")),
            policy: SandboxPolicy(level: .workspaceWrite), sessionID: "approve")
  }

  /// 记录被问了几次，供断言「拒绝后不再询问」。
  private final class AskLog: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func note() { lock.lock(); count += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
  }

  func testAccessRequestDeniedByDefaultWithoutApprover() throws {
    let toolkit = try makeToolkit(root: try scratch("default"))
    let (_, outcome) = toolkit.invokeCapability(kind: "request_access", arguments: ["network", "安装依赖"])
    XCTAssertEqual(outcome.status, .deniedByHuman, "没有批准者时必须默认拒绝")
    XCTAssertFalse(toolkit.policy.allowNetwork, "拒绝后不得放宽沙箱")
  }

  func testApprovedAccessWidensSessionPolicy() throws {
    let toolkit = try makeToolkit(root: try scratch("grant"))
    toolkit.approver = { _ in .approved }

    let (_, first) = toolkit.invokeCapability(kind: "request_access", arguments: ["network", "安装依赖"])
    XCTAssertEqual(first.status, .applied)
    XCTAssertTrue(toolkit.policy.allowNetwork, "批准后本会话应放宽")

    // 再次申请走重放：授权保持，且不再问人
    let asking = AskLog()
    toolkit.approver = { _ in asking.note(); return .approved }
    let (_, second) = toolkit.invokeCapability(kind: "request_access", arguments: ["network", "安装依赖"])
    XCTAssertEqual(second.status, .replayed)
    XCTAssertEqual(asking.total, 0, "已批准的申请不该重复问人")
    XCTAssertTrue(toolkit.policy.allowNetwork)
  }

  func testDeniedAccessIsStickyAndNotAskedAgain() throws {
    let toolkit = try makeToolkit(root: try scratch("sticky"))
    let asking = AskLog()
    toolkit.approver = { _ in asking.note(); return .denied }

    _ = toolkit.invokeCapability(kind: "request_access", arguments: ["fullAccess", "跑部署"])
    // 换成批准也不行：人的拒绝是永久的
    toolkit.approver = { _ in asking.note(); return .approved }
    let (_, second) = toolkit.invokeCapability(kind: "request_access", arguments: ["fullAccess", "跑部署"])

    XCTAssertEqual(second.status, .deniedByHuman)
    XCTAssertEqual(asking.total, 1, "拒绝之后不得再问")
    XCTAssertNotEqual(toolkit.policy.level, .fullAccess, "被拒的授权不得生效")
  }

  /// 裁决必须留在 Context Log 里 —— 否则续跑会静默跨越人的授权边界。
  func testApprovalDecisionIsRecordedInContextLog() throws {
    let root = try scratch("log")
    let toolkit = try makeToolkit(root: root)
    toolkit.approver = { _ in .approved }
    let log = try EventLog(directory: root, sessionID: "approve")
    let arguments = #"{"kind":"request_access","arguments":["network","安装依赖"]}"#
    let provider = ScriptedProvider([
      ModelReply(text: "这一步需要联网。", requests: [
        PrimitiveRequest(id: "c1", primitive: .effect, arguments: arguments)
      ]),
      ModelReply(text: "好了。", requests: []),
    ])
    let loop = TurnLoop(provider: provider, toolkit: toolkit, log: log)

    _ = try loop.run(goal: "装个依赖", limits: .init(maxTurns: 3))

    let decisions = try log.load().compactMap { record -> SessionEvent? in
      if case .approval = record.event { return record.event }
      return nil
    }
    XCTAssertEqual(decisions.count, 1, "裁决必须落成一条 Context Log 事件")
    guard case let .approval(_, kind, decision) = decisions[0] else { return XCTFail() }
    XCTAssertEqual(kind, AccessScope.network.rawValue)
    XCTAssertEqual(decision, .approved)
    XCTAssertTrue(toolkit.policy.allowNetwork)
  }
}
