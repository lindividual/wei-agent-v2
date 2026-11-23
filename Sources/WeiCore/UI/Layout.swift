import AgentCore
import SwiftUI
import WeiDesign

// 两栏：侧栏 + 详述。比旧版少掉中间那一栏（会话列表），其余沿用旧版的排法：
// NavigationSplitView、透明工具栏、栏头标题、浮在对话上的输入卡片。
struct MainView: View {
  @Bindable var model: WeiModel
  @State private var section: SidebarSection = .brief
  @State private var showSearch = false
  @State private var chatOpen = false

  var body: some View {
    NavigationSplitView {
      Sidebar(model: model, section: $section)
        .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 300)
        .navigationTitle("Wei")
        .navigationSubtitle(model.statusLine)
    } detail: {
      DetailView(model: model, section: $section, chatOpen: $chatOpen)
        .frame(minWidth: 520, minHeight: 320)
        // 写库失败/数据库打不开不能只写日志：用户得知道这次的数据可能丢。
        .overlay(alignment: .top) {
          if let warning = model.storageWarning {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
              Text(warning)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 8)
              Button("知道了") { model.dismissStorageWarning() }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(12)
          }
        }
        .toolbar {
          ToolbarSpacer(.flexible, placement: .primaryAction)
          ToolbarItem(placement: .primaryAction) {
            Button {
              showSearch = true
            } label: {
              Image(systemName: "magnifyingglass")
            }
            .keyboardShortcut("k", modifiers: .command)
            .help("搜索（⌘K）")
          }
          ToolbarItem(placement: .primaryAction) {
            Button("在 Finder 中打开工作台") { model.openDesk() }
          }
        }
    }
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .frame(minWidth: 900, minHeight: 560)
    .sheet(isPresented: $showSearch) {
      SearchPalette(model: model) { hit in
        showSearch = false
        switch hit.kind {
        case .message: chatOpen = true
        case .topic: section = .topics
        case .task: section = .tasks
        case .output: section = .outputs
        }
      }
    }
    .onAppear {
      let args = ProcessInfo.processInfo.arguments
      if args.contains("--show-brief") { section = .brief }
      if args.contains("--show-topics") { section = .topics }
      if args.contains("--show-search") { showSearch = true }
      if args.contains("--show-tasks") { section = .tasks }
      if args.contains("--show-outputs") { section = .outputs }
      if args.contains("--show-settings") { section = .settings }
    }
  }
}

struct Sidebar: View {
  @Bindable var model: WeiModel
  @Binding var section: SidebarSection

  var body: some View {
    VStack(spacing: 0) {
      brand
      List(selection: selection) {
        Section("视图") {
          row(.brief, badge: nil)
          row(.topics, badge: model.topics.isEmpty ? nil : String(model.topics.count))
          row(.tasks, badge: model.runningCount > 0 ? String(model.runningCount) : nil)
          row(.outputs, badge: outputCount > 0 ? String(outputCount) : nil)
        }
        Section("工作台") {
          Button {
            model.openDesk()
          } label: {
            Label("在 Finder 中打开", systemImage: "folder")
          }
          .buttonStyle(.plain)
        }
      }
      .listStyle(.sidebar)
      footer
    }
    .toolbar {
      ToolbarItem(placement: .automatic) {
        Button {
          section = .settings
        } label: {
          Image(systemName: "gearshape")
        }
        .help("设置")
        .accessibilityLabel("设置")
      }
    }
  }

