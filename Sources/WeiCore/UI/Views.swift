import AgentCore
import AppKit
import SwiftUI
import WeiDesign

enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
  case brief, topics, conversation, tasks, outputs, settings

  var id: String { rawValue }

  var label: String {
    switch self {
    case .brief: return "简报"
    case .topics: return "话题"
    case .conversation: return "对话"
    case .tasks: return "任务"
    case .outputs: return "产出"
    case .settings: return "设置"
    }
  }

  var symbol: String {
    switch self {
    case .brief: return "square.grid.2x2"
    case .topics: return "text.bubble"
    case .conversation: return "bubble.left.and.bubble.right"
    case .tasks: return "checklist"
    case .outputs: return "doc.text"
    case .settings: return "gearshape"
    }
  }
}

struct RootView: View {
  @Bindable var model: WeiModel

  var body: some View {
    Group {
      if model.setupComplete {
        MainView(model: model)
      } else {
        SetupView(model: model)
      }
    }
    .frame(minWidth: 980, minHeight: 640)
    .tint(Wei.Palette.accent)
    .onAppear {
      Task { @MainActor in
        await Task.yield()
        model.markWindowReady()
      }
    }
  }
}

// MARK: - 主窗口

struct LegacyMainView: View {
  @Bindable var model: WeiModel
  @State private var section: SidebarSection = .conversation

  var body: some View {
    HStack(spacing: 0) {
      Sidebar(model: model, section: $section)
      Divider()
      VStack(spacing: 0) {
        header
        Divider()
        content
      }
      .background(Color(nsColor: .windowBackgroundColor))
    }
    .onAppear {
      let args = ProcessInfo.processInfo.arguments
      if args.contains("--show-tasks") { section = .tasks }
      if args.contains("--show-outputs") { section = .outputs }
      if args.contains("--show-settings") { section = .settings }
    }
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(section.label).font(.title2.weight(.semibold))
        Text(subtitle).font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      if model.runningCount > 0 {
        HStack(spacing: 5) {
          ProgressView().controlSize(.small)
          Text(String(model.runningCount) + " 个任务在跑")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      Button("打开桌面") { model.openDesk() }
        .buttonStyle(.link)
      Button {
        section = .settings
      } label: {
        Image(systemName: "gearshape")
      }
      .buttonStyle(.borderless)
      .help("设置")
    }
    .padding(.horizontal, 24)
    .frame(height: 58)
  }

  private var subtitle: String {
    switch section {
    case .brief:
      return "模型用一段沙箱 JS 组织这一屏"
    case .topics:
      return "对话的语义分组；可以有多段"
    case .conversation:
      return "只有一条。任务在后台跑，你还可以继续聊。"
    case .tasks:
      return String(model.tasks.count) + " 个任务 · " + String(model.runningCount) + " 个在跑 · " + String(model.queuedCount) + " 个排队"
    case .outputs:
      return String(model.tasks.filter { $0.status == .done }.count) + " 个任务完成，产出在各自的任务文件夹里"
    case .settings:
      return "服务、模型与数据位置"
    }
  }

  @ViewBuilder private var content: some View {
    switch section {
    case .brief:
      BriefPage(model: model)
    case .topics:
      TopicsPage(model: model)
    case .conversation:
      ConversationPage(model: model)
    case .tasks:
      TasksPage(model: model)
    case .outputs:
      OutputsPage(model: model)
    case .settings:
      SettingsPage(model: model)
    }
  }
}

// MARK: - 侧栏

struct LegacySidebar: View {
  @Bindable var model: WeiModel
  @Binding var section: SidebarSection

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 9) {
        Image(nsImage: Wei.Icon.image(size: 22))
          .frame(width: 22, height: 22)
        VStack(alignment: .leading, spacing: 1) {
          Text("Wei").font(.headline)
          Text(model.statusLine).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 18)
      .padding(.bottom, 22)

      VStack(spacing: 4) {
        nav(.conversation, badge: nil)
        nav(.tasks, badge: model.runningCount > 0 ? String(model.runningCount) : nil)
        nav(.outputs, badge: outputCount > 0 ? String(outputCount) : nil)
      }

      Spacer()

      VStack(alignment: .leading, spacing: 8) {
        Divider().padding(.bottom, 2)
        Button {
          model.openDesk()
        } label: {
          Label("在 Finder 中打开工作台", systemImage: "folder")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        Text("0.1").font(.caption2).foregroundStyle(.tertiary)
      }
      .padding(16)
    }
    .frame(width: 216)
    .background(.regularMaterial)
  }

