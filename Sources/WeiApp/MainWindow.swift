import AgentCore
import SwiftUI
import UniformTypeIdentifiers

/// 工作区里的三个视图。用工具栏里的分段控件切换，不用 `TabView` ——
/// macOS 上的 `TabView` 会在内容上方悬一个居中的分段控件，还留一片空白，
/// 和「贴着工具栏往下排」的观感不是一路。
enum WorkspaceTab: String, CaseIterable, Identifiable {
  case conversation, changes, steps

  var id: String { rawValue }

  var label: String {
    switch self {
    case .conversation: return "对话"
    case .changes: return "改动"
    case .steps: return "步骤"
    }
  }

  var symbol: String {
    switch self {
    case .conversation: return "bubble.left.and.bubble.right"
    case .changes: return "checkmark.circle"
    case .steps: return "list.bullet.rectangle"
    }
  }
}

/// 主窗口：左边会话，右边工作区（对话 / 改动 / 步骤）。
///
/// 布局上的硬规矩 —— 每一条都是踩出来的：
/// - **不用 `NavigationSplitView` / `.inspector`。** 把这类 AppKit 分栏容器插进一个已经
///   排好版的窗口时，约束更新收不住，直接崩在 "more Update Constraints in Window passes…"。
///   换成 `HSplitView` 就稳。（`HSplitView` 只是 NSSplitView 的薄包装。）
/// - **分栏里不放条件内容。** 面板数量在运行中增减，等于运行中插入/删除一个容器，同一类问题。
///   所以「改动」「步骤」进同一格的切换，不做可开关的第三栏。
/// - **一条轴上只用一个改尺寸的修饰符。** 不做 `.frame(maxWidth: X).frame(maxWidth: .infinity)`
///   这种叠加：每轮布局都会重新提出不同的宽度，迭代就不收敛了。要限宽用
///   `containerRelativeFrame`（宽度只由容器算出来，是纯函数）。
struct MainWindow: View {
  @Bindable var settings: AppSettings
  @Bindable var session: SessionModel

  @Environment(\.openSettings) private var openSettings
  @State private var tab: WorkspaceTab = .conversation
  @State private var pendingDeletion: SessionIndex.Summary?
  @State private var choosingWorkspace = false

  var body: some View {
    HSplitView {
      SessionSidebar(session: session, settings: settings,
                     onDelete: { pendingDeletion = $0 },
                     onChooseWorkspace: { choosingWorkspace = true })
        .frame(minWidth: 200, idealWidth: 240, maxWidth: 320)

      workspace
        .frame(minWidth: 460, idealWidth: 760)
    }
    // 尺寸下限归各层自己管：向导需要的是窄而高的一屏，主窗口才需要这么宽。
    .frame(minWidth: 880, minHeight: 580)
    .task {
      if let goal = ProcessInfo.processInfo.environment["WEI_AUTORUN"] {
        session.composer = goal
        session.send()
      }
    }
    .toolbar { toolbar }
    // 窗口标题就是当前会话：和备忘录一样，标题栏回答「我在看哪一条」。
    .navigationTitle(session.title)
    .navigationSubtitle(activityText)
    .fileImporter(isPresented: $choosingWorkspace, allowedContentTypes: [.folder]) { result in
      guard case let .success(url) = result else { return }
      settings.workspacePath = url.path
      session.refreshActions()
    }
    .confirmationDialog("删除这个会话？",
                        isPresented: Binding(get: { pendingDeletion != nil },
                                             set: { if !$0 { pendingDeletion = nil } }),
                        presenting: pendingDeletion) { summary in
      Button("删除", role: .destructive) {
        session.delete(summary)
        pendingDeletion = nil
      }
      Button("保留", role: .cancel) { pendingDeletion = nil }
    } message: { summary in
      Text("「\(summary.title)」的对话和改动记录会一起删掉，不能恢复。")
    }
  }

  @ViewBuilder
  private var workspace: some View {
    switch tab {
    case .conversation:
      ConversationView(settings: settings, session: session, onOpenSettings: { openSettings() })
    case .changes:
      ChangesView(entries: session.actionEntries)
    case .steps:
      StepsView(steps: session.steps, running: session.running)
    }
  }

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .principal) {
      Picker("视图", selection: $tab) {
        ForEach(WorkspaceTab.allCases) { tab in
          Text(tab.label).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .help("在对话、改动、步骤之间切换")
    }
    ToolbarItem(placement: .primaryAction) {
      Button { session.newSession() } label: {
        Label("新建会话", systemImage: "square.and.pencil")
      }
      .help("新建会话")
      .disabled(session.running)
    }
    ToolbarItem(placement: .primaryAction) {
      Button { openSettings() } label: {
        Label("设置", systemImage: "gearshape")
      }
      .help("设置")
    }
  }

  /// 工具栏副标题：当前在看哪个会话、它最近怎么样。
  private var activityText: String {
    guard let summary = session.sessions.first(where: { $0.id == session.sessionID }) else {
      return "还没有开始"
    }
    return summary.isRunning
      ? "正在运行"
      : summary.lastActivity.formatted(.relative(presentation: .named))
  }
}

