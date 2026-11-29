import XCTest
@testable import WeiClassic
import AgentCore
import AgentHarness

/// 外壳的多会话规则。
///
/// 这些断言守的是一件事：**运行态是按会话分的**。底层本来就是每条会话一套（日志、写锁、journal
/// 各自一份），而这个外壳从前只有一份 loop/running —— 于是「两条不同工作区的会话同时跑」只剩
/// 另一个进程做得到。这里把那套规则钉住：切走不打断别的那条，闸门只挡正在跑的那一条。
///
/// **不启真实运行**（不起线程、不连模型）：running 直接写进去，测的是规则，不是慢机器上的时序。
@MainActor
final class SessionRunsTests: XCTestCase {
  private var root: URL!
  private var suiteName: String!

  override func setUp() async throws {
    try await super.setUp()
    // 每次一块自己的运行数据目录与自己的 UserDefaults：**绝不能碰真的那份**
    // （真的那份里有读者的会话、草稿和 key 的路径）。
    root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-runs-\\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    suiteName = "wei-runs-tests-\\(UUID().uuidString)"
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
    settings.workspacePath = root.appendingPathComponent("ws").path
    try? FileManager.default.createDirectory(atPath: settings.workspacePath,
                                             withIntermediateDirectories: true)
    return SessionModel(settings: settings)
  }

  /// 一个已落盘的会话：写一条日志，让它出现在列表里。
  private func seed(_ id: String, cwd: String, goal: String) throws {
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: id)
    try log.append(.sessionStarted(cwd: cwd))
    try log.append(.userPrompt(text: goal, images: []))
  }

  /// **两条会话各跑各的。** 一条在跑，另一条自己的状态、输入框都不受影响。
  func testRunStateIsPerSession() throws {
    let session = makeModel()
    try seed("aaaa", cwd: "/tmp/ws-a", goal: "甲的目标")
    try seed("bbbb", cwd: "/tmp/ws-b", goal: "乙的目标")
    session.refreshSessions()

    session.withRun("aaaa") {
      $0.running = true
      $0.composer = "写给甲的"
      $0.statusMessage = "甲在跑"
    }
    session.withRun("bbbb") { $0.composer = "写给乙的" }

    let bbbb = try XCTUnwrap(session.sessions.first { $0.id == "bbbb" })
    session.select(bbbb)
    XCTAssertEqual(session.sessionID, "bbbb")
    XCTAssertFalse(session.running, "乙没在跑 —— 甲在跑不算乙在跑")
    XCTAssertEqual(session.composer, "写给乙的")
    XCTAssertEqual(session.statusMessage, "就绪")
    XCTAssertEqual(session.runs["aaaa"]?.running, true, "甲那一格还在跑")
    XCTAssertEqual(session.runs["aaaa"]?.composer, "写给甲的")
  }

  /// **运行中也能切。** 从前这里是 guard !running —— 另一条在跑，这一条连看都切不过去。
  func testSelectIsAllowedWhileAnotherSessionRuns() throws {
    let session = makeModel()
    try seed("aaaa", cwd: "/tmp/ws-a", goal: "甲的目标")
    try seed("bbbb", cwd: "/tmp/ws-b", goal: "乙的目标")
    session.refreshSessions()
    session.withRun("aaaa") { $0.running = true }

    let bbbb = try XCTUnwrap(session.sessions.first { $0.id == "bbbb" })
    session.select(bbbb)
    XCTAssertEqual(session.sessionID, "bbbb")
  }

  /// 新建会话不被「别的那条在跑」挡住。
  func testNewSessionIsAllowedWhileAnotherRuns() throws {
    let session = makeModel()
    try seed("aaaa", cwd: "/tmp/ws-a", goal: "甲的目标")
    session.refreshSessions()
    session.withRun("aaaa") { $0.running = true }

    let before = session.sessionID
    session.newSession()
    XCTAssertNotEqual(session.sessionID, before)
    XCTAssertEqual(session.statusMessage, "新会话")
    XCTAssertEqual(session.runs["aaaa"]?.running, true, "新建不动别的那条")
  }

  /// 删除只挡**正在跑的那一条**：另一条在跑，与删它无关。
  func testDeleteRefusesOnlyTheRunningSession() throws {
    let session = makeModel()
    try seed("aaaa", cwd: "/tmp/ws-a", goal: "甲的目标")
    try seed("bbbb", cwd: "/tmp/ws-b", goal: "乙的目标")
    session.refreshSessions()
    session.withRun("aaaa") { $0.running = true }

    let bbbb = try XCTUnwrap(session.sessions.first { $0.id == "bbbb" })
    session.delete(bbbb)
    XCTAssertFalse(session.sessions.contains { $0.id == "bbbb" }, "没在跑的那条删得掉")

    let aaaa = try XCTUnwrap(session.sessions.first { $0.id == "aaaa" })
    session.delete(aaaa)
    XCTAssertTrue(session.sessions.contains { $0.id == "aaaa" }, "在跑的那条删不掉")
  }

  /// Pin 与 Fork 也只按**这一条**算：另一条在跑，不影响给这条 Fork 或 Pin。
  func testForkAndPinAreJudgedPerSession() throws {
    let session = makeModel()
    try seed("aaaa", cwd: "/tmp/ws-a", goal: "甲的目标")
    try seed("bbbb", cwd: "/tmp/ws-b", goal: "乙的目标")
    session.refreshSessions()
    session.withRun("aaaa") { $0.running = true }

    let bbbb = try XCTUnwrap(session.sessions.first { $0.id == "bbbb" })
    session.select(bbbb)
    session.togglePin()
    XCTAssertTrue(session.isPinned)

    session.fork()
    XCTAssertEqual(session.sessions.count, 3, "另一条在跑时，这条照样 Fork 得出来")
  }

  /// 一条会话的工作区取自**它自己的项目**，不是窗口正在浏览的那个。
  /// 这一条是多工作区的地基：否则两条同时跑的会话会一起用窗口浏览的那个文件夹。
  func testARunUsesItsOwnSessionWorkspace() throws {
    let session = makeModel()
    try seed("aaaa", cwd: "/tmp/ws-a", goal: "甲的目标")
    try seed("bbbb", cwd: "/tmp/ws-b", goal: "乙的目标")
    session.refreshSessions()

    let bbbb = try XCTUnwrap(session.sessions.first { $0.id == "bbbb" })
    session.select(bbbb)
    XCTAssertEqual(session.workspacePath(for: "bbbb"), "/tmp/ws-b")
    XCTAssertEqual(session.workspacePath(for: "aaaa"), "/tmp/ws-a")
    // 窗口浏览到别处也不改这条会话的工作区。
    session.browse("/tmp/ws-a")
    XCTAssertEqual(session.workspacePath(for: "bbbb"), "/tmp/ws-b")
  }
}