  private var outputCount: Int {
    model.deskEntries.filter { $0.name == "RESULT.md" }.count
  }

  private func nav(_ item: SidebarSection, badge: String?) -> some View {
    Button {
      section = item
    } label: {
      HStack(spacing: 9) {
        Image(systemName: item.symbol)
          .font(.system(size: 13, weight: .medium))
          .frame(width: 18)
        Text(item.label).font(.callout)
        Spacer()
        if let badge {
          Text(badge)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.18))
            .clipShape(Capsule())
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .contentShape(Rectangle())
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(section == item ? Wei.Palette.selection : Color.clear)
      )
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 8)
  }
}

// MARK: - 对话

struct LegacyConversationPage: View {
  @Bindable var model: WeiModel

  var body: some View {
    ZStack(alignment: .bottom) {
      ScrollViewReader { proxy in
        ScrollView {
          HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
              if model.items.isEmpty {
                emptyState
                  .padding(.top, 54)
              } else {
                HStack(spacing: 10) {
                  Text("今天").font(.caption).foregroundStyle(.secondary)
                  Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
                }
                .padding(.top, 18)
                .padding(.bottom, 14)

                LazyVStack(alignment: .leading, spacing: 18) {
                  ForEach(model.items) { item in
                    switch item.kind {
                    case .user:
                      userBubble(item.text)
                    case .assistant:
                      assistantBubble(item)
                    case .task:
                      if let task = model.task(item.taskID) {
                        TaskCard(task: task, model: model)
                      }
                    }
                  }
                }
                .padding(.bottom, 130)
              }
              Color.clear.frame(height: 1).id("bottom")
            }
            .frame(maxWidth: 760, alignment: .leading)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 24)
          .frame(maxWidth: .infinity, alignment: .top)
        }
        .onChange(of: model.items.count) {
          withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo("bottom", anchor: .bottom)
          }
        }
        .onChange(of: model.tasks.map(\.status)) {
          proxy.scrollTo("bottom", anchor: .bottom)
        }
        .onChange(of: model.items.map(\.text)) {
          proxy.scrollTo("bottom", anchor: .bottom)
        }
      }

      Composer(model: model)
        .frame(maxWidth: 760)
        .padding(.horizontal, 24)
        .padding(.bottom, 18)
    }
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("先说说，你现在手上是哪件事？")
        .font(.title.weight(.semibold))
      Text("说一句就聊；要它去做事，点旁边的「派任务」。任务在后台跑，你还可以继续聊。")
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: 520, alignment: .leading)
      HStack(spacing: 8) {
        chip("整理一段文字")
        chip("起草一封回信")
        chip("看一个文件夹")
      }
      .padding(.top, 4)
    }
  }

  private func chip(_ text: String) -> some View {
    Button(text) { model.draft = text + "：" }
      .buttonStyle(.bordered)
      .controlSize(.small)
  }

  private func userBubble(_ text: String) -> some View {
    HStack {
      Spacer(minLength: 100)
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

// MARK: - 输入区

struct LegacyComposer: View {
  @Bindable var model: WeiModel
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .bottom, spacing: 8) {
        TextField("说一句…", text: $model.draft, axis: .vertical)
          .textFieldStyle(.plain)
          .font(.body)
          .lineLimit(1...5)
          .focused($focused)
          .onSubmit { model.send(asTask: false) }

        Button {
          model.send(asTask: false)
        } label: {
          Image(systemName: "arrow.up.circle.fill")
            .font(.system(size: 23))
        }
        .buttonStyle(.borderless)
        .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("说一句（↩）")

        Button {
          model.send(asTask: true)
        } label: {
          Label("派任务", systemImage: "plus.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .keyboardShortcut(.return, modifiers: .command)
        .help("派任务（⌘↩）")
      }

      HStack(spacing: 8) {
        Text("↩ 说一句 · ⌘↩ 派任务")
          .font(.caption2)
          .foregroundStyle(.tertiary)
        Spacer()
        if model.chatBusy {
          Text("在想…").font(.caption2).foregroundStyle(.secondary)
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
    .background(.regularMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .stroke(Color(nsColor: .separatorColor))
    )
    .shadow(color: .black.opacity(0.08), radius: 14, y: 5)
  }
}

// MARK: - 任务卡

struct TaskCard: View {
  let task: TaskRecord
  let model: WeiModel
  @State private var showContext = false
  @State private var didAutoOpen = false
  @State private var showSteer = false
  @State private var steerText = ""
  @FocusState private var steerFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack(spacing: 8) {
        Circle().fill(statusColor).frame(width: 7, height: 7)
        Text(task.title).font(.headline).lineLimit(1)
        statusPill
        if let topicID = task.topicID,
           let topic = model.topics.first(where: { $0.id == topicID }) {
          Text(topic.title)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer()
        if task.status == .running {
          Button("插话") {
            withAnimation(.spring(response: 0.25, dampingFraction: 1.0)) {
              showSteer.toggle()
            }
            if showSteer { steerFocused = true }
          }
          .buttonStyle(.link)
          .font(.caption)

          Button("停") { model.cancel(task.id) }
            .buttonStyle(.link)
            .font(.caption)
        }
        Menu {
          if task.status == .running || task.status == .queued {
            Button("补充要求") {
              withAnimation(.spring(response: 0.25, dampingFraction: 1.0)) {
                showSteer = true
              }
              steerFocused = true
            }
          }
          Button("查看工作集") { showContext = true }
          Button("在 Finder 中显示") { model.reveal(task.id) }
          if task.status == .running || task.status == .queued {
            Button("取消任务") { model.cancel(task.id) }
          }
        } label: {
          Image(systemName: "ellipsis")
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .frame(width: 18)
      }

      if showSteer && (task.status == .running || task.status == .queued) {
        HStack(spacing: 8) {
          TextField("给任务补充一句话…", text: $steerText)
            .textFieldStyle(.plain)
            .font(.callout)
            .focused($steerFocused)
            .onSubmit(submitSteer)

          Button("发送", action: submitSteer)
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(steerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

          Button("取消") {
            withAnimation(.spring(response: 0.25, dampingFraction: 1.0)) {
              showSteer = false
              steerText = ""
            }
          }
          .buttonStyle(.plain)
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(Color(nsColor: .separatorColor))
        )
      }

      if task.text.isEmpty {
        if task.status == .running {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("在想…").font(.callout).foregroundStyle(.secondary)
          }
        }
      } else {
        rendered(task.text)
          .font(.body)
          .lineSpacing(3)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      if !task.steps.isEmpty {
        DisclosureGroup("步骤 " + String(task.steps.count)) {
          VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(task.steps.suffix(10).enumerated()), id: \.offset) { _, step in
              Text(step)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
          }
          .padding(.top, 4)
        }
        .font(.caption)
      }

      if let error = task.error, task.status == .failed {
        Text(error).font(.caption).foregroundStyle(.red)
      }

      HStack(spacing: 10) {
        Text(task.createdAt, style: .time)
          .font(.caption2)
          .foregroundStyle(.tertiary)
        Spacer()
        Button("工作集") { showContext = true }
          .buttonStyle(.link)
          .font(.caption)
        Button("在 Finder 中显示") { model.reveal(task.id) }
          .buttonStyle(.link)
          .font(.caption)
      }
    }
    .padding(15)
    .sheet(isPresented: $showContext) {
      ContextSheet(model: model, task: task)
    }
    .onAppear {
      if !didAutoOpen, ProcessInfo.processInfo.arguments.contains("--show-context") {
        didAutoOpen = true
        showContext = true
      }
    }
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .stroke(Color(nsColor: .separatorColor))
    )
  }

  private var statusPill: some View {
    Text(task.status.label)
      .font(.caption2)
      .foregroundStyle(statusColor)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(statusColor.opacity(0.12))
      .clipShape(Capsule())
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

  private var statusColor: Color {
    switch task.status {
    case .running: return Wei.Palette.accent
    case .done: return .green
    case .failed: return .red
    case .queued, .cancelled: return .secondary
    }
  }

  private func submitSteer() {
    let trimmed = steerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    model.steer(taskID: task.id, message: trimmed)
    steerText = ""
    withAnimation(.spring(response: 0.25, dampingFraction: 1.0)) {
      showSteer = false
    }
  }
}


// MARK: - 工作集（Context）

struct ContextSheet: View {
  let model: WeiModel
  let task: TaskRecord
  @Environment(\.dismiss) private var dismiss
  @State private var text = ""
  @State private var saved = ""
  @State private var editing = false
  @State private var revisions = 0
  @State private var error = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        Text("工作集").font(.title2.weight(.semibold))
        Text(revisionLabel).font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("导出 Markdown") { export() }
          .disabled(text.isEmpty)
        Button("关闭") { dismiss() }
      }
      Divider()

      if editing {
        TextEditor(text: $text)
          .font(.body)
          .scrollContentBackground(.hidden)
          .padding(8)
          .background(Color(nsColor: .textBackgroundColor))
          .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
      } else {
        ScrollView {
          if text.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              Text("还没有工作集").font(.headline)
              Text("派任务时模型会写第一版；你也可以点「编辑」自己写。").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          } else {
            Text(text)
              .font(.body)
              .lineSpacing(3)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }

      if !error.isEmpty {
        Text(error).font(.caption).foregroundStyle(.red)
      }

      HStack(spacing: 10) {
        if editing {
          Button("保存为新版本") { save() }
            .buttonStyle(.borderedProminent)
          Button("取消") {
            text = saved
            editing = false
          }
        } else {
          Button("编辑") { editing = true }
        }
        Spacer()
        Text("数据库保存版本；导出才生成 CONTEXT.md")
          .font(.caption2)
          .foregroundStyle(.tertiary)
      }
    }
    .padding(20)
    .frame(minWidth: 640, minHeight: 500)
    .onAppear { reload() }
  }

  private var revisionLabel: String {
    revisions == 0 ? "还没有版本" : "第 " + String(revisions) + " 版"
  }

  private func reload() {
    text = model.context(for: task.id)
    saved = text
    revisions = model.contextRevisionCount(for: task.id)
  }

  private func save() {
    do {
      try model.saveContext(taskID: task.id, markdown: text)
      reload()
      editing = false
      error = ""
    } catch {
      self.error = String(describing: error)
    }
  }

  private func export() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "CONTEXT.md"
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      try? text.write(to: url, atomically: true, encoding: .utf8)
    }
  }
}

