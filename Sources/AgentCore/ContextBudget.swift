import Foundation

/// 上下文预算：模型能装多少 - 留给回复的。
///
/// 为什么需要它：单个能力（read/grep/exec）的输出不设限时，一次读取就能把整个上下文吃掉，
/// 之后 API 直接硬报错——模型看不到任何可行动的提示。所以上限要从「窗口」推出来，而不是拍脑袋。
/// 没有真 tokenizer，一律按 4 字符 ≈ 1 token 粗估，宁可低估容量。
public struct ContextBudget: Sendable, Equatable {
  public let windowTokens: Int
  public let outputReserveTokens: Int

  public init(windowTokens: Int, outputReserveTokens: Int? = nil) {
    self.windowTokens = max(1, windowTokens)
    // 预留不超过窗口的 1/4：窗口很小时也要留得出输入预算，否则永远超预算
    self.outputReserveTokens = min(outputReserveTokens ?? 16_384, max(1, self.windowTokens / 4))
  }

  public var inputBudgetTokens: Int { max(1, windowTokens - outputReserveTokens) }

  /// 单次能力输出的上限：给几次大输出留空间，取输入预算的 1/8。
  public var perCallOutputTokens: Int { max(128, inputBudgetTokens / 8) }
  public var perCallOutputBytes: Int { perCallOutputTokens * 4 }

  /// 窗口优先取环境变量 `WEI_CONTEXT_WINDOW`；否则给一个保守默认。
  /// 未知模型一律按 64k（DeepSeek 系列就是 64k）——低估窗口只会更保守，不会撑爆 API。
  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> ContextBudget {
    if let raw = env["WEI_CONTEXT_WINDOW"], let value = Int(raw), value > 0 {
      return ContextBudget(windowTokens: value)
    }
    return ContextBudget(windowTokens: 65_536)
  }
}
