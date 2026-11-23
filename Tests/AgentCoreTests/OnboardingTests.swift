@testable import AgentCore
@testable import AgentHarness
import XCTest

/// 首次使用向导的放行条件、跳过规则与回退路径。
/// 这些规则不靠点界面验证 —— 界面改版不该让它们失去覆盖。
final class OnboardingTests: XCTestCase {
  private func makeDir(_ name: String) throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-onboard-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func makeFile(_ name: String) throws -> URL {
    let url = try makeDir(name).appendingPathComponent("not-a-folder.txt")
    try Data("x".utf8).write(to: url)
    return url
  }

  // MARK: - 连接模型的路线

  func testConnectModelPathGatesOnFolderThenOnKey() throws {
    var flow = OnboardingFlow()
    XCTAssertEqual(flow.step, .welcome)
    XCTAssertTrue(flow.canAdvance, "起始页总是可以往前走")

    flow.advance()
    XCTAssertEqual(flow.step, .folder)
    XCTAssertFalse(flow.canAdvance, "没选文件夹不该放行")
    XCTAssertEqual(flow.blockingHint, "选一个存在的文件夹")

    flow.selectWorkspace(try makeDir("ws"))
    XCTAssertTrue(flow.canAdvance)
    flow.advance()
    XCTAssertEqual(flow.step, .model)

    XCTAssertFalse(flow.canAdvance, "没填 key 不该放行")
    XCTAssertEqual(flow.blockingHint, "填入 API key 才能继续")

    flow.hasAPIKey = true
    XCTAssertTrue(flow.canAdvance, "默认服务地址是合法的，填了 key 就该放行")
    flow.advance()
    XCTAssertEqual(flow.step, .permissions)
    flow.advance()
    XCTAssertEqual(flow.step, .ready)
  }

  /// 还没保存、只是刚敲进输入框的 key 也要能放行，否则「继续」按钮永远点不动。
  func testUnsavedKeyDraftAlsoUnblocksTheModelStep() throws {
    var flow = OnboardingFlow()
    flow.selectWorkspace(try makeDir("ws"))
    flow.advance(); flow.advance()
    XCTAssertEqual(flow.step, .model)
    XCTAssertFalse(flow.canAdvance)

    flow.pendingKey = "sk-draft"
    XCTAssertTrue(flow.canAdvance)

    flow.pendingKey = "   "
    XCTAssertFalse(flow.canAdvance, "只有空白不算填了 key")
  }

  func testConnectModelPathKeepsAllFiveStepsVisible() {
    let flow = OnboardingFlow()
    XCTAssertEqual(flow.visibleSteps, [.welcome, .folder, .model, .permissions, .ready])
  }

  // MARK: - 示例项目路线

  func testSamplePathSkipsFolderAndModelSteps() throws {
    var flow = OnboardingFlow()
    flow.chooseSample(at: try makeDir("sample"))
    XCTAssertTrue(flow.destination.usesOfflineDemo)
    XCTAssertTrue(flow.canAdvance)

    flow.advance()
    XCTAssertEqual(flow.step, .permissions, "示例路线不经过选择文件夹，也不经过连接模型")
    XCTAssertTrue(flow.canAdvance)
    flow.advance()
    XCTAssertEqual(flow.step, .ready)
    XCTAssertEqual(flow.visibleSteps, [.welcome, .permissions, .ready], "没有的步骤不该在指示器里占一格")
  }

  /// 起始页选示例项目但目录没造出来时不放行 —— 否则会一路走到一个不存在的工作区。
  func testSamplePathStillNeedsARealWorkspace() {
    var flow = OnboardingFlow()
    flow.chooseSample(at: URL(fileURLWithPath: "/definitely/not/here-\(UUID().uuidString)"))
    XCTAssertFalse(flow.canAdvance)
    XCTAssertEqual(flow.blockingHint, "先选一个文件夹，或改用示例项目")
  }

  // MARK: - 回退

