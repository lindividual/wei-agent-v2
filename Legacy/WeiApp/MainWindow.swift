import AgentCore
import AgentHarness
import SwiftUI
import UniformTypeIdentifiers
import WeiDesign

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

/// 主窗口：三栏 —— 工作区 / 会话 / 工作区里的内容（对话、改动、步骤）。
///
/// 分栏方式和备忘录一致：容器 → 条目 → 正文。第一栏是 Wei 干活的那个文件夹，
/// 第二栏是它的会话，第三栏是选中的那条会话。
///
/// 布局上的硬规矩 —— 每一条都是踩出来的：
/// - ~~不用 `NavigationSplitView`~~ —— **这条已经作废，别再照它做。**
///   当年崩在 "more Update Constraints in Window passes…"，原因是在同一个窗口里**切换两套根视图**
///   （向导 ↔ 主窗口），不是分栏容器本身。换回 `NavigationSplitView` 后实测：启动稳定、8 秒存活、
///   0 约束报错。而且窗口标题的归属、工具栏透明、侧栏收放都是它给的 —— `HSplitView` 给不了。
/// - **分栏数量固定。** 三栏始终都在，不在运行中增减面板 —— 那等于运行中插入/删除一个容器，
///   同一类问题。所以「改动」「步骤」在第三栏里切换，不做第四个可开关的栏。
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
  /// 「唯一候选」的重接建议。非 nil 时弹确认框。
  @State private var relinkOffer: SessionModel.RelinkOffer?

  var body: some View {
    // 三栏用平台自己的分栏容器，而不是 `HSplitView`。
    //
    // 我们当年在注释里记过「`NavigationSplitView` 会崩在 more Update Constraints」。
    // 那次崩溃的原因是**在同一个窗口里切换两套完全不同的根视图**（向导 ↔ 主窗口），
    // 而不是分栏容器本身 —— 已实测：现在这种用法启动稳定，无约束报错。
    //
    // 换过来的意义不只是「用它更正规」：窗口标题的归属、工具栏的透明、侧栏的收放
    // 都是这个容器给的。三栏里**标题由中间那一栏赢得**，详述栏的 `navigationTitle` 会被忽略。
    NavigationSplitView {
      WorkspaceSidebar(settings: settings, session: session,
                       onAdd: { choosingWorkspace = true },
                       onOpenSettings: { openSettings() })
        .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 300)
        .navigationTitle("工作区")
    } content: {
      SessionSidebar(session: session, title: sessionListTitle, subtitle: sessionListSubtitle,
                     onDelete: { pendingDeletion = $0 })
        .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 460)
        // 标题栏说的是**这一栏在列什么**（哪个项目、有多少条），而不是正在读的那条会话：
        // 一个窗口只有一个标题，而这一栏是那个列表。
        .navigationTitle(sessionListTitle)
        .navigationSubtitle(sessionListSubtitle)
    } detail: {
      workspace
        .frame(minWidth: 420, minHeight: 320)
    }
    // 工具栏透明，透出来的是页面本身。有自己底色的工具栏是横跨三栏的一条带子，
    // 而一条横跨三栏的带子会让三栏读成**一个**区域 —— 实测参考项目与备忘录差一档灰（254 对 255）。
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .frame(minWidth: 900, minHeight: 560)
    // 窗口标题回答「在哪个项目里、有多少条会话」，会话名归**对话栏自己的标题** ——
    // 两处都写会话名的话，同一个名字在一屏上出现两次，而项目名一次都不出现。
    // 参考的三栏也是这个分工（它的窗口标题是「项目名 + 计数」）。
    // 标题归 content 栏（见上），这里不再声明
    .toolbar { toolbar }
    .fileImporter(isPresented: $choosingWorkspace, allowedContentTypes: [.folder]) { result in
      guard case let .success(url) = result else { return }
      // **「添加」是唯一会把工作区排到最前的动作**：读者刚亲手挑了这个文件夹，
      // 它在最上面是他能立刻看到自己刚才做了什么。选一个已有的工作区不重排（见 AppSettings）。
      settings.addWorkspace(url.path)
      session.browse(url.path)
      session.refreshSessions()
      // 读者刚挑完文件夹，正是他知道新路径的时刻；而**只有唯一候选才问** ——
      // 有多个就不猜：猜错是把两段历史混在一起，那比多问一句严重得多。
      relinkOffer = session.relinkOffer(forAdding: url.path)
    }
    // 「唯一候选」的那一句问话。它出现在读者刚做完的动作里，不是凭空打断；
    .alert("把「\(relinkOffer?.oldName ?? "")」的会话接过来？", isPresented: offerPresented,
           presenting: relinkOffer) { offer in
      Button("接过来") {
        session.relink(offer.old, to: offer.new)
        relinkOffer = nil
      }
      Button("不接过来", role: .cancel) { relinkOffer = nil }
    } message: { offer in
      Text("它原来的文件夹不在了。接过来之后，这 \(offer.count) 条会话归到「\(offer.newName)」下；随时可以取消。")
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
    // 工具栏是**从左往右排**的：中栏那一项标题多大，后面这一组就从哪里开始。标题被截短之后，
    // 这一组会悬在窗口中间（实测：尾部空出两百多点）。要它留在尾部，就得在两者之间放一个可伸缩的空隙。
    ToolbarSpacer(.flexible, placement: .primaryAction)
    // **不再放在 `.principal`。** 那是窗口正中的位置，而三栏里窗口标题是**中间栏赢得的** ——
    // 一个居中的分段控件会把标题挤走（参考实测：标题从 x=230…864 缩到 397…557）。
    // 挪到窗口尾部，和「新建会话」同一条边。
    ToolbarItem(placement: .primaryAction) {
      Picker("视图", selection: $tab) {
        ForEach(WorkspaceTab.allCases) { tab in
          Text(tab.label).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .help("在对话、改动、步骤之间切换")
    }
    // 「更多」是一条**菜单**，不是四个并排的按钮：新建会话、Fork、Pin、删除是四件不同重量的事，
    // 其中还有一件是破坏性的。摊成四个图标，删除就和新建一样容易点到；收进菜单，
    // 每条都带着自己的字，读者不必猜图标是什么意思。
    ToolbarItem(placement: .primaryAction) {
      Menu {
        Button { session.newSession() } label: {
          Label("新建会话", systemImage: "square.and.pencil")
        }
        // 这条会话自己在跑，也可以另开一条：新会话是空的，不欠谁什么。
        // Fork 要有一条已经落盘的会话才谈得上：空会话复制出来就是另一条空会话。
        Button { session.fork() } label: {
          Label("Fork", systemImage: "arrow.triangle.branch")
        }
        // 跑着的会话复制不了：它的日志正被追加，复制到的是半截（见 SessionIndex.fork）。
        .disabled(session.running || session.currentSummary == nil)
        Button { session.togglePin() } label: {
          Label(session.isPinned ? "取消 Pin" : "Pin",
                systemImage: session.isPinned ? "pin.slash" : "pin")
        }
        .disabled(session.currentSummary == nil)
        Divider()
        Button(role: .destructive) {
          if let summary = session.currentSummary { pendingDeletion = summary }
        } label: {
          Label("删除会话", systemImage: "trash")
        }
        .disabled(session.running || session.currentSummary == nil)
      } label: {
        Label("更多", systemImage: "ellipsis.circle")
      }
      .help("更多会话操作")
      .accessibilityLabel("更多")
    }
    // 设置已经移到工作区栏自己的工具条里（见 `WorkspaceSidebar`）
  }

  /// 正在读的那条会话的标题：会话名一行，模型与工作区一行。
  ///
  /// 宽度给的是**区间**而不是定值：它是工具栏里一个可以被压缩的项 —— 窄了就让位给旁边那几个
  /// 控件，谁的空间不够谁自己省略（两行都限一行 + 尾部省略），而不是把别人挤出去。
  private var conversationTitleBar: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(session.title)
        .font(.headline)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(session.title)
      Text("\(settings.modelName) · \(conversationWorkspaceName)")
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(settings.workspacePath)
    }
    .frame(minWidth: 120, idealWidth: 240, maxWidth: 320, alignment: .leading)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("会话：\(session.title)，模型 \(settings.modelName)")
  }

  private var conversationWorkspaceName: String {
    let name = URL(fileURLWithPath: settings.workspacePath).lastPathComponent
    return name.isEmpty ? settings.workspacePath : name
  }

  private var offerPresented: Binding<Bool> {
    Binding(get: { relinkOffer != nil }, set: { if !$0 { relinkOffer = nil } })
  }

  /// 中间栏自己的标题：**这一栏在列什么** —— 哪个项目、多少条会话。
  private var sessionListTitle: String {
    if let project = session.projects.first(where: { $0.cwd == session.browsedProject }) {
      return project.name
    }
    return session.browsedProject.isEmpty ? "会话" : URL(fileURLWithPath: session.browsedProject).lastPathComponent
  }

  private var sessionListSubtitle: String {
    let count = session.scopedSessions.count
    let header = count == 0 ? "还没有会话" : "\(count) 条会话"
    let current = session.sessions.first { $0.id == session.sessionID }
    return current?.isRunning == true ? "\(header) · 正在运行" : header
  }

}

