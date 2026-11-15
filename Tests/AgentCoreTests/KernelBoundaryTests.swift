import XCTest

/// 内核边界：`WeiKernel` 里**不许出现 IO**。
///
/// 参考项目把这条约束交给编译器（`core/` 必须能编到 js 与 wasm-gc，一碰 IO 就编不过）。
/// Swift 没有等价的东西 —— `import Foundation` 同时带来 `FileManager` 和 `pow`，
/// 所以这里用一条**每次 `swift test` 都会跑**的检查代替。
///
/// 边界靠自觉守不住，而绕过一次之后它就不存在了 —— 所以它必须是一条会失败的测试，
/// 不是文档里的一句话。
final class KernelBoundaryTests: XCTestCase {
  /// 内核不许出现的名字：文件、网络、进程、数据库、脚本引擎、线程。
  private static let banned = [
    "FileManager", "FileHandle", "URLSession", "URLRequest",
    "ProcessInfo", "Process(", "Pipe(", "sqlite3", "JS_", "flock",
    "DispatchQueue", "Thread(", "Socket",
  ]

  private var kernelDirectory: URL {
    // #filePath = <root>/Tests/AgentCoreTests/KernelBoundaryTests.swift
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()   // AgentCoreTests
      .deletingLastPathComponent()   // Tests
      .deletingLastPathComponent()   // 包根
      .appendingPathComponent("Sources/WeiKernel")
  }

  func testKernelSourcesNeverReachForIO() throws {
    let files = try FileManager.default
      .contentsOfDirectory(at: kernelDirectory, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "swift" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }

    // 找不到文件时这条测试必须红：否则路径算错了它会「永远通过」
    XCTAssertGreaterThanOrEqual(files.count, 5,
                                "内核里应当有这些文件（(kernelDirectory.path)）")

    for file in files {
      let source = try String(contentsOf: file, encoding: .utf8)
      for name in Self.banned {
        XCTAssertFalse(source.contains(name),
                       "\(file.lastPathComponent) 里出现了「\(name)」—— 内核不许碰 IO")
      }
      XCTAssertFalse(source.contains("import AgentCore"),
                     "\(file.lastPathComponent) 反向依赖了外层，边界就不成立了")
    }
  }

  /// 边界是有内容的：内核必须真的装着那些「能离线测」的东西，
  /// 否则这条测试守的是一个空目录。
  func testTheKernelActuallyHoldsThePureDecisions() throws {
    let names = Set(try FileManager.default
      .contentsOfDirectory(atPath: kernelDirectory.path))
    for expected in ["Models.swift", "Projection.swift", "Repair.swift",
                     "TokenEstimate.swift", "Compaction.swift", "ContextBudget.swift"] {
      XCTAssertTrue(names.contains(expected), "内核里少了 \(expected)")
    }
  }
}
