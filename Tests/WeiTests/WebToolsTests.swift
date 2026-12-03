import Foundation
import XCTest
@testable import WeiCore

/// 联网工具的离线部分：DDG lite 结果解析、HTML 正文抽取。
/// 网络路径本身由 live eval 的任务执行场景覆盖。
final class WebToolsTests: XCTestCase {

  /// 夹具是 2026-12 实际抓回来的 lite.duckduckgo.com 结果页形状：
  /// uddg 在 result-link 之前，摘要在后面的 result-snippet td 里。
  private let fixture = """
  <html><body>
      <tr>
        <td valign="top">1.&nbsp;</td>
        <td>
          <a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.sz.gov.cn%2Fcn%2Fxxgk%2Fpost_12760206.html&amp;rut=abc123" class='result-link'>深圳住房限购政策</a>
        </td>
      </tr>
      <tr>
        <td>&nbsp;&nbsp;</td>
        <td class='result-snippet'>
          深圳市南山区限购政策最新解读，<b>房贷</b>利率与首付比例。
        </td>
      </tr>
      <tr>
        <td valign="top">2.&nbsp;</td>
        <td>
          <a rel="nofollow" href="//duckduckgo.com/l/?uddg=http%3A%2F%2Fbsy.sz.bendibao.com%2Fdetail.html&amp;rut=def456" class='result-link'>本地宝购房指南</a>
        </td>
      </tr>
      <tr>
        <td>&nbsp;&nbsp;</td>
        <td class='result-snippet'>购房资格查询与流程。</td>
      </tr>
  </body></html>
  """

  func testParsesRealDDGShape() {
    let results = WebTools.parseLiteResults(fixture)
    XCTAssertEqual(results.count, 2)

    XCTAssertEqual(results[0].url, "https://www.sz.gov.cn/cn/xxgk/post_12760206.html",
                   "uddg 要解码出真实 URL，不是 duckduckgo 跳转链")
    XCTAssertEqual(results[0].title, "深圳住房限购政策")
    XCTAssertTrue(results[0].snippet.contains("南山区"), "摘要要在，实际：\(results[0].snippet)")

    XCTAssertEqual(results[1].url, "http://bsy.sz.bendibao.com/detail.html")
    XCTAssertEqual(results[1].title, "本地宝购房指南")
    XCTAssertTrue(results[1].snippet.contains("购房资格"),
                  "第二条摘要不能串到第一条去：\(results[1].snippet)")
  }

  func testSkipsNonHTTPDecodeFailures() {
    let html = """
    <a rel="nofollow" href="//duckduckgo.com/l/?uddg=javascript%3Avoid&amp;rut=x" class='result-link'>bad</a>
    <a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fok.example.com%2F&amp;rut=y" class='result-link'>good</a>
    """
    let results = WebTools.parseLiteResults(html)
    XCTAssertEqual(results.count, 1)
    XCTAssertEqual(results[0].title, "good")
  }

  func testHTMLToTextStripsScriptsAndCollapsesWhitespace() {
    let html = """
    <html><head><style>body{color:red}</style><script>var x=1;</script></head>
    <body><h1>标题</h1><p>第一段&nbsp;内容</p><script>alert(1)</script><p>第二段</p></body></html>
    """
    let text = WebTools.htmlToText(html)
    XCTAssertTrue(text.contains("标题"))
    XCTAssertTrue(text.contains("第一段 内容"), "实体要解、白空要收：\(text)")
    XCTAssertFalse(text.contains("var x"), "script 内容不能进正文")
    XCTAssertFalse(text.contains("color:red"), "style 内容不能进正文")
    XCTAssertFalse(text.contains("<p"), "标签要剥掉")
  }

  func testBadURLIsRejected() {
    XCTAssertThrowsError(try WebTools.fetch(url: "javascript:alert(1)"))
    XCTAssertThrowsError(try WebTools.fetch(url: "ftp://example.com/x"))
    XCTAssertThrowsError(try WebTools.fetch(url: "notaurl"))
  }

  /// article 容器胜出：导航/页脚被剔除，正文保留。
  func testExtractMainPrefersArticle() {
    let longText = String(repeating: "这是正文段落，讲述购房政策的细节。", count: 40)
    let html = """
    <html><body>
    <nav><ul><li>首页</li><li>导航垃圾导航垃圾</li></ul></nav>
    <article><h1>标题</h1><p>\(longText)</p></article>
    <footer>版权所有 备案号 噪音噪音</footer>
    </body></html>
    """
    let main = WebTools.extractMain(from: html)
    let text = WebTools.htmlToText(main)
    XCTAssertTrue(text.contains("正文段落"), "正文要留下")
    XCTAssertFalse(text.contains("导航垃圾"), "nav 要剔除，实际：\(text.prefix(200))")
    XCTAssertFalse(text.contains("备案号"), "footer 要剔除")
  }

  /// 负向 class 块剔除：sidebar/related 推荐位不进正文。
  func testExtractMainRemovesNegativeClass() {
    let longText = String(repeating: "main 容器正文内容。", count: 50)
    let html = """
    <html><body>
    <main><p>\(longText)</p></main>
    <div class="sidebar-related"><p>相关阅读推荐位噪音</p></div>
    </body></html>
    """
    let text = WebTools.htmlToText(WebTools.extractMain(from: html))
    XCTAssertTrue(text.contains("容器正文"))
    XCTAssertFalse(text.contains("推荐位噪音"), "sidebar/related 要剔除")
  }

  /// 没有 article/main 的页面兜底 body 全文 —— 抽空是大忌。
  func testExtractMainFallbackToBody() {
    let html = "<html><body><div><p>普通页面的正文内容在这里</p></div></body></html>"
    let text = WebTools.htmlToText(WebTools.extractMain(from: html))
    XCTAssertTrue(text.contains("正文内容"), "兜底要给全文，实际：\(text)")
  }

  /// 同标签嵌套是字符串扫描的死穴、真 DOM 的主场：
  /// 正文 div 里再嵌 div，闭合必须精确配对，内容一个字不能丢。
  func testExtractMainNestedDivs() {
    let longText = String(repeating: "嵌套正文内容。", count: 60)
    let html = """
    <html><body>
    <div class="post-content">
      <div class="section"><p>\(longText)</p>
        <div class="inner"><p>深层嵌套的细节内容</p></div>
      </div>
    </div>
    <div class="sidebar"><div><p>侧栏噪音</p></div></div>
    </body></html>
    """
    let text = WebTools.htmlToText(WebTools.extractMain(from: html))
    XCTAssertTrue(text.contains("深层嵌套的细节内容"), "嵌套内容必须完整保留，实际：\(text.suffix(150))")
    XCTAssertFalse(text.contains("侧栏噪音"))
  }

  /// 畸形 HTML 不许崩：未闭合标签、孤立尖括号都是真实网页的日常。
  func testParserSurvivesMalformed() {
    let html = "<div><p>没闭合的标签<span>还有更多 < 孤立尖括号"
    let main = WebTools.extractMain(from: html)
    XCTAssertFalse(WebTools.htmlToText(main).isEmpty, "畸形页面也要抽出东西")
  }
}
