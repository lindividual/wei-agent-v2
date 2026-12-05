import Foundation

/// Markdown → 「块 + 行内 span」树。
///
/// 为什么不直接用 ATTR(markdown:)：它把块级结构（标题、围栏代码、列表、引用）
/// 压进一段属性文本，画出来就只剩一行行字 —— 代码块没有底色、列表没有项目符号、引用没有竖线；
/// 而且它是**第二份实现**，行为跟着系统版本走，不跟着这个 build 走。
/// 这个 App 收到的答案里代码和列表是常态，所以解析自己做、画的规则也自己定。
///
/// 解析与绘制分家：这一层**只有纯逻辑**（有测试守着），SwiftUI 在 WeiApp 里。
/// 认不出的写法一律**当纯文本留下**，不丢 —— 丢一个块就是丢掉答案的一段。
public enum Markdown {
  /// 一列的对齐方式。它是 markdown 表格里唯一一件「单元格自己没说」的事。
  public enum Align: Equatable, Sendable { case left, center, right }

  /// 一段带样式的文字。
  ///
  /// 扁平列表而不是树：嵌套靠**累加属性**表达，所以**粗体里套斜体**是一次遍历的事。
  /// link 是例外 —— 目标属于链接本身，不属于里面的字，所以它自己带着内层的 span。
  public enum Span: Equatable, Sendable {
    case text(String)
    case code(String)
    case emph([Span])
    case strong([Span])
    case strike([Span])
    case link(String, [Span])
  }

  /// 一个块。
  ///
  /// 只覆盖这个 App 的答案真正会用的那一组：段落、标题、围栏代码、列表、引用、分隔线、表格。
  /// 其余写法（HTML、脚注、定义列表）以纯文本形式落进段落，而不是被丢掉。
  public enum Block: Equatable, Sendable {
    case paragraph([Span])
    case heading(Int, [Span])
    case code(lang: String, text: String)
    case bullets([[Block]])
    case numbers(start: Int, items: [[Block]])
    case quote([Block])
    case rule
    case table(header: [[Span]], rows: [[[Span]]], align: [Align])
  }

  // MARK: - 块

  public static func blocks(_ source: String) -> [Block] {
    let lines = source
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n")
    return blocks(lines)
  }

  static func blocks(_ lines: [String]) -> [Block] {
    var out: [Block] = []
    var index = 0
    while index < lines.count {
      let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty { index += 1; continue }

      // 围栏代码先认：它里面的一切都不是 markdown，所以它必须排在所有别的规则之前 ——
      // 否则一段「# 不是标题」会被当成标题。
      if let fence = fence(trimmed) {
        let lang = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
        var body: [String] = []
        index += 1
        while index < lines.count, !closes(lines[index], fence: fence) {
          body.append(lines[index])
          index += 1
        }
        if index < lines.count { index += 1 }   // 收尾的那道围栏
        out.append(.code(lang: lang, text: body.joined(separator: "\n")))
        continue
      }

      if let heading = heading(trimmed) {
        out.append(.heading(heading.level, spans(heading.text)))
        index += 1
        continue
      }

      if isRule(trimmed) {
        out.append(.rule)
        index += 1
        continue
      }

      if trimmed.hasPrefix(">") {
        var inner: [String] = []
        while index < lines.count {
          let line = lines[index].trimmingCharacters(in: .whitespaces)
          guard line.hasPrefix(">") else { break }
          var body = String(line.dropFirst())
          if body.hasPrefix(" ") { body.removeFirst() }
          inner.append(body)
          index += 1
        }
        out.append(.quote(blocks(inner)))
        continue
      }

      if let table = table(lines, at: index) {
        out.append(table.block)
        index = table.next
        continue
      }

      if let list = list(lines, at: index) {
        out.append(list.block)
        index = list.next
        continue
      }

      // 段落：一直吃到空行，或者另一个块的开始。
      var paragraph: [String] = []
      while index < lines.count {
        let text = lines[index].trimmingCharacters(in: .whitespaces)
        if text.isEmpty { break }
        if !paragraph.isEmpty, startsBlock(lines, at: index) { break }
        paragraph.append(text)
        index += 1
      }
      out.append(.paragraph(spans(joinSoftBreaks(paragraph))))
    }
    return out
  }

  private static func startsBlock(_ lines: [String], at index: Int) -> Bool {
    let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
    return fence(trimmed) != nil
      || heading(trimmed) != nil
      || isRule(trimmed)
      || trimmed.hasPrefix(">")
      || table(lines, at: index) != nil
      || list(lines, at: index) != nil
  }

  // MARK: - 标题 / 分隔线 / 围栏

