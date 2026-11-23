import Foundation
import AgentCore

/// 「先用示例项目试用」用的种子项目。
///
/// 刻意生成在临时目录：用户拿它试手时不必担心弄坏自己的文件。
/// 内容里埋了若干 `TODO`，好让内置的离线演示（统计 TODO 并写进 SUMMARY.md）
/// 一上手就有真实结果可看，而不是一串没有意义的空动作。
public enum SampleProject {
  /// 演示脚本写出来的汇总文件，也是它刻意排除在输入之外的那个文件。
  public static let summaryFileName = "SUMMARY.md"
  /// 生成的项目里含 `TODO` 的行数。文案与测试都引用这个数。
  public static let todoCount = 5

  /// 生成项目并返回它的根目录。同名冲突时靠后缀区分，不覆盖既有目录。
  @discardableResult
  public static func create(named name: String = "wei-sample") throws -> URL {
    let fm = FileManager.default
    let root = fm.temporaryDirectory
      .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root.appendingPathComponent("Sources"), withIntermediateDirectories: true)
    try fm.createDirectory(at: root.appendingPathComponent("Tests"), withIntermediateDirectories: true)
    for (path, text) in files {
      try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }
    return root
  }

  /// 文件清单。写死内容而不是随机生成：示例要稳定，用户第二次看到的是同一个项目。
  static let files: [String: String] = [
    "README.md": """
      # 示例项目

      这是 Wei Agent 生成的练习场。随便改，改坏了也不要紧 —— 它就在临时目录里。

      可以试着让它做点什么：

      - 统计这个项目里还剩多少处待办，汇总成 SUMMARY.md
      - 修掉 Formatter.swift 里那个把负数也夹到 0 的问题
      - 给 format(_:) 补上空数组的用例
      """,

    "Sources/main.swift": """
      import Foundation

      // TODO: 支持从标准输入读取测量值

      let readings = [12.5, -3.0, 108.0, 47.25]

      // TODO: 加一个 --json 开关，方便别的脚本消费
      print(Formatter.format(readings))
      """,

    "Sources/Formatter.swift": """
      import Foundation

      /// 把一组测量值格式化成一行人类可读的文本。
      ///
      /// TODO: 分隔符是写死的，应该能自定义
      enum Formatter {
        /// 把 value 约束在 0...100。
        /// 负数会被夹到 0 —— 但负数是合法读数，这里其实应当原样保留。
        static func clamp(_ value: Double) -> Double {
          min(max(value, 0), 100)
        }

        static func format(_ values: [Double]) -> String {
          // TODO: 空数组应当给出「暂无数据」，而不是返回空串
          values.map { String(format: "%.1f", clamp($0)) }.joined(separator: ", ")
        }
      }
      """,

    "Tests/FormatterTests.swift": """
      import XCTest

      final class FormatterTests: XCTestCase {
        func testFormatKeepsOneDecimal() {
          XCTAssertEqual(Formatter.format([1, 2.25]), "1.0, 2.3")
        }

        // TODO: 补一个负数读数的用例（现在会被错误地夹到 0）
        func testFormatKeepsNegativeReadings() {
          XCTAssertEqual(Formatter.format([-3]), "-3.0")
        }
      }
      """,

    ".gitignore": """
      .DS_Store
      """,
  ]
}