// MARK: - 第一栏：工作区

/// Wei 干活的那个文件夹。第一栏要回答「它在哪里动手」，所以选中即切换。
///
/// 列表里是**用过的**文件夹，不是「所有文件夹」：Wei 一次只在一个工作区里干活，
/// 这里放的是最近选过的那些，省得每次翻一遍 Finder。
private struct WorkspaceSidebar: View {
  @Bindable var settings: AppSettings
  @Bindable var session: SessionModel
  let onAdd: () -> Void
  let onOpenSettings: () -> Void
  /// 正在「重新指向」的项目。非 nil 时弹文件夹选择框。
  @State private var relinking: SessionIndex.Project?
  /// 正在二次确认要移除的项目。
  @State private var removing: SessionIndex.Project?
  /// 正在给「更早的会话」挑一个归属的文件夹。
  @State private var assigning = false

  var body: some View {
    VStack(spacing: 0) {
      brand
      // 搜索在**这一栏**，因为查询跨所有会话 —— 放在会话栏会被读成「筛当前项目」。
      SearchField(text: $session.searchQuery, placeholder: "搜索所有会话")
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
      List(selection: selection) {
        // 分组标题自带上面那点空气，**不用 `.contentMargins(.top:)`**：
        // 滚动内容的边距属于滚动视图，重新套用是另一趟；中间那几帧整栏会被画成没有它
        // （参考实测差 16pt，静止时看不出来，每次点击都出现）。
        SectionTitle("工作区").padding(.top, 16)
        addRow
        ForEach(session.projects) { project in
          row(project)
            .tag(project.cwd)
        }
      }
      .listStyle(.sidebar)
      // **不再随「当前会话在跑」而封住**：换工作区、换会话都是看别人干活，
      // 和那条会话自己在跑没有关系。
      .overlay { if session.projects.isEmpty { emptyState } }
    }
    // **「重新指向」是一次显式动作**，只有读者按下它才会有映射条目 ——
    // 不静默合并、不静默改写。选完文件夹就是把这一批会话接到新路径上。
    .fileImporter(isPresented: relinkPresented, allowedContentTypes: [.folder]) { result in
      guard let project = relinking, case let .success(url) = result else { relinking = nil; return }
      settings.relink(from: project.cwd, to: url.path)
      session.browse(url.path)
      relinking = nil
    }
    // 「更早的会话」的出口：挑一个文件夹，这一桶就并进去（走别名，日志一个字节不改）
    .fileImporter(isPresented: $assigning, allowedContentTypes: [.folder]) { result in
      guard case let .success(url) = result else { return }
      session.assignUnattributed(to: url.path)
    }
    // 移除前的二次确认。**只有项目里还有会话时才弹** —— 空条目移除不是破坏性的，
    // 一次点击就能加回来；每次都弹框只会让人学会闭着眼睛点。
    .sheet(item: $removing) { project in
      RemoveProjectSheet(project: project) { alsoDelete in
        session.forget(project.cwd, deletingSessions: alsoDelete)
        removing = nil
      } onCancel: {
        removing = nil
      }
    }
    // 设置放在**这一栏自己的工具条**里（`.automatic` 就是这一栏的带子）。
    // 它原来在窗口尾部 —— 但偏好设置是「这个 App 自己的控件」，归给栏体的带子；
    // 而栏首那一行是 App 的**身份**，身份先被读到，所以标志在上、设置在带子里。
    .toolbar {
      ToolbarItem(placement: .automatic) {
        Button { onOpenSettings() } label: {
          Image(systemName: "gearshape")
        }
        .help("设置（⌘,）")
        .accessibilityLabel("设置")
      }
    }
  }

