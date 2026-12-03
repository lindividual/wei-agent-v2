import Foundation

/// 联网工具：web_search / fetch_url。
///
/// 只给任务侧用（WeiTools），前台保持纯编排 —— 「帮我搜集资料」本来就是
/// 该派任务的动手活，联网检索是任务执行的手段，不是闲聊的延伸。
///
/// 纪律：
/// - 全部同步阻塞实现 —— 调用点是 TaskRunner 的后台线程，和 provider 同一套约束；
/// - 输出硬截断：网页是注入面，也是上下文面，进 prompt 前必须收口；
/// - 搜索走 DuckDuckGo lite（无需 key）。HTML 结构会变，解析失败要响亮报错，
///   不能静默返回空结果让模型以为「网上没有」。
enum WebTools {

  // MARK: - web_search

  struct SearchResult {
    let title: String
    let url: String
    let snippet: String
  }

  /// 同步搜索。失败抛错，由 WeiTools.execute 包成工具结果文本。
  static func search(query: String, limit: Int = 8) throws -> String {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "检索词是空的。" }

    var components = URLComponents(string: "https://lite.duckduckgo.com/lite/")
    components?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
    guard let url = components?.url else { throw WebError.badURL(trimmed) }

    let html = try fetchRaw(url, maxBytes: 512 * 1024)
    let results = parseLiteResults(html)
    guard !results.isEmpty else {
      // 解析不到结果有两种可能：真没结果，或 DDG 改版/风控页。
      // 分不出来的时候按「可能坏了」报，让模型知道要换路子而不是当成「网上没有」。
      if html.contains("result-link") == false && html.count > 2_000 {
        throw WebError.parseFailed("搜索引擎返回的页面结构变了或触发了风控，换个问法或过会儿再试")
      }
      return "没有搜到相关内容。换个关键词再试。"
    }