// MARK: - 侧边栏

private struct SessionSidebar: View {
  @Bindable var session: SessionModel
  @Bindable var settings: AppSettings
  let onDelete: (SessionIndex.Summary) -> Void
  let onChooseWorkspace: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      if session.sessions.isEmpty {
        emptySessions
      } else {
        List(selection: selection) {
          ForEach(groups) { group in
            Section(group.title) {
              ForEach(group.sessions) { summary in
                SessionRow(summary: summary)
                  .tag(summary.id)
                  .contextMenu {
                    Button("删除会话", role: .destructive) { onDelete(summary) }
                      .disabled(session.running)
                  }
              }
            }
          }
        }
        .listStyle(.sidebar)
      }

      Divider()
      workspaceRow
    }
  }

  private var emptySessions: some View {
    VStack(spacing: 6) {
      Image(systemName: "bubble.left.and.bubble.right")
        .font(.title3)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text("还没有会话")
        .foregroundStyle(.secondary)
      Text("按 ⌘N 开始一次")
        .font(.caption)
        .foregroundStyle(.tertiary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(16)
  }

  private struct Group: Identifiable {
    let title: String
    let sessions: [SessionIndex.Summary]
    var id: String { title }
  }

  /// 按「今天 / 昨天 / 过去 7 天 / 更早」分组，和备忘录一致：时间是最自然的目录。
  private var groups: [Group] {
    let calendar = Calendar.current
    let now = Date()
    var today: [SessionIndex.Summary] = []
    var yesterday: [SessionIndex.Summary] = []
    var week: [SessionIndex.Summary] = []
    var older: [SessionIndex.Summary] = []
    for summary in session.sessions {
      if calendar.isDateInToday(summary.lastActivity) {
        today.append(summary)
      } else if calendar.isDateInYesterday(summary.lastActivity) {
        yesterday.append(summary)
      } else if let days = calendar.dateComponents([.day], from: summary.lastActivity, to: now).day,
                days < 7 {
        week.append(summary)
      } else {
        older.append(summary)
      }
    }
    return [Group(title: "今天", sessions: today),
            Group(title: "昨天", sessions: yesterday),
            Group(title: "过去 7 天", sessions: week),
            Group(title: "更早", sessions: older)]
      .filter { !$0.sessions.isEmpty }
  }

  private var selection: Binding<String?> {
    Binding(get: { session.sessionID },
            set: { id in
              guard let id, let summary = session.sessions.first(where: { $0.id == id }) else { return }
              session.select(summary)
            })
  }

  /// 一行说清「它在哪里干活」，点一下就能换。工作区是这类应用最要紧的一件事，不能藏。
  private var workspaceRow: some View {
    Button { onChooseWorkspace() } label: {
      Label {
        Text(workspaceName)
          .lineLimit(1)
          .truncationMode(.middle)
      } icon: {
        Image(systemName: "folder")
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
    }
    .buttonStyle(.borderless)
    .disabled(session.running)
    .help(settings.hasWorkspace ? settings.workspacePath : "还没有可用的工作区")
    .accessibilityLabel("工作区：\(workspaceName)。点按以更换")
  }

  private var workspaceName: String {
    guard settings.hasWorkspace else { return "选择工作区" }
    return URL(fileURLWithPath: settings.workspacePath).lastPathComponent
  }
}

private struct SessionRow: View {
  let summary: SessionIndex.Summary

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(summary.title)
        .lineLimit(2)
        .help(summary.title)
      HStack(spacing: 6) {
        if summary.isRunning {
          Label("运行中", systemImage: "circle.dotted")
        }
        Text(summary.lastActivity, format: .relative(presentation: .named))
      }
      .font(.caption2)
      .foregroundStyle(.secondary)
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(summary.title)，\(summary.isRunning ? "正在运行，" : "")\(summary.lastActivity.formatted(.relative(presentation: .named)))")
  }
}