  /// 最左栏的第一行：标志 + 名字。
  ///
  /// **这不是装饰。** 窗口标题回答的是「我在看哪条会话」，所以 app 自己的名字
  /// 在界面里没有别的地方会出现（只剩关于框和 Dock）。
  private var brand: some View {
    HStack(spacing: 4) {
      Wei.MarkView(height: 18)
      Text("Wei")
        .font(.headline)
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    // 前缘 16 与列表行内容的前缘同一条线（实测参考：标志与放大镜都在 x=24）。
    .padding(.leading, 16)
    .padding(.trailing, 12)
    .padding(.top, 8)
    // 这一栏的头是**两段**：上面是 App 的身份（标志 + 名字），下面是工具（搜索框）。
    // 两段之间要能看出是一次换段，否则标志和搜索框会读成同一组控件里的两个东西。
    // 4 是「贴着」，12 是「分开一段」——用 12。
    .padding(.bottom, 12)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Wei")
  }

  private var relinkPresented: Binding<Bool> {
    Binding(get: { relinking != nil }, set: { if !$0 { relinking = nil } })
  }

  private var selection: Binding<String?> {
    Binding(get: { session.browsedProject.isEmpty ? nil : session.browsedProject },
            set: { path in
              guard let path, path != session.browsedProject else { return }
              session.browse(path)
            })
  }

  /// 一个项目：文件夹图标、名字、会话数。
  ///
  /// 「文件夹不在」用**次要色**，不用橙色：换了机器、外置盘没挂上、项目确实删了 ——
  /// 这件事经常是正常的，橙色是「出错了」的语言。动作仍然就近给在右键菜单里。
  private func row(_ project: SessionIndex.Project) -> some View {
    let exists = project.isUnattributed || settings.workspaceExists(project.cwd)
    let incoming = settings.projectAliases.filter { $0.value == project.cwd }.map(\.key).sorted()
    return HStack(spacing: Metric.iconGap) {
      Image(systemName: project.isUnattributed
            ? "clock.arrow.circlepath"
            : (exists ? "folder" : "folder.badge.questionmark"))
        .foregroundStyle(.secondary)
        .frame(width: Metric.iconSlot)
        .accessibilityHidden(true)
      Text(project.name)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 4)
      if !project.sessions.isEmpty {
        Text("\(project.sessions.count)")
          .font(.subheadline)
          .monospacedDigit()
          .foregroundStyle(.tertiary)
      }
    }
    .help(helpText(project, exists: exists, incoming: incoming))
    .contextMenu {
      if !exists, !project.isUnattributed {
        Button("重新指向…") { relinking = project }
      }
      // 「更早的会话」是一个**没有路径**的桶，但它同样需要一个出口：
      // 读者说一句「这些就是这个项目的」，它就走别名表并进去，日志一个字节都不改。
      if project.isUnattributed {
        Button("归到某个文件夹…") { assigning = true }
      }
      // 反过来也要能撤销：撤销就是删掉那条映射，会话日志一个字节都没动过
      ForEach(incoming, id: \.self) { old in
        Button("取消重新指向（\(Self.sourceName(old))）") { session.unlink(old) }
      }
      if !project.isUnattributed {
        Divider()
        // 当前打开的项目不移除：那一行没了，中栏还在列它的会话，窗口会自相矛盾
        Button("从列表移除…") { remove(project) }
          .disabled(project.cwd == session.browsedProject)
      }
    }
    .accessibilityLabel("\(project.isUnattributed ? "更早的会话" : "项目：\(project.name)")，\(project.sessions.count) 条会话")
  }