// MARK: - 任务页


struct TasksPage: View {
  @Bindable var model: WeiModel

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if model.tasks.isEmpty {
          empty("还没有任务。在对话里点「派任务」。")
        } else {
          ForEach(model.tasks.reversed()) { task in
            TaskCard(task: task, model: model)
          }
        }
      }
      .frame(maxWidth: 760, alignment: .leading)
      .padding(.horizontal, 24)
      .padding(.vertical, 20)
      .frame(maxWidth: .infinity, alignment: .top)
    }
  }

  private func empty(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("还没有任务").font(.title2.weight(.semibold))
      Text(text).font(.callout).foregroundStyle(.secondary)
    }
    .padding(.top, 40)
  }
}

// MARK: - 产出页

struct OutputsPage: View {
  @Bindable var model: WeiModel
  @State private var preview: OutputRecord?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if model.outputs.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("还没有产出").font(.title2.weight(.semibold))
            Text("任务完成时会把它写的 RESULT.md 提升为产出。").font(.callout).foregroundStyle(.secondary)
          }
          .padding(.top, 40)
        } else {
          ForEach(model.outputs) { output in
            Button {
              preview = output
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "doc.text")
                  .font(.title3)
                  .foregroundStyle(Wei.Palette.accent)
                  .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                  Text(output.title)
                    .font(.headline)
                    .lineLimit(1)
                  Text(output.path.split(separator: "/").last.map(String.init) ?? output.kind)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
              }
              .padding(14)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Color(nsColor: .controlBackgroundColor))
              .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
              .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(nsColor: .separatorColor)))
            }
            .buttonStyle(.plain)
          }
        }
      }
      .frame(maxWidth: 760, alignment: .leading)
      .padding(.horizontal, 24)
      .padding(.vertical, 20)
      .frame(maxWidth: .infinity, alignment: .top)
    }
    .sheet(item: $preview) { output in
      OutputPreview(model: model, output: output)
    }
  }
}