  private var brand: some View {
    HStack(spacing: 4) {
      Wei.MarkView(height: 18)
      Text("Wei").font(.headline).lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.leading, 16)
    .padding(.trailing, 12)
    .padding(.top, 8)
    .padding(.bottom, 12)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Wei")
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 3) {
      if model.runningCount > 0 {
        Text(String(model.runningCount) + " 个任务在跑")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      Text(model.settings.offline ? "示例模式" : model.settings.model)
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .lineLimit(1)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private var outputCount: Int {
    model.outputs.count
  }

  private var selection: Binding<SidebarSection?> {
    Binding(get: { section }, set: { if let value = $0 { section = value } })
  }

  private func row(_ item: SidebarSection, badge: String?) -> some View {
    HStack(spacing: 6) {
      Label(item.label, systemImage: item.symbol)
      Spacer(minLength: 4)
      if let badge {
        Text(badge)
          .font(.subheadline)
          .monospacedDigit()
          .foregroundStyle(.tertiary)
      }
    }
    .tag(item)
  }
}

struct DetailView: View {
  @Bindable var model: WeiModel
  @Binding var section: SidebarSection
  @Binding var chatOpen: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack(alignment: .bottom) {
      content
        .safeAreaBar(edge: .top, alignment: .leading) { titleBar }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if section != .conversation && section != .settings {
            Composer(model: model, context: section, onExpand: { chatOpen = true })
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      if chatOpen {
        ChatPanel(model: model, onClose: { chatOpen = false })
          .frame(maxWidth: 960, maxHeight: 620)
          .padding(.horizontal, 16)
          .padding(.bottom, 16)
          .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: chatOpen)
    .onAppear {
      if ProcessInfo.processInfo.arguments.contains("--show-chat") {
        chatOpen = true
      }
    }
  }

  @ViewBuilder private var content: some View {
    switch section {
    case .brief: BriefPage(model: model)
    case .topics: TopicsPage(model: model)
    case .conversation: ConversationPage(model: model)
    case .tasks: TasksPage(model: model)
    case .outputs: OutputsPage(model: model)
    case .settings: SettingsPage(model: model)
    }
  }

  private var titleBar: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(section.label)
        .font(.title3.weight(.semibold))
        .lineLimit(1)
      Text(subtitle)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .padding(.leading, 16)
    .padding(.trailing, 16)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var subtitle: String {
    switch section {
    case .brief:
      return "模型用一段沙箱 JS 组织这一屏"
    case .topics:
      return String(model.topics.count) + " 个话题 · 对话的语义分组"
    case .conversation:
      return "只有一条 · " + model.statusLine
    case .tasks:
      return String(model.tasks.count) + " 个任务 · " + String(model.runningCount) + " 个在跑 · " + String(model.queuedCount) + " 个排队"
    case .outputs:
      return String(model.tasks.filter { $0.status == .done }.count) + " 个任务完成"
    case .settings:
      return "服务、模型与数据位置"
    }
  }
}


struct ChatPanel: View {
  @Bindable var model: WeiModel
  let onClose: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("对话").font(.headline)
        Spacer()
        Button("关闭") { onClose() }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      Divider()
      ConversationPage(model: model)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .stroke(Color(nsColor: .separatorColor))
    )
    .shadow(color: .black.opacity(0.16), radius: 24, y: 8)
  }
}

// MARK: - 对话

struct ConversationPage: View {
  @Bindable var model: WeiModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if model.items.isEmpty {
        emptyState
      } else {
        transcript
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      Composer(model: model)
    }
  }

  private var transcript: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
            if showsSeparator(at: index) {
              TimeSeparator(date: item.date)
            }
            row(item)
          }
          Color.clear.frame(height: 1).id("bottom")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
      }
      .containerRelativeFrame(.horizontal) { width, _ in min(width, 760) }
      .defaultScrollAnchor(.top)
      .onChange(of: model.items.count) {
        if reduceMotion {
          proxy.scrollTo("bottom", anchor: .bottom)
        } else {
          withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo("bottom", anchor: .bottom)
          }
        }
      }
      .onChange(of: model.items.map(\.text)) {
        proxy.scrollTo("bottom", anchor: .bottom)
      }
      .onChange(of: model.tasks.map(\.status)) {
        proxy.scrollTo("bottom", anchor: .bottom)
      }
    }
  }

  private var emptyState: some View {
    VStack(spacing: 12) {
      Text("先说说，你现在手上是哪件事？")
        .font(.title2.weight(.semibold))
      Text("说一句就聊；要它去做事，点「派任务」。任务在后台跑，你还可以继续聊。")
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 460)
      HStack(spacing: 8) {
        chip("整理一段文字")
        chip("起草一封回信")
        chip("看一个文件夹")
      }
      .padding(.top, 2)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func chip(_ text: String) -> some View {
    Button(text) { model.draft = text + "：" }
      .buttonStyle(.bordered)
      .controlSize(.small)
  }

  private func showsSeparator(at index: Int) -> Bool {
    guard index > 0 else { return true }
    let previous = model.items[index - 1].date
    return !Calendar.current.isDate(previous, inSameDayAs: model.items[index].date)
  }

  @ViewBuilder private func row(_ item: TimelineItem) -> some View {
    switch item.kind {
    case .user:
      userBubble(item.text)
    case .assistant:
      assistantBubble(item)
    case .task:
      if let task = model.task(item.taskID) {
        TaskCard(task: task, model: model)
          .padding(.vertical, 4)
      }
    }
  }

  private func userBubble(_ text: String) -> some View {
    HStack {
      Spacer(minLength: 80)
      Text(text)
        .font(.body)
        .textSelection(.enabled)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(Wei.Palette.selection)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
  }

  private func assistantBubble(_ item: TimelineItem) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("Wei").font(.caption).foregroundStyle(.secondary)
      if item.text.isEmpty {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("在想…").font(.callout).foregroundStyle(.secondary)
        }
      } else {
        rendered(item.text)
          .font(.body)
          .lineSpacing(3)
          .textSelection(.enabled)
      }
    }
    .frame(maxWidth: 680, alignment: .leading)
  }

  private func rendered(_ text: String) -> Text {
    if let attributed = try? AttributedString(
      markdown: text,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) {
      return Text(attributed)
    }
    return Text(text)
  }
}

