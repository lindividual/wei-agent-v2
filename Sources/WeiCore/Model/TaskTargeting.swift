import Foundation

/// 前台工具（取消/插话）要作用到哪个任务上。
///
/// 抽成纯函数是因为这里曾经有一条「找不到就取 active.last」的兜底：
/// 三个任务同时跑时，一句「顺便改成周四」可能被插到别的任务里（review/app.md P1-3）。
/// 现在不明确就返回 nil，由调用方告诉用户。
enum TaskTargeting {
  /// - 显式 id 精确命中；
  /// - 否则按标题包含匹配（模型常给标题而不是 id）；
  /// - 没给 id 时，只有唯一一个活跃任务才认；
  /// - 其余情况一律 nil。
  static func activeTask(in tasks: [TaskRecord], matching taskID: String) -> TaskRecord? {
    let active = tasks.filter { $0.status == .running || $0.status == .queued }
    guard !active.isEmpty else { return nil }
    let trimmed = taskID.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      return active.count == 1 ? active[0] : nil
    }
    if let exact = active.first(where: { $0.id == trimmed }) { return exact }
    return active.first(where: {
      !$0.title.isEmpty && ($0.title.contains(trimmed) || trimmed.contains($0.title))
    })
  }
}
