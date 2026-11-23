import Foundation
import AgentCore

/// 技能：可复用的一页说明书，按需加载。
///
/// 一个技能是一个目录包（`<名字>/SKILL.md`）或一个平铺的 `<名字>.md`，开头一段 YAML frontmatter
/// 里写 `name` 与一行 `description`。这里只读这两个字段，也只认它们在真实文件里的几种写法
/// （普通标量、带引号、块状 `|` / `>`）；frontmatter 里别的东西一概忽略。
///
/// 「名单 + 正文」这个拆法是这件事的全部意义，也是它成本可控的原因：模型平时只看到名字与一行说明
/// （十几个技能几百 token），只有当任务对得上某一条时，才用普通的 `read` 把正文取进来。
/// 把每份正文都塞进 system prompt，等于为这一轮用不到的技能付 token。
///
/// 格式是上游（Agent Skills 约定）的，所以照上游写的技能在这里原样可用。解析是纯函数：
/// 给它一段文本和一个用来称呼它的路径，它不碰别的 —— 所以不必有文件系统也能测。
public struct Skill: Equatable, Sendable {
  /// 技能自己的名字，取自 frontmatter。也是 `/skill:<名字>` 要匹配的那个。
  public let name: String
  /// 一行说明这个技能什么时候适用。它是模型挑不挑它的**全部依据**。
  public let description: String
  /// 说明书文件的绝对路径：包是 `SKILL.md`，平铺技能就是这个 `.md` 自己。
  /// 目录告诉模型该去读哪个文件。
  public let path: String

  public init(name: String, description: String, path: String) {
    self.name = name
    self.description = description
    self.path = path
  }
}