struct OutputPreview: View {
  let model: WeiModel
  let output: OutputRecord
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(output.title).font(.title2.weight(.semibold))
        Spacer()
        Button("在 Finder 中显示") { model.revealOutput(output) }
          .buttonStyle(.link)
        Button("关闭") { dismiss() }
      }
      Divider()
      ScrollView {
        Text(model.readOutput(output) ?? "读不到这个文件。")
          .font(.body)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(20)
    .frame(minWidth: 620, minHeight: 520)
  }
}

// MARK: - 设置页

struct SettingsPage: View {
  @Bindable var model: WeiModel
  @State private var endpoint = ""
  @State private var modelName = ""
  @State private var key = ""
  @State private var offline = false
  @State private var error = ""

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        field("服务地址", text: $endpoint)
        field("模型", text: $modelName)
        VStack(alignment: .leading, spacing: 6) {
          Text("API key").font(.caption).foregroundStyle(.secondary)
          SecureField("sk-…", text: $key)
            .textFieldStyle(.roundedBorder)
            .disabled(offline)
            .opacity(offline ? 0.4 : 1)
        }
        Toggle("示例模式（不发网络请求）", isOn: $offline)
          .toggleStyle(.switch)
        if !error.isEmpty {
          Text(error).font(.callout).foregroundStyle(.red)
        }
        HStack {
          Button("保存") {
            do {
              try model.updateSettings(endpoint: endpoint, model: modelName,
                                       key: key, offline: offline)
              error = ""
            } catch {
              self.error = String(describing: error)
            }
          }
          .buttonStyle(.borderedProminent)
          Button("打开工作台") { model.openDesk() }
            .buttonStyle(.link)
        }