  /// 移除一个项目。有会话才问一句；空条目直接走，因为一次点击就能加回来。
  private func remove(_ project: SessionIndex.Project) {
    if project.sessions.isEmpty {
      session.forget(project.cwd, deletingSessions: false)
    } else {
      removing = project
    }
  }

  /// 一条别名的**来源**怎么称呼。空串是「更早的会话」那一桶 —— 它没有路径可显示。
  static func sourceName(_ path: String) -> String {
    path.isEmpty ? "更早的会话" : URL(fileURLWithPath: path).lastPathComponent
  }

  private func helpText(_ project: SessionIndex.Project, exists: Bool,
                        incoming: [String]) -> String {
    if project.isUnattributed {
      return "这些会话是在记录项目之前建的，所以不知道它们属于哪个文件夹"
    }
    var lines = [project.cwd]
    if !exists { lines.append("这个文件夹不在了。会话还在，读它们不需要文件夹存在 —— 右键可以重新指向。") }
    if let first = incoming.first { lines.append("由「\(Self.sourceName(first))」重新指向而来") }
    return lines.joined(separator: "\n")
  }

  private var emptyState: some View {
    VStack(spacing: 8) {
      Image(systemName: "folder")
        .font(.title3)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      VStack(spacing: 2) {
        Text("还没有工作区").foregroundStyle(.secondary)
        Text("Wei 需要一个文件夹才能干活")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(16)
  }

  /// 「添加工作区…」是列表里的**一行**，不是栏底的一个按钮：它和它下面的文件夹是同一件事的两种状态。
  /// 省略号是有意义的 —— 它后面跟着一个选择框。
  private var addRow: some View {
    Button { onAdd() } label: {
      HStack(spacing: Metric.iconGap) {
        Image(systemName: "plus")
          .frame(width: Metric.iconSlot)
          .accessibilityHidden(true)
        Text("添加工作区…")
        Spacer(minLength: 0)
      }
    }
    .buttonStyle(.plain)
    .help("选一个文件夹作为工作区")
  }
}

/// 移除一个项目前的二次确认。
///
/// 用 `sheet` 而不是 `alert`：**这里要放一个勾选框**，而 macOS 的 alert 只装按钮。
/// 勾选框默认不勾 —— 移除一个列表项默认不该能毁掉对话。
private struct RemoveProjectSheet: View {
  let project: SessionIndex.Project
  let onConfirm: (Bool) -> Void
  let onCancel: () -> Void
  @State private var alsoDelete = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("移除「\(project.name)」？").font(.headline)
      Text("它不会再出现在这一栏。")
      Toggle("同时删除这 \(project.sessions.count) 条会话", isOn: $alsoDelete)
      Text(alsoDelete ? "会话会从磁盘上删掉，不能恢复。"
                      : "会话不会被删除；把文件夹再加一次就回来了。")
        .font(.caption)
        .foregroundStyle(alsoDelete ? Color.red : Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("取消") { onCancel() }
          .keyboardShortcut(.cancelAction)
        Button(alsoDelete ? "移除并删除会话" : "移除") { onConfirm(alsoDelete) }
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 360)
  }
}

// MARK: - 第二栏：会话

private struct SessionSidebar: View {
  @Bindable var session: SessionModel
  let title: String
  let subtitle: String
  let onDelete: (SessionIndex.Summary) -> Void
  /// 这一栏实测的宽度。标题要**按它**截断，所以先量再画。
  @State private var columnWidth: CGFloat = 0