public enum SkillFile {
  /// 读一个技能文件的 frontmatter；不是技能就返回 nil。
  ///
  /// 对围栏刻意严格：开头是 `---` 却一直没闭合的文件**不是**技能 —— 把整篇当成 frontmatter，
  /// 会从正文里编出一个 description 来。完全不是技能的文件（README、随手记的笔记）同样是 nil，
  /// 这正是「一个被扫描的目录里可以放普通 markdown」的原因。
  public static func header(text: String, path: String) -> Skill? {
    // 先规范化换行，再按行切。**不能**直接 `split(separator: "\n")`：
    // Swift 里 "\r\n" 是**一个** Character（字素簇），按字素切分时那个 \n 不算 \n，
    // 于是一个 CRLF 文件会被切成「一整块」，frontmatter 一个字段都读不出来（见 normalizeNewlines）。
    let lines = normalizeNewlines(text)
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map(String.init)
    guard !lines.isEmpty, isFence(lines[0]) else { return nil }
    var name = ""
    var description = ""
    var closed = false
    var index = 1
    while index < lines.count {
      let raw = lines[index]
      if isFence(raw) { closed = true; break }
      // 顶格的键才算键。缩进的行属于它上面那个键的子项（`metadata:` 之类），
      // 跳过而不是当成字段读 —— 否则会从别人的元数据里读出一个 description。
      if raw.hasPrefix(" ") || raw.hasPrefix("\t") { index += 1; continue }
      guard let colon = raw.firstIndex(of: ":") else { index += 1; continue }
      let key = String(raw[raw.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
      var value = String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
      if isBlockMarker(value) {
        let block = collectBlock(lines, start: index + 1)
        value = block.text
        index = block.next
      } else {
        value = unquote(value)
        index += 1
      }
      // 先出现的赢：同一个键写了两遍，更可能是文件写错了，而不是有人想覆盖。
      if key == "name", name.isEmpty { name = collapseWhitespace(value) }
      if key == "description", description.isEmpty { description = collapseWhitespace(value) }
    }
    guard closed, !name.isEmpty, !description.isEmpty else { return nil }
    return Skill(name: name, description: description, path: path)
  }

  /// 一份名单的注入文本；没有技能时是**空串**。
  ///
  /// 返回空串而不是一个空区块，是为了让「没有技能」的机器发出去的 system prompt 与这个功能
  /// 出现之前逐字节相同 —— 那样它连一次前缀缓存失效都不欠。
  ///
  /// XML 的形状是上游的（Agent Skills 约定），转义不是可选项：description 是文件里的任意文本，
  /// 里面一个 `<` 就可能变成模型读成结构的标记。
  public static func catalog(_ skills: [Skill]) -> String {
    guard !skills.isEmpty else { return "" }
    var out = ""
    out += "The following skills provide specialized instructions for specific tasks.\n"
    out += "Use the read tool to load a skill's file when the task matches its description.\n"
    out += "When a skill file references a relative path, resolve it against the skill directory "
    out += "(the one holding SKILL.md) and use that absolute path in tool commands.\n\n"
    out += "<available_skills>\n"
    for skill in dedup(skills) {
      out += "  <skill>\n"
      out += "    <name>\(xmlEscape(skill.name))</name>\n"
      out += "    <description>\(xmlEscape(skill.description))</description>\n"
      out += "    <location>\(xmlEscape(skill.path))</location>\n"
      out += "  </skill>\n"
    }
    out += "</available_skills>\n"
    return out
  }

  /// 同名只留一条，并按名字排序。
  ///
  /// **后出现的那条赢**，这就是发现顺序编码下来的优先级：项目里的技能排在全局的后面，
  /// 于是它能盖掉全局那个同名的。按名字排序而不是保持发现顺序，是为了目录里加一个文件
  /// 不会让整份名单重排 —— 名单只在内容真的变了时才变，前缀才缓存得住。
  public static func dedup(_ skills: [Skill]) -> [Skill] {
    var byName: [String: Skill] = [:]
    for skill in skills { byName[skill.name] = skill }
    return byName.values.sorted { $0.name < $1.name }
  }

  // MARK: - 够用就好的一段 YAML

  /// 开闭那对 `---`，容忍文件开头有一个 BOM。
  static func isFence(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed == "---" || trimmed == "\u{FEFF}---"
  }

  /// 这个值是不是要引出一个块状标量：`|` 或 `>`，可带 chomping 记号。
  /// 两种在这里收法一样：description 最后都会被压成一行，差别只在没人读的结尾换行。
  static func isBlockMarker(_ value: String) -> Bool {
    ["|", ">", "|-", "|+", ">-", ">+"].contains(value)
  }

  /// 收一个块状标量的缩进行，以及扫描该从哪里接着走。
  ///
  /// 缩进就是块的边界：回到第 0 列的第一行是下一个键，所以这里把下标交回去而不是吃掉它。
  static func collectBlock(_ lines: [String], start: Int) -> (text: String, next: Int) {
    var out = ""
    var index = start
    while index < lines.count {
      let line = lines[index]
      if line.trimmingCharacters(in: .whitespaces).isEmpty {
        // 空行分开的是段落；留一个空格，等整段压成一行时那个边界还在。
        out += " "
        index += 1
        continue
      }
      if line.hasPrefix(" ") || line.hasPrefix("\t") {
        out += line.trimmingCharacters(in: .whitespaces) + " "
        index += 1
      } else {
        break
      }
    }
    return (out, index)
  }

  static func unquote(_ value: String) -> String {
    if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
      return String(value.dropFirst().dropLast())
    }
    if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
      return String(value.dropFirst().dropLast())
    }
    return value
  }

  /// 把每一段空白压成一个空格，并去掉两头的。
  ///
  /// 不管文件里怎么折行，description 到手里都是一行：模型是在**扫**这份名单找匹配，
  /// 而 `<description>` 里夹一个换行是 XML 不需要的噪声。
  static func collapseWhitespace(_ text: String) -> String {
    var out = ""
    var pendingSpace = false
    for character in text {
      // 用 `isWhitespace` 而不是逐个比字符：`"\r\n"` 是一个 Character，
      // 拿它去和 `"\n"` 比永远不会相等。
      if character.isWhitespace {
        pendingSpace = true
      } else {
        if pendingSpace, !out.isEmpty { out.append(" ") }
        pendingSpace = false
        out.append(character)
      }
    }
    return out
  }