        Divider().padding(.vertical, 6)
        VStack(alignment: .leading, spacing: 5) {
          Text("数据").font(.headline)
          Text("工作台：~/Documents/Wei").font(.caption).foregroundStyle(.secondary)
          Text("数据库与 key：~/Library/Application Support/Wei").font(.caption).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: 520, alignment: .leading)
      .padding(.horizontal, 24)
      .padding(.vertical, 22)
      .frame(maxWidth: .infinity, alignment: .top)
    }
    .onAppear {
      endpoint = model.settings.endpoint
      modelName = model.settings.model
      key = model.currentKey()
      offline = model.settings.offline
    }
  }

  private func field(_ label: String, text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      TextField("", text: text).textFieldStyle(.roundedBorder)
    }
  }
}

// MARK: - 首次设置

struct SetupView: View {
  @Bindable var model: WeiModel
  @State private var endpoint = OpenAICompatProvider.Config.defaultEndpoint
  @State private var modelName = OpenAICompatProvider.Config.defaultModel
  @State private var key = ""
  @State private var offline = false
  @State private var error = ""

  var body: some View {
    ZStack {
      Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
      VStack(spacing: 18) {
        Spacer()
        VStack(alignment: .leading, spacing: 15) {
          HStack(spacing: 10) {
            Image(nsImage: Wei.Icon.image(size: 28))
            Text("Wei").font(.title.weight(.semibold))
          }
          Text("先接上模型").font(.title2.weight(.semibold))
          Text("填一个 OpenAI 兼容的服务地址。也可以先用示例模式，不需要 key。")
            .font(.callout)
            .foregroundStyle(.secondary)

          field("服务地址", text: $endpoint)
          field("模型", text: $modelName)
          VStack(alignment: .leading, spacing: 6) {
            Text("API key").font(.caption).foregroundStyle(.secondary)
            SecureField("sk-…", text: $key)
              .textFieldStyle(.roundedBorder)
              .disabled(offline)
              .opacity(offline ? 0.4 : 1)
          }
          Toggle("先用示例模式（不发网络请求）", isOn: $offline)
            .toggleStyle(.switch)

          if !error.isEmpty {
            Text(error).font(.callout).foregroundStyle(.red)
          }

          Button("开始使用") {
            do {
              try model.completeSetup(endpoint: endpoint, model: modelName,
                                      key: key, offline: offline)
            } catch {
              self.error = String(describing: error)
            }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(24)
        .frame(maxWidth: 460, alignment: .leading)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(nsColor: .separatorColor)))
        Spacer()
        Text("key 存在本机一个 0600 文件里，不进钥匙串。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(32)
    }
  }

  private func field(_ label: String, text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      TextField("", text: text).textFieldStyle(.roundedBorder)
    }
  }
}