  var body: some View {
    // 这一栏没有搜索框、没有自己的工具条：查询在左边那一栏（它跨所有会话），
    // 重命名和新建在窗口尾部（`.primaryAction` 就是窗口的尾部，不管哪一栏声明它）。
    List(selection: selection) {
      // 搜索时这一栏是**结果集**，「新建会话」没有项目可依附，所以那时它不出现。
      if session.searchQuery.isEmpty { newSessionRow }
      ForEach(groups) { group in
        Section {
          ForEach(group.sessions) { summary in
            SessionRow(summary: summary, pinned: session.pinnedSessions.contains(summary.id))
              .tag(summary.id)
              .contextMenu {
                // 后台那条跑飞了，得有不切过去就能收掉它的路。
                if summary.isRunning {
                  Button("结束运行") { session.cancel(summary.id) }
                  Divider()
                }
                // 挡的是**这一条**：别的会话在跑，与删它无关。
                Button("删除会话", role: .destructive) { onDelete(summary) }
                  .disabled(summary.isRunning)
              }
          }
        } header: {
          SectionTitle(group.title)
        }
      }
    }
    // `.inset` 而不是 `.sidebar` —— 参考用的是前面那个，侧栏样式是给最左栏的。
    .listStyle(.inset)
    .overlay {
      // 什么都没有就要说**为什么**：一个没有消息的空列表和「还没加载完」长得一模一样。
      if groups.isEmpty {
        Text(emptyMessage)
          .font(.body)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 24)
      }
    }
    // 标题仍然是**平台画的**（`navigationTitle`）：撤掉它（`.toolbar(removing: .title)`）之后
    // 工具栏会整条往左挤 —— 实测分段控件与「更多」会跑到中栏头上去。
    //
    // 但交出去的那句话是**按这一栏的宽度先截好的**（见 `ToolbarTitle`）：平台给标题的宽度是
    // 整个窗口，直接用原话，项目名一长就会跨过栏界压到右栏自己画的标题上。
    .navigationTitle(displayTitle)
    .navigationSubtitle(subtitle)
    .background(
      GeometryReader { proxy in
        Color.clear
          .onAppear { columnWidth = proxy.size.width }
          .onChange(of: proxy.size.width) { _, width in columnWidth = width }
      }
    )
  }

