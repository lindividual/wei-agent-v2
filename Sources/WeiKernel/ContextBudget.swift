import Foundation

/// 上下文预算：模型能装多少 - 留给回复的。
///
/// 为什么需要它：单个能力（read/grep/exec）的输出不设限时，一次读取就能把整个上下文吃掉，
/// 之后 API 直接硬报错——模型看不到任何可行动的提示。所以上限要从「窗口」推出来，而不是拍脑袋。
/// 没有真 tokenizer，一律走 TokenEstimate —— 它的口径**一律偏高**。
/// 「宁可低估容量」这句曾经写在这里，而它当时指向的做法恰好是反的：
/// 低估*用量*等于高估剩余容量，结果是更晚发现超窗。
public struct ContextBudget: Sendable, Equatable {
  public let windowTokens: Int
  public let outputReserveTokens: Int

  public init(windowTokens: Int, outputReserveTokens: Int? = nil) {
    self.windowTokens = max(1, windowTokens)
    // 预留不超过窗口的 1/4：窗口很小时也要留得出输入预算，否则永远超预算
    self.outputReserveTokens = min(outputReserveTokens ?? 16_384, max(1, self.windowTokens / 4))
  }

  public var inputBudgetTokens: Int { max(1, windowTokens - outputReserveTokens) }

  /// 压缩阈值：到输入预算的这个比例就开始把早前的对话写成摘要。
  /// 它必须**低于**硬停的那条线 —— 否则先撞上硬停，压缩永远没机会跑。
  public var compactionThresholdTokens: Int { max(1, inputBudgetTokens * 8 / 10) }

  /// 压缩时原样保留最近这么多 token。留着是因为「刚做完的事」细节最多，而摘要是有损的。
  public var keepRecentTokens: Int { max(1, inputBudgetTokens / 4) }

  /// 单次能力输出的上限：给几次大输出留空间，取输入预算的 1/8。
  public var perCallOutputTokens: Int { max(128, inputBudgetTokens / 8) }
  public var perCallOutputBytes: Int { perCallOutputTokens * 4 }

  /// 未知模型一律按 64k（DeepSeek 系列就是 64k）——低估窗口只会更保守，不会撑爆 API。
  public static let conservativeWindowTokens = 65_536
}
