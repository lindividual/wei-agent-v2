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

  /// 正文提取（readability-lite，参考 Mozilla Readability 与 trafilatura 的思路，
  /// 无依赖简化版）：
  /// 1. 剔噪声元素：nav/footer/header/aside/form/iframe，及 class/id 命中负向词
  ///    （nav/sidebar/comment/related/promo/ad/share/menu/cookie/banner）的 div/section；
  /// 2. 候选容器优选：<article>、<main>、class/id 命中正向词（article/content/post/
  ///    entry/main/story）的容器，取纯文本量最大者；足够长（≥600 字）就认定为正文；
  /// 3. 兜底：body 全文 —— 宁可多给噪声，不能抽空了事（抽空模型会以为页面没内容）。
  /// 嵌套标签的闭合匹配是近似的（同标签嵌套会提前截断），对正文提取这种
  /// 启发式场景够用 —— 追求精确该上真正的 HTML parser，那是另一个量级的依赖。
  static func extractMain(from html: String) -> String {
    var work = html
    work = removeElements(work, tags: ["nav", "footer", "header", "aside", "form", "iframe"])
    work = removeNegativeBlocks(work)

    let body = sliceBetween(work, open: "<body", close: "</body>") ?? work

    var candidates: [String] = []
    for tag in ["article", "main"] {
      candidates.append(contentsOf: allSlices(work, tag: tag))
    }
    candidates.append(contentsOf: positiveClassBlocks(work))

    var best = ""
    var bestLen = 0
    for candidate in candidates {
      let len = stripTags(candidate)
        .trimmingCharacters(in: .whitespacesAndNewlines).count
      if len > bestLen { bestLen = len; best = candidate }
    }
    if bestLen >= 600 { return best }
    return body
  }

  /// 删除指定标签及其内容。大小写不敏感，近似匹配（不处理同标签嵌套）。
  static func removeElements(_ html: String, tags: [String]) -> String {
    var result = html
    for tag in tags {
      while let openRange = result.range(of: "<" + tag, options: .caseInsensitive) {
        // 确认是标签开头而不是名字前缀（<navx 不算 <nav）
        let afterOpen = result[openRange.upperBound...]
        guard let first = afterOpen.first, first == ">" || first == " " || first == "\n" || first == "/" else { break }
        guard let gtIndex = result[openRange.upperBound...].firstIndex(of: ">") else { break }
        let contentStart = result.index(after: gtIndex)
        guard let closeRange = result.range(of: "</" + tag + ">",
                                            options: .caseInsensitive,
                                            range: contentStart..<result.endIndex) else {
          // 没有闭合标签：只删开标签本身
          result.removeSubrange(openRange.lowerBound..<contentStart)
          continue
        }
        result.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
      }
    }
    return result
  }

  /// class/id 命中负向词的 div/section 整块删除。正则在这里够用：
  /// 目标是启发式去噪，不是精确解析。
  static func removeNegativeBlocks(_ html: String) -> String {
    let negative = "nav|sidebar|sidenav|footer|comment|related|recommend|share|promo|advert|ad[-_]|menu|cookie|banner|popup|breadcrumb|pagination"
    return removeBlocksMatching(html, pattern: "<(div|section)[^>]*(?:class|id)=[\"'][^\"']*(?:" + negative + ")[^\"']*[\"'][^>]*>")
  }

  /// class/id 命中正向词的容器，全部收为候选。
  static func positiveClassBlocks(_ html: String) -> [String] {
    let positive = "article|content|post|entry|main|story|article-body|post-content"
    guard let regex = try? NSRegularExpression(
      pattern: "<(div|section)[^>]*(?:class|id)=[\"'][^\"']*(?:" + positive + ")[^\"']*[\"'][^>]*>",
      options: .caseInsensitive) else { return [] }
    let ns = html as NSString
    var blocks: [String] = []
    for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
      let openEnd = match.range.upperBound
      // 找对应的闭合标签：同标签近似 —— 取 </div> 或 </section> 中先到的
      guard openEnd < ns.length else { continue }
      let rest = ns.substring(from: openEnd) as String
      let closeDiv = rest.range(of: "</div>", options: .caseInsensitive)
      let closeSec = rest.range(of: "</section>", options: .caseInsensitive)
      var closeEnd: String.Index?
      switch (closeDiv, closeSec) {
      case let (d?, s?): closeEnd = min(d.upperBound, s.upperBound)
      case let (d?, nil): closeEnd = d.upperBound
      case let (nil, s?): closeEnd = s.upperBound
      default: closeEnd = nil
      }
      guard let end = closeEnd else { continue }
      let openStart = String.Index(utf16Offset: match.range.location, in: html)
      let restStart = String.Index(utf16Offset: openEnd, in: html)
      let piece = String(html[openStart..<restStart]) + String(rest[..<end])
      blocks.append(piece)
    }
    return blocks
  }

  private static func removeBlocksMatching(_ html: String, pattern: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return html }
    var result = html
    // 反复扫：每删一块重扫，避免索引失效。负向块通常不多，代价可接受。
    while true {
      let ns = result as NSString
      guard let match = regex.firstMatch(in: result, range: NSRange(result.startIndex..., in: result)) else { break }
      let openStart = String.Index(utf16Offset: match.range.location, in: result)
      let openEnd = String.Index(utf16Offset: match.range.upperBound, in: result)
      let rest = result[openEnd...]
      guard let close = rest.range(of: "</div>", options: .caseInsensitive)
        ?? rest.range(of: "</section>", options: .caseInsensitive) else {
        result.removeSubrange(openStart..<openEnd)
        continue
      }
      result.removeSubrange(openStart..<close.upperBound)
    }
    return result
  }

  /// 取第一个 <tag ...>...</tag> 之间的内容（含标签本身）。
  static func sliceBetween(_ html: String, open: String, close: String) -> String? {
    guard let openRange = html.range(of: open, options: .caseInsensitive),
          let gt = html[openRange.upperBound...].firstIndex(of: ">") else { return nil }
    let start = html.index(after: gt)
    guard let closeRange = html.range(of: close, options: .caseInsensitive,
                                      range: start..<html.endIndex) else { return nil }
    return String(html[start..<closeRange.lowerBound])
  }

  /// 所有 <tag>...</tag> 块（非重叠，近似）。
  static func allSlices(_ html: String, tag: String) -> [String] {
    var blocks: [String] = []
    var cursor = html.startIndex
    while cursor < html.endIndex {
      guard let openRange = html.range(of: "<" + tag, options: .caseInsensitive,
                                       range: cursor..<html.endIndex),
            let gt = html[openRange.upperBound...].firstIndex(of: ">") else { break }
      let start = html.index(after: gt)
      guard let closeRange = html.range(of: "</" + tag + ">", options: .caseInsensitive,
                                        range: start..<html.endIndex) else { break }
      blocks.append(String(html[start..<closeRange.lowerBound]))
      cursor = closeRange.upperBound
    }
    return blocks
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
