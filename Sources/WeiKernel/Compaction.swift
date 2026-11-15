import Foundation

/// 压缩：把早前的一段对话交给模型写成摘要，用一条 `summary` 事件**覆盖**那段 seq 区间。
///
/// 四条承重的东西，每一条都是别人的学费：
/// 1. **先瘦身、再压缩。** 瘦身是免费的，压缩要花一次调用；免费的那一步够用时，
///    付钱的那一步就不该跑。这里目前只有压缩这一半。
/// 2. **被替换的内容仍在文件里。** 这是「可逆」唯一有意义的意思 —— 摘要写坏了还能回去读原文。
/// 3. **摘要是可选的。** 调用失败或摘要为空时什么都不记，宁可带着大上下文继续，
///    也不拿一次失败的调用换掉历史。
/// 4. **切点不许切开一次调用和它的结果。** tool 结果必须紧跟在要它的那条 assistant 消息后面，
///    切在中间会留下一条挂不上任何调用的结果 —— provider 会拒掉**整条**请求。
public enum Compaction {
  public struct Plan {
    public let fromSeq: Int
    public let toSeq: Int
    /// 交给模型的那段对话，消息形态与它当初看到的一致
    public let messages: [ChatMessage]
    /// 确定性抽取出来的事实，摘要出来后逐字附在后面
    public let facts: [String]
  }

  /// 给摘要模型看的指令。它同时是验收口径：只写事实、保住路径与命令、不许调用工具。
  public static let instruction = """
    把上面的对话压缩成一份摘要，供后续在同一个任务上继续工作时使用。
    - 只写事实：目标是什么、已经做成了什么、结论是什么、还没做完的是什么。
    - 文件路径、命令、错误信息原样保留 —— 后面还要用它们。
    - 不要复述工具输出的原文，不要提建议，不要调用任何工具，只输出摘要正文。
    """

  /// 切点必须落在这些记录**之前**。`modelTurn` 也在内，因为一条 assistant 消息
  /// 永远可以开启一段合法的上下文；而 `codeRun` / `effect` / `wait` / `refused` 不行 ——
  /// 它们是结果，前面必须有要它们的那条消息。
  static func isSafeCut(_ event: SessionEvent) -> Bool {
    switch event {
    case .userPrompt, .steer, .modelTurn: return true
    default: return false
    }
  }

  public static func plan(records: [SessionRecord], budget: ContextBudget) -> Plan? {
    // 已经压过的部分不再压一遍：从最后一条 summary 之后开始算
    let lastSummary = records.lastIndex { if case .summary = $0.event { return true }; return false }
    let start = lastSummary.map { $0 + 1 } ?? 0
    guard let cut = cutIndex(records: records, from: start,
                             keepRecentTokens: budget.keepRecentTokens) else { return nil }
    let covered = records[start..<cut]
    guard !covered.isEmpty else { return nil }
    return Plan(fromSeq: records[start].seq,
                toSeq: records[cut - 1].seq,
                messages: covered.flatMap { Projection.project(event: $0.event) },
                facts: extractFacts(from: covered))
  }

  /// 从后往前攒够 `keepRecentTokens`，再把切点**往回**挪到一个安全边界上。
  /// 往回挪而不是往前：保留的原文更多，方向是安全的（宁可多留，不可切开）。
  static func cutIndex(records: [SessionRecord], from start: Int,
                       keepRecentTokens: Int) -> Int? {
    var accumulated = 0
    var index = records.count
    while index > start {
      let cost = Projection.estimatedTokens(of: records[index - 1].event)
      // 最后一条无论如何都要留下：否则它会停在 records.count，被下面当成「全都装得下」，
      // 于是保留窗口比单条记录还小时压缩**永远不会发生**（而且是静默的）。
      if accumulated > 0, accumulated + cost > keepRecentTokens { break }
      accumulated += cost
      index -= 1
    }
    // 整段都在保留窗口里：没什么可压的，硬压只会把刚做完的事也写成摘要
    guard index < records.count else { return nil }
    var cut = index
    while cut > start, !isSafeCut(records[cut].event) { cut -= 1 }
    return cut > start ? cut : nil
  }

  /// 摘要正文 + 逐字附上的事实。
  public static func assemble(prose: String, facts: [String]) -> String {
    guard !facts.isEmpty else { return prose }
    return prose + "\n\n事实（原样保留）：\n" + facts.map { "- \($0)" }.joined(separator: "\n")
  }

  // MARK: - 确定性的事实抽取

  /// **规则能读出来的东西不要再问模型。** 路径和错误行由正则抽出来，逐字附在摘要后面：
  /// 摘要写得再顺，写错一个路径就等于丢掉一次工具调用，而这一点在验收上是要接近 100% 的。
  static func extractFacts(from records: ArraySlice<SessionRecord>) -> [String] {
    var texts: [String] = []
    for record in records { appendText(record.event, to: &texts) }

    var paths: [String] = []
    var errors: [String] = []
    for text in texts {
      if let regex = pathRegex {
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
          guard let range = Range(match.range, in: text) else { continue }
          let path = String(text[range])
          if !paths.contains(path), paths.count < 40 { paths.append(path) }
        }
      }
      for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > 8, trimmed.count < 200, looksLikeError(trimmed) else { continue }
        if !errors.contains(trimmed), errors.count < 8 { errors.append(trimmed) }
      }
    }
    return paths.map { "路径 \($0)" } + errors.map { "错误 \($0)" }
  }

  private static func appendText(_ event: SessionEvent, to texts: inout [String]) {
    switch event {
    case let .modelTurn(text, requests):
      texts.append(text)
      for request in requests { texts.append(request.arguments) }
    case let .codeRun(_, source, outcome):
      texts.append(source)
      texts.append(outcome.value)
      texts.append(outcome.log)
    case let .effect(_, kind, identity, outcome):
      texts.append("\(kind) \(identity) \(outcome.detail)")
    case let .error(_, message):
      texts.append(message)
    default:
      break
    }
  }

  private static func looksLikeError(_ line: String) -> Bool {
    let lowered = line.lowercased()
    return lowered.contains("error") || lowered.contains("fatal")
      || line.contains("错误") || line.contains("失败")
  }

  /// 扩展名用白名单：不然 `1.2`、`v0.4.6` 这类版本号也会被当成路径。
  private static let pathRegex: NSRegularExpression? = try? NSRegularExpression(
    pattern: "[A-Za-z0-9_][A-Za-z0-9_./-]*\\.(?:swift|md|json|txt|ya?ml|toml|py|js|ts|tsx|sh|css|html|mbt|plist|sql|c|h)")
}
