import SwiftUI

// MARK: - 标尺

/// 间距标尺。界面上所有间距只能取这几个值 —— 这是「韵律」的底座。
/// 没有标尺时，每处都各差一点，人眼读出来是毛躁，不是节奏。
enum Space {
  /// 紧贴的一对：主行与它的次行
  static let hairline: CGFloat = 2
  static let xs: CGFloat = 4
  static let s: CGFloat = 8
  static let m: CGFloat = 12
  static let l: CGFloat = 16
  static let xl: CGFloat = 24
  static let xxl: CGFloat = 32
}

/// 圆角标尺。和间距同一套比例：控件、块、气泡各取一档。
enum Radius {
  static let small: CGFloat = 6
  static let medium: CGFloat = 10
  static let large: CGFloat = 14
}

/// 尺寸标尺。
enum Metric {
  /// 行首图标的槽位宽度。图标挂在槽里，文字从槽后面开始 ——
  /// 全 App 共用这一条「图标线 + 文字线」，这就是对齐。
  static let iconSlot: CGFloat = 18
  /// 图标槽到文字的距离。
  static let iconGap: CGFloat = Space.s
  /// 正文那条基准线，离内容列左缘多远。
  static var textLine: CGFloat { iconSlot + iconGap }
  /// 阅读栏宽度上限。再宽行长就超出舒适区。
  static let readingMeasure: CGFloat = 800
  /// 向导一屏的宽度。
  static let formMeasure: CGFloat = 576
  /// 摘要行左侧标签列的宽度，让右侧的值对齐。
  static let formLabelColumn: CGFloat = 72
  /// 设置窗口的尺寸。
  static let settingsWindow = CGSize(width: 500, height: 560)
  /// 输入框的宽度区间。放大字号时它要跟着长，所以给区间而不是定值。
  static let fieldMin: CGFloat = 160
  static let fieldIdeal: CGFloat = 220
  static let fieldMax: CGFloat = 280
}

/// 字体层级。只有这几档，别处不要再临时取字号。
enum TypeScale {
  /// 一屏的主标题：向导的步骤名
  static let pageTitle = Font.title2.weight(.semibold)
  static let body = Font.body
  /// 卡片、列表条目的名字
  static let cardTitle = Font.callout.weight(.semibold)
  /// 紧凑界面里的正文（设置项的值、摘要行）
  static let callout = Font.callout
  /// 说明、次行
  static let detail = Font.caption
  /// 时间戳、标签
  static let micro = Font.caption2
  static let code = Font.system(.caption, design: .monospaced)
}

// MARK: - 状态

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
    .font(TypeScale.detail)
    .foregroundStyle(status.tint)
    .accessibilityLabel(status.label)
  }
}

// MARK: - 行语法

/// 三处列表（会话 / 改动 / 步骤）共用的行内文字：主行 + 次行。
/// 行高、字号、主次关系只有这一处说了算 —— 否则三页各有各的节奏。
struct ListRowText: View {
  let title: String
  var detail: String? = nil
  /// 主行是否加粗。条目名（会话标题、改动类型、步骤名）要压得住次行。
  var emphasized: Bool = false
  var titleLineLimit: Int = 1

  var body: some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      Text(title)
        .font(emphasized ? TypeScale.cardTitle : TypeScale.body)
        .lineLimit(titleLineLimit)
      if let detail, !detail.isEmpty {
        Text(detail)
          .font(TypeScale.detail)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

// MARK: - 块

/// 对话流里的内容卡片。用系统语义层级填充，不自绘半透明底色（AGENTS.md §5）。
///
/// 卡片是一块**缩进到正文基准线**的方块：它的左缘与消息正文对齐，
/// 里面的文字再由自己的内边距缩进一层。这样一列看下来只有「图标线 / 正文线」两条。
struct CardSurface<Content: View>: View {
  private let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    content
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(Space.m)
      .background(.quaternary, in: .rect(cornerRadius: Radius.medium))
      .padding(.leading, Metric.textLine)
  }
}

// MARK: - 时间分隔

/// 对话流里的时间分隔。不逐条挂时间 —— 那会把对话读成日志；
/// 只在跨度拉开（超过 10 分钟）或跨天时出现一次（AGENTS.md §4）。
/// 时间落在正文基准线上，右边接一条细线：既是分隔，也不破对齐。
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
    HStack(spacing: Space.s) {
      Color.clear.frame(width: Metric.iconSlot, height: 1)
      Text(Self.text(for: date))
        .font(TypeScale.micro)
        .foregroundStyle(.secondary)
        .fixedSize()
      Rectangle()
        .fill(.quaternary)
        .frame(height: 1)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("时间 \(Self.text(for: date))")
  }
}

// MARK: - 设置项

/// 带说明的设置项：说明写「开启后会发什么」，不解释关闭时的反面（AGENTS.md §2）。
///
/// 无障碍字号下改纵向堆叠：宁可换行，不要截断（AGENTS.md §4、§10）。
/// **注意 macOS 的实测**：把 `dynamicTypeSize` 设成 `.accessibility2` 后，这条分支确实会切换，
/// 但 `.font(.body)` 这类文字样式在 macOS 上并不随之变大 —— 也就是说系统文字不会撑爆行宽。
/// 分支留着是因为 `dynamicTypeSize` 是真实的系统信号，成本也只是一个 `if`。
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
    VStack(alignment: .leading, spacing: Space.xs) {
      if typeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: Space.s) {
          Text(title)
          control
        }
      } else {
        HStack {
          Text(title)
          Spacer(minLength: Space.m)
          control
        }
      }
      if let help {
        Text(help)
          .font(TypeScale.detail)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
