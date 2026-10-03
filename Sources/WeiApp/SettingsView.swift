import AgentCore
import SwiftUI
import UniformTypeIdentifiers

/// 设置场景（⌘,）。用户平时不看这里，所以按「模型 / 工作区 / 改动范围 / 高级」分组，
/// 原始字段都收在最后一组里。
struct SettingsView: View {
  @Bindable var settings: AppSettings
  @Bindable var session: SessionModel

  @State private var keyDraft = ""
  @State private var saveNote: String?
  @State private var choosingWorkspace = false
  @State private var confirmingForget = false

  var body: some View {
    Form {
      modelSection
      workspaceSection
      accessSection
      advancedSection
    }
    .formStyle(.grouped)
    .frame(width: Metric.settingsWindow.width, height: Metric.settingsWindow.height)
    .fileImporter(isPresented: $choosingWorkspace, allowedContentTypes: [.folder]) { result in
      guard case let .success(url) = result else { return }
      settings.workspacePath = url.path
      session.refreshActions()
    }
    .confirmationDialog("移除 API key？", isPresented: $confirmingForget) {
      Button("移除", role: .destructive) {
        settings.forgetKey()
        saveNote = "已移除"
      }
      Button("保留", role: .cancel) {}
    } message: {
      Text("移除后要重新填入才能连接模型。")
    }
    .onAppear { settings.refreshKeyState() }
  }

  // MARK: - 模型

  private var modelSection: some View {
    Section("模型") {
      SettingRow("服务地址", help: "模型服务的网址，可以带 /chat/completions。") {
        TextField("https://api.deepseek.com", text: $settings.serviceAddress)
          .textFieldStyle(.roundedBorder)
          .labelsHidden()
          .frame(minWidth: Metric.fieldMin, idealWidth: Metric.fieldIdeal, maxWidth: Metric.fieldMax)
      }
      SettingRow("模型", help: "要调用的模型名。") {
        TextField("deepseek-chat", text: $settings.modelName)
          .textFieldStyle(.roundedBorder)
          .labelsHidden()
          .frame(minWidth: Metric.fieldMin, idealWidth: Metric.fieldIdeal, maxWidth: Metric.fieldMax)
      }

      VStack(alignment: .leading, spacing: Space.s) {
        HStack(spacing: Space.s) {
          SecureField("API key", text: $keyDraft)
            .textFieldStyle(.roundedBorder)
          Button("保存") { saveKey() }.disabled(keyDraft.isEmpty)
          if settings.keyState.isReady {
            Button("移除") { confirmingForget = true }
          }
        }
        keyStatus
        HStack(spacing: Space.s) {
          Button("测试连接") { session.testConnection() }
            .disabled(settings.offline)
          if !session.connectionTest.isEmpty {
            Text(session.connectionTest)
              .font(TypeScale.detail)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("key 存放位置").font(TypeScale.detail).foregroundStyle(.secondary)
        Text(settings.credentials.fileURL.path)
          .font(TypeScale.code)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Text("只有你的账户可读（0600），不会上传。环境变量 WEI_API_KEY 优先于这个文件。")
          .font(TypeScale.detail)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, Space.hairline)

      SettingRow("用示例模型运行",
                 help: "开启后不发网络请求，用内置脚本跑：适合先看看界面和流程。它会在工作区里生成一个 SUMMARY.md。") {
        Toggle("", isOn: $settings.offline).labelsHidden()
      }
    }
  }

  @ViewBuilder
  private var keyStatus: some View {
    if let saveNote {
      Text(saveNote).font(TypeScale.detail).foregroundStyle(.secondary)
    }
    switch settings.keyState {
    case .missing:
      Text("还没有 API key。填好保存后就能连接模型。")
        .font(TypeScale.detail).foregroundStyle(.secondary)
    case let .ready(source):
      Label("已保存：\(source)", systemImage: "checkmark.seal")
        .font(TypeScale.detail).foregroundStyle(.secondary)
    case let .unreadable(reason):
      Label(reason, systemImage: "exclamationmark.triangle")
        .font(TypeScale.detail).foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: - 工作区

  private var workspaceSection: some View {
    Section("工作区") {
      VStack(alignment: .leading, spacing: Space.s) {
        Text(settings.workspacePath.isEmpty ? "还没有选" : settings.workspacePath)
          .font(TypeScale.code)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Button("选择文件夹…") { choosingWorkspace = true }
      }
      .padding(.vertical, Space.hairline)
    }
  }

  // MARK: - 改动范围

  private var accessSection: some View {
    Section("改动范围") {
      Picker("允许 Wei 改到哪里", selection: accessBinding) {
        ForEach(AccessChoice.allCases) { choice in
          Text(choice.label).tag(choice)
        }
      }
      .pickerStyle(.radioGroup)

      Text(settings.access.help)
        .font(TypeScale.detail)
        .foregroundStyle(.secondary)

      SettingRow("允许联网", help: "开启后可以安装依赖、查文档。这项放宽会被记下来。") {
        Toggle("", isOn: networkBinding).labelsHidden()
      }
      if settings.access == .fullAccess || settings.allowNetwork {
        Label("当前的放宽会在改动记录里留下一条授权事件。",
              systemImage: "info.circle")
          .font(TypeScale.detail)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  // MARK: - 高级

  private var advancedSection: some View {
    Section("高级") {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("本会话的标识").font(TypeScale.detail).foregroundStyle(.secondary)
        Text(session.sessionID)
          .font(TypeScale.code)
          .textSelection(.enabled)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("运行数据位置").font(TypeScale.detail).foregroundStyle(.secondary)
        Text(settings.runtimeRoot.path)
          .font(TypeScale.code)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      Button("重新看一遍初次设置") { settings.restartOnboarding() }
    }
  }

  private var accessBinding: Binding<AccessChoice> {
    Binding(get: { settings.access }, set: { session.setAccess($0) })
  }

  private var networkBinding: Binding<Bool> {
    Binding(get: { settings.allowNetwork }, set: { session.setNetwork($0) })
  }

  private func saveKey() {
    do {
      try settings.saveKey(keyDraft)
      keyDraft = ""
      saveNote = "已保存到本机"
    } catch {
      saveNote = "\(error)"
    }
  }
}