  func testBackRetracesEveryStepIncludingTheSkippedOnes() throws {
    var flow = OnboardingFlow()
    flow.selectWorkspace(try makeDir("ws"))
    flow.hasAPIKey = true
    for _ in 0..<4 { flow.advance() }
    XCTAssertEqual(flow.step, .ready)

    flow.goBack(); XCTAssertEqual(flow.step, .permissions)
    flow.goBack(); XCTAssertEqual(flow.step, .model)
    flow.goBack(); XCTAssertEqual(flow.step, .folder)
    flow.goBack(); XCTAssertEqual(flow.step, .welcome)
    XCTAssertFalse(flow.canGoBack, "起始页没有上一步")
    flow.goBack()
    XCTAssertEqual(flow.step, .welcome, "在起始页再回退应当原地不动")
  }

  func testSamplePathBackGoesStraightToWelcome() throws {
    var flow = OnboardingFlow()
    flow.chooseSample(at: try makeDir("sample"))
    flow.advance()
    XCTAssertEqual(flow.step, .permissions)
    flow.goBack()
    XCTAssertEqual(flow.step, .welcome)
  }

  // MARK: - 服务地址

  func testServiceAddressNeedsSchemeAndHost() {
    for bad in ["", "   ", "abc", "deepseek.com", "ftp://x.test", "https://"] {
      XCTAssertFalse(OpenAICompatProvider.Config.isUsableAddress(bad), "不该通过：\(bad)")
    }
    for good in ["https://api.deepseek.com", "http://localhost:11434",
                 "https://api.deepseek.com/chat/completions"] {
      XCTAssertTrue(OpenAICompatProvider.Config.isUsableAddress(good), "应当通过：\(good)")
    }
  }

  func testAddressBlocksTheModelStepWithAnActionableHint() throws {
    var flow = OnboardingFlow()
    flow.selectWorkspace(try makeDir("ws"))
    flow.advance()   // -> folder
    flow.advance()   // -> model
    XCTAssertEqual(flow.step, .model)
    flow.serviceAddress = "abc"
    flow.hasAPIKey = true
    XCTAssertFalse(flow.canAdvance)
    XCTAssertEqual(flow.blockingHint, "服务地址要以 http:// 或 https:// 开头")
  }

  // MARK: - 工作区判定

  func testWorkspaceMustBeAnExistingDirectory() throws {
    var flow = OnboardingFlow()
    flow.selectWorkspace(try makeFile("file"))
    XCTAssertFalse(flow.isWorkspaceUsable, "文件不是工作区")

    flow.selectWorkspace(URL(fileURLWithPath: "/definitely/not/here-\(UUID().uuidString)"))
    XCTAssertFalse(flow.isWorkspaceUsable, "不存在的路径不是工作区")

    flow.selectWorkspace(try makeDir("dir"))
    XCTAssertTrue(flow.isWorkspaceUsable)
  }
}

/// 示例项目要真的能当练习场用：文件齐、TODO 数与常量一致、每次都是新的。
final class SampleProjectTests: XCTestCase {
  func testCreatesExpectedFiles() throws {
    let root = try SampleProject.create(named: "test-sample")
    defer { try? FileManager.default.removeItem(at: root) }

    let expected = ["README.md", "Sources/main.swift", "Sources/Formatter.swift",
                    "Tests/FormatterTests.swift", ".gitignore"]
    for path in expected {
      XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path),
                    "缺文件：\(path)")
    }
  }

  /// `todoCount` 是文案与测试共同引用的数；一旦示例内容改了，这条会先亮。
  func testTodoCountConstantMatchesTheGeneratedFiles() throws {
    let root = try SampleProject.create(named: "count-sample")
    defer { try? FileManager.default.removeItem(at: root) }

    var count = 0
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
    while let url = files?.nextObject() as? URL {
      guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
            let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
      count += text.split(separator: "\n", omittingEmptySubsequences: false).filter { $0.contains("TODO") }.count
    }
    XCTAssertEqual(count, SampleProject.todoCount)
  }

  func testEachCallIsAFreshDirectoryUnderTemporaryDirectory() throws {
    let a = try SampleProject.create(named: "same-name")
    let b = try SampleProject.create(named: "same-name")
    defer {
      try? FileManager.default.removeItem(at: a)
      try? FileManager.default.removeItem(at: b)
    }
    XCTAssertNotEqual(a, b, "同名不该互相覆盖")
    XCTAssertTrue(a.path.hasPrefix(FileManager.default.temporaryDirectory.path),
                  "示例必须落在临时目录，绝不能碰到用户自己的文件：\(a.path)")
  }
}