struct TimeSeparator: View {
  let date: Date

  var body: some View {
    HStack(spacing: 10) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
    }
    .padding(.vertical, 6)
  }

  private var label: String {
    if Calendar.current.isDateInToday(date) {
      return "今天 " + date.formatted(date: .omitted, time: .shortened)
    }
    return date.formatted(date: .abbreviated, time: .shortened)
  }
}

// MARK: - 输入区（沿用旧版：浮在对话上的一张卡片）

struct Composer: View {
  @Bindable var model: WeiModel
  var context: SidebarSection? = nil
  var onExpand: (() -> Void)? = nil
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      card
      statusLine
    }
    .padding(.horizontal, 16)
    .containerRelativeFrame(.horizontal) { width, _ in min(width, 760) }
    .padding(.top, 12)
    .padding(.bottom, 8)
    .background(
      LinearGradient(colors: [.clear, Color(nsColor: .windowBackgroundColor)],
                     startPoint: .top, endPoint: .bottom)
    )
    .onAppear { focused = true }
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let context, context != .conversation {
        HStack(spacing: 6) {
          Text(contextLabel(context))
            .font(.caption2)
            .foregroundStyle(.secondary)
          Spacer()
          if let onExpand {
            Button("展开对话") { onExpand() }
              .buttonStyle(.link)
              .font(.caption2)
          }
        }
      }
      TextField("想让 Wei 做什么？", text: $model.draft, axis: .vertical)
        .textFieldStyle(.plain)
        .font(.body)
        .lineLimit(2...12)
        .frame(minHeight: 32, alignment: .topLeading)
        .focused($focused)
        .onSubmit { send(false) }
        .onKeyPress(.return, phases: .down) { press in
          if press.modifiers.contains(.shift) {
            model.draft += "\n"
            return .handled
          }
          send(false)
          return .handled
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
      HStack(spacing: 8) {
        Button {
          send(true)
        } label: {
          Label("派任务", systemImage: "plus.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(empty)
        .keyboardShortcut(.return, modifiers: .command)
        .help("派任务（⌘↩）")
        Spacer()
        if model.chatBusy {
          Text("在想…").font(.caption2).foregroundStyle(.secondary)
        }
        Button {
          send(false)
        } label: {
          Image(systemName: "arrow.up.circle.fill")
            .font(.system(size: 23))
        }
        .buttonStyle(.borderless)
        .disabled(empty)
        .help("说一句（↩）")
        .accessibilityLabel("说一句")
      }
    }
    .padding(12)
    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
  }

  private var statusLine: some View {
    HStack {
      Text(model.statusLine)
        .font(.caption)
        .foregroundStyle(.secondary)
      Spacer()
      if model.runningCount > 0 {
        Text(String(model.runningCount) + " 个任务在跑")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 4)
  }

  private var empty: Bool {
    model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }


  private func send(_ asTask: Bool) {
    if let context, context != .conversation {
      model.pendingContext = contextLabel(context)
    } else {
      model.pendingContext = nil
    }
    model.send(asTask: asTask)
  }

  private func contextLabel(_ section: SidebarSection) -> String {
    switch section {
    case .brief: return "在简报里"
    case .topics: return "在话题里"
    case .tasks: return "在任务里"
    case .outputs: return "在产出里"
    case .conversation: return "对话"
    case .settings: return "设置"
    }
  }
}
