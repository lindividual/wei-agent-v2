@testable import AgentCore
@testable import AgentHarness
import XCTest

/// 会话索引的回归测试：列表内容、排序、标题来源，以及删除的三道闸
///（运行中不删、名字不安全不删、删就该把日志/锁/改动记录一起删掉）。
final class SessionIndexTests: XCTestCase {
  private func makeRoot(_ name: String) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-index-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  /// 建一个会话并写入事件。函数返回时 `EventLog` 已析构，写锁随之释放。
  @discardableResult
  private func makeSession(_ root: URL, id: String, events: [SessionEvent]) throws -> URL {
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: id)
    for event in events { try log.append(event) }
    return log.sessionFileURL
  }

  private func touch(_ url: URL, at date: Date) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
  }

  func testMissingDirectoryListsEmpty() throws {
    let index = SessionIndex(runtimeRoot: try makeRoot("missing"))
    XCTAssertEqual(try index.list().count, 0)
  }

  func testListsNewestFirstAndTitlesFromFirstGoal() throws {
    let root = try makeRoot("order")
    let older = try makeSession(root, id: "older", events: [
      .userPrompt(text: "把 README 里的错别字改掉", images: []),
      .summary(fromSeq: 0, toSeq: 1, text: "改好了"),
    ])
    let newer = try makeSession(root, id: "newer", events: [
      .userPrompt(text: "给这个项目补一份安装说明", images: []),
    ])
    try touch(older, at: Date(timeIntervalSince1970: 1_000))
    try touch(newer, at: Date(timeIntervalSince1970: 2_000))

    let listed = try SessionIndex(runtimeRoot: root).list()
    XCTAssertEqual(listed.map(\.id), ["newer", "older"])
    XCTAssertEqual(listed[0].title, "给这个项目补一份安装说明")
    XCTAssertEqual(listed[1].title, "把 README 里的错别字改掉")
    XCTAssertFalse(listed[0].isRunning)
  }

  /// 标题取的是第一条目标，不是最后一条 —— 会话跑了很多轮也要认得出来。
  func testTitleComesFromFirstGoalNotLatest() throws {
    let root = try makeRoot("first-goal")
    try makeSession(root, id: "multi", events: [
      .userPrompt(text: "第一个目标", images: []),
      .userPrompt(text: "第二个目标", images: []),
    ])
    XCTAssertEqual(try SessionIndex(runtimeRoot: root).list().first?.title, "第一个目标")
  }

  func testSessionWithoutGoalGetsPlaceholderTitle() throws {
    let root = try makeRoot("untitled")
    try makeSession(root, id: "silent", events: [
      .error(kind: "provider", message: "连接失败"),
    ])
    XCTAssertEqual(try SessionIndex(runtimeRoot: root).list().first?.title, SessionIndex.untitled)
  }

  func testLongTitleIsCollapsedAndTruncated() throws {
    let root = try makeRoot("long-title")
    try makeSession(root, id: "long", events: [
      .userPrompt(text: "第一行\n\n第二行   带很多空格" + String(repeating: "很长", count: 60), images: []),
    ])
    let title = try XCTUnwrap(try SessionIndex(runtimeRoot: root).list().first?.title)
    XCTAssertFalse(title.contains("\n"), "标题不能带换行：\(title)")
    XCTAssertFalse(title.contains("  "), "标题不能留连续空格：\(title)")
    XCTAssertTrue(title.hasSuffix("…"), "超长标题要截断：\(title)")
  }

  func testDeleteRemovesLogLockAndJournal() throws {
    let root = try makeRoot("delete")
    let file = try makeSession(root, id: "doomed", events: [.userPrompt(text: "删我", images: [])])
    let journal = root.appendingPathComponent("journals/doomed.sqlite")
    try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data("x".utf8).write(to: journal)

    try SessionIndex(runtimeRoot: root).delete("doomed")

    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "事件日志要删掉")
    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path), "改动记录要一起删掉")
    XCTAssertEqual(try SessionIndex(runtimeRoot: root).list().count, 0)
  }

  /// 正在运行的会话不许删：写锁被占时删除会把它脚下的文件抽掉。
  func testDeleteRefusesSessionHeldByAWriter() throws {
    let root = try makeRoot("running")
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: "busy")
    try log.append(.userPrompt(text: "跑着呢", images: []))
    let index = SessionIndex(runtimeRoot: root)

    XCTAssertTrue(try index.list().first?.isRunning == true, "持有写锁的会话应标为运行中")
    XCTAssertThrowsError(try index.delete("busy")) { error in
      XCTAssertTrue("\(error)".contains("正在运行"), "实际: \(error)")
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: log.sessionFileURL.path), "拒绝删除后文件必须还在")
  }

  // MARK: - 项目归属

  /// 项目记录读自**会话文件本身**。读不出来就是 nil（这次改动之前建的会话），**不猜** ——
  /// 猜一个等于把两段历史混在一起，那比多一行「更早的会话」严重得多。
  func testProjectIsReadFromTheSessionItself() throws {
    let root = try makeRoot("project")
    try makeSession(root, id: "here", events: [
      .sessionStarted(cwd: "/Users/me/src/app"),
      .userPrompt(text: "改个错别字", images: []),
    ])
    try makeSession(root, id: "old", events: [.userPrompt(text: "以前建的会话", images: [])])

    let listed = try SessionIndex(runtimeRoot: root).list()
    let here = try XCTUnwrap(listed.first { $0.id == "here" })
    let old = try XCTUnwrap(listed.first { $0.id == "old" })
    XCTAssertEqual(here.cwd, "/Users/me/src/app")
    XCTAssertEqual(here.title, "改个错别字", "项目记录不能把标题挤掉")
    XCTAssertNil(old.cwd)
  }

  /// 别名是**项目级**的一条映射，所以解析要能连着走，而且不能转圈 —— 别名是用户给的。
  func testAliasResolutionIsChainedAndCycleSafe() {
    XCTAssertEqual(SessionIndex.resolve("/a", aliases: [:]), "/a")
    XCTAssertEqual(SessionIndex.resolve("/a", aliases: ["/a": "/b"]), "/b")
    XCTAssertEqual(SessionIndex.resolve("/a", aliases: ["/a": "/b", "/b": "/c"]), "/c")
    XCTAssertEqual(SessionIndex.resolve("/a", aliases: ["/a": "/a"]), "/a", "指向自己等于没指")
    XCTAssertEqual(SessionIndex.resolve("/a", aliases: ["/a": "/b", "/b": "/a"]), "/b",
                   "互指必须停下来")
  }

  func testProjectsGroupByCwdAndMergeAcrossAliases() throws {
    let now = Date()
    let sessions = [
      SessionIndex.Summary(id: "1", title: "A", cwd: "/w/old", lastActivity: now, isRunning: false),
      SessionIndex.Summary(id: "2", title: "B", cwd: "/w/old",
                           lastActivity: now.addingTimeInterval(-10), isRunning: false),
      SessionIndex.Summary(id: "3", title: "C", cwd: "/w/new", lastActivity: now, isRunning: false),
      SessionIndex.Summary(id: "4", title: "D", cwd: nil,
                           lastActivity: now.addingTimeInterval(-100), isRunning: false),
    ]

    XCTAssertEqual(SessionIndex.projects(sessions).map(\.cwd).sorted(), ["", "/w/new", "/w/old"],
                   "没有别名时三个路径就是三个项目")

    // 「重新指向」之后，改名前的和改名后的并成**一个**项目 —— 这正是它要解决的问题
    let merged = SessionIndex.projects(sessions, aliases: ["/w/old": "/w/new"])
    XCTAssertEqual(merged.count, 2)
    let project = try XCTUnwrap(merged.first { $0.cwd == "/w/new" })
    XCTAssertEqual(project.sessions.map(\.id), ["1", "3", "2"], "项目内按最新倒序")
    XCTAssertEqual(project.name, "new", "名字取路径最后一段")

    let unattributed = try XCTUnwrap(merged.first { $0.isUnattributed })
    XCTAssertEqual(unattributed.name, "更早的会话")
    XCTAssertEqual(unattributed.sessions.map(\.id), ["4"])
  }

  /// 「唯一候选才问」是这条规则的**全部**。有多个候选就不猜 ——
  /// 猜错是把两段历史混在一起，那比多问一句严重得多。
  func testRelinkIsOfferedOnlyForASingleMissingCandidate() throws {
    let now = Date()
    func project(_ cwd: String, _ ids: [String]) -> SessionIndex.Project {
      SessionIndex.Project(cwd: cwd, sessions: ids.map {
        SessionIndex.Summary(id: $0, title: $0, cwd: cwd, lastActivity: now, isRunning: false)
      })
    }
    let missing = project("/w/old", ["1"])
    let alsoMissing = project("/w/older", ["9"])
    let fresh = project("/w/new", [])
    let here = project("/w/here", ["2"])
    let unattributed = SessionIndex.Project(cwd: SessionIndex.unattributedCwd,
                                            sessions: [SessionIndex.Summary(
                                              id: "3", title: "C", cwd: nil,
                                              lastActivity: now, isRunning: false)])
    let exists: (String) -> Bool = { $0 != "/w/old" && $0 != "/w/older" }

    // 恰好一个孤儿、目标是全新的文件夹 → 问
    let all = [missing, fresh, here, unattributed]
    XCTAssertEqual(SessionIndex.relinkCandidate(projects: all, target: "/w/new",
                                                exists: exists)?.cwd, "/w/old")

    // 目标已经有会话：它不是一个新项目，没什么可接的
    XCTAssertNil(SessionIndex.relinkCandidate(projects: [missing, here], target: "/w/here",
                                              exists: exists))

    // 两个孤儿 → **不猜**
    XCTAssertNil(SessionIndex.relinkCandidate(projects: [missing, alsoMissing, fresh],
                                              target: "/w/new", exists: exists))

    // 「更早的会话」不是候选：它没有路径可接
    XCTAssertNil(SessionIndex.relinkCandidate(projects: [unattributed, fresh], target: "/w/new",
                                              exists: exists))

    // 文件夹还在的那个项目也不是候选
    XCTAssertNil(SessionIndex.relinkCandidate(projects: [here, fresh], target: "/w/new",
                                              exists: exists))

    // 没有孤儿时安静
    XCTAssertNil(SessionIndex.relinkCandidate(projects: [fresh], target: "/w/new", exists: exists))
  }

  /// 「从列表移除」= **不列出来**，会话一个都没动。过滤在纯函数里，所以这条能被测。
  func testHiddenProjectsAreLeftOutWithoutTouchingTheirSessions() {
    let now = Date()
    let kept = SessionIndex.Summary(id: "1", title: "A", cwd: "/w/a",
                                    lastActivity: now, isRunning: false)
    let hidden = SessionIndex.Summary(id: "2", title: "B", cwd: "/w/b",
                                      lastActivity: now, isRunning: false)

    XCTAssertEqual(SessionIndex.projects([kept, hidden], hidden: ["/w/b"]).map(\.cwd), ["/w/a"])
    XCTAssertEqual(SessionIndex.projects([kept, hidden]).count, 2,
                   "会话本身还在 —— 移除只影响这一栏")
  }

  /// 「更早的会话」不是一个终点：读者说一句「这些就是这个项目的」，它就并进去。
  /// 机制是别名表（**旧键是空串**），所以会话日志一个字节都不用改。
  func testUnattributedSessionsCanBeAssignedToAProject() {
    let now = Date()
    let old = SessionIndex.Summary(id: "1", title: "旧会话", cwd: nil,
                                   lastActivity: now, isRunning: false)
    let fresh = SessionIndex.Summary(id: "2", title: "新会话", cwd: "/w/app",
                                     lastActivity: now, isRunning: false)

    let before = SessionIndex.projects([old, fresh])
    XCTAssertEqual(before.count, 2, "没有别名时是两桶")
    XCTAssertTrue(before.contains { $0.isUnattributed })

    let after = SessionIndex.projects([old, fresh], aliases: ["": "/w/app"])
    XCTAssertEqual(after.count, 1)
    XCTAssertEqual(after.first?.cwd, "/w/app")
    XCTAssertEqual(after.first?.sessions.map(\.id).sorted(), ["1", "2"])
    XCTAssertFalse(after.first?.isUnattributed ?? true, "归入之后它就是一个普通项目了")
  }

  // MARK: - 列表的两条规则：筛标题、按时间分组

  private func summary(_ id: String, _ title: String, daysAgo: Int, now: Date) -> SessionIndex.Summary {
    SessionIndex.Summary(id: id, title: title,
                         lastActivity: Calendar.current.date(byAdding: .day, value: -daysAgo,
                                                             to: now) ?? now,
                         isRunning: false)
  }

  func testSearchMatchesTitlesCaseInsensitivelyAndIgnoresBlankQueries() {
    let now = Date()
    let all = [summary("a", "改 README 的错别字", daysAgo: 0, now: now),
               summary("b", "补一份安装说明", daysAgo: 0, now: now)]

    XCTAssertEqual(SessionIndex.groups(all, query: "").flatMap(\.sessions).count, 2,
                   "空搜索词等于不筛")
    XCTAssertEqual(SessionIndex.groups(all, query: "   ").flatMap(\.sessions).count, 2,
                   "只有空白的词也等于不筛")
    XCTAssertEqual(SessionIndex.groups(all, query: "readme").flatMap(\.sessions).map(\.id), ["a"],
                   "大小写不敏感")
    XCTAssertEqual(SessionIndex.groups(all, query: "说明").flatMap(\.sessions).map(\.id), ["b"])
    XCTAssertTrue(SessionIndex.groups(all, query: "没有这个词").isEmpty,
                  "没有匹配时分段也要为空 —— 空状态才能说清是「没有匹配」而不是「没有会话」")
  }

  func testGroupsSplitByTimeAndDropEmptySections() {
    let now = Date()
    let all = [summary("t", "今天的事", daysAgo: 0, now: now),
               summary("y", "昨天的事", daysAgo: 1, now: now),
               summary("w", "上周的事", daysAgo: 3, now: now),
               summary("o", "很久以前", daysAgo: 40, now: now)]
    let groups = SessionIndex.groups(all, query: "")
    XCTAssertEqual(groups.map(\.title), ["今天", "昨天", "过去 7 天", "更早"])
    XCTAssertEqual(groups.map { $0.sessions.count }, [1, 1, 1, 1])

    // 只有今天和很早：中间两段必须消失，而不是留两个空标题
    let sparse = SessionIndex.groups([all[0], all[3]], query: "")
    XCTAssertEqual(sparse.map(\.title), ["今天", "更早"])
  }

  func testDeleteRejectsPathTraversal() throws {
    let root = try makeRoot("unsafe")
    let index = SessionIndex(runtimeRoot: root)
    for bad in ["..", "../evil", "a/b", ""] {
      XCTAssertThrowsError(try index.delete(bad), "应拒绝：\(bad)")
    }
  }

  // MARK: - Pin 与 Fork

  /// Pin 是**把一条会话从时间轴上抬出来**，不是给它加个标记 —— 所以它自成一段，
  /// 而且原来那个日子组里不再有它（留在原处再加个图钉，位置还是会随着别的会话变）。
  func testPinnedSessionsAreLiftedIntoTheirOwnSection() {
    let now = Date()
    let all = [summary("a", "今天的事", daysAgo: 0, now: now),
               summary("b", "上周的事", daysAgo: 3, now: now),
               summary("c", "很久以前", daysAgo: 40, now: now)]

    let groups = SessionIndex.groups(all, query: "", pinned: ["c"])
    XCTAssertEqual(groups.first?.title, SessionIndex.pinnedGroupTitle)
    XCTAssertEqual(groups.first?.sessions.map(\.id), ["c"])
    XCTAssertEqual(groups.map(\.title), [SessionIndex.pinnedGroupTitle, "今天", "过去 7 天"],
                   "被 Pin 的那条不再出现在日子组里")
    XCTAssertEqual(groups.flatMap(\.sessions).count, 3, "抬出来不等于复制一份")

    // 搜索时它仍然排在最前：那一条确实匹配，只是它同时还是被 Pin 住的。
    XCTAssertEqual(SessionIndex.groups(all, query: "以前", pinned: ["c"])
      .flatMap(\.sessions).map(\.id), ["c"])
  }

  /// Fork 是**复制**：新会话读起来和原来那条一模一样，而两条各自独立 ——
  /// 之后往原会话里写什么，Fork 出来的那条不受影响。
  func testForkCopiesTheLogAndTheJournalAndStaysIndependent() throws {
    let root = try makeRoot("fork")
    try makeSession(root, id: "parent", events: [
      .sessionStarted(cwd: "/w/app"),
      .userPrompt(text: "原会话的目标", images: []),
    ])
    let journal = root.appendingPathComponent("journals/parent.sqlite")
    try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data("x".utf8).write(to: journal)

    let index = SessionIndex(runtimeRoot: root)
    try index.fork("parent", to: "child")

    let listed = try index.list()
    XCTAssertEqual(Set(listed.map(\.id)), ["parent", "child"])
    XCTAssertEqual(listed.first { $0.id == "child" }?.title, "原会话的目标")
    XCTAssertEqual(listed.first { $0.id == "child" }?.cwd, "/w/app", "项目归属跟着复制")
    XCTAssertTrue(FileManager.default.fileExists(
      atPath: root.appendingPathComponent("journals/child.sqlite").path),
      "改动记录要一起带过来：Fork 的那条应当记得哪些改动此前已经做过")

    let parent = try EventLog(directory: root.appendingPathComponent("sessions"),
                              sessionID: "parent")
    try parent.append(.userPrompt(text: "后来又说的", images: []))
    let childEvents = try EventLog.readWithoutLock(
      directory: root.appendingPathComponent("sessions"), sessionID: "child")
    XCTAssertEqual(childEvents.count, 2, "两条日志各写各的")
  }

  /// 正在运行的会话不能 Fork：日志正被追加，复制到的是半截。
  func testForkRefusesARunningSession() throws {
    let root = try makeRoot("fork-running")
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: "busy")
    try log.append(.userPrompt(text: "跑着呢", images: []))
    XCTAssertThrowsError(try SessionIndex(runtimeRoot: root).fork("busy", to: "child"))
  }

  func testForkOfAMissingSessionThrows() throws {
    let root = try makeRoot("fork-missing")
    XCTAssertThrowsError(try SessionIndex(runtimeRoot: root).fork("nope", to: "child"))
  }
}