  /// 转义五个会提前结束文本节点或属性的字符。
  static func xmlEscape(_ text: String) -> String {
    var out = ""
    for character in text {
      switch character {
      case "&": out += "&amp;"
      case "<": out += "&lt;"
      case ">": out += "&gt;"
      case "\"": out += "&quot;"
      case "'": out += "&apos;"
      default: out.append(character)
      }
    }
    return out
  }

  /// 一个文件的所在目录。技能包里的相对引用按它解析。
  public static func directory(of path: String) -> String {
    let url = URL(fileURLWithPath: path)
    let parent = url.deletingLastPathComponent().path
    return parent.isEmpty ? "/" : parent
  }

  // MARK: - 换行与 BOM

  /// 开头的 BOM 去掉。编辑器加上它的文件，不该被当成「不是技能」。
  static func stripBOM(_ text: String) -> String {
    text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
  }

  /// CRLF 与孤立的 CR 一律变成 LF。
  ///
  /// 这里有个 Swift/Foundation 的坑，实测过，值得写下来：`"\r\n"` 是**一个** Character
  /// （一个字素簇），而字符串查找与切分是按字素比的 —— 在一个 CRLF 文本里搜单独一个 `"\r"`，
  /// `range(of:)` 返回 nil、`contains` 返回 false；`split(separator: "\n")` 也一行都切不出来
  /// （要搜 `"\r\n"` 才是 true）。于是「没有回车就直接返回」这种看似最省的短路**永远不成立**，
  /// 整个函数变成空操作 —— 表现是 frontmatter 在所有 CRLF 文件上读不出来，而且一声不响。
  ///
  /// 所以这里不短路：两次替换都很快，一个没有回车的字符串原样穿过。
  /// 读文件之前先走这一步：header 按行切、stripFrontmatter 找围栏，都靠它。
  /// `SkillTests` 里两条测试钉着它（一条 header、一条 stripFrontmatter）。
  static func normalizeNewlines(_ text: String) -> String {
    text.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
  }
}

/// 读者点名要一个技能，而不是让模型自己挑。
///
/// 名单告诉模型有什么、由它决定；这一条是**读者在决定**。两条路最后落在同一个地方
/// （技能正文到达模型），差别只在谁选的 —— 而这一点在模型的判断不奏效时很重要：
/// 读者自己知道相关的那个技能，不该取决于一行 description 能不能说服谁。
///
/// 语法与展开都是上游的（Agent Skills 约定）：`/skill:<名字>`，后面可以跟自己的话。
/// 名字是 frontmatter 里的 `name`，不是目录名。
public enum SkillCommand {
  /// `/skill:<名字> …` 里的名字与后面那段话；不是这个命令就返回 nil。
  ///
  /// 冒号正是这个拦截安全的理由：一条以 `/skill:` 开头的消息，不可能是路径、除法或正则，
  /// 于是认出它不会吞掉读者本来当正文写的东西。别的 `/x` 之所以一律不当命令，也正因为这个担心。
  public static func parts(_ text: String) -> (name: String, args: String)? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("/skill:") else { return nil }
    let rest = String(trimmed.dropFirst("/skill:".count))
    guard let space = rest.firstIndex(of: " ") else { return (rest, "") }
    let name = String(rest[rest.startIndex..<space])
    let args = String(rest[rest.index(after: space)...])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (name, args)
  }

  /// 光一条 `/skill`：读者在问「有什么」而不是点名要哪一个。
  ///
  /// `/skill:` 后面什么都没有也算 —— 两者都是「还差一个字才想起名字」的那一刻，
  /// 回一份名单比沉默或报错都有用。
  public static func isListCommand(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed == "/skill" || trimmed == "/skill:"
  }
}

