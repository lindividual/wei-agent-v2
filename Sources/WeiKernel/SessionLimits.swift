import Foundation

/// 一次运行的三条上限：轮次、花费、用时。
///
/// **三条一定在，而且一定大于 0** —— 这个类型里既没有「不限制」这个值，也构造不出来。
/// 想表达「没意见」就传 `nil`（或一个 ≤ 0 的、不成数的输入），那时用出厂默认。
///
/// 为什么把「关掉」从类型上删掉：**能被关掉的保险，在真的失控那一次多半是关着的**。
/// 而三条各自挡住的失控不一样 ——
///
/// - 轮次挡住「模型在原地打转」：每一轮都还有请求，但目标没有靠近。
/// - 花费挡住「一次请求就很贵」：长轮次不等于贵，一次大上下文未命中缓存的请求
///   可以比五十次小请求更贵，所以数调用次数并不封顶账单。
/// - 用时挡住「没有模型调用、也不花钱，但让人一直等」：一个卡住的命令就是这种。
///
/// 三者都是**事后保险**，不是「大任务」的刻度 —— 正常任务应当远远用不满其中任何一条。
public struct SessionLimits: Equatable, Sendable {
  /// 最多几轮（一轮 = 一次模型调用及其触发的动作）。恒 ≥ 1。
  public let maxTurns: Int
  /// 最多花多少美元。恒 > 0。
  public let maxCostUSD: Double
  /// 最多用时多少秒，从这次运行开始算。恒 ≥ 1。
  public let maxSeconds: Int

  // MARK: - 出厂默认

  /// 界面与命令行读的是同一组数 —— 默认值只有一处。
  ///
  /// 100 轮 / $1 / 20 分钟：按参考项目量过的 2280 次真实运行，花费中位数 $0.004、
  /// 九十分位 $0.036、最贵一次 $0.295，最长一次 165 轮；5 万次运行里
  /// 一半在 2 秒内完成、99% 在 50 秒内。所以这三个数是给**失控**准备的，
  /// 不是给「大任务」准备的。
  public static let defaultTurns = 100
  public static let defaultCostUSD = 1.0
  public static let defaultSeconds = 20 * 60

  /// 出厂默认那一组。
  public static let builtIn = SessionLimits(maxTurns: defaultTurns,
                                            maxCostUSD: defaultCostUSD,
                                            maxSeconds: defaultSeconds)

  /// 按当前读数判断撞上了哪一条。
  ///
  /// **顺序即优先级**：同一时刻撞上两条时，报出来的要是先耗尽的那条。
  /// 判定放在**每次模型调用之前**（见 `TurnLoop.run`），所以这里比较的是「已经用掉的」，
  /// 而不是「将要用的」—— 一次已经发生的调用无法收回，上限只能在它之后生效。
  public func reached(turns: Int, costUSD: Double, elapsed: TimeInterval) -> StopReason? {
    if turns >= maxTurns { return .turns }
    if costUSD >= maxCostUSD { return .cost }
    if elapsed >= Double(maxSeconds) { return .time }
    return nil
  }

  /// 从此刻算起的用时截止点。**一定有值** —— 用时上限同样关不掉。
  public func deadline(from now: Date) -> Date {
    now.addingTimeInterval(Double(maxSeconds))
  }
}

extension SessionLimits {
  /// **唯一的构造入口。** `nil` = 没填，≤ 0 = 不成数的输入，两者都落到出厂默认。
  ///
  /// 「没意见」写成 `nil` 而不是 `0`：`0` 是一个数，「没意见」不是数 ——
  /// 这个区别写在签名里，调用点就不必各自再判一次「他填了没有」。
  ///
  /// 它刻意放在 extension 里：**Swift 只在这个类型没有自定初始化器时才合成逐成员初始化器**，
  /// 所以「绕过归一化、直接造一个 0」这件事在整个包里都不存在 —— 连内核自己也没这个口子。
  public init(maxTurns: Int? = nil, maxCostUSD: Double? = nil, maxSeconds: Int? = nil) {
    self.maxTurns = Self.usable(maxTurns) ?? Self.defaultTurns
    self.maxCostUSD = Self.usable(maxCostUSD) ?? Self.defaultCostUSD
    self.maxSeconds = Self.usable(maxSeconds) ?? Self.defaultSeconds
  }

  private static func usable(_ value: Int?) -> Int? { (value ?? 0) > 0 ? value : nil }
  private static func usable(_ value: Double?) -> Double? { (value ?? 0) > 0 ? value : nil }
}

/// 一次运行为什么停下。
///
/// 「撞上上限」既不是「模型自己收尾」，也不是「被取消」，必须能与两者区分：
/// 前两者会被上游当成成功或失败，而上限是**没做完就停**，还有下一步可走。
public enum StopReason: String, Codable, Equatable, Sendable, CaseIterable {
  /// 轮次到顶。
  case turns
  /// 花费到顶。
  case cost
  /// 用时到顶。
  case time
}