    var lines: [String] = []
    for (index, result) in results.prefix(limit).enumerated() {
      lines.append("\(index + 1). \(result.title)\n   \(result.url)")
      if !result.snippet.isEmpty {
        lines.append("   " + clampText(result.snippet, limit: 200))
      }
    }
    return lines.joined(separator: "\n")
  }

  /// DuckDuckGo lite 的结果页。每条结果的形状：
  /// `<a rel="nofollow" href="//duckduckgo.com/l/?uddg=<真实URL>&amp;rut=..." class='result-link'>标题</a>`
  /// 摘要跟在后面的 `<td class='result-snippet'>`。
  /// uddg 在 result-link 之前 —— 必须按 uddg 锚定向后取，按 result-link 切块会错位一整行。
  static func parseLiteResults(_ html: String) -> [SearchResult] {
    var results: [SearchResult] = []
    var cursor = html.startIndex

    while results.count < 10 {
      guard let uddgRange = html.range(of: "uddg=", range: cursor..<html.endIndex) else { break }
      // 真实 URL：uddg= 到下一个 & 为止（&amp;rut 是分隔）
      let tail = html[uddgRange.upperBound...]
      guard let encodedEnd = tail.firstIndex(where: { $0 == "&" || $0 == "\"" || $0 == "'" }) else { break }
      let encoded = String(tail[..<encodedEnd])
      cursor = encodedEnd

      guard let decoded = encoded.removingPercentEncoding, decoded.hasPrefix("http") else { continue }

      // 标题：同一个锚里的 result-link'>...</a>
      var title = decoded
      let window = html[cursor..<html.endIndex]
      if let classRange = window.range(of: "result-link'") ?? window.range(of: "result-link\""),
         let gt = window[classRange.upperBound...].firstIndex(of: ">") {
        let afterGt = window[window.index(after: gt)...]
        if let close = afterGt.range(of: "</a>") {
          let text = stripTags(String(afterGt[..<close.lowerBound]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty { title = text }
        }
      }

      // 摘要：往后一小段内的 result-snippet td。窗口要短，否则会抢到下一个结果的摘要。
      var snippet = ""
      let lookaheadEnd = html.index(cursor, offsetBy: 2_000, limitedBy: html.endIndex) ?? html.endIndex
      let lookahead = html[cursor..<lookaheadEnd]
      if let snipClass = lookahead.range(of: "result-snippet"),
         let gt = lookahead[snipClass.upperBound...].firstIndex(of: ">") {
        let afterGt = lookahead[lookahead.index(after: gt)...]
        if let end = afterGt.range(of: "</td>") {
          snippet = stripTags(String(afterGt[..<end.lowerBound]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        }
      }
      results.append(SearchResult(title: title, url: decoded, snippet: snippet))
    }
    return results
  }

  // MARK: - fetch_url

  /// 抓网页正文。HTML 剥标签、收白空、硬截断 —— 这是注入面，原始 HTML 绝不进 prompt。
  static func fetch(url rawURL: String) throws -> String {
    let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          url.host != nil else {
      throw WebError.badURL(rawURL)
    }
    let html = try fetchRaw(url, maxBytes: 2 * 1024 * 1024)
    let text = htmlToText(extractMain(from: html))
    guard !text.isEmpty else {
      return "抓到了页面但抽不出正文（可能是纯 JS 渲染的页面）。原始大小 \(html.count) 字节。"
    }
    return clampText(text, limit: 16_000)
  }

  /// 正文提取（readability-lite，思路参考 Mozilla Readability 与 trafilatura）：
  /// 1. 真 DOM 解析（HTMLDOM —— 嵌套精确，同标签嵌套不再是问题）；
  /// 2. 摘噪声：nav/footer/header/aside/form/iframe 标签 + class/id 命中
  ///    负向词（nav/sidebar/comment/related/promo/ad/share/menu/cookie/banner）的元素；
  /// 3. 候选优选：<article>/<main>/正向 class 容器，取纯文本量最大者，
  ///    ≥600 字认定为正文；
  /// 4. 兜底 body 全文 —— 宁可多给噪声不能抽空，抽空模型会以为页面没内容。
  static func extractMain(from html: String) -> String {
    let root = HTMLDOM.parse(html)

    // 1. 噪声标签摘除
    for tag in ["script", "style", "noscript", "svg", "nav", "footer", "header", "aside", "form", "iframe"] {
      for node in HTMLDOM.elements(root, tag: tag) { HTMLDOM.detach(node) }
    }
    // 2. 负向 class/id 摘除。注意先摘后代再摘祖先会重复 —— detach 幂等，无所谓顺序。
    let negative = ["nav", "sidebar", "sidenav", "footer", "comment", "related", "recommend",
                    "share", "promo", "advert", "ad-", "ad_", "menu", "cookie", "banner",
                    "popup", "breadcrumb", "pagination"]
    for node in HTMLDOM.elementsMatching(root, keywords: negative) {
      // 正向容器即使名字沾边也不摘（post-content 含 "content" 是正资产）——
      // 但 article/main 标签本身不会在负向词表里，这里只管 class/id。
      if node.tag == "article" || node.tag == "main" { continue }
      HTMLDOM.detach(node)
    }

    // 3. 候选评分：纯文本量最大者
    var candidates: [HTMLDOM.Node] = []
    candidates.append(contentsOf: HTMLDOM.elements(root, tag: "article"))
    candidates.append(contentsOf: HTMLDOM.elements(root, tag: "main"))
    let positive = ["article", "content", "post", "entry", "main", "story"]
    candidates.append(contentsOf: HTMLDOM.elementsMatching(root, keywords: positive)
      .filter { $0.tag == "div" || $0.tag == "section" })

    var best: HTMLDOM.Node?
    var bestLen = 0
    for candidate in candidates {
      let len = candidate.text().trimmingCharacters(in: .whitespacesAndNewlines).count
      if len > bestLen { bestLen = len; best = candidate }
    }
    if let best, bestLen >= 600 {
      return HTMLDOM.serialize(best)
    }

    // 4. 兜底：body（没有 body 就整棵树）
    if let body = HTMLDOM.elements(root, tag: "body").first {
      return HTMLDOM.serialize(body)
    }
    return HTMLDOM.serialize(root)
  }

  /// HTML → 纯文本：去 script/style/noscript，剥标签，解常见实体，收白空。
  static func htmlToText(_ html: String) -> String {
    var text = html
    for tag in ["script", "style", "noscript", "iframe", "svg"] {
      text = replaceBlocks(text, tag: tag)
    }
    // 块级标签换成换行，剩下的标签直接剥掉
    for tag in ["p", "div", "br", "li", "tr", "h1", "h2", "h3", "h4", "section", "article"] {
      text = text.replacingOccurrences(of: "<" + tag, with: "\n<" + tag,
                                       options: .caseInsensitive)
    }
    text = stripTags(text)
    text = decodeEntities(text)
    // 收白空：行内多空格合一，多余空行合一
    var lines: [String] = []
    for line in text.components(separatedBy: "\n") {
      let collapsed = line.replacingOccurrences(of: "[ \\t]+", with: " ",
                                                options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
      if !collapsed.isEmpty { lines.append(collapsed) }
    }
    return lines.joined(separator: "\n")
  }

  private static func replaceBlocks(_ html: String, tag: String) -> String {
    var result = html
    let pattern = "<" + tag + "[^>]*>.*?</" + tag + ">"
    while let range = result.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
      result.replaceSubrange(range, with: " ")
    }
    // 自闭合/无内容的也剥
    let selfClosing = "<" + tag + "[^>]*/?>"
    result = result.replacingOccurrences(of: selfClosing, with: " ",
                                         options: [.regularExpression, .caseInsensitive])
    return result
  }

  static func stripTags(_ html: String) -> String {
    html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
  }

  private static func decodeEntities(_ text: String) -> String {
    var result = text
    for (entity, char) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
                           ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                           ("&nbsp;", " ")] {
      result = result.replacingOccurrences(of: entity, with: char)
    }
    return result
  }

  // MARK: - 底层抓取

  /// 同步桥：和 OpenAICompatProvider.send 同一套 —— 调用方是后台线程，阻塞它是安全的。
  private static func fetchRaw(_ url: URL, maxBytes: Int) throws -> String {
    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) WeiAgent/1.0",
                     forHTTPHeaderField: "User-Agent")
    request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

    let semaphore = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: Result<Data, Error>?
    URLSession.shared.dataTask(with: request) { data, response, error in
      if let error { result = .failure(error); semaphore.signal(); return }
      guard let data, let http = response as? HTTPURLResponse else {
        result = .failure(WebError.network("空响应")); semaphore.signal(); return
      }
      guard (200..<300).contains(http.statusCode) else {
        result = .failure(WebError.httpStatus(http.statusCode)); semaphore.signal(); return
      }
      result = .success(Data(data.prefix(maxBytes)))
      semaphore.signal()
    }.resume()
    semaphore.wait()

    switch result {
    case let .success(data):
      // 优先 utf8，解不开退回 gb18030（大量中文站点仍是 GBK）
      if let text = String(data: data, encoding: .utf8) { return text }
      let gb = CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
      if let text = String(data: data, encoding: String.Encoding(rawValue: gb)) { return text }
      throw WebError.network("页面编码解不开")
    case let .failure(error): throw error
    case nil: throw WebError.network("请求没有返回")
    }
  }

  private static func clampText(_ text: String, limit: Int) -> String {
    text.count > limit ? String(text.prefix(limit)) + "\n…[截断]" : text
  }

  enum WebError: Error, CustomStringConvertible {
    case badURL(String)
    case network(String)
    case httpStatus(Int)
    case parseFailed(String)

    var description: String {
      switch self {
      case let .badURL(value): return "URL 不可用：" + value
      case let .network(why): return "网络错误：" + why
      case let .httpStatus(code): return "HTTP \(code)"
      case let .parseFailed(why): return why
      }
    }
  }
}
