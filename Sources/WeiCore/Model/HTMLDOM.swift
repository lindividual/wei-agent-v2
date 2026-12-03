import Foundation

/// 轻量 HTML DOM 解析器：tokenize + 栈式构树，**嵌套关系精确**。
///
/// 为什么自己写而不是引 SwiftSoup：Package.swift 的纪律是不引入第三方 Swift 包
/// （QuickJS vendored、SQLite 用系统的）。正文提取需要的不是 HTML5 规范级解析
/// （错误恢复、foster parenting 那些是为浏览器渲染服务的），而是**正确的嵌套树** ——
/// 字符串扫描的死穴是同标签嵌套提前截断，树没有这个问题。
///
/// 刻意的简化（对提取场景够用，不要当浏览器引擎用）：
/// - void 元素（br/img/meta/link/input/hr 等）不进栈；
/// - `<p>/<li>/<tr>/<td>` 等的隐式闭合不处理 —— 嵌套略深但不影响文本提取与密度统计；
/// - 畸形标签（未闭合、属性残缺）按文本跳过，解析器永不抛错 —— 网页是注入面，不能崩。
enum HTMLDOM {

  final class Node {
    enum Kind {
      case root, element, text
    }
    let kind: Kind
    let tag: String            // element 有效，小写
    let attrs: [String: String] // element 有效，key 小写
    var children: [Node] = []
    weak var parent: Node?

    init(kind: Kind, tag: String = "", attrs: [String: String] = [:]) {
      self.kind = kind; self.tag = tag; self.attrs = attrs
    }

    /// 纯文本量 —— 密度统计的分子。
    var textLength: Int { text().count }

    /// 拼接全部后代文本，块级元素间补换行。
    func text() -> String {
      var out = ""
      collectText(into: &out)
      return out
    }

    private static let blockTags: Set<String> = [
      "p", "div", "section", "article", "main", "header", "footer", "nav", "aside",
      "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "td", "th", "br", "blockquote",
      "pre", "ul", "ol", "table", "figure", "figcaption",
    ]

    private func collectText(into out: inout String) {
      switch kind {
      case .text:
        out += tag // text 节点把内容存在 tag 字段，省一个字段
      case .element, .root:
        for child in children {
          if child.kind == .element, Self.blockTags.contains(child.tag), !out.isEmpty, !out.hasSuffix("\n") {
            out += "\n"
          }
          child.collectText(into: &out)
        }
      }
    }

    /// 深度优先遍历所有元素节点（含自身若适用）。
    func eachElement(_ visit: (Node) -> Void) {
      if kind == .element { visit(self) }
      for child in children { child.eachElement(visit) }
    }
  }

  private static let voidTags: Set<String> = [
    "br", "img", "meta", "link", "input", "hr", "area", "base", "col",
    "embed", "source", "track", "wbr", "param",
  ]

