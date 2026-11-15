import Foundation

/// 一个模型的单价：**美元 / 百万 token**，三个数分别对应三类 token。
///
/// 缓存命中的输入不能和普通输入合并计价：前者便宜两个数量级
/// （官方价目表上是 1/50 的量级），合并就是把账单高估几十倍 ——
/// 而账单高估的代价是费用上限提前误触发，看起来就是「明明没花那么多却停了」。
public struct ModelPricing: Equatable, Sendable {
  /// 未命中缓存的输入 token。
  public let inputPerMillion: Double
  /// 命中前缀缓存的输入 token。
  public let cachedInputPerMillion: Double
  /// 输出 token（含思考）。
  public let outputPerMillion: Double

  public init(inputPerMillion: Double, cachedInputPerMillion: Double, outputPerMillion: Double) {
    self.inputPerMillion = max(0, inputPerMillion)
    self.cachedInputPerMillion = max(0, cachedInputPerMillion)
    self.outputPerMillion = max(0, outputPerMillion)
  }

  /// 三个数都是 0 时这份单价没有意义：按它算出来的花费永远是 0，
  /// 费用上限会变成一个**永远不会触发的开关** —— 界面必须把这件事说出来。
  public var isUsable: Bool { inputPerMillion > 0 || outputPerMillion > 0 }

  /// 一次调用花了多少美元。
  ///
  /// `usage.promptTokens` 是**含缓存命中**的总数（provider 报的 prompt_tokens 就是总和），
  /// 所以命中那部分按缓存价、其余按新输入价。两个数都可能是脏的（第三方端点漏报、
  /// 报得比总数还大），这里把它们夹回有意义的区间，宁可少算也不算出负数。
  public func cost(of usage: Usage) -> Double {
    let prompt = max(0, usage.promptTokens)
    let cached = min(max(0, usage.cachedTokens), prompt)
    let fresh = prompt - cached
    let output = max(0, usage.completionTokens)
    return (Double(fresh) * inputPerMillion
            + Double(cached) * cachedInputPerMillion
            + Double(output) * outputPerMillion) / 1_000_000
  }

  /// 一笔钱怎么写给人看。**一处定义**：状态栏、转录里的那句停止提示、设置里的读数
  /// 用的是同一个函数，所以同一个数不会在三处写成三个样子。
  ///
  /// 规则只有一条：**一分钱以下的真花费绝不写成 $0.00**。一次调用花 $0.003 是真花了钱，
  /// 写成零会让人以为不计费；向上取整到一分又会让上限看起来早就该触发。
  /// 所以小额补到四位小数，其余两位。
  public static func usdText(_ value: Double) -> String {
    if value <= 0 { return "$0.00" }
    if value < 0.01 { return String(format: "$%.4f", value) }
    return String(format: "$%.2f", value)
  }

  /// 内置价目表。**按模型名精确匹配**（含旧名），认不出来就返回 nil。
  ///
  /// 不用前缀猜：猜错的价格是一个看不出来的错数，而「没有单价」是界面上说得清的一件事
  /// （费用上限不生效，填上单价才生效）。价目会变，所以设置里那三个数是可以改的，
  /// 界面同时给出官方价目表的位置。
  ///
  /// 取的是**高峰价**（官方价目表里 peak 那一列）：上限要挡住的是最坏情况，
  /// 高估只会早停一点点，低估则会让上限形同虚设。高峰时段是 UTC 周一至周五
  /// 01:00–04:00 与 06:00–10:00，其余时间（含周末）是高峰价的一半。
  ///
  /// 来源：https://api-docs.deepseek.com/quick_start/pricing
  public static func catalog(for model: String) -> ModelPricing? {
    switch model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "deepseek-flash", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp",
         // 旧名：请求由 Flash 这一代模型服务，按 Flash 计费
         "deepseek-chat", "deepseek-reasoner":
      return ModelPricing(inputPerMillion: 0.30, cachedInputPerMillion: 0.006, outputPerMillion: 1.20)
    case "deepseek-v4-pro":
      return ModelPricing(inputPerMillion: 1.32, cachedInputPerMillion: 0.044, outputPerMillion: 3.96)
    default:
      return nil
    }
  }
}
