import XCTest
@testable import WeiKernel

/// 分页的规则。
///
/// 它守的是三件事：页**从轮的开头**开始（绝不从半句回答开始）、两项预算都按「这一轮塞不塞得下」
/// 判、以及**至少收一轮**（一页一轮都没有不叫一页）。
final class TranscriptPageTests: XCTestCase {
  /// 每行 100 字节。
  private func sizes(_ count: Int) -> [Int] { Array(repeating: 100, count: count) }

  /// 每 3 行一轮，从第 0 行起。
  private func turns(_ count: Int) -> [Int] { (0..<count).map { $0 * 3 } }

  func testAShortSessionIsOnePage() {
    let page = TranscriptPage.page(endingAt: 9, boundaries: turns(3), sizes: sizes(9))
    XCTAssertEqual(page, 0..<9, "三轮、六轮一页：整条就是一页")
  }

  func testAPageStartsOnATurn() {
    // 30 行 = 10 轮，六轮一页
    let page = TranscriptPage.page(endingAt: 30, boundaries: turns(10), sizes: sizes(30))
    XCTAssertEqual(page, 12..<30, "从第 4 轮开始（下标 12），不是从半句回答开始")
    XCTAssertTrue(turns(10).contains(page.lowerBound))
  }

  func testPagesTileTheTranscriptWithoutGapOrOverlap() {
    var end = 30
    var seen: [Range<Int>] = []
    while end > 0 {
      let page = TranscriptPage.page(endingAt: end, boundaries: turns(10), sizes: sizes(30))
      seen.append(page)
      end = page.lowerBound
    }
    XCTAssertEqual(seen, [12..<30, 0..<12], "每往前一页正好接上，不重不漏")
  }

  func testTheByteBudgetStopsThePageEarly() {
    // 每轮 300 字节。预算 700：两轮 600 装得下，三轮 900 就超了。
    let page = TranscriptPage.page(endingAt: 30, boundaries: turns(10), sizes: sizes(30),
                                   bytesPerPage: 700)
    XCTAssertEqual(page, 24..<30, "字节预算先到，就停在一轮的开头")
  }

  /// 预算算的是**这一轮**那一段，不是「这一轮到末尾」那一段。
  ///
  /// 后者含了先前收下的那几轮，拿它相加会把同一批字节数两遍 —— 症状是预算处在一轮刚好装得下的
  /// 边界上时，却提前一轮停。
  func testTheBudgetCountsOnlyTheTurnBeingAdded() {
    let exactly = TranscriptPage.page(endingAt: 30, boundaries: turns(10), sizes: sizes(30),
                                      bytesPerPage: 600)
    XCTAssertEqual(exactly, 24..<30, "刚好装得下两轮（600 ≤ 600）")
    let oneByteShort = TranscriptPage.page(endingAt: 30, boundaries: turns(10), sizes: sizes(30),
                                           bytesPerPage: 599)
    XCTAssertEqual(oneByteShort, 27..<30, "差一个字节就只收一轮")
  }

  func testOneTurnIsAlwaysTakenEvenWhenItIsHuge() {
    // 一轮就 5000 字节，预算 100：仍然收下这一轮 —— 一页一轮都没有不叫一页
    let page = TranscriptPage.page(endingAt: 3, boundaries: [0], sizes: [5000, 10, 10],
                                   bytesPerPage: 100)
    XCTAssertEqual(page, 0..<3)
  }

  func testATranscriptWithNoQuestionStillHasABoundary() {
    // 一条续过的、或者被压缩过的转录：开头不是提问。它同样得有个地方能停。
    let page = TranscriptPage.page(endingAt: 6, boundaries: [], sizes: sizes(6))
    XCTAssertEqual(page, 0..<6)
  }

  func testTheTurnBudgetWinsOnALongTranscript() {
    // 每轮 1 行、10 字节：字节预算用不上，靠轮数收
    let page = TranscriptPage.page(endingAt: 100, boundaries: (0..<100).map { $0 },
                                   sizes: sizes(100), turnsPerPage: 6)
    XCTAssertEqual(page, 94..<100)
  }

  func testAnEmptyOrOutOfRangeWindowIsEmptyNotACrash() {
    XCTAssertEqual(TranscriptPage.page(endingAt: 0, boundaries: [0], sizes: []), 0..<0)
    // 窗口比手里的字节表长：按最后一行算，不能下标越界
    XCTAssertEqual(TranscriptPage.page(endingAt: 99, boundaries: [0, 3], sizes: sizes(6)),
                   0..<99)
  }
}