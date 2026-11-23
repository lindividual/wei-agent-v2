import AgentHarness
import AppKit
import SwiftUI
import WeiDesign

// MARK: - 布局几何
//
// 这里只剩**布局几何**：图标槽宽度、正文基准线、阅读栏宽度上限。
//
// 它们不是「样式」。样式（字号、间距、圆角、颜色、材质）已经全部交还给平台：
// 文字用系统 Text Style，间距用 SwiftUI 栈自己的默认间距与 `.padding()`，
// 浮层用 `.glassEffect`。留着这几个数，是因为「图标线 / 正文线」是全 App 共用的
// **对齐语法**，而不是某一屏的偏好 —— 删掉它，三处列表就会各对各的线。

enum Metric {
  /// 行首图标的槽位宽度。图标挂在槽里，文字从槽后面开始 ——
  /// 全 App 共用这一条「图标线 + 文字线」，这就是对齐。
  static let iconSlot: CGFloat = 18
  /// 图标槽到文字的距离。
  static let iconGap: CGFloat = 8
  /// 正文那条基准线，离内容列左缘多远。
  static var textLine: CGFloat { iconSlot + iconGap }
  /// 阅读栏宽度上限。再宽行长就超出舒适区。
  static let readingMeasure: CGFloat = 800
  /// 向导一屏的宽度。
  static let formMeasure: CGFloat = 576
  /// 摘要行左侧标签列的宽度，让右侧的值对齐。
  static let formLabelColumn: CGFloat = 72
  /// 设置窗口的尺寸。比一列分类的布局要的还宽一点：目录占掉约 170pt，
  /// 右边那一页剩下的宽度要放得下服务地址、key 路径与单价三列数字。
  static let settingsWindow = CGSize(width: 760, height: 560)
  /// 设置目录那一栏的宽度。它是**固定**的：窗口尺寸固定，目录也就不必参与「谁让谁」的分配，
  /// 更不需要一个收起它的按钮（见 SettingsView 开头）。
  static let settingsSidebar: CGFloat = 172
  /// 输入框的宽度区间。放大字号时它要跟着长，所以给区间而不是定值。
  static let fieldMin: CGFloat = 160
  static let fieldIdeal: CGFloat = 220
  static let fieldMax: CGFloat = 280
}

// MARK: - 栏标题

/// 工具栏标题的**定尺截断**。
///
/// 中栏的标题是平台画的（navigationTitle），而平台给它的宽度是整个窗口 —— 项目名一长就跨过栏界，
/// 压到右栏自己画的标题上。所以这一栏先按**自己的宽度**把字截好再交出去，平台那边就不必再省略。
/// 度量用系统字（标题是平台画的，字号由平台定），所以这里和平台量出来的宽度是同一套。
enum ToolbarTitle {
  /// 系统标题离栏体边缘的净空。少了它，截出来的字会正好顶在边界上。
  /// 给得比平台实际用的边距略宽：度量用的是系统字，而平台那一条的字体我们只能照着估，
  /// 估窄了就是标题顶到栏界上（实测按 28 给时，四十四字的标题正好差十来点）。
  static let insets: CGFloat = 44

  static func elide(
    _ text: String,
    to width: CGFloat,
    font: NSFont = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
  ) -> String {
    guard width > 0 else { return text }
    func measure(_ value: String) -> CGFloat {
      (value as NSString).size(withAttributes: [.font: font]).width
    }
    guard measure(text) > width else { return text }
    let ellipsis = "…"
    let room = width - measure(ellipsis)
    guard room > 0 else { return ellipsis }
    var kept = ""
    for character in text {
      let candidate = kept + String(character)
      if measure(candidate) > room { break }
      kept = candidate
    }
    return kept + ellipsis
  }
}

/// 把一栏的标题条抬到工具栏那一行上。
///
/// 工具栏高 52 点，平台把自己的控件居中在它的第 26 点上；而标题是画在这一栏内容里的
/// （`.safeAreaBar`），落点在工具栏**下面**那一行。所以要抬的距离就是「居中」本身：
/// 工具栏的一半加标题条的一半。
///
/// 用 `offset` 而不是负的 `padding`：画的位置变了，条子占的高度不变 ——
/// 那个高度正是下面内容要避开的安全区。
///
/// 标题**由每一栏自己画**，这一点是它存在的全部理由：系统画的窗口标题只认窗口的宽度，
/// 项目名一长就跨过栏界压到旁边那一栏的标题上。自己画的条子宽度就是这一栏的宽度，
/// 于是「过长就省略」按的是这一栏有多少地方，而不是整个窗口有多少地方。
enum ColumnTitle {
  static let toolbarHeight: CGFloat = 52
  static func lift(height: CGFloat) -> CGFloat { toolbarHeight / 2 + height / 2 }
}

/// 标题条实测的高度。它自己要参与「抬多少」的计算，所以得先量再画。
struct ColumnTitleHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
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
    // 完成用品牌色：整屏挂同一种绿徽标时，真正的异常反而被淹掉（见 needsAttention）
    case .done: return Wei.Palette.accent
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
    .font(.callout)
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
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(emphasized ? .headline : .body)
        .lineLimit(titleLineLimit)
      if let detail, !detail.isEmpty {
        Text(detail)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

// MARK: - 细节弹窗

/// 一步的细节：脚本、输出、思考全文。
///
/// **为什么是弹窗，而不是在行里展开。** 这些东西动辄几百上千行：一展开就把对话里真正要读的
/// 下一句话顶出屏幕；展开与收起还会让整条转录重排一次 —— 读者正在读的位置被推走，
/// 而这正是「看一眼细节」不该付的代价。弹窗是这种内容的正确容器：它自己滚，关掉之后页面回到原样。
///
/// 多个小节（脚本 / 返回值 / 打印输出）放在同一个弹窗里，而不是各开一个：
/// 它们说的是同一步，分开放只会让读者来回开合（AGENTS §5：相关控件聚在一组）。
struct DetailSheet: View {
  /// 弹窗里的一节。
  struct Section: Identifiable {
    let id = UUID()
    /// 小节标题。只有一节时给 nil —— 那时再起一个标题是多余的。
    let title: String?
    let text: String
    /// 脚本与输出按等宽排；思考全文是散文，按正文排。
    let monospaced: Bool

    init(title: String? = nil, text: String, monospaced: Bool) {
      self.title = title
      self.text = text
      self.monospaced = monospaced
    }
  }

  let title: String
  let sections: [Section]

  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        Text(title)
          .font(.headline)
          .lineLimit(1)
        Spacer(minLength: 12)
        Button("完成") { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(sections) { section in
            VStack(alignment: .leading, spacing: 4) {
              if let heading = section.title {
                Text(heading)
                  .font(.callout)
                  .foregroundStyle(.secondary)
              }
              Text(section.text)
                .font(section.monospaced ? .system(.body, design: .monospaced) : .body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
        .padding(20)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    // 固定尺寸：内容是滚动的，没有内在高度可依 —— 让它自己撑，窗口会跳着长。
    .frame(width: 680, height: 480)
    // Esc 也能关：macOS 上「关掉一个浮层」最顺手的键，不该只认按钮。
    .onExitCommand { dismiss() }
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
      .padding(12)
      .background(.quaternary, in: .rect(cornerRadius: 12))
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

  /// 两种形态的 formatter，**建一次**。
  ///
  /// `DateFormatter()` 不便宜（实测约 0.13ms 一个），而这条文案**每次重绘、每条可见的时间分隔**
  /// 都要一次（上面和下面的无障碍标签还要再来一次）。一次滚动就是几十次 —— 单看一行量不出来，
  /// 要对「一帧有多少行」做乘法才看得见。
  ///
  /// 按「同一天 / 不是同一天」分两份，而不是按 locale 做键：locale 在 App 活着的时候不会变，
  /// 真变了也该由系统推一次重绘，不值得为它在这里多养一层缓存。
  private static let timeOnly: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = .current
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    return formatter
  }()

  private static let dateAndTime: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = .current
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter
  }()

  static func text(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    let formatter = calendar.isDate(date, inSameDayAs: now) ? timeOnly : dateAndTime
    return formatter.string(from: date)
  }

  var body: some View {
    HStack(spacing: 8) {
      Color.clear.frame(width: Metric.iconSlot, height: 1)
      Text(Self.text(for: date))
        .font(.subheadline)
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

// MARK: - 分组标题

/// 列表里的分组标题。
///
/// **平台默认给的是 caption**（参考实测 10pt 的墨），读起来像一条说明而不像一个标题；
/// 备忘录用的是控件字号的 semibold。差别就在「这一行是标题」这件事上。
struct SectionTitle: View {
  private let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.headline)
      .accessibilityAddTraits(.isHeader)
  }
}

// MARK: - 搜索

/// 平台的搜索控件，**不是自画的胶囊**。
///
/// 两条理由都是量出来的：自画的 `.glassEffect` 胶囊压在侧栏材质上会**发黑**
/// （参考项目实测填充 124–138，而侧栏本身 220–247）；而自画的没有前置放大镜、
/// 内联清除、Return 提交这三件事 —— 它们正是「搜索框」之所以是搜索框的部分。
/// 所以用真的 `NSSearchField`，只换**谁来摆它**。
struct SearchField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String

  func makeNSView(context: Context) -> NSSearchField {
    let field = NSSearchField()
    field.placeholderString = placeholder
    field.controlSize = .small
    field.sendsSearchStringImmediately = true
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: NSSearchField, context: Context) {
    if field.stringValue != text { field.stringValue = text }
  }

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  final class Coordinator: NSObject, NSSearchFieldDelegate {
    private let text: Binding<String>
    init(text: Binding<String>) { self.text = text }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSSearchField else { return }
      text.wrappedValue = field.stringValue
    }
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
    VStack(alignment: .leading, spacing: 4) {
      if typeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 8) {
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
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
