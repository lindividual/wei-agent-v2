import CoreGraphics
import WeiDesign
import XCTest

/// 设计系统里的**样式**层（字号阶梯、间距栅格、圆角阶梯、自绘材质）已经删掉，
/// 那些断言随之失效 —— 它们守的是一份已经不存在的规范。
///
/// 留下的三类断言守的是**没有交还给平台**的东西：品牌色读不读得出来、标志的几何对不对、
/// 数字的读法会不会骗人。这三样都不是「看着还行」能确定的。
final class DesignTests: XCTestCase {
  private func ratio(_ a: Wei.RGB, _ b: Wei.RGB) -> Double { a.contrast(with: b) }

  // MARK: - 颜色：一个色相，两个明度

  /// 浅色外观的 accent 与深色外观的 accent，各自要过 AA。
  func testEachAppearanceGetsAReadableAccent() {
    XCTAssertEqual(ratio(Wei.Brand.pine, Wei.Backdrop.light), 5.86, accuracy: 0.05)
    XCTAssertEqual(ratio(Wei.Ink.onAccent.light, Wei.Brand.pine), 5.86, accuracy: 0.05)
    XCTAssertEqual(ratio(Wei.Brand.mint, Wei.Backdrop.dark), 10.75, accuracy: 0.05)
    XCTAssertEqual(ratio(Wei.Brand.forest, Wei.Brand.mint), 9.92, accuracy: 0.05)
  }

  /// 胶囊里的字画在洗色上，这一对也要过 AA。
  func testChipTextHoldsUpOnTheWash() {
    XCTAssertEqual(ratio(Wei.Ink.onHighlight.light, Wei.Ink.highlightWash.light), 5.47, accuracy: 0.05)
    XCTAssertEqual(ratio(Wei.Ink.onHighlight.dark, Wei.Ink.highlightWash.dark), 6.23, accuracy: 0.05)
  }

  /// 两条**应该失败**的断言。它们不是缺陷，是选色蕴含的约束：
  /// 单色相品牌把「两种外观都读得出来」全压在明度上，代价就是亮色在白底上只能是填充。
  /// 谁把 mint 拿去当浅色 accent，失败的断言会解释为什么不行。
  func testMintCannotBeAnAccentOnLightAndPineCannotOnDark() {
    XCTAssertLessThan(ratio(Wei.Brand.mint, Wei.Backdrop.light), 3,
                      "mint 在白底上读不出来 —— 它在浅色外观里只能是填充")
    XCTAssertLessThan(ratio(Wei.Brand.pine, Wei.Backdrop.dark), 3,
                      "pine 在深色底上读不出来 —— 它在深色外观里只能是填充")
  }

  // MARK: - 增强对比度是**另一种情形**，不是「让系统去猜」

  /// 四种情形（两种外观 × 普通 / 增强对比度）都要有自己的值。
  /// 只写两套是缺陷：系统开着「增强对比度」时，文字会被画在一个为普通对比度挑的颜色上。
  func testEveryBrandColourHasAHighContrastTwin() {
    // 文字色：高档必须比普通档更强，否则它没有存在的意义
    XCTAssertGreaterThan(ratio(Wei.Brand.pineDeep, Wei.Backdrop.light),
                         ratio(Wei.Brand.pine, Wei.Backdrop.light))
    XCTAssertGreaterThan(ratio(Wei.Brand.mintBright, Wei.Backdrop.dark),
                         ratio(Wei.Brand.mint, Wei.Backdrop.dark))

    // §4：自定义色按 7:1 设计（小字号的硬线是 4.5:1）
    XCTAssertGreaterThanOrEqual(ratio(Wei.Brand.pineDeep, Wei.Backdrop.light), 7,
                                "浅色增强对比度的 accent")
    XCTAssertGreaterThanOrEqual(ratio(Wei.Brand.mintBright, Wei.Backdrop.dark), 7,
                                "深色增强对比度的 accent")
    XCTAssertGreaterThanOrEqual(ratio(Wei.Brand.forestDeep, Wei.Brand.mintBright), 7,
                                "画在亮端填充上的字")
    XCTAssertGreaterThanOrEqual(ratio(Wei.Ink.onAccent.highLight, Wei.Brand.pineDeep), 7,
                                "画在深端填充上的字")

    // 填充档：增强对比度下要更实，不是同一桶
    XCTAssertNotEqual(Wei.Ink.highlightWash.highLight, Wei.Ink.highlightWash.light)
    XCTAssertNotEqual(Wei.Ink.highlightWash.highDark, Wei.Ink.highlightWash.dark)
    XCTAssertNotEqual(Wei.Ink.selection.highLight, Wei.Ink.selection.light)
    XCTAssertNotEqual(Wei.Ink.selection.highDark, Wei.Ink.selection.dark)
  }

  /// 标志是**一张图**，不是文字：它在四种情形下都是同一组颜色。
  /// 它不是漏了高对比版本 —— 它本来就不该跟着外观走（深色下笔画会变成和容器一样的绿）。
  func testTheMarkIsTheSamePictureInEveryAppearance() {
    let fixed = Wei.Appearance.fixed(Wei.Brand.mint)
    XCTAssertEqual(fixed.light, fixed.highLight)
    XCTAssertEqual(fixed.dark, fixed.highDark)
    XCTAssertEqual(fixed.light, fixed.dark, "标志在四种情形下是同一组颜色 —— 它是一张图，不是文字")
    XCTAssertEqual(Wei.Ink.highlight.highLight, Wei.Ink.highlight.light,
                   "填充色相在增强对比度下不变 —— 变的是画在它上面的字")
    XCTAssertEqual(Wei.Ink.highlight.highDark, Wei.Ink.highlight.dark)
  }

