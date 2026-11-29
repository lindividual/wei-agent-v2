import Foundation

/// 启动参数集中在一处解析。演示/截图用的 `--flag` 只服务开发流程，
/// 视图不再各自读 ProcessInfo.arguments —— 新增参数先在这里登记。
enum LaunchFlags {
  static let arguments = ProcessInfo.processInfo.arguments

  static func has(_ flag: String) -> Bool {
    arguments.contains(flag)
  }

  /// `--name=value` 形式的取值；没有返回 nil。
  static func value(_ name: String) -> String? {
    let prefix = "--" + name + "="
    return arguments.first(where: { $0.hasPrefix(prefix) })
      .map { String($0.dropFirst(prefix.count)) }
  }
}
