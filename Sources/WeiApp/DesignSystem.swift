import SwiftUI

/// 一个步骤 / 一次改动在界面上的统一状态语言。
/// 状态用「图标 + 文字 + 颜色」三者同时表达，颜色只做加强，不单独承载信息（AGENTS.md §6）。
enum StepStatus: Sendable, Equatable {
  case running
  case done
  case reused
  case failed
  case denied
  case cancelled

  var label: String {
    switch self {
    case .running: return "进行中"
    case .done: return "完成"
    case .reused: return "沿用上次结果"
    case .failed: return "失败"
    case .denied: return "已拒绝"
    case .cancelled: return "已取消"
    }
  }

  var symbol: String {
    switch self {
    case .running: return "circle.dotted"
    case .done: return "checkmark.circle.fill"
    case .reused: return "arrow.clockwise.circle.fill"
    case .failed: return "exclamationmark.triangle.fill"
    case .denied: return "hand.raised.fill"
    case .cancelled: return "slash.circle.fill"
    }
  }

  var tint: Color {
    switch self {
    case .running, .cancelled: return .secondary
    case .done: return .green
    case .reused: return .blue
    case .failed: return .red
    case .denied: return .orange
    }
  }

  /// 完成是常态：整屏都挂同一种绿徽标时，真正的异常反而被淹掉。
  /// 只有需要注意的状态才带文字，完成态收敛成一个对勾。
  var needsAttention: Bool { self != .done }
}

/// 状态徽标。同一个 tint 同时作用于图标与文字，两者任一缺失都不算完整表达。
/// 完成态只用图标，无障碍标签仍然是完整的一句话。
struct StatusBadge: View {
  let status: StepStatus

  var body: some View {
    Group {
      if status.needsAttention {
        Label(status.label, systemImage: status.symbol)
      } else {
        Image(systemName: status.symbol)
      }
    }
    .font(.caption)
    .foregroundStyle(status.tint)
    .accessibilityLabel(status.label)
  }
}

/// 对话流里的时间分隔。不逐条挂时间 —— 那会把对话读成日志；
/// 只在跨度拉开（超过 10 分钟）或跨天时出现一次（AGENTS.md §4）。
struct TimeSeparator: View {
  let date: Date

  /// 超过这个间隔就值得补一条时间。
  static let gap: TimeInterval = 10 * 60

  static func text(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = .current
    if calendar.isDate(date, inSameDayAs: now) {
      formatter.dateStyle = .none
      formatter.timeStyle = .short
    } else {
      formatter.dateStyle = .medium
      formatter.timeStyle = .short
    }
    return formatter.string(from: date)
  }

  var body: some View {
    Text(Self.text(for: date))
      .font(.caption2)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity)
      .accessibilityLabel("时间 \(Self.text(for: date))")
  }
}

/// 对话流里的内容卡片。用系统语义层级填充，不自绘半透明底色（AGENTS.md §5）。
struct CardSurface<Content: View>: View {
  private let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    content
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(.quaternary, in: .rect(cornerRadius: 10))
  }
}

/// 带说明的设置项：说明写「开启后会发生什么」，不解释关闭时的反面（AGENTS.md §2）。
///
/// 放大字号时改纵向堆叠 —— 宁可换行，不要截断（AGENTS.md §4、§10）。
///
/// 这里**不能用 `ViewThatFits`**：`TextField` 在 macOS 上由 AppKit 支撑，
/// `ViewThatFits` 会把所有候选分支都实例化再挑，AppKit 控件会漏进视图树 ——
/// 实测结果是输入框里出现幽灵占位符、文字还错位。条件分支只造一个，安全。
struct SettingRow<Control: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize

  private let title: String
  private let help: String?
  private let control: Control

  init(_ title: String, help: String? = nil, @ViewBuilder control: () -> Control) {
    self.title = title
    self.help = help
    self.control = control()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if typeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 6) {
          Text(title)
          control
        }
      } else {
        HStack {
          Text(title)
          Spacer(minLength: 12)
          control
        }
      }
      if let help {
        Text(help)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
