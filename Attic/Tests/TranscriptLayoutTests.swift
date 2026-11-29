@testable import WeiClassic
import AgentCore
import AgentHarness
import SwiftUI
import XCTest

/// 转录版式的两个回归。
///
/// 1. **流式思考那一块的高度不许随文字长短变**。它曾经是自由高度（取末尾三行，行数在 1~3 之间变），
///    而画面钉在底部 —— 模型每想一个字，上面一整列内容就被推一次，读者看到的是一屏字在抖。
///    原型里量过幅度 60 多像素（docs/conversation-prototype.html 的「思考尾部」对照）。
/// 2. **每一种转录行都渲染得出来、且不是 0×0**。0×0 是这一路上最贵的一种坏法：
///    它不报错、不崩，只是空着一块，而你会以为是数据没来。
///
/// 想看排版长什么样：`WEI_UI_DUMP=1 swift test --filter TranscriptLayoutTests`，
/// 会把浅色与深色两版写到 /tmp/wei-gallery-*.png（这个环境里开不了窗口，ImageRenderer 不需要窗口）。
@MainActor
final class TranscriptLayoutTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_760_000_000)

  private var sample: [SessionModel.Item] {
    [
      .user(id: "u1", date: now, text: "把错误和空状态也画出来，别只画顺利路径。", images: [], isSteer: false),
      .assistant(id: "a1", date: now, text: "好，我先看一遍现状：\n\n1. 读一遍现在的转录\n2. 再定两条线", streaming: false),
      .thinking(id: "t1", date: now, text: "读者要在两秒内分清说和做。", streaming: false),
      .code(id: "c1", date: now, source: "print(grep('TODO', 'src'))",
            outcome: RunOutcome(status: .ok, value: "3 处", log: "找到 3 处")),
      .effect(id: "e1", date: now, title: "读取 Sources/WeiApp/Composer.swift", kind: "read",
              outcome: EffectOutcome(status: .applied, detail: "1.2 KB · 43 行")),
      .effect(id: "e2", date: now, title: "修改 docs/glossary.md", kind: "edit",
              outcome: EffectOutcome(status: .applied, detail: "加了两行术语")),
      .effect(id: "e3", date: now, title: "运行命令：swift test", kind: "exec",
              outcome: EffectOutcome(status: .applied,
                                     detail: "exit 0\nTest Suite 'All tests' passed\n236 tests, 0 failures")),
      .effect(id: "e4", date: now, title: "用 fake 的 echo", kind: "mcp",
              outcome: EffectOutcome(status: .applied, detail: "echo:你好")),
      .effect(id: "e5", date: now, title: "搜索「TODO」", kind: "grep",
              outcome: EffectOutcome(status: .failed, detail: "错误: 路径越出工作区")),
      .wait(id: "w1", date: now, seconds: 3),
      .approval(id: "p1", date: now, scope: "fullAccess", decision: .approved),
      .notice(id: "n1", date: now, text: "早前的内容已压缩成摘要"),
      .error(id: "x1", date: now, kind: "mcp", message: "MCP 服务器「github」没有起来：command 找不到"),
    ]
  }

  /// 把一条行真的渲染一遍，回报它的尺寸。宽度写死，是为了让「折几行」只由文字决定。
  private func size(_ item: SessionModel.Item, width: CGFloat = 600) -> CGSize {
    let renderer = ImageRenderer(content: TranscriptRow(item: item).frame(width: width))
    guard let image = renderer.nsImage else { return .zero }
    return image.size
  }

  // MARK: - ① 流式思考是定高槽

  func testLiveThinkingHeightDoesNotFollowTheText() {
    let short = size(.thinking(id: "t", date: now, text: "先看一眼。", streaming: true)).height
    let medium = size(.thinking(id: "t", date: now,
                                text: String(repeating: "想了一句。", count: 8), streaming: true)).height
    let long = size(.thinking(id: "t", date: now,
                              text: String(repeating: "想了很多很多字，多到一定要折好几行才放得下。", count: 40),
                              streaming: true)).height
    XCTAssertGreaterThan(short, 0, "渲染不出来就说明这条测试什么也没测到")
    XCTAssertEqual(short, medium, accuracy: 0.5, "槽高不该跟着文字变")
    XCTAssertEqual(medium, long, accuracy: 0.5, "槽高不该跟着文字变")
  }

  /// 反过来：想完之后折起来，那一行要**更矮** —— 这是设计，不是缺陷。
  func testThinkingFoldsToASingleLineWhenItStops() {
    let live = size(.thinking(id: "t", date: now, text: "正在想。", streaming: true)).height
    let folded = size(.thinking(id: "t", date: now, text: "想完了。", streaming: false)).height
    XCTAssertLessThan(folded, live)
  }

  // MARK: - ② 每一种行都画得出来

  func testEveryTranscriptRowRenders() throws {
    for (index, item) in sample.enumerated() {
      let rendered = size(item)
      XCTAssertGreaterThan(rendered.height, 8, "第 \(index) 行渲染成了 0 高：\(item)")
      XCTAssertGreaterThan(rendered.width, 100, "第 \(index) 行渲染成了 0 宽：\(item)")
    }
  }

  /// **细节不再撑高这一行。** 输出动辄几百行；它现在只留一个「查看输出（N 行）」的入口，
  /// 所以行的长度不该随输出变 —— 从前它是行内的「显示全部」，一多就把整条转录顶开。
  func testALongOutputDoesNotGrowTheRow() {
    func row(_ lines: Int) -> CGFloat {
      size(.effect(id: "e", date: now, title: "运行命令：swift test", kind: "exec",
                   outcome: EffectOutcome(status: .applied,
                                          detail: "exit 0\n"
                                            + (0..<lines).map { "第 \($0) 行输出" }
                                              .joined(separator: "\n")))).height
    }
    let twenty = row(20)
    let fourHundred = row(400)
    XCTAssertEqual(twenty, fourHundred, accuracy: 0.5, "行的长短不该跟着输出走")
    XCTAssertLessThan(fourHundred, 100, "四百行输出也只该占两行上下：全文在弹窗里")
  }

  /// 读一整篇文件：行里只报**规模**（多少行、多大），内容进弹窗。
  /// 从前它会把文件开头两百字铺在行里 —— 那不是「读了什么」，是细节。
  func testALongFileResultIsReducedToItsSize() {
    func row(_ lines: Int) -> CGFloat {
      size(.effect(id: "e", date: now, title: "读取 a.md", kind: "read",
                   outcome: EffectOutcome(status: .applied,
                                          detail: (0..<lines).map { "第 \($0) 行" }
                                            .joined(separator: "\n")))).height
    }
    let hundred = row(100)
    let threeThousand = row(3000)
    XCTAssertEqual(hundred, threeThousand, accuracy: 0.5, "行的长短不该跟着结果大小走")
    XCTAssertLessThan(threeThousand, 100, "三千行也只该占两行上下：全文在弹窗里")
  }

  /// 一条「做完了、没有输出」的动作应当是**轻行**：标题 + 说明两行上下，
  /// 不是一块带内边距的卡片。这里用「它比同一段文字的两行文本高不了多少」来钉住这件事 ——
  /// 卡片会多出内边距与边框，高度会明显越过去。
  func testADoneActionIsALightRowNotACard() {
    let row = size(.effect(id: "e1", date: now, title: "读取 Sources/WeiApp/Composer.swift", kind: "read",
                           outcome: EffectOutcome(status: .applied, detail: "1.2 KB · 43 行"))).height
    let twoLines = size(.assistant(id: "a", date: now, text: "一行\n两行", streaming: false)).height
    XCTAssertLessThan(row, twoLines + 26,
                      "轻行不该带卡片的内边距与边框（实测 row=\(row), 两行正文=\(twoLines)）")
  }

  // MARK: - 想看的时候把它们渲染成图

  func testDumpGalleryWhenAsked() throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["WEI_UI_DUMP"] == "1",
                      "只有想看排版时才跑：WEI_UI_DUMP=1")
    for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
      let gallery = VStack(alignment: .leading, spacing: 10) {
        // **图里那条黄色占位不是界面。** ImageRenderer 画不出 `.buttonStyle(.link)` 的按钮
        // （它背后是 AppKit 的控件），会用一个禁止符号的色条顶上；真窗口里那几处就是强调色的文字链接。
        // 这一行是给看图的人留的说明，免得把工具的限制当成界面的样子。
        Text("说明：黄色条是 ImageRenderer 画不出 .link 按钮的占位；App 里那几处是强调色文字链接。")
          .font(.caption)
          .foregroundStyle(.secondary)
        ForEach(Array(sample.enumerated()), id: \.offset) { _, item in
          TranscriptRow(item: item)
        }
      }
      .padding(20)
      .frame(width: 760, alignment: .leading)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, scheme)
      let renderer = ImageRenderer(content: gallery)
      // 想放大看对齐细节时给 WEI_UI_SCALE=4：一张 4 倍的图里，1 点的偏差是 4 个像素。
      renderer.scale = CGFloat(Double(ProcessInfo.processInfo.environment["WEI_UI_SCALE"] ?? "") ?? 1)
      let image = try XCTUnwrap(renderer.nsImage, "渲染不出来")
      let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
      let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      try png.write(to: URL(fileURLWithPath: "/tmp/wei-gallery-\(name).png"))
    }

    // 细节弹窗也画一张：它是「点开才看得到」的那一半，没法在无窗口的环境里点，只能渲染出来看。
    // **注意：ImageRenderer 不画 ScrollView 的内容**（实测：一个 60pt 高的滚动区里两行字，
    // 渲染出来是空的，同一张图里滚动区外面的字都好好的）。所以这张图里只有弹窗的框
    // ——标题、分隔线、按钮；正文那一块要靠代码读，不能靠这张图。
    let sheet = DetailSheet(title: "执行脚本", sections: [
      .init(text: "const hits = grep('TODO', 'src')\nprint(hits)\nreturn 'done'", monospaced: true),
      .init(title: "返回值", text: "wrote SUMMARY.md", monospaced: true),
      .init(title: "打印输出", text: (0..<40).map { "第 \($0) 行输出" }.joined(separator: "\n"),
            monospaced: true),
    ])
    .environment(\.colorScheme, .light)
    let sheetRenderer = ImageRenderer(content: sheet)
    sheetRenderer.scale = CGFloat(Double(ProcessInfo.processInfo.environment["WEI_UI_SCALE"] ?? "") ?? 1)
    let sheetImage = try XCTUnwrap(sheetRenderer.nsImage, "弹窗渲染不出来")
    let sheetRep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(sheetImage.tiffRepresentation)))
    try XCTUnwrap(sheetRep.representation(using: .png, properties: [:]))
      .write(to: URL(fileURLWithPath: "/tmp/wei-sheet.png"))
  }
}