/// 把点名的那一个展开成模型读到的那一段。
public enum SkillExpansion {
  /// 技能正文：去掉 frontmatter，换行规范化。
  ///
  /// 规则逐条照上游，而不是「差不多」：frontmatter 是名单读过的部分，再发一遍就是为一段
  /// 已经交代过含义的 YAML 付 token。
  public static func stripFrontmatter(_ text: String) -> String {
    let normalized = SkillFile.normalizeNewlines(SkillFile.stripBOM(text))
    guard normalized.hasPrefix("---") else { return normalized }
    guard let range = normalized.range(of: "\n---") else { return normalized }
    let bodyStart = range.upperBound
    guard bodyStart < normalized.endIndex else { return "" }
    return String(normalized[bodyStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// 一个技能正文的框：`<skill name="…" location="…">`，前面一句说明相对引用按哪里解析。
  ///
  /// 那个 location 是必需的：技能包是一个目录的文档，正文很可能写着 `./reference.md`。
  /// 读者自己写的话跟在块后面，于是 `/skill:pdf-report 把 data.csv 里的数做进去`
  /// 读起来是「技能 + 一句要求」，而不是两段互不相干的文字。
  ///
  /// 两个属性值都转义。名字是文件里的任意文本，含一个引号就会提前结束属性，
  /// 把名字剩下的一截变成模型读成结构的标记 —— 普通名字下输出与上游逐字节相同。
  public static func block(_ skill: Skill, body: String, args: String) -> String {
    let name = SkillFile.xmlEscape(skill.name)
    let location = SkillFile.xmlEscape(skill.path)
    var out = "<skill name=\"\(name)\" location=\"\(location)\">\n"
    out += "References are relative to \(SkillFile.directory(of: skill.path)).\n\n"
    out += body
    out += "\n</skill>"
    if !args.isEmpty { out += "\n\n" + args }
    return out
  }

  /// `block` 拆回去的三段：名字、正文、读者自己的话。
  ///
  /// **它是上面那个函数的逆函数，存在的理由是那个函数是有损的。** 一条 `/skill:<名字>` 的话
  /// 写进日志之后，框（`<skill …>` 标签、那句相对引用、正文）与读者自己敲的字已经无从分辨：
  /// 日志里只有一段文本，前端只画一个气泡，而那可能是一份一万两千字的文档挂在一句话中间。
  /// 想把读者自己的话拿回来，就只能照着当初写出去的那个形状再拆一遍。
  ///
  /// 这里不猜任何东西：框是**匹配**出来的，不是推断出来的。仅仅是**提到**某个技能的消息
  /// （一句在引用它的回答、读者把一行 `/skill:` 粘进句子里）不是框，返回 nil ——
  /// 因为整段前言必须按顺序出现在开头。正文里引用了结束标签的技能，会被读到它自己第一个标签为止，
  /// 这与 frontmatter 解析对围栏用的是同一条规则，也以同样罕见的方式出错。
  public static func parts(of text: String) -> (name: String, args: String, body: String)? {
    let open = "<skill name=\""
    let preamble = "\">\nReferences are relative to "
    guard text.hasPrefix(open) else { return nil }
    // 都是**第一次**出现的位置，而且都在它们被写出去的位置上：
    // 两个属性都转过义了，谁也不含引号或换行。
    guard let locationRange = text.range(of: "\" location=\"") else { return nil }
    guard let preambleRange = text.range(of: preamble) else { return nil }
    let rest = text[preambleRange.upperBound...]
    // 越过前言下面那个空行 —— 它点名的目录是任意的，所以分界是那个空行而不是某个字符数。
    guard let blankLine = rest.range(of: "\n\n") else { return nil }
    let afterPreamble = rest[blankLine.upperBound...]
    guard let bodyEnd = afterPreamble.range(of: "\n</skill>") else { return nil }
    let tail = afterPreamble[bodyEnd.upperBound...]
    let args: String
    if tail.isEmpty {
      args = ""
    } else if tail.hasPrefix("\n\n") {
      args = String(tail.dropFirst(2))
    } else {
      return nil
    }
    let name = String(text[text.index(text.startIndex, offsetBy: open.count)..<locationRange.lowerBound])
    let body = String(afterPreamble[afterPreamble.startIndex..<bodyEnd.lowerBound])
    return (name, args, body)
  }

}