  /// 交出去的标题：按这一栏的宽度截断，省略号落在这一栏的右缘以内。
  private var displayTitle: String {
    ToolbarTitle.elide(title, to: columnWidth - ToolbarTitle.insets)
  }

  private var emptyMessage: String {
    if !session.searchQuery.isEmpty {
      return "这个项目里没有匹配的会话\n换个词，或清空搜索"
    }
    return "这个项目还没有会话\n按 ⌘N 开始一次"
  }

  /// 新建会话是列表的**第一行**，也是窗口尾部那个按钮 —— 同一个动作的两种够得着的方式：
  /// 指针已经在窗口顶部时用按钮，列表告诉你「你要的那条不在」时用这一行。
  ///
  /// **标签里没有省略号**（和「添加工作区…」不同）：那一个后面跟着选择框，这一个就地开始。
  private var newSessionRow: some View {
    Button { session.newSession() } label: {
      HStack(spacing: Metric.iconGap) {
        Image(systemName: "plus")
          .frame(width: Metric.iconSlot)
          .accessibilityHidden(true)
        Text("新建会话")
        Spacer(minLength: 0)
      }
    }
    .buttonStyle(.plain)
    // List 给每行都画一条分隔线，而这一行下面紧跟着分组标题 —— 标题自己已经把上下分开了，
    // 两条线并排只显得多。所以这一行不要分隔线（有会话时才看得见那条，正是这个原因）。
    .listRowSeparator(.hidden)
  }

  /// 分组与筛选的规则在 `SessionIndex.groups` —— 它是纯函数，所以有测试守着；
  /// 写成视图里的一个循环就只能靠看。
  private var groups: [SessionIndex.Group] {
    SessionIndex.groups(session.scopedSessions, query: session.searchQuery,
                        pinned: session.pinnedSessions)
  }

  private var selection: Binding<String?> {
    Binding(get: { session.sessionID },
            set: { id in
              guard let id, let summary = session.sessions.first(where: { $0.id == id }) else { return }
              session.select(summary)
            })
  }
}

private struct SessionRow: View {
  let summary: SessionIndex.Summary
  /// 这一条是否被 Pin 住。它来自设置里那一个集合，不是行自己的状态。
  let pinned: Bool

  var body: some View {
    // 会话行没有图标（和备忘录的便签列表一致），但字号与主次关系和其他两处列表同一套。
    // 第三行**只在有话说时**才出现：跑着的时候是一个胶囊，否则就是「多久以前」。
    VStack(alignment: .leading, spacing: 2) {
      Text(summary.title)
        .font(.body)
        // **一行。** 两行会让每行的高度取决于标题长短，一列会话看下来就是参差的；
        // 限了行数就得给读全文的路（AGENTS §6）：悬停提示 + 下面那条读屏文案都带全名。
        .lineLimit(1)
        .truncationMode(.tail)
        .help(summary.title)
      HStack(spacing: 4) {
        if summary.isRunning { runningChip }
        // Pin 标记不是装饰：这一条为什么在最上面，只有它能回答。
        if pinned {
          Image(systemName: "pin.fill")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        Text(relative)
          .font(.callout)
          .foregroundStyle(.secondary)
      }
    }
    // 四周留白放大一点：行与行之间松一些，选中时那块底也更像「一条」而不是贴着字的框。
    .padding(.vertical, 8)
    .padding(.horizontal, 6)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(pinned ? "已 Pin，" : "")\(summary.title)，\(summary.isRunning ? "正在运行，" : "")\(relative)")
  }

  /// 「正在发生」用品牌色当底 —— 这是这个 App 唯一表示「进行中」的颜色。
  /// 它和时间戳并存，因为两者回答的是不同的问题。
  private var runningChip: some View {
    Text("运行中")
      .font(.callout)
      .foregroundStyle(Wei.Palette.onHighlight)
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
      .background(Wei.Palette.highlightWash, in: Capsule())
  }

  private var relative: String {
    summary.lastActivity.formatted(.relative(presentation: .named))
  }
}