  private static func heading(_ trimmed: String) -> (level: Int, text: String)? {
    let hashes = trimmed.prefix { $0 == "#" }
    guard (1...6).contains(hashes.count),
          trimmed.dropFirst(hashes.count).hasPrefix(" ") else { return nil }
    var text = String(trimmed.dropFirst(hashes.count + 1))
    // 结尾那串 # 是装饰，不是内容（## 标题 ##）
    while text.hasSuffix("#") { text.removeLast() }
    return (hashes.count, text.trimmingCharacters(in: .whitespaces))
  }

  private static func isRule(_ trimmed: String) -> Bool {
    for marker in ["-", "*", "_"] {
      let run = trimmed.prefix { $0 == Character(marker) }
      guard run.count >= 3 else { continue }
      if trimmed.dropFirst(run.count).trimmingCharacters(in: .whitespaces).isEmpty { return true }
    }
    return false
  }

  private static func fence(_ trimmed: String) -> String? {
    for marker in ["`", "~"] {
      let symbol = Character(marker)
      let run = trimmed.prefix { $0 == symbol }
      guard run.count >= 3 else { continue }
      return String(repeating: marker, count: run.count)
    }
    return nil
  }

  /// 收尾的围栏至少要和开头一样长，而且后面不能再有别的东西。
  private static func closes(_ line: String, fence: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard let marker = fence.first else { return false }
    let run = trimmed.prefix { $0 == marker }
    guard run.count >= fence.count else { return false }
    return trimmed.dropFirst(run.count).trimmingCharacters(in: .whitespaces).isEmpty
  }

  // MARK: - 表格

  private static func table(_ lines: [String], at index: Int) -> (block: Block, next: Int)? {
    guard index + 1 < lines.count, lines[index].contains("|") else { return nil }
    let header = cells(lines[index])
    let separator = cells(lines[index + 1])
    guard !header.isEmpty, separator.count == header.count else { return nil }

    var align: [Align] = []
    for cell in separator {
      let trimmed = cell.trimmingCharacters(in: .whitespaces)
      guard trimmed.contains("-"),
            trimmed.allSatisfy({ $0 == "-" || $0 == ":" }) else { return nil }
      let left = trimmed.hasPrefix(":")
      let right = trimmed.hasSuffix(":")
      align.append(left && right ? .center : right ? .right : .left)
    }

    var rows: [[[Span]]] = []
    var next = index + 2
    while next < lines.count {
      let line = lines[next]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty, line.contains("|") else { break }
      // 格子数向表头对齐：少补空、多截掉。格子数不齐的一行会让整张表各画各的列。
      var row: [[Span]] = cells(line).map { spans($0) }
      if row.count < header.count { row += Array(repeating: [Span](), count: header.count - row.count) }
      if row.count > header.count { row = Array(row.prefix(header.count)) }
      rows.append(row)
      next += 1
    }
    return (.table(header: header.map { spans($0) }, rows: rows, align: align), next)
  }

  private static func cells(_ line: String) -> [String] {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    var parts = trimmed.components(separatedBy: "|")
    if trimmed.hasPrefix("|"), !parts.isEmpty { parts.removeFirst() }
    if trimmed.hasSuffix("|"), !parts.isEmpty { parts.removeLast() }
    return parts.map { $0.trimmingCharacters(in: .whitespaces) }
  }

  // MARK: - 列表

  private static func list(_ lines: [String], at index: Int) -> (block: Block, next: Int)? {
    guard let first = marker(lines[index]) else { return nil }
    let base = first.indent
    let ordered = first.ordered
    var items: [[String]] = []
    var current: [String] = []
    var next = index

    while next < lines.count {
      let line = lines[next]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty { break }

      if let item = marker(line), item.indent == base, item.ordered == ordered {
        if !current.isEmpty { items.append(current) }
        current = [item.text]
        next += 1
        continue
      }
      // 续行：比基准缩进更深的一行属于当前这一项（列表项是**容器**，不是一行）。
      guard !current.isEmpty, indent(line) > base else { break }
      current.append(trimmed)
      next += 1
    }
    if !current.isEmpty { items.append(current) }
    guard !items.isEmpty else { return nil }

    let itemBlocks = items.map { blocks($0) }
    return (ordered ? .numbers(start: first.number, items: itemBlocks) : .bullets(itemBlocks), next)
  }

  private static func marker(_ line: String) -> (indent: Int, ordered: Bool, number: Int, text: String)? {
    let indent = self.indent(line)
    let rest = String(line.dropFirst(indent))
    guard let symbol = rest.first else { return nil }

    if "-*+".contains(symbol) {
      let body = rest.dropFirst()
      guard body.hasPrefix(" ") else { return nil }
      return (indent, false, 0, String(body.dropFirst()))
    }
    let digits = rest.prefix { $0.isNumber }
    guard !digits.isEmpty, digits.count <= 9 else { return nil }
    let afterDigits = rest.dropFirst(digits.count)
    guard afterDigits.hasPrefix(".") || afterDigits.hasPrefix(")") else { return nil }
    let body = afterDigits.dropFirst()
    guard body.hasPrefix(" ") else { return nil }
    return (indent, true, Int(digits) ?? 1, String(body.dropFirst()))
  }

