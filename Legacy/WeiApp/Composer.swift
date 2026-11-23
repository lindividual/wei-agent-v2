import AgentCore
import AgentHarness
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WeiDesign

/// 输入区：**浮在对话上的一张卡片**，底下跟着一行状态和一行数字。
///
/// 卡片里装的全是「这一句话」的东西 —— 附的图、要写的字、以及写这句话时会伸手够到的控件
/// （加一张图、改动范围、发送）。放在卡片里而不是卡片周围，是因为它们都关于*这条*消息，
/// 而一个会改变「将要发出去什么」的控件，本该紧挨着将要发出去的那个东西。
///
/// 卡片下面那两行在卡片**外面**：那是这条会话的账（走到哪一步、上次占了多少上下文），
/// 不是这封信的一部分。读它们的人是正在决定「还要不要再问一句」的那个人。
struct Composer: View {
  @Bindable var settings: AppSettings
  @Bindable var session: SessionModel
  /// 去设置的直达路。提示里要说「换一个能看图的模型」时，它得是**一个按钮**，
  /// 而不是一句「你去设置里找找」（AGENTS §2：需要引导用户去设置时给直达按钮）。
  let onOpenSettings: () -> Void

  @FocusState private var editorFocused: Bool
  @State private var pickingFiles = false
  /// 正在拍屏。它挡的是第二次点击：读者按住菜单里那一项时，菜单会先关一次。
  @State private var shooting = false
  /// 有文件正被拖到卡片上。只用来画那个圈 —— 落点才是改变事情的那一下。
  @State private var dropping = false
  /// 一次没拍成的截图要说的话。非 nil 时弹一个对话框。
  @State private var shotTrouble: ScreenshotTrouble?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      card
      statusLine
    }
    // 限宽 + 居中：这是「浮在对话上的一张卡片」和「横在窗口底部的一条带子」的分界，
    // 用的也是对话栏自己的阅读宽度 —— 两处不一样宽的话，卡片会读成另一种东西。
    //
    // 用 `containerRelativeFrame` 而不是两个 `frame` 叠着改宽度：后者的宽度每轮布局都会
    // 重新提出来，迭代不收敛（见 MainWindow 的同一句话）。这一个只由容器算出来，是纯函数。
    //
    // **左右留白要写在限宽里面。** 反过来（先限宽、再加 padding）时，那一圈 padding 是加在
    // 已经定死的宽度**外面**的：整块比容器宽 32 点，于是卡片贴住（甚至越过）这一栏的边缘 ——
    // 而正文那一条左边线在限宽里面，两者对不齐。
    .padding(.horizontal, 16)
    .containerRelativeFrame(.horizontal) { width, _ in min(width, Metric.readingMeasure) }
    .padding(.top, 12)
    .padding(.bottom, 8)
    // 对话从卡片下面淡出去，而不是被卡片一刀切断 —— 硬边读起来像「对话到这里就没了」。
    // 下半段是**不透明**的：底下那两行数字不能和背后的对话文字叠在一起。
    .background(
      LinearGradient(colors: [.clear, Color(nsColor: .windowBackgroundColor)],
                     startPoint: .top, endPoint: .bottom)
    )
    .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.image],
                  allowsMultipleSelection: true) { result in
      // 读者取消选择不是失败；读不出来的文件由 `AttachmentLoader` 说清楚。
      guard case let .success(urls) = result else { return }
      for url in urls { session.attach(later: { try AttachmentLoader.load(file: url) }) }
    }
    .alert(shotTroubleTitle, isPresented: shotTroublePresented, presenting: shotTrouble) { trouble in
      if trouble == .permission {
        Button("打开系统设置") { openScreenRecordingPane() }
        Button("稍后", role: .cancel) {}
      } else {
        Button("好", role: .cancel) {}
      }
    } message: { trouble in
      Text(shotTroubleMessage(trouble))
    }
    // 窗口里只有这一个文本框，而一个没被聚焦的文本框，会让读者的第一个动作变成先点一下它。
    // 能打字的时候就把键盘给它，一轮结束后交还给它。
    .onAppear { editorFocused = true }
    .onChange(of: session.sessionID) { _, _ in editorFocused = true }
    .onChange(of: session.running) { _, _ in editorFocused = true }
  }

  // MARK: - 卡片

  private var card: some View {
    VStack(alignment: .leading, spacing: 8) {
      attachments
      editor
      // 这句原先是输入框的 placeholder（运行中显示「插话（下一轮生效）」）。
      // **不能拿状态当 placeholder**：运行状态一翻，SwiftUI 会对正在编辑的那只 NSTextField
      // 重新设 placeholder 字符串，AppKit 于是重启字段编辑 → 交还第一响应者 → 输入法失活，
      // 而输入法失活会反过来再跑一遍主线程 runloop —— 属性图就地成环（实测：改成常量后
      // AttributeGraph 的 cycle 从每次 27 条降到 0 条）。所以这句话从字段里搬出来。
      if session.running {
        Text("插话（下一轮生效）")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      toolbar
    }
    .padding(12)
    // 液态玻璃，用平台自己的材质（AGENTS.md §5：支持 Liquid Glass 的系统用系统材质，
    // 不要自绘半透明底色）。它同时干两件事：卡片浮在对话上，以及对话从它下面透出来。
    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    // 把文件拖到卡片上就是附上它：卡片是屏幕上「关于这封信」的那块地方，
    // 所以它就该是接住「给这封信加个东西」的那个手势的地方。
    .dropDestination(for: URL.self) { urls, _ in
      // 运行中不收：那时候发出去的话是「插话」，它只带文字（见 canAttach）。
      // 收下一张不会跟着走的图，比当场拒绝更让人困惑。
      guard canAttach else { return false }
      for url in urls { session.attach(later: { try AttachmentLoader.load(file: url) }) }
      return !urls.isEmpty
    } isTargeted: { dropping = canAttach && $0 }
    .overlay {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .strokeBorder(Wei.Palette.accent, lineWidth: dropping ? 2 : 0)
        .opacity(dropping ? 1 : 0)
    }
    // 粘一张图就是附上它；粘别的东西照旧落进输入框。
    // `onPasteCommand(of:)` 只在剪贴板拿得出这个类型时才出现，所以它不会把 ⌘V 的文字吃掉。
    .onPasteCommand(of: [.image]) { _ in
      guard canAttach else { return }
      // 剪贴板**要在主线程上读**（那是它的规矩），之后的解码、缩放、编码都搬到后台 ——
      // 一张全屏截图重新编码是几十毫秒，不该发生在读者按下 ⌘V 的那一帧里。
      let board = NSPasteboard.general
      guard let data = board.data(forType: .png) ?? board.data(forType: .tiff) else {
        // **失败要说话**：剪贴板里明明有图而读不出来，静默什么都不发生等于告诉读者 ⌘V 坏了。
        session.attach(.failure(AttachmentLoader.Trouble.unreadable("粘贴的图片")))
        return
      }
      session.attach(later: { try AttachmentLoader.load(png: data, named: "粘贴的图片") })
    }
  }

  /// 挂着的图，以及挂不上去时那句话。
  private var attachments: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !session.attachments.isEmpty {
        // 间隔 8 而不是 6：每张图角上那颗「拿掉」压在图的边界外一点，
        // 间隔刚好等于它伸出去的宽度时，两颗按钮会在两张图之间贴在一起。
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 56, maximum: 56), spacing: 8)],
                  alignment: .leading, spacing: 8) {
          ForEach(session.attachments) { attachment in
            AttachmentChip(attachment: attachment) { session.detach(attachment) }
          }
        }
        if !modelSeesImages { cannotSeeWarning }
      }
      if let trouble = session.attachmentTrouble { troubleLine(trouble) }
    }
  }

  /// 加图片没成功时的那一句话。**就近显示**：它说的是上面那个「+」，
  /// 混进底下那条会话状态里，读者会去错的地方找原因。
  private func troubleLine(_ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
        .accessibilityHidden(true)
      Text(text)
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      Button("知道了") { session.dismissAttachmentTrouble() }
        .font(.callout)
        .buttonStyle(.link)
    }
    // `.contain` 而不是 `.combine`：合并会把里面那颗按钮也吃掉，读屏的人于是关不掉这句话。
    .accessibilityElement(children: .contain)
  }

  /// 当前模型看不见图时先说清楚，而不是发出去之后让服务端来拒绝。
  /// 收益前置、给下一步：图照留在对话里，换一个能看图的模型再发。
  private var cannotSeeWarning: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: "eye.slash")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text("\(settings.modelName) 看不了图：它收到的是一句「附图已省略」。")
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      Button("换一个模型") { onOpenSettings() }
        .font(.callout)
        .buttonStyle(.link)
    }
    .accessibilityElement(children: .contain)
  }

  private var modelSeesImages: Bool {
    ImageSupport.seesImages(model: settings.modelName)
  }

  private var editor: some View {
    TextField("想让 Wei 做什么？", text: $session.composer, axis: .vertical)
      .textFieldStyle(.plain)
      .font(.body)
      .lineLimit(2...12)
      // 空的时候也有两行高：那点空气是「浮着的一张卡片」需要的，再往上长是从这里长。
      .frame(minHeight: 32, alignment: .topLeading)
      .focused($editorFocused)
      // Return 发送，⇧Return 换行。**两个都不是平台的默认答案** —— 字段能长高时，
      // 平台给的是「Return 换行、⇧Return 提交」，而这个框要的正好相反，所以在这里明说。
      //
      // 接手 Return 只有一件事要小心：输入法正在拼字时，Return 是**提交候选词**的那个键。
      // 吃掉它等于把读者刚打的字丢掉、还发出一条空的 —— 拼字中一律放行（见 isComposing）。
      .onKeyPress(.return, phases: .down) { press in
        // **拼字中两个分支都放行。** ⇧Return 也一样：直接往绑定里塞一个换行会绕开字段编辑器，
        // 把输入法正在拼的那段字挤乱 —— 而 Return 这个键在拼字时本来就归输入法。
        guard !isComposing else { return .ignored }
        if press.modifiers.contains(.shift) {
          // 插入而不是放行：平台把 ⇧Return 读成这个字段的提交，交出去就变成「发送」而不是换行。
          session.composer += "\n"
          return .handled
        }
        session.send()
        return .handled
      }
      // 平台自己那条提交路径也留着（菜单里的命令会走到它），走的是同一个 send。
      .onSubmit { session.send() }
      .padding(.horizontal, 2)
      .padding(.top, 2)
      .accessibilityLabel(session.running ? "插话内容" : "目标")
  }

  /// 输入法是不是正在这个框里拼字。
  ///
  /// 问的是**字段编辑器自己**（`hasMarkedText`）—— 那是文本输入系统对「有一段字还没定下来」的
  /// 官方回答，对每一种输入法、每一种文字都一样。刻意不拿绑定里的字符串去比：
  /// 绑定比输入法晚一个键，第一个字符打进来时正好是「编辑器有字、绑定没有」的样子，
  /// 把它当成拼字，就会吃掉一条正常的消息。
  private var isComposing: Bool {
    guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
    return editor.hasMarkedText()
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      attachMenu
      accessMenu
      Spacer(minLength: 8)
      if session.running {
        Button("取消") { session.cancel() }
          .font(.callout)
      }
      sendButton
    }
  }

  /// 「加一张图」：盘上的一张，或者屏幕上的一块。
  ///
  /// 菜单而不是三个并排的图标：这三样共同的东西是「会有一张已经存在的图」，
  /// 而名字才是它们的区别。一排各自需要解释的图标，就是让工具栏变成一场记忆测试。
  private var attachMenu: some View {
    Menu {
      Button("选择图片…") { pickingFiles = true }
      Divider()
      // 快捷键写在绑定上，平台的键位列才会把它画出来；拼进标题里是不行的 ——
      // 菜单会丢掉自定义标签，两项于是长得一模一样。
      Button("截屏") { shoot(hiding: false) }
        .keyboardShortcut(ScreenshotShortcuts.onScreen)
      Button("截屏（把本窗口留在图外）") { shoot(hiding: true) }
        .keyboardShortcut(ScreenshotShortcuts.withoutWindow)
    } label: {
      Image(systemName: "plus")
        .font(.system(size: 11, weight: .semibold))
        // 26 而不是 22：命中区要比图形大一圈（AGENTS §6：可点的东西宁可大一点，
        // 而这一颗是输入区里最常用的那一个）。
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(!canAttach)
    .help(canAttach ? "加一张图" : "运行中不能加图片，等这一步结束")
    .accessibilityLabel("加一张图")
  }

  /// 运行中**加不了图**：运行中发出去的那句话是「插话」，而插话进的是下一轮的上下文，
  /// 它只带文字（见 `SessionModel.send`）。让读者先挂上再看着它没发出去，是更坏的一种诚实。
  private var canAttach: Bool { !session.running && !shooting }

  /// 改动范围 + 联网。放宽会记一条授权事件，所以这两个开关不藏在深层设置里。
  private var accessMenu: some View {
    Menu {
      Picker("改动范围", selection: accessBinding) {
        ForEach(AccessChoice.allCases) { choice in
          Text(choice.label).tag(choice)
        }
      }
      .pickerStyle(.inline)
      Divider()
      Toggle("允许联网", isOn: networkBinding)
    } label: {
      // 文字颜色交给控件 tint（窗口根部那只 accent），**不在这里覆盖** ——
      // 菜单标题的文字是 AppKit 画的，foregroundStyle / foregroundColor 都改不动它，
      // 硬改只会得到「图标变灰、文字还是品牌绿」这种半灰半绿的样子（实测）。
      Label(accessLabel, systemImage: settings.allowNetwork ? "network" : "lock.shield")
        .font(.callout)
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .help("改动范围：\(settings.access.help)")
    .accessibilityLabel("改动范围：\(settings.access.label)\(settings.allowNetwork ? "，允许联网" : "")")
  }

  private var sendButton: some View {
    Button { session.send() } label: {
      Image(systemName: "arrow.up")
        .font(.system(size: 12, weight: .semibold))
        // 28 是 AGENTS §6 给「绝对下限」的那个数：发送是这条路径上最不能点不中的一颗。
        .frame(width: 28, height: 28)
        .contentShape(Circle())
        .background(session.canSend ? AnyShapeStyle(Wei.Palette.accent) : AnyShapeStyle(.quaternary),
                    in: Circle())
        .foregroundStyle(session.canSend ? Wei.Palette.onAccent : Color.secondary)
    }
    .buttonStyle(.plain)
    .disabled(!session.canSend)
    // ⌘↩ 而不是裸 Return：裸 Return 已经归输入框（发送 / 换行 / 拼字三件事都要用它），
    // 同一个键再挂一个按钮，两处就会争同一个按键。
    .keyboardShortcut(.return, modifiers: .command)
    .help(session.running ? "插话，下一轮生效（⌘↩）" : "执行（⌘↩）")
    .accessibilityLabel(session.running ? "插话" : "执行")
  }

  // MARK: - 看屏幕

  /// 拍一张屏，挂到输入区。三种结局各有各的去处：
  /// 读者按了 Escape 就什么都不发生（**安静是取消该有的样子**，弹一个框解释他刚按了 Escape
  /// 是最烦人的那种截图功能）；被拒时说清楚是权限，并给出能打开开关的那一个动作；
  /// 拍到了就附上它。
  ///
  /// **故意没有超时。** 框选要多久由读者决定（他有权框一分钟），而一个会把他正在做的事掐断的
  /// 计时器，比一个万一卡住的菜单更坏 —— 退出这件事归读者的 Escape，工具是系统命令。
  private func shoot(hiding: Bool) {
    guard !shooting else { return }
    shooting = true
    Task {
      // 藏起来的是**整个 App**，不只是这个窗口：窗口是屏幕上最靠前的那个东西，
      // 而只把一个窗口收起来，菜单栏和 Dock 还在照片里替这个 App 报幕。
      if hiding { NSApp.hide(nil) }
      let outcome = await Screenshot.take()
      if hiding {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
      }
      shooting = false
      switch outcome {
      case .cancelled:
        break
      case let .taken(png):
        session.attach(later: { try AttachmentLoader.load(png: png, named: "截屏") })
      case let .refused(trouble):
        // 被拒的这一刻才知道权限就是解释，所以**这时候**才去申请 ——
        // 提前问就是启动即索权：读者还没见到这个功能有什么用，先吃一个权限框。
        if trouble == .permission { Screenshot.requestAccess() }
        shotTrouble = trouble
      }
    }
  }

  private var shotTroublePresented: Binding<Bool> {
    Binding(get: { shotTrouble != nil }, set: { if !$0 { shotTrouble = nil } })
  }

  private var shotTroubleTitle: String {
    shotTrouble == .permission ? "需要屏幕录制权限" : "截屏没有成功"
  }

  private func shotTroubleMessage(_ trouble: ScreenshotTrouble) -> String {
    switch trouble {
    case .permission:
      // 不写路径，因为旁边那颗按钮就是路径。但**重新打开 App 这一句不能省**：
      // 授权是这次进程启动时读的，不重启它不会生效 —— 少这一句，读者会以为按钮没起作用。
      return "允许 Wei 录制屏幕，然后重新打开 App：授权要重新启动才生效。"
    case let .other(said):
      return said.isEmpty ? "没有拿到图，再试一次。" : said
    }
  }

  private func openScreenRecordingPane() {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security"
                        + "?Privacy_ScreenCapture") else { return }
    NSWorkspace.shared.open(url)
  }

  // MARK: - 状态与用量

  /// 状态与用量**同一行**：左边说这条会话现在怎么样，右边说这几次请求的账。
  ///
  /// 两者都是「扫一眼就走」的读数，各占一行会把卡片下面变成一段要读的话；
  /// 而它们本来就在同一条带子、同一个水平位置上。
  private var statusLine: some View {
    HStack(spacing: 8) {
      if session.running {
        ProgressView().controlSize(.small)
      } else {
        Image(systemName: "checkmark.circle")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      Text(session.statusMessage)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Spacer(minLength: 8)
      Text(trailingReadings)
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .padding(.horizontal, 4)
    .help(usageHelp)
    .accessibilityElement(children: .combine)
  }

  /// 状态行右边那一串：运行中先报轮次与花费，再跟用量数字；不在跑就只剩用量。
  private var trailingReadings: String {
    var parts: [String] = []
    if session.running { parts.append(turnAndSpend) }
    if !usageParts.isEmpty { parts.append(usageParts.joined(separator: " · ")) }
    return parts.joined(separator: " · ")
  }

  /// 运行中那一行右边的读数：跑到第几轮、花了多少。
  ///
  /// 花费**真花了才显示**：离线示例不算钱，一直挂着一个 $0.00 会让人以为计费坏了。
  /// 开着花费上限时把上限一起写出来 —— 「离上限还有多远」才是这个数的用处，
  /// 上限在设置里，而读者做决定的时候是在这里。
  private var turnAndSpend: String {
    guard session.runCostUSD > 0 else { return "第 \(session.turn) 轮" }
    let spent = ModelPricing.usdText(session.runCostUSD)
    let limit = settings.limits.maxCostUSD
    return limit > 0
      ? "第 \(session.turn) 轮 · 已花 \(spent) / \(ModelPricing.usdText(limit))"
      : "第 \(session.turn) 轮 · 已花 \(spent)"
  }

  /// 用量数字（并进状态行）。
  ///
  /// 上下文占用是**锚定**出来的，所以它会说明这一眼是实报还是估算 ——
  /// 两者能差一个数量级，长得一样就等于在骗人。
  private var usageParts: [String] {
    var parts: [String] = []
    if let pressure = session.contextPressure {
      let value = Wei.Number.tokens(pressure.tokens)
      parts.append(pressure.measured ? "上下文 \(value)" : "上下文 \(value)（估算）")
    }
    if let usage = session.lastUsage {
      if usage.cachedTokens > 0 {
        let hit = Wei.Number.cacheHitPercent(cached: usage.cachedTokens, prompt: usage.promptTokens)
        parts.append("缓存 \(Wei.Number.tokens(usage.cachedTokens)) · \(hit)% 命中")
      }
      parts.append("出 \(Wei.Number.tokens(usage.completionTokens))")
    }
    return parts
  }

  private var usageHelp: String {
    var lines: [String] = []
    if let pressure = session.contextPressure {
      lines.append(pressure.measured
                   ? "上下文占用：provider 实报的 prompt token，加上此后新增内容的估算"
                   : "上下文占用：还没有实报用量，这一眼全是估算")
    }
    if session.lastUsage?.cachedTokens ?? 0 > 0 {
      lines.append("缓存：命中前缀缓存的输入 token。部分命中不会进位成 100%")
    }
    return lines.joined(separator: "\n")
  }

  private var accessBinding: Binding<AccessChoice> {
    Binding(get: { settings.access }, set: { session.setAccess($0) })
  }

  private var networkBinding: Binding<Bool> {
    Binding(get: { settings.allowNetwork }, set: { session.setNetwork($0) })
  }

  private var accessLabel: String {
    settings.allowNetwork ? "\(settings.access.label) · 联网" : settings.access.label
  }
}

/// 挂着一张图的小方块，角上有一个「拿掉」。
///
/// 角上那颗按钮**压在图的外面**一点：56 点的图里再让出一块给按钮，图就只剩一半可看。
///
/// 两颗东西（图 + 按钮）各自说话，所以外面用 `.contain` 而不是 `.combine` ——
/// 合并会把那颗按钮吃进一句描述里，读屏的人于是拿不掉任何一张图（见 TranscriptRow 里同一条规矩）。
private struct AttachmentChip: View {
  let attachment: Attachment
  let onRemove: () -> Void

  private static let side: CGFloat = 56

  var body: some View {
    PictureThumb(part: attachment.part, key: attachment.part.pictureKey, side: Self.side)
      .overlay(alignment: .topTrailing) {
        Button(action: onRemove) {
          Image(systemName: "xmark")
            .font(.system(size: 8, weight: .bold))
            .frame(width: 16, height: 16)
            .background(.regularMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        // 看得见的是 16 点，**点得着的是 24 点**：指针目标要比图形大一圈，
        // 而 16 点的圆圈旁边就是相邻那张图的按钮。
        .contentShape(Rectangle())
        .padding(4)
        .offset(x: 4, y: -4)
        .help("拿掉这张图")
        .accessibilityLabel("拿掉「\(attachment.name)」")
      }
      .help(attachment.name)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("已附上 \(attachment.name)")
  }
}

/// 两条截图快捷键。
///
/// `⌘⇧S` 而不是系统的 `⌘⇧4`：那一个要留着 —— 读者想要系统自己那张截图时，它还在。
/// 这一条要回答的是另一个问题：这张图之后去哪儿。
///
/// 第二条多一个 ⌃，因为它是同一条命令只改了一件事（把本窗口留在图外），快捷键就该这么说。
enum ScreenshotShortcuts {
  static let onScreen = KeyboardShortcut("s", modifiers: [.command, .shift])
  static let withoutWindow = KeyboardShortcut("s", modifiers: [.command, .shift, .control])
}
