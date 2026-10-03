import AgentCore
import SwiftUI
import UniformTypeIdentifiers

/// 首次使用的向导：一屏只解决一个问题。
/// 步骤推进与放行条件都在 `OnboardingFlow` 里，这里只负责画出来。
///
/// 结构就是三段：顶部步骤指示、中间滚动的内容、底部操作条。限宽只用一个
/// `containerRelativeFrame`，不叠第二层 frame。
struct OnboardingView: View {
  let settings: AppSettings
  let onFinish: () -> Void

  @State private var flow = OnboardingFlow()
  @State private var choosingFolder = false
  @State private var testing = false
  @State private var testResult: String?
  @State private var errorText: String?

  var body: some View {
    VStack(spacing: 0) {
      stepIndicator.padding(.top, Space.xl)

      ScrollView {
        stepBody
          .padding(.horizontal, Space.xxl)
          .padding(.vertical, Space.xl)
          .containerRelativeFrame(.horizontal) { width, _ in Metric.formMeasure }
      }

      Divider()
      footer
    }
    .frame(minWidth: 640, minHeight: 560)
    .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
      switch result {
      case let .success(url): flow.selectWorkspace(url)
      case let .failure(error): errorText = "打不开这个文件夹：\(error.localizedDescription)"
      }
    }
    .onAppear {
      flow.serviceAddress = settings.serviceAddress
      flow.modelName = settings.modelName
      flow.hasAPIKey = settings.keyState.isReady
    }
  }

  // MARK: - 顶部步骤

  private var stepIndicator: some View {
    let steps = flow.visibleSteps
    let current = steps.firstIndex(of: flow.step) ?? 0
    return HStack(spacing: Space.xs) {
      ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
        HStack(spacing: Space.xs) {
          Image(systemName: index < current ? "checkmark.circle.fill"
                : index == current ? "circle.inset.filled" : "circle")
            .foregroundStyle(index <= current ? Color.accentColor : Color.secondary)
          Text(Self.name(of: step))
            .font(TypeScale.detail)
            .foregroundStyle(index == current ? .primary : .secondary)
        }
        if index < steps.count - 1 {
          Rectangle().fill(.quaternary).frame(width: Space.l, height: 1)
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("第 \(current + 1) 步，共 \(steps.count) 步：\(Self.name(of: flow.step))")
  }

  private static func name(of step: OnboardingFlow.Step) -> String {
    switch step {
    case .welcome: return "开始"
    case .folder: return "工作区"
    case .model: return "模型"
    case .permissions: return "改动范围"
    case .ready: return "可以开始"
    }
  }

  // MARK: - 每一步

  @ViewBuilder
  private var stepBody: some View {
    switch flow.step {
    case .welcome: welcome
    case .folder: folder
    case .model: model
    case .permissions: permissions
    case .ready: ready
    }
  }

  private var welcome: some View {
    StepLayout(title: "在你的文件夹里干活",
               detail: "Wei 只在你指定的文件夹里读写文件。要动这个范围之外的东西，或者要联网，它都会先来问你。") {
      Button("没有 API key？先用示例项目试用") { startSampleTrial() }
        .buttonStyle(.link)
        .accessibilityHint("在临时目录生成一个小项目，用内置的示例模型跑一次")
    }
  }

  private var folder: some View {
    StepLayout(title: "选一个文件夹",
               detail: "这个文件夹就是工作区：Wei 只在这里读写文件。以后随时可以换。") {
      VStack(alignment: .leading, spacing: Space.s) {
        Button("选择文件夹…") { choosingFolder = true }
        Text(flow.workspacePath ?? "还没选文件夹")
          .font(TypeScale.code)
          .foregroundStyle(flow.workspacePath == nil ? .secondary : .primary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var model: some View {
    StepLayout(title: "连接模型",
               detail: "Wei 自己不会写代码：它把你的目标和文件夹内容交给模型，再照着模型的要求动手。填一个可用的模型服务就行。") {
      VStack(alignment: .leading, spacing: Space.m) {
        SettingRow("服务地址", help: "模型服务的网址，可以带 /chat/completions。") {
          TextField(OpenAICompatProvider.Config.defaultEndpoint, text: $flow.serviceAddress)
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .frame(minWidth: Metric.fieldMin, idealWidth: Metric.fieldIdeal, maxWidth: Metric.fieldMax)
        }
        SettingRow("模型", help: "要调用的模型名。") {
          TextField(OpenAICompatProvider.Config.defaultModel, text: $flow.modelName)
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .frame(minWidth: Metric.fieldMin, idealWidth: Metric.fieldIdeal, maxWidth: Metric.fieldMax)
        }
        SettingRow("API key", help: "存在本机一个只有你的账户可读的文件里，不会上传。") {
          SecureField("必填", text: $flow.pendingKey)
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .frame(minWidth: Metric.fieldMin, idealWidth: Metric.fieldIdeal, maxWidth: Metric.fieldMax)
        }

        HStack(spacing: Space.s) {
          Button("测试连接") { testConnection() }
            .disabled(testing || !flow.isServiceAddressValid)
          if testing { ProgressView().controlSize(.small) }
          if let testResult {
            Text(testResult)
              .font(TypeScale.detail)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }

        if case let .ready(source) = settings.keyState {
          Label("已经有一个可用的 key：\(source)", systemImage: "checkmark.seal")
            .font(TypeScale.detail)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private var permissions: some View {
    StepLayout(title: "改动范围",
               detail: flow.destination.usesOfflineDemo
                 ? "示例项目需要能在自己的目录里写文件，已经帮你选好「可改工作区」。"
                 : "默认只在工作区里读写文件，不联网。越出范围的申请会先弹给你确认。") {
      VStack(alignment: .leading, spacing: Space.m) {
        Label("可改工作区", systemImage: "checkmark.shield")
          .font(TypeScale.cardTitle)
        Text("只在这个文件夹里读写，别处不动。这是推荐设置。")
          .font(TypeScale.detail)
          .foregroundStyle(.secondary)

        SettingRow("允许联网", help: "开启后，agent 可以安装依赖、查文档。仅本次设置有效。") {
          Toggle("", isOn: $flow.allowsNetwork).labelsHidden()
        }

        DisclosureGroup("更多选项") {
          SettingRow("允许改动工作区之外的文件",
                     help: "开启后命令不再局限于这个文件夹，可以改动这台机器上任意位置的文件。这项放宽会被记下来。") {
            Toggle("", isOn: $flow.allowsFullAccess).labelsHidden()
          }
          .padding(.top, Space.xs)
        }
      }
    }
  }

  private var ready: some View {
    StepLayout(title: "可以开始了", detail: "随时可以在设置里改这些。") {
      VStack(alignment: .leading, spacing: Space.s) {
        summaryRow("工作区", flow.workspacePath ?? "还没选")
        summaryRow("模型", flow.destination.usesOfflineDemo
                   ? "示例模型（离线，不发网络请求）"
                   : "\(flow.modelName) · \(flow.serviceAddress)")
        summaryRow("改动范围", flow.allowsFullAccess ? "完全访问" : "可改工作区")
        summaryRow("联网", flow.allowsNetwork ? "允许" : "不允许")
      }
    }
  }

  private func summaryRow(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
      Text(label).font(TypeScale.callout).foregroundStyle(.secondary).frame(width: Metric.formLabelColumn, alignment: .leading)
      Text(value).font(TypeScale.callout).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
  }

  // MARK: - 底部

  private var footer: some View {
    HStack(spacing: Space.m) {
      if flow.canGoBack {
        Button("上一步") { flow.goBack() }
          .keyboardShortcut(.cancelAction)
      }
      if let errorText {
        Label(errorText, systemImage: "exclamationmark.triangle")
          .font(TypeScale.detail)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      if let hint = flow.blockingHint {
        Text(hint).font(TypeScale.detail).foregroundStyle(.secondary)
      }
      Button(flow.step == .ready ? "开始使用" : "继续") { commit() }
        .buttonStyle(.glassProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!flow.canAdvance)
    }
    .padding(.horizontal, Space.xxl)
    .padding(.vertical, Space.l)
    .background(.bar)
  }

  private func commit() {
    errorText = nil
    // 模型这一步要先把 key 存进文件，存不进去就不放行 —— 否则用户会以为配好了。
    if flow.step == .model {
      do {
        try settings.saveKey(flow.pendingKey)
        flow.pendingKey = ""
        flow.hasAPIKey = settings.keyState.isReady
      } catch {
        errorText = "\(error)"
        return
      }
    }
    if flow.step == .ready {
      settings.applyOnboarding(flow)
      onFinish()
      return
    }
    flow.advance()
  }

  private func startSampleTrial() {
    errorText = nil
    do {
      flow.chooseSample(at: try SampleProject.create())
      flow.advance()
    } catch {
      errorText = "生成示例项目失败：\(error)"
    }
  }

  private func testConnection() {
    testing = true
    testResult = nil
    let address = flow.serviceAddress
    let modelName = flow.modelName
    let draft = flow.pendingKey.trimmingCharacters(in: .whitespacesAndNewlines)
    // 已存的 key 在主线程先取好：detached 任务不该去碰主线程隔离的设置
    let storedKey = (try? settings.credentials.resolve()) ?? nil
    Task.detached(priority: .userInitiated) {
      let outcome: String
      do {
        let key = draft.isEmpty ? storedKey : draft
        guard let key, !key.isEmpty else { throw SessionError.missingAPIKey }
        guard let endpoint = OpenAICompatProvider.Config.endpoint(from: address) else {
          throw SessionError.badEndpoint(address)
        }
        let provider = OpenAICompatProvider(config: .init(endpoint: endpoint, apiKey: key, model: modelName),
                                            tools: [])
        let reply = try provider.complete(messages: [.user("只回复两个字：收到")], onTextDelta: { _ in })
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        outcome = text.isEmpty ? "连接上了，但模型没有返回文本" : "连接成功，模型回复「\(text.prefix(20))」"
      } catch {
        outcome = "连接失败：\(error)"
      }
      await MainActor.run {
        testing = false
        testResult = outcome
      }
    }
  }
}

/// 一步的排版：标题、说明、然后是控件。说明允许换行，不截断。
private struct StepLayout<Content: View>: View {
  private let title: String
  private let detail: String
  private let content: Content

  init(title: String, detail: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.detail = detail
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.l) {
      // 标题和它的说明是一对，贴紧；说明与下面的控件拉开一档
      VStack(alignment: .leading, spacing: Space.s) {
        Text(title).font(TypeScale.pageTitle)
        Text(detail)
          .font(TypeScale.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      content
    }
  }
}