  private static func indent(_ line: String) -> Int {
    line.prefix { $0 == " " }.count
  }

  // MARK: - 行内

  public static func spans(_ text: String) -> [Span] {
    var out: [Span] = []
    var plain = ""
    let chars = Array(text)
    var index = 0

    func flushPlain() {
      guard !plain.isEmpty else { return }
      out.append(.text(plain))
      plain = ""
    }

    while index < chars.count {
      let character = chars[index]

      // 转义：反斜杠加一个星号就是一个星号，不是强调的开始
      if character == "\\", index + 1 < chars.count {
        plain.append(chars[index + 1])
        index += 2
        continue
      }

      if character == "`" {
        let run = runLength(chars, at: index, of: "`")
        if let close = findRun(chars, from: index + run, of: "`", count: run) {
          flushPlain()
          let code = String(chars[(index + run)..<close])
          out.append(.code(trimEdgeSpaces(code)))
          index = close + run
          continue
        }
      }

      if character == "*" || character == "_" || character == "~" {
        let run = runLength(chars, at: index, of: character)
        if character == "~" && run < 2 {
          plain.append(character)
          index += 1
          continue
        }
        let width = min(run, 2)
        if let close = findRun(chars, from: index + width, of: character, count: width) {
          // 收尾那一串比开头长时，多出来的标记属于**内层**：`**粗里的*斜***` 的最后一个星号
          // 是内层 emphasis 的收尾。留给内层去配，比把它当孤立字符丢在外面正确。
          let overshoot = max(0, runLength(chars, at: close, of: character) - width)
          let innerEnd = close + overshoot
          flushPlain()
          let inner = spans(String(chars[(index + width)..<innerEnd]))
          switch (character, width) {
          case ("~", _): out.append(.strike(inner))
          case (_, 2): out.append(.strong(inner))
          default: out.append(.emph(inner))
          }
          index = innerEnd + width
          continue
        }
      }

      // 图片在对话里没有地方挂（图片是**附件**，见 ImagePart），把 alt 当文字留下。
      if character == "!", index + 1 < chars.count, chars[index + 1] == "[",
         let labelEnd = first(chars, of: "]", from: index + 2),
         labelEnd + 1 < chars.count, chars[labelEnd + 1] == "(",
         let targetEnd = first(chars, of: ")", from: labelEnd + 2) {
        plain += String(chars[(index + 2)..<labelEnd])
        index = targetEnd + 1
        continue
      }

      if character == "[",
         let labelEnd = first(chars, of: "]", from: index + 1),
         labelEnd + 1 < chars.count, chars[labelEnd + 1] == "(",
         let targetEnd = first(chars, of: ")", from: labelEnd + 2) {
        flushPlain()
        let label = String(chars[(index + 1)..<labelEnd])
        let target = String(chars[(labelEnd + 2)..<targetEnd]).trimmingCharacters(in: .whitespaces)
        out.append(.link(target, spans(label)))
        index = targetEnd + 1
        continue
      }

      plain.append(character)
      index += 1
    }
    flushPlain()
    return out
  }

  private static func runLength(_ chars: [Character], at index: Int, of marker: Character) -> Int {
    var length = 0
    while index + length < chars.count, chars[index + length] == marker { length += 1 }
    return length
  }

  private static func findRun(_ chars: [Character], from start: Int, of marker: Character,
                              count: Int) -> Int? {
    var index = start
    while index < chars.count {
      if chars[index] == marker, runLength(chars, at: index, of: marker) >= count { return index }
      index += 1
    }
    return nil
  }

  private static func first(_ chars: [Character], of target: Character, from start: Int) -> Int? {
    var index = start
    while index < chars.count {
      if chars[index] == target { return index }
      index += 1
    }
    return nil
  }

  /// 代码 span 两端各留一个空格是写作习惯（为了能写出反引号本身），不是内容。
  private static func trimEdgeSpaces(_ code: String) -> String {
    guard code.count >= 2, code.hasPrefix(" "), code.hasSuffix(" ") else { return code }
    return String(code.dropFirst().dropLast())
  }

  /// 段落里的软换行按 markdown 的规矩是空格，但**中日韩之间加空格是错的** ——
  /// 上一行以 CJK 收尾、下一行以 CJK 开头时直接相接。
  private static func joinSoftBreaks(_ lines: [String]) -> String {
    var out = ""
    for line in lines {
      if out.isEmpty { out = line; continue }
      if let last = out.last, let first = line.first, isCJK(last), isCJK(first) {
        out += line
      } else {
        out += " " + line
      }
    }
    return out
  }

  static func isCJK(_ character: Character) -> Bool {
    guard let scalar = character.unicodeScalars.first else { return false }
    switch scalar.value {
    case 0x2E80...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
         0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FA1F:
      return true
    default:
      return false
    }
  }
}
