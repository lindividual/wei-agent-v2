import Foundation
import WeiKernel
import AgentCore

extension ContextBudget {
  /// 窗口按三级解析：环境变量 `WEI_CONTEXT_WINDOW` > 已知模型的窗口 > 保守默认（64K）。
  ///
  /// 读进程环境是**平台**的事，所以这一半留在核外 —— 内核里只有模型表与默认值常量。
  /// 中间那一级是后补的：没有它，一个 1M 窗口的模型会被当成 64K 用，压缩在 4% 处就开始，
  /// 而那看起来像「模型窗口很小」，不像「我们没去问」。
  public static func fromEnvironment(
    _ env: [String: String] = ProcessInfo.processInfo.environment,
    model: String? = nil
  ) -> ContextBudget {
    if let raw = env["WEI_CONTEXT_WINDOW"], let value = Int(raw), value > 0 {
      return ContextBudget(windowTokens: value)
    }
    if let model, let window = ModelContext.windowTokens(for: model) {
      return ContextBudget(windowTokens: window)
    }
    return ContextBudget(windowTokens: ContextBudget.conservativeWindowTokens)
  }
}