  /// 被选中那一行比洗色重：40 行里要能一眼扫到它。
  func testSelectionIsHeavierThanTheWash() {
    let wash = Wei.Ink.highlightWash.light
    let selection = Wei.Ink.selection.light
    let distance = abs(wash.red - selection.red) + abs(wash.green - selection.green)
    XCTAssertGreaterThan(distance, 0.05, "选中底色必须明显重于洗色，否则「这一行被选中了」要靠找")
  }

  // MARK: - 标志

  /// 两条笔画互为镜像。这是让它们成为**一对**的性质，靠眼睛看不出来。
  ///
  /// 比较用容差而不是相等：**镜像不是浮点上的对合** —— `mirror(mirror(x))` 会和 `x` 差在最后几位
  /// （实测：9.80558 变成 9.805579999999999）。几何断言就该按几何精度比，
  /// 否则这条测试守的是「编辑器有没有重写数字」而不是「形状对不对」。
  func testTheTwoStrokesAreMirrors() {
    assertSameShape(Wei.Mark.mirrored(Wei.Mark.mirrored(Wei.Mark.stroke)), Wei.Mark.stroke)
    XCTAssertFalse(sameShape(Wei.Mark.mirrored(Wei.Mark.stroke), Wei.Mark.stroke),
                   "镜像必须真的镜像，否则右笔画只是左笔画的复制")
  }

  private func assertSameShape(_ lhs: [Wei.Mark.Segment], _ rhs: [Wei.Mark.Segment],
                               file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(lhs.count, rhs.count, file: file, line: line)
    for (a, b) in zip(lhs, rhs) {
      XCTAssertTrue(sameShape(a, b, accuracy: 1e-6), "\(a)\n≠ \(b)", file: file, line: line)
    }
  }

  private func sameShape(_ lhs: [Wei.Mark.Segment], _ rhs: [Wei.Mark.Segment]) -> Bool {
    lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { sameShape($0, $1, accuracy: 1e-6) }
  }

  private func sameShape(_ a: Wei.Mark.Segment, _ b: Wei.Mark.Segment, accuracy: CGFloat) -> Bool {
    func close(_ p: CGPoint, _ q: CGPoint) -> Bool {
      abs(p.x - q.x) <= accuracy && abs(p.y - q.y) <= accuracy
    }
    switch (a, b) {
    case let (.move(p), .move(q)): return close(p, q)
    case let (.line(p), .line(q)): return close(p, q)
    case let (.curve(t1, c1, c2), .curve(t2, d1, d2)):
      return close(t1, t2) && close(c1, d1) && close(c2, d2)
    case (.close, .close): return true
    default: return false
    }
  }

  /// 顶边在中点**下凹** —— 那是标志本身，压缩成「圆角方里两条胶囊」就会丢掉它。
  func testTheMarksTopEdgeDipsInTheMiddle() {
    func endpoints(_ segments: [Wei.Mark.Segment]) -> [CGPoint] {
      segments.compactMap { segment in
        switch segment {
        case let .move(point), let .line(point): return point
        case let .curve(to, _, _): return to
        case .close: return nil
        }
      }
    }
    let edge = endpoints(Wei.Mark.container).filter { $0.y >= 7 && $0.y <= 10 }
    XCTAssertTrue(edge.contains { $0.x == 0 && $0.y == 7 }, "左端应当在高处")
    XCTAssertTrue(edge.contains { $0.x == 52 && $0.y == 7 }, "右端应当在高处")
    XCTAssertTrue(edge.contains { $0.x == 26 && $0.y > 7 }, "中点必须下凹")
    XCTAssertEqual(Wei.Mark.box.width / Wei.Mark.box.height, 52.0 / 32.0, accuracy: 0.001)
  }

  // MARK: - 数字的读法

  func testTokenCountsStayComparable() {
    XCTAssertEqual(Wei.Number.tokens(0), "0")
    XCTAssertEqual(Wei.Number.tokens(999), "999")
    XCTAssertEqual(Wei.Number.tokens(1_234), "1.2k")
    XCTAssertEqual(Wei.Number.tokens(12_345), "12.3k")
    XCTAssertEqual(Wei.Number.tokens(123_456), "123k")
  }

  /// 部分命中**绝不进位成 100%**：那是读者据以判断「这一段前缀有没有被重算」的数字，
  /// 而 99% 和 100% 在读者眼里是两件事。
  func testCacheHitRateNeverRoundsUpToOneHundred() {
    XCTAssertEqual(Wei.Number.cacheHitPercent(cached: 87, prompt: 100), "87")
    XCTAssertEqual(Wei.Number.cacheHitPercent(cached: 100, prompt: 100), "100",
                   "真的满命中才写 100")
    XCTAssertEqual(Wei.Number.cacheHitPercent(cached: 9_999, prompt: 10_000), "99.99")
    XCTAssertEqual(Wei.Number.cacheHitPercent(cached: 9_999_999, prompt: 10_000_000), "99.99",
                   "小数位补到尽头也不许进位成 100")
    for cached in stride(from: 1, through: 9_999, by: 7) {
      let text = Wei.Number.cacheHitPercent(cached: cached, prompt: 10_000)
      XCTAssertNotEqual(text, "100", "部分命中不得读成满命中：\(cached)/10000")
    }
    XCTAssertEqual(Wei.Number.cacheHitPercent(cached: 0, prompt: 0), "0", "没有输入时不显示 NaN")
  }
}
