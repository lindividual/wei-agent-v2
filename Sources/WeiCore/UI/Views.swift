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