  /// 解析成树。永不抛错：畸形输入产出畸形的树，但一定有树。
  static func parse(_ html: String) -> Node {
    let root = Node(kind: .root)
    var current = root
    var i = html.startIndex

    while i < html.endIndex {
      guard let lt = html[i...].firstIndex(of: "<") else {
        appendText(String(html[i...]), to: current); break
      }
      if lt > i { appendText(String(html[i..<lt]), to: current) }

      // 注释 <!-- ... --> 与 <!DOCTYPE / CDATA 等：整段跳过
      if html[lt...].hasPrefix("<!--") {
        if let end = html.range(of: "-->", range: html.index(after: lt)..<html.endIndex) {
          i = end.upperBound
        } else { break }
        continue
      }
      if html[lt...].hasPrefix("<!") || html[lt...].hasPrefix("<?") {
        if let gt = html[lt...].firstIndex(of: ">") {
          i = html.index(after: gt)
        } else { break }
        continue
      }

      // 闭合标签 </tag>：栈回退到对应元素（找不到就丢弃，容错）
      if html[lt...].hasPrefix("</") {
        var j = html.index(lt, offsetBy: 2, limitedBy: html.endIndex) ?? html.endIndex
        var name = ""
        while j < html.endIndex, html[j].isLetter || html[j].isNumber {
          name.append(html[j].lowercased().first ?? html[j])
          j = html.index(after: j)
        }
        if let gt = html[j...].firstIndex(of: ">") {
          i = html.index(after: gt)
        } else { break }
        var node: Node? = current
        while let n = node, n.kind == .element || n.kind == .root {
          if n.tag == name { current = n.parent ?? root; break }
          node = n.parent
        }
        continue
      }

      // 开标签 <tag attr="v" ...>
      var j = html.index(after: lt)
      var name = ""
      while j < html.endIndex, html[j].isLetter || html[j].isNumber {
        name.append(html[j].lowercased().first ?? html[j])
        j = html.index(after: j)
      }
      guard !name.isEmpty else {
        // 孤立 "<" 当文本
        appendText("<", to: current)
        i = html.index(after: lt)
        continue
      }
      // 属性扫描到 > 为止；引号内的 > 不算数
      var attrs: [String: String] = [:]
      var selfClosing = false
      var gt: String.Index?
      var k = j
      while k < html.endIndex {
        let ch = html[k]
        if ch == ">" { gt = k; break }
        if ch == "/" {
          let next = html.index(after: k)
          if next < html.endIndex, html[next] == ">" {
            selfClosing = true; gt = next; break
          }
        }
        k = html.index(after: k)
      }
      guard let closeIndex = gt else { break } // 未闭合的开标签：丢弃剩余，容错退出
      let attrText = String(html[j..<closeIndex])
      attrs = parseAttrs(attrText)

      let node = Node(kind: .element, tag: name, attrs: attrs)
      node.parent = current
      current.children.append(node)
      if !selfClosing && !voidTags.contains(name) {
        current = node
      }
      i = html.index(after: closeIndex)
    }
    return root
  }

  private static func appendText(_ raw: String, to node: Node) {
    guard !raw.isEmpty else { return }
    let text = Node(kind: .text, tag: raw)
    node.children.append(text)
  }

  /// 解析属性串 `class="a b" id='x' disabled`。值无引号也收。
  static func parseAttrs(_ text: String) -> [String: String] {
    var attrs: [String: String] = [:]
    for piece in text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }) {
      guard let eq = piece.firstIndex(of: "=") else {
        if piece != "/" { attrs[String(piece).lowercased()] = "" }
        continue
      }
      let key = String(piece[..<eq]).lowercased()
      var value = String(piece[piece.index(after: eq)...])
      if value.hasPrefix("\"") || value.hasPrefix("'") {
        value = String(value.dropFirst())
        while value.hasSuffix("\"") || value.hasSuffix("'") { value = String(value.dropLast()) }
      }
      attrs[key] = value
    }
    return attrs
  }

  // MARK: - 查询辅助（正文提取用）

  /// 按标签名收集所有元素。
  static func elements(_ root: Node, tag: String) -> [Node] {
    var out: [Node] = []
    root.eachElement { if $0.tag == tag { out.append($0) } }
    return out
  }

  /// class/id 命中任一关键词的元素。
  static func elementsMatching(_ root: Node, keywords: [String]) -> [Node] {
    var out: [Node] = []
    root.eachElement { node in
      let haystack = ((node.attrs["class"] ?? "") + " " + (node.attrs["id"] ?? "")).lowercased()
      if keywords.contains(where: { haystack.contains($0) }) { out.append(node) }
    }
    return out
  }

  /// 从树中摘除节点。
  static func detach(_ node: Node) {
    node.parent?.children.removeAll { $0 === node }
    node.parent = nil
  }

  /// 子树序列化回 HTML（提取出的正文片段要进后续管线）。
  static func serialize(_ node: Node) -> String {
    switch node.kind {
    case .text: return node.tag
    case .root: return node.children.map(serialize).joined()
    case .element:
      let inner = node.children.map(serialize).joined()
      return "<" + node.tag + ">" + inner + "</" + node.tag + ">"
    }
  }
}
