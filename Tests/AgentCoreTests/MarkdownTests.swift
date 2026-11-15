import XCTest
import WeiMarkdown

/// markdown 解析的规矩。
///
/// 每一条都是「画出来会看到什么」的直接断言：块怎么切、行内怎么认、认不出的怎么留下。
/// 解析是纯函数，所以这些断言不需要窗口、不需要渲染。
final class MarkdownTests: XCTestCase {
  private func text(_ blocks: [Markdown.Block]) -> String {
    blocks.map { block in
      switch block {
      case let .paragraph(spans), let .heading(_, spans): return plain(spans)
      case let .code(_, body): return body
      case let .bullets(items), let .numbers(_, items):
        return items.map { item in item.map { text([$0]) }.joined() }.joined(separator: "|")
      case let .quote(inner): return text(inner)
      case .rule: return "---"
      case let .table(header, rows, _):
        return (header.map { plain($0) } + rows.map { row in row.map { plain($0) }.joined(separator: "/") })
          .joined(separator: " ")
      }
    }.joined(separator: "\n")
  }

  private func plain(_ spans: [Markdown.Span]) -> String {
    spans.map { span in
      switch span {
      case let .text(value), let .code(value): return value
      case let .emph(inner), let .strong(inner), let .strike(inner): return plain(inner)
      case let .link(_, inner): return plain(inner)
      }
    }.joined()
  }

  // MARK: - 块

  func testHeadingLevelsAndClosingHashes() {
    XCTAssertEqual(Markdown.blocks("## 标题 ##"), [
      .heading(2, [.text("标题")]),
    ])
    // 七个 # 不是标题，是段落：标题的层级只有一到六。
    XCTAssertEqual(Markdown.blocks("####### 不是标题"), [
      .paragraph([.text("####### 不是标题")]),
    ])
  }

  func testParagraphJoinsSoftBreaksAndKeepsCJKTogether() {
    XCTAssertEqual(text(Markdown.blocks("foo\nbar")), "foo bar")
    // 中文之间不插空格：插了就成了另一个句子。
    XCTAssertEqual(text(Markdown.blocks("第一行\n第二行")), "第一行第二行")
  }

  func testFenceKeepsItsContentsVerbatimIncludingMarkdownLookingLines() {
    let fence = "```"
    let source = "介绍\n\n" + fence + "swift\n# 不是标题\n- 不是列表\n" + fence + "\n结束"
    XCTAssertEqual(Markdown.blocks(source), [
      .paragraph([.text("介绍")]),
      .code(lang: "swift", text: "# 不是标题\n- 不是列表"),
      .paragraph([.text("结束")]),
    ])
  }

  func testUnterminatedFenceStillDrawsTheRest() {
    let source = "```\nlet x = 1"
    XCTAssertEqual(Markdown.blocks(source), [.code(lang: "", text: "let x = 1")])
  }

  func testBulletsKeepContinuationLinesInsideTheItem() {
    let source = "- 第一项\n  接着说\n- 第二项"
    // 中文续行之间不插空格（见 `joinSoftBreaks`）：这是把一个句子接回去，不是两个词。
    XCTAssertEqual(text(Markdown.blocks(source)), "第一项接着说|第二项")
  }

  func testNumbersStartWhereTheSourceSays() {
    XCTAssertEqual(Markdown.blocks("3. 三\n4. 四"), [
      .numbers(start: 3, items: [
        [.paragraph([.text("三")])],
        [.paragraph([.text("四")])],
      ]),
    ])
  }

  func testQuoteAndRule() {
    XCTAssertEqual(Markdown.blocks("> 引用\n\n---"), [
      .quote([.paragraph([.text("引用")])]),
      .rule,
    ])
  }

  func testTableCarriesAlignmentsAndPadsRaggedRows() {
    let source = "| 名 | 数 | 价 |\n|:--|:-:|--:|\n| a | 1 |\n| b | 2 | 3 |"
    guard case let .table(header, rows, align)? = Markdown.blocks(source).first else {
      return XCTFail("expected one table")
    }
    XCTAssertEqual(header.map(plain), ["名", "数", "价"])
    XCTAssertEqual(align, [.left, .center, .right])
    XCTAssertEqual(rows.count, 2)
    // 少一个格子的一行补空、多一个的截掉：格子数不齐会让整张表各画各的列。
    XCTAssertEqual(rows[0].map(plain), ["a", "1", ""])
    XCTAssertEqual(rows[1].map(plain), ["b", "2", "3"])
  }

  func testAPipeLineWithoutASeparatorIsJustText() {
    XCTAssertEqual(text(Markdown.blocks("a | b")), "a | b")
  }

  // MARK: - 行内

  func testInlineStyles() {
    XCTAssertEqual(Markdown.spans("**粗** 和 *斜* 和 `code` 和 ~~删~~"), [
      .strong([.text("粗")]),
      .text(" 和 "),
      .emph([.text("斜")]),
      .text(" 和 "),
      .code("code"),
      .text(" 和 "),
      .strike([.text("删")]),
    ])
  }

  func testNestingAccumulates() {
    XCTAssertEqual(Markdown.spans("**粗里的*斜***"), [
      .strong([.text("粗里的"), .emph([.text("斜")])]),
    ])
  }

  func testEscapedMarkerStaysLiteral() {
    XCTAssertEqual(Markdown.spans("\\*不是斜体\\*"), [.text("*不是斜体*")])
  }

  func testLinkKeepsItsTarget() {
    XCTAssertEqual(Markdown.spans("见 [文档](https://example.com/a)"), [
      .text("见 "),
      .link("https://example.com/a", [.text("文档")]),
    ])
  }

  func testUnclosedMarkersAreLeftAsText() {
    XCTAssertEqual(Markdown.spans("**没写完"), [.text("**没写完")])
    XCTAssertEqual(Markdown.spans("a [b](c"), [.text("a [b](c")])
  }

  func testImageBecomesItsAltText() {
    // 图片在对话里没有地方挂（图片是附件），所以留下的是 alt 那段字。
    XCTAssertEqual(Markdown.spans("前 ![一只猫](/tmp/cat.png) 后"), [.text("前 一只猫 后")])
  }

  func testEmptyInputIsNoBlocks() {
    XCTAssertEqual(Markdown.blocks(""), [])
    XCTAssertEqual(Markdown.blocks("\n\n  \n"), [])
  }
}
