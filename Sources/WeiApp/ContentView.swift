import AgentCore
import AppKit
import SwiftUI

struct ContentView: View {
  @ObservedObject var model: SessionModel
  @State private var apiKeyDraft = ""
  @State private var keyStatus = Credentials.sourceDescription
  @State private var permissiveKey = false

  var body: some View {
    HSplitView {
      transcript
        .frame(minWidth: 520)
      inspector
        .frame(minWidth: 280, idealWidth: 320, maxWidth: 420)
    }
    .safeAreaInset(edge: .bottom) { composer }
    .toolbar { toolbarItems }
  }

  // MARK: - 对话区

  private var transcript: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          if model.items.isEmpty {
            emptyState
          }
          ForEach(model.items) { item in
            TranscriptRow(item: item).id(item.id)
          }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
      }
      .onChange(of: model.items.count) { _, _ in
        if let last = model.items.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
      }
    }
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("没有对话").font(.title3.weight(.semibold))
      Text("写目标后回车。运行中再发消息 = 插话，不打断当前 step。")
        .foregroundStyle(.secondary)
      Text("离线模式用内置脚本跑通链路；填好 key 关掉离线即接真实模型。")
        .font(.callout)
        .foregroundStyle(.tertiary)
    }
    .padding(.vertical, 40)
  }

  // MARK: - 输入区

  private var composer: some View {
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        TextField(model.running ? "插话（下一轮生效）…" : "目标，例如：统计工作区里的 TODO 并写入 SUMMARY.md",
                  text: $model.composer)
          .textFieldStyle(.roundedBorder)
          .onSubmit { model.send() }
        Button(model.running ? "插话" : "执行") { model.send() }
          .keyboardShortcut(.return, modifiers: [])
          .disabled(model.composer.isEmpty && !model.running && model.lastGoal.isEmpty)
        if model.running {
          Button("取消") { model.cancel() }
            .tint(.red)
        }
      }
      HStack(spacing: 12) {
        Label(model.statusMessage, systemImage: model.running ? "circle.dotted" : "checkmark.circle")
          .font(.caption)
          .foregroundStyle(.secondary)
        if model.running { ProgressView().controlSize(.small) }
        Spacer()
        Text("轮次 \(model.turn) · 真执行 \(model.liveEffects) · 重放 \(model.replayedEffects)")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 10)
    .background(.bar)
  }

  // MARK: - 右侧检查器

  private var inspector: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        group("模型") {
          labeledField("Base URL（可含 /chat/completions）", text: $model.baseURL)
          labeledField("Model", text: $model.model)
          HStack {
            SecureField("API key（存 Keychain）", text: $apiKeyDraft)
              .textFieldStyle(.roundedBorder)
            Button("保存") { saveKey() }
              .disabled(apiKeyDraft.isEmpty)
          }
          Toggle("允许本机应用读取（重编译后不用重填 key）", isOn: $permissiveKey)
            .toggleStyle(.checkbox)
            .font(.caption)
          HStack {
            Button("测试连接") { model.testConnection() }
            if !model.connectionTest.isEmpty {
              Text(model.connectionTest).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
          }
          Text("当前来源：\(keyStatus)").font(.caption).foregroundStyle(.secondary)
          Toggle("离线模式（内置脚本，不发网络请求）", isOn: $model.offline)
            .toggleStyle(.switch)
        }

        group("工作区") {
          Text(model.workspacePath).font(.caption).textSelection(.enabled)
          HStack {
            Button("选择…") { chooseWorkspace() }
            Button("刷新 journal") { model.refreshJournal() }
          }
          labeledField("会话 ID", text: $model.sessionID)
          Button("载入该会话历史") { model.loadSession() }
        }

        group("journal（世界被改成什么）") {
          if model.journalEntries.isEmpty {
            Text("空").font(.caption).foregroundStyle(.secondary)
          }
          ForEach(Array(model.journalEntries.enumerated()), id: \.offset) { _, entry in
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                statusBadge(entry.status)
                Text(entry.kind).font(.caption.weight(.semibold))
              }
              Text(entry.outcome).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
          }
        }
      }
      .padding(14)
    }
  }

  @ToolbarContentBuilder
  private var toolbarItems: some ToolbarContent {
    ToolbarItem(placement: .navigation) {
      Text("Wei Agent").font(.headline)
    }
    ToolbarItem(placement: .primaryAction) {
      Text(model.offline ? "离线" : model.model)
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(model.offline ? Color.orange.opacity(0.2) : Color.green.opacity(0.2), in: Capsule())
    }
  }

  private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.subheadline.weight(.semibold))
      content()
    }
  }

  private func labeledField(_ label: String, text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      TextField(label, text: text).textFieldStyle(.roundedBorder)
    }
  }

  private func statusBadge(_ status: String) -> some View {
    let color: Color = switch status {
    case "resolved": .green
    case "denied": .red
    case "running": .orange
    default: .gray
    }
    return Text(status)
      .font(.caption2)
      .padding(.horizontal, 5)
      .padding(.vertical, 1)
      .background(color.opacity(0.18), in: Capsule())
  }

  private func saveKey() {
    do {
      try Credentials.save(apiKey: apiKeyDraft, permissive: permissiveKey)
      apiKeyDraft = ""
      keyStatus = Credentials.sourceDescription
      model.statusMessage = permissiveKey ? "已保存（本机应用可读）" : "已保存到 Keychain"
    } catch {
      keyStatus = "\(error)"
      model.statusMessage = "\(error)"
    }
  }

  private func chooseWorkspace() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url {
      model.workspacePath = url.path
    }
  }
}
