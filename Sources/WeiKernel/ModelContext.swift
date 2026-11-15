import Foundation

/// 一个已知模型的上下文窗口。**按模型名精确匹配**，认不出来就返回 nil。
///
/// 与价目表（`ModelPricing.catalog`）同一个口径，也同一个理由：不用前缀猜。
/// 猜大的窗口会让请求直接超窗被拒（provider 的错误模型读不懂），猜小的窗口会让压缩在远没到
/// 上限时就开始 —— 两个方向都比「说出来」坏。认不出来时由调用方退到保守默认（64K）。
///
/// 窗口是**输入 + 输出**共享的那一个数：请求的 prompt 与它预留的回复都从里面出。
/// 所以这里给的是模型的总窗口，不是可用输入。
///
/// 来源：https://api-docs.deepseek.com/quick_start/pricing
public enum ModelContext {
  public static func windowTokens(for model: String) -> Int? {
    switch model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "deepseek-flash", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp",
         // 旧名：请求由 Flash 这一代模型服务（与价目表同一条事实）
         "deepseek-chat", "deepseek-reasoner",
         "deepseek-v4-pro":
      return 1_000_000
    default:
      return nil
    }
  }
}
