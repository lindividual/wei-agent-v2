import Foundation

extension Wei {
  /// 界面上一眼能**比较**的数字。放在这里而不是视图里，是因为「绝不把它四舍五入成满命中」
  /// 是一条能被检验的规则，而规则写在视图里就只能靠看。
  public enum Number {
    /// 1234 → "1.2k"，999 → "999"。三位以内给准确值，再大只保留一位小数 ——
    /// 这排数字是用来比较的，不是用来记账的。
    public static func tokens(_ count: Int) -> String {
      if count < 1000 { return String(count) }
      let thousands = Double(count) / 1000
      return thousands < 100 ? String(format: "%.1fk", thousands) : String(format: "%.0fk", thousands)
    }

    /// 缓存命中率。
    ///
    /// **部分命中绝不四舍五入成 100%。** 整数位读到「满命中」时自动补小数 ——
    /// 99% 和 100% 在读者眼里是两件事，而后者意味着这一段前缀完全没有重算。
    /// 所以 99 以上的档位一律**截断**而不是四舍五入：截断过的数不可能跨过 100。
    public static func cacheHitPercent(cached: Int, prompt: Int) -> String {
      guard prompt > 0 else { return "0" }
      if cached >= prompt { return "100" }
      let exact = Double(cached) / Double(prompt) * 100
      func truncated(_ digits: Int) -> Double {
        let scale = pow(10.0, Double(digits))
        return (exact * scale).rounded(.down) / scale
      }
      if exact >= 99.9 { return String(format: "%.2f", truncated(2)) }
      if exact >= 99 { return String(format: "%.1f", truncated(1)) }
      return String(Int(exact.rounded()))
    }
  }
}
