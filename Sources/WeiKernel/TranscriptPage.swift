import Foundation

/// 一条会话的转录**分页**。
///
/// **为什么要有它。** 一条长会话全量铺进滚动视图，得到的是一份几万点高的文档；落到它末尾那一下
/// 是几百毫秒（参考项目量过：19 轮的会话 2.06MB 行、文档 32000 点，落位 240ms —— 那 240ms 不在
/// 滚动锚点上，而在文档本身有多高）。而读一条会话本来就从**最新那一头**读起。
///
/// 规则是纯的：给它行数、轮的开头、每行多少字节，它给一个 `[start, end)`。所以它能被测，
/// 也不需要一条会话、一个窗口或者一个文件。
public enum TranscriptPage {
  /// 一页最多几轮。
  ///
  /// 六，是按真实会话量出来的一个折中：最新六轮通常占全文的一成上下，而**短会话一页就装完了** ——
  /// 大部分会话根本不会碰到分页这件事。
  public static let turnsPerPage = 6

  /// 一页最多多少字节的行。
  ///
  /// 256KB 是「文档多高」那个代价的量纲：按这些会话的密度算，这个体量的行排出来是几千点，
  /// 而不是几万点。
  public static let bytesPerPage = 262_144

  /// 结束于 `end`（不含）的那一页。
  ///
  /// - `boundaries`：可以当作页**起点**的行号（一轮的开头），升序。
  /// - `sizes`：每一行占多少字节，下标与行号一致。
  ///
  /// 页从轮的开头开始，**绝不切在轮中间**：一页从半句回答开始，读者拿到的是一段没有问题的答案。
  /// 预算有两项（轮数、字节），但**至少收一轮** —— 一页一轮都没有不叫一页。
  public static func page(endingAt end: Int,
                          boundaries: [Int],
                          sizes: [Int],
                          turnsPerPage: Int = TranscriptPage.turnsPerPage,
                          bytesPerPage: Int = TranscriptPage.bytesPerPage) -> Range<Int> {
    guard end > 0 else { return 0..<0 }
    let limit = min(end, sizes.count)
    // 前缀和：每一轮都要问「这一段多大」，前缀和把它变成一次减法。
    var prefix = [Int](repeating: 0, count: limit + 1)
    for index in 0..<limit { prefix[index + 1] = prefix[index] + sizes[index] }
    // `end` 落在 `sizes` 之外（调用方给的窗口比它手里的字节表长）时按最后一行算，
    // 而不是让下标越界 —— 这条规则是给界面用的，它不该因为一次算错就崩。
    func clamped(_ index: Int) -> Int { max(0, min(index, limit)) }
    /// 从 `from` 到 `to` 这一段有多少字节。
    ///
    /// **是「这一轮」那一段，不是「这一轮到末尾」那一段** —— 后者已经含了先前收下的那几轮，
    /// 拿它去和 `bytes` 相加就把同一批字节数了两遍，预算会提前一轮用光。
    func span(from: Int, to: Int) -> Int { prefix[clamped(to)] - prefix[clamped(from)] }

    // 可用的起点：轮的开头，且严格在 end 之前。**第 0 行也算一个边界** ——
    // 一条没有提问打头的转录（续过的、压缩过的）同样得有个地方能停。
    var candidates = boundaries.filter { $0 > 0 && $0 < end }
    candidates.insert(0, at: 0)

    var start = end
    var turns = 0
    var bytes = 0
    for candidate in candidates.reversed() {
      if turns >= turnsPerPage { break }
      let added = span(from: candidate, to: start)
      // 第一轮无论如何都收；之后两项预算都按「这一轮塞不塞得下」判，从不切在轮中间。
      if turns > 0, bytes + added > bytesPerPage { break }
      start = candidate
      bytes += added
      turns += 1
    }
    return start..<end
  }
}