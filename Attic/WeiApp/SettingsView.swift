import AgentCore
import AgentHarness
import SwiftUI
import UniformTypeIdentifiers

/// 设置场景（⌘,）。
///
/// 布局是**左边一列分类、右边一页**（System Settings 的样子）。设置页「太长」的解法不是把字缩小，
/// 而是给它一个目录：一条 Form 滚到最后，读者要找的那一项永远在屏幕外。
///
/// 代价也说清楚：目录本身占宽度（约 170pt），所以窗口比原来宽（见 `Metric.settingsWindow`），
/// 右侧每一页因此比原来窄。分类都只有几个控件时，顶部标签页更省地方 —— 参考项目量过这笔账
/// （它最后选了偏好设置那种工具条标签）。这里选目录，是因为「运行上限」是一组**带说明的数字**，
/// 它比另外几页都长，值得有自己的一栏入口。
struct SettingsView: View {
  @Bindable var settings: AppSettings
  @Bindable var session: SessionModel

  @State private var keyDraft = ""
  @State private var saveNote: String?
  @State private var confirmingForget = false
  /// 正看哪一页。窗口会被系统留着（`Settings` 是一个 scene），所以回来时还是这一页。
  @State private var pane: Pane? = .model
  /// 三条上限的**文字草稿**。它们必须是文本而不是数字绑定：留空是一个有意义的状态
  /// （用户没意见），而数字绑定表达不了它 —— 空框和「0」在那里长得一模一样。
  /// 也要是 @State 而不是从设置现算：现算会在读者刚敲下「0」的那一帧把框清空。
  @State private var turnsDraft = ""
  @State private var costDraft = ""
  @State private var minutesDraft = ""
  @State private var limitsLoaded = false
  /// 这个工作目录里能看到的技能。**现算**：读者在终端里刚放进去一个，回到这里就该看到它。
  @State private var skills = SkillLibrary.empty
  /// MCP 服务器的一行行状态。同样现读配置 —— 这一页存在的理由之一就是「我刚改完配置文件」。
  @State private var serverStatuses: [MCPStatus] = []

  /// 设置页的分类。命名避开 `Section`：`SwiftUI.Section` 才是每一页真正画出来的东西，
  /// 同名嵌套类型会在这个文件里把 `Section(...)` 全部变成枚举。
  /// **没有「工作区」这一页。** 工作区是**多个**，而且它属于主窗口第一栏那份列表 ——
  /// 在设置里再放一个「当前工作区」的输入框，等于把同一件事做成两个入口：一个列出全部、
  /// 一个只显示一个，而且从这里改完还得回第一栏去看它有没有生效。要换工作区就在那一栏点。
  enum Pane: String, CaseIterable, Identifiable, Hashable {
    // 「技能」与「MCP 服务器」排在「运行上限」后面：它们回答的是同一个问题的两半 ——
    // 这个工作目录里的 Wei 能用到什么（技能是说明，MCP 是工具）。
    case model, access, limits, skills, mcp, advanced

    var id: String { rawValue }

    var title: String {
      switch self {
      case .model: return "模型"
      case .access: return "可改动的范围"
      case .limits: return "运行上限"
      case .skills: return "技能"
      case .mcp: return "MCP 服务器"
      case .advanced: return "高级"
      }
    }

    /// 侧栏图标只帮找，名字还是文字 —— 图标认不出来也不影响用（AGENTS.md §6）。
    var symbol: String {
      switch self {
      case .model: return "cpu"
      case .access: return "lock.shield"
      case .limits: return "gauge.with.dots.needle.33percent"
      case .skills: return "book.closed"
      case .mcp: return "server.rack"
      case .advanced: return "gearshape.2"
      }
    }
  }

  var body: some View {
    // **不用 NavigationSplitView。** 那个容器会在工具栏里放一个「收起/展开侧栏」的按钮，
    // 而设置窗口是固定尺寸的一页纸：目录收起来之后，没有任何入口回到别的页 ——
    // 一个按下去只会把自己锁在门外的按钮，不该存在。
    //
    // 「.toolbar(removing: .sidebarToggle)」试过：那是平台给这个容器开的口子，但按钮出不出
    // 由容器自己定，撤不干净。所以这一栏自己摆：固定宽度的列表 + 一条分隔线 + 内容。
    // 窗口本来就是固定尺寸的，两边都不需要「谁让谁」的逻辑。
    HStack(spacing: 0) {
      List(selection: $pane) {
        ForEach(Pane.allCases) { item in
          Label(item.title, systemImage: item.symbol).tag(item)
        }
      }
      .listStyle(.sidebar)
      .frame(width: Metric.settingsSidebar)
      Divider()
      Form { content }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity)
    }
    .frame(width: Metric.settingsWindow.width, height: Metric.settingsWindow.height)
    .confirmationDialog("移除 API key？", isPresented: $confirmingForget) {
      Button("移除", role: .destructive) {
        settings.forgetKey()
        saveNote = "已移除"
      }
      Button("保留", role: .cancel) {}
    } message: {
      Text("移除后要重新填入才能连接模型。")
    }
    .onAppear {
      settings.refreshKeyState()
      reloadSkills()
      reloadServers()
    }
  }

  @ViewBuilder
  private var content: some View {
    switch pane ?? .model {
    case .model: modelPane
    case .access: accessPane
    case .limits: limitsPane
    case .skills: skillsPane
    case .mcp: mcpPane
    case .advanced: advancedPane
    }
  }

  // MARK: - 模型

  private var modelPane: some View {
    Section {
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

      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          SecureField("API key", text: $keyDraft)
            .textFieldStyle(.roundedBorder)
          Button("保存") { saveKey() }.disabled(keyDraft.isEmpty)
          if settings.keyState.isReady {
            Button("移除") { confirmingForget = true }
          }
        }
        keyStatus
        HStack(spacing: 8) {
          Button("测试连接") { session.testConnection() }
            .disabled(settings.offline)
          if !session.connectionTest.isEmpty {
            Text(session.connectionTest)
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      VStack(alignment: .leading, spacing: 4) {
        Text("key 存放位置").font(.callout).foregroundStyle(.secondary)
        Text(settings.credentials.fileURL.path)
          .font(.system(.body, design: .monospaced))
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Text("只有你的账户可读（0600），不会上传。环境变量 WEI_API_KEY 优先于这个文件。")
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, 2)

      SettingRow("用示例模型运行",
                 help: "开启后不发网络请求，用内置脚本跑：适合先看看界面和流程。它会在工作区里生成一个 SUMMARY.md。") {
        Toggle("", isOn: $settings.offline).labelsHidden()
      }
    } footer: {
      Text("换模型之后，运行上限那一页的单价会跟着换 —— 认不出来的模型没有单价，花费上限就不生效。")
    }
  }

  @ViewBuilder
  private var keyStatus: some View {
    if let saveNote {
      Text(saveNote).font(.callout).foregroundStyle(.secondary)
    }
    switch settings.keyState {
    case .missing:
      Text("还没有 API key。填好保存后就能连接模型。")
        .font(.callout).foregroundStyle(.secondary)
    case let .ready(source):
      Label("已保存：\(source)", systemImage: "checkmark.seal")
        .font(.callout).foregroundStyle(.secondary)
    case let .unreadable(reason):
      Label(reason, systemImage: "exclamationmark.triangle")
        .font(.callout).foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: - 可改动的范围

  private var accessPane: some View {
    Group {
      Section {
        Picker("允许 Wei 改到哪里", selection: accessBinding) {
          ForEach(AccessChoice.allCases) { choice in
            Text(choice.label).tag(choice)
          }
        }
        .pickerStyle(.radioGroup)
        Text(settings.access.help)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      } header: {
        Text("能改到哪里")
      }
      Section {
        SettingRow("允许联网", help: "开启后可以安装依赖、查文档。这项放宽会被记下来。") {
          Toggle("", isOn: networkBinding).labelsHidden()
        }
        if settings.access == .fullAccess || settings.allowNetwork {
          Label("当前的放宽会在改动记录里留下一条授权事件。",
                systemImage: "info.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      } header: {
        Text("联网")
      }
    }
  }

  // MARK: - 运行上限

  /// 三条上限各自是**一次运行的保险**。
  ///
  /// 为什么要有三条：它们挡住的失控不一样 —— 轮次挡「原地打转」，花费挡「一次请求就很贵」，
  /// 用时挡「不调模型也不花钱、但让人一直等」。任何一条到顶，这次运行就停。
  private var limitsPane: some View {
    Group {
      Section {
        limitRow("最多轮次", unit: "轮", value: $turnsDraft,
                 placeholder: "\(SessionLimits.defaultTurns)",
                 help: "一轮是一次模型调用。跑满就停，再发一条消息可以接着做。")
        limitRow("最多花费", unit: "美元", value: $costDraft,
                 placeholder: costPlaceholder,
                 help: "按下面的单价估算，估算会略高于实际账单。到顶就停。")
        limitRow("最长用时", unit: "分钟", value: $minutesDraft,
                 placeholder: "\(SessionLimits.defaultSeconds / 60)",
                 help: "从发出目标算起，包含等你确认权限的时间。到点就停。")
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(limitsSummary)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 12)
          Button("恢复默认值") { settings.resetLimits() }
        }
      } header: {
        Text("一次运行的上限")
      } footer: {
        Text("三条一定生效，没有关掉它们的开关：留空或填 0 就用默认值。"
             + "任意一条到顶，这次运行就停，并说明是哪一条。"
             + "改完对下一次运行生效：正在跑的那一次不会中途变松。")
      }
      pricingSection
    }
    // 草稿只在第一次显示这一页时读一次：之后再读会把读者正在敲的字冲掉。
    .onAppear { loadLimitDrafts() }
    // 每敲一个字就写回设置。上限只影响下一次运行，所以不存在「半成品被用上」的问题；
    // 而一个显式的「应用」按钮会让「我改了但它没生效」变成一种可能的误会。
    .onChange(of: [turnsDraft, costDraft, minutesDraft]) { _, _ in applyLimitDrafts() }
  }

  private var pricingSection: some View {
    Section {
      priceRow("输入", value: $settings.priceInput, help: "没命中缓存的那部分。")
      priceRow("缓存命中", value: $settings.priceCachedInput, help: "命中前缀缓存的那部分，通常便宜一个数量级。")
      priceRow("输出", value: $settings.priceOutput, help: "模型写出来的部分，含思考。")
      HStack(spacing: 8) {
        Text("现在按「\(settings.pricingSource)」算。")
          .font(.callout).foregroundStyle(.secondary)
        Spacer(minLength: 12)
        Link("核对官方价目表",
             destination: URL(string: "https://api-docs.deepseek.com/quick_start/pricing")!)
          .font(.callout)
      }
      // 花费上限一定开着，所以「这个模型没有单价」必须说出来 —— 否则读者以为自己在被保护。
      if settings.pricing == nil {
        Label("这个模型没有单价：花费上限不会生效。填上任意一项单价后生效。",
              systemImage: "exclamationmark.triangle")
          .font(.callout)
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
    } header: {
      Text("模型单价")
    } footer: {
      Text("单位是美元 / 百万 token。三项都留 0 就用内置价目表；填了任意一项，就整份按你填的算。")
    }
  }

  /// 一条上限：数字 + 单位，下面一行说清「到顶会怎样」。
  ///
  /// **没有开关**：上限一定在，用户能选的只有「填多大」和「不说」。
  /// 灰字占位符就是默认值 —— 空框因此不会读成「没有上限」，而是「按默认的来」。
  private func limitRow(_ title: String, unit: String, value: Binding<String>,
                        placeholder: String, help: String) -> some View {
    SettingRow(title, help: help) {
      HStack(spacing: 6) {
        TextField(placeholder, text: value)
          .textFieldStyle(.roundedBorder)
          .labelsHidden()
          .multilineTextAlignment(.trailing)
          .frame(width: 78)
          .accessibilityLabel(title)
          .accessibilityHint("留空就用默认的 \(placeholder)")
        Text(unit).foregroundStyle(.secondary)
      }
    }
  }

  private func priceRow(_ title: String, value: Binding<Double>, help: String) -> some View {
    SettingRow(title, help: help) {
      HStack(spacing: 6) {
        TextField("", value: value, format: .number.precision(.fractionLength(0...4)))
          .textFieldStyle(.roundedBorder)
          .labelsHidden()
          .multilineTextAlignment(.trailing)
          .frame(width: 78)
          .accessibilityLabel(title)
        Text("美元 / 百万 token").font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  /// 三个框里可能有空的 —— 这一行把**真正在用的**三个数拼出来。
  ///
  /// 「留空 = 默认」这件事不能让读者自己在脑子里补一遍，尤其是他已经忘了自己留过空的时候。
  private var limitsSummary: String {
    let limits = settings.limits
    var blanks = 0
    if settings.limitTurns <= 0 { blanks += 1 }
    if settings.limitCostUSD <= 0 { blanks += 1 }
    if settings.limitMinutes <= 0 { blanks += 1 }
    let inForce = ["\(limits.maxTurns) 轮", ModelPricing.usdText(limits.maxCostUSD),
                   TurnLoop.durationText(limits.maxSeconds)].joined(separator: " · ")
    let suffix = blanks == 0 ? ""
      : (blanks == 3 ? "（三项都是默认值）" : "（留空的 \(blanks) 项用默认值）")
    return "在用的上限：" + inForce + suffix
  }

  /// 默认值在灰字里长什么样。它必须和 `SessionLimits.builtIn` 是同一个数，所以现算。
  private var costPlaceholder: String { trimmedNumber(SessionLimits.defaultCostUSD) }

  /// 小数只在需要时才写出来：1 → "1"，0.05 → "0.05"。
  /// 末尾补零会让框里的数和读者记得的自己填过的数看起来不一样。
  private func trimmedNumber(_ value: Double) -> String {
    value == value.rounded() ? String(Int(value)) : String(value)
  }

  /// 第一次显示这一页时，把设置里已经有的值搬进草稿。空的就是空着（用默认值）。
  private func loadLimitDrafts() {
    guard !limitsLoaded else { return }
    turnsDraft = settings.limitTurns > 0 ? String(settings.limitTurns) : ""
    costDraft = settings.limitCostUSD > 0 ? trimmedNumber(settings.limitCostUSD) : ""
    minutesDraft = settings.limitMinutes > 0 ? String(settings.limitMinutes) : ""
    limitsLoaded = true
  }

  /// 草稿写回设置。**空、0、写不成数，三者同义：用户没说 → 用默认值。**
  /// 这也是「上限没有关掉这个状态」在代码里的样子：最松的输入落在默认值上，不是落在无限上。
  private func applyLimitDrafts() {
    settings.limitTurns = max(0, Int(turnsDraft.trimmingCharacters(in: .whitespaces)) ?? 0)
    settings.limitCostUSD = max(0, Double(costDraft.trimmingCharacters(in: .whitespaces)) ?? 0)
    settings.limitMinutes = max(0, Int(minutesDraft.trimmingCharacters(in: .whitespaces)) ?? 0)
  }

  // MARK: - 技能

  /// 技能这一页。
  ///
  /// 它是**只读**的：技能是磁盘上的文件，读者用写代码的那套工具写它们。这里能做的是告诉他
  /// 这个工作目录里现在有什么、是从哪个文件读出来的、以及怎么点名用其中一个。
  /// 一个「在设置里新建技能」的按钮会很诱人，但那会把这个 App 变成一个编辑器 ——
  /// 而技能的作者工作流本来就在别处（终端、编辑器、版本控制）。
  private var skillsPane: some View {
    Group {
      Section {
        if skills.listing.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            Text("这个工作目录里还没有技能。")
            Text("把技能放在 ~/.wei/skills/<名字>/SKILL.md，或工作区里的 .wei/skills/<名字>/SKILL.md。")
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        } else {
          ForEach(skills.listing, id: \.name) { skill in
            VStack(alignment: .leading, spacing: 2) {
              Text(skill.name).font(.headline)
              Text(skill.description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
              Text(skill.path)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
          }
        }
      } header: {
        Text("这个工作区能用的技能")
      } footer: {
        Text("技能是一份按需读的说明书：模型平时只看到名字与一行说明，任务对得上时才读正文。"
             + "在对话里输入 /skill:<名字> 点名用其中一个，输入 /skill 看全部。")
      }
      Section {
        Button("重新扫描") { reloadSkills() }
      }
    }
  }

  // MARK: - MCP 服务器

  /// MCP 这一页。
  ///
  /// 配置本身**不在这里编辑**：它是工作区里的 .mcp.json 或 ~/.wei/mcp.json —— 一份读者已经会写、
  /// 也常常和别的工具共用的文件。这一页回答的是另外两件事：他写了什么、现在能不能用。
  /// 开关是这一页自己的：关掉一台是在说「这段时间别用它」，而不是在改那台服务器是什么。
  private var mcpPane: some View {
    Group {
      Section {
        if serverStatuses.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            Text("这个工作目录里还没有配置 MCP 服务器。")
            Text("在工作区根目录放一个 .mcp.json，或写 ~/.wei/mcp.json，"
                 + "例如 {\"mcpServers\":{\"名字\":{\"command\":\"npx\",\"args\":[\"-y\",\"某个服务器包\"]}}}")
              .font(.system(.caption, design: .monospaced))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        } else {
          ForEach(serverStatuses, id: \.name) { status in
            SettingRow(status.name, help: serverHelp(status)) {
              Toggle("", isOn: serverBinding(status))
                .labelsHidden()
                .accessibilityLabel("\(status.name)\(status.enabled ? "已开启" : "已关闭")")
            }
          }
        }
      } header: {
        Text("这个工作区能用的服务器")
      } footer: {
        Text("MCP 服务器给 Wei 更多工具。它们是你自己配置的本机程序：这一页只列出配置里有什么、"
             + "现在能不能连上。关掉的服务器不会被启动。")
      }
      Section {
        Button("重新读取配置") { reloadServers() }
      }
    }
  }

  /// 一台服务器那一行的说明。顺序就是读者问的顺序：怎么连的 → 是干什么的 → 有什么 →
  /// 开着吗 → 没起来是为什么。
  private func serverHelp(_ status: MCPStatus) -> String {
    var bits: [String] = []
    if !status.transport.isEmpty { bits.append(status.transport) }
    if !status.summary.isEmpty { bits.append(status.summary) }
    if status.toolCount > 0 { bits.append("\(status.toolCount) 个工具") }
    if !status.enabled { bits.append("已关闭，下一次运行不会启动它") }
    if !status.note.isEmpty { bits.append(status.note) }
    return bits.joined(separator: " · ")
  }

  private func serverBinding(_ status: MCPStatus) -> Binding<Bool> {
    Binding(get: { settings.isServerEnabled(status.name) },
            set: { enabled in
              settings.setServer(status.name, enabled: enabled)
              reloadServers()
            })
  }

  /// 现读一次技能。**按需而不是缓存**：这一页正好是读者会在编辑器与这个窗口之间来回的那一页。
  private func reloadSkills() {
    skills = session.skillsHere()
  }

  private func reloadServers() {
    let cwd = session.workspacePath(for: session.sessionID)
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let entries = MCPConfig.read(cwd: cwd, home: home)
    // 「起着吗」只有正在跑的那条会话知道 —— 服务器是它起的，也随它结束。
    serverStatuses = MCPHub.statuses(entries: entries,
                                     disabled: settings.disabledServers,
                                     live: session.liveMCPHub)
  }

  // MARK: - 高级

  private var advancedPane: some View {
    Section {
      VStack(alignment: .leading, spacing: 4) {
        Text("本会话的标识").font(.callout).foregroundStyle(.secondary)
        Text(session.sessionID)
          .font(.system(.body, design: .monospaced))
          .textSelection(.enabled)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text("运行数据位置").font(.callout).foregroundStyle(.secondary)
        Text(settings.runtimeRoot.path)
          .font(.system(.body, design: .monospaced))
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
