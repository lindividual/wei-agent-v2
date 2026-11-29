import AgentCore
import AgentHarness
import SwiftUI
import WeiDesign

/// 对话区：提示行 + 标题 + 内容，输入区**浮在内容上**。
///
/// 输入区不是压在下面的一段，而是浮着的一张卡片（见 `Composer`）。两条理由：
/// 卡片浮着才能让对话从它下面透出来（那是这个 App 里唯一一处「材质」在说话），
/// 而 `safeAreaInset` 会把卡片的高度变成滚动内容的底部安全区 ——
/// 于是最后一条消息不会被卡片盖住，也不必手写一个「底部留白 ≈ 卡片高度」的魔数。
///
/// 空状态放在滚动容器**外面**：`ContentUnavailableView` 会去撑满可用空间，
/// 套在 `LazyVStack` 里会和视口尺寸互相追着要。
struct ConversationView: View {
  @Bindable var settings: AppSettings
  @Bindable var session: SessionModel
  let onOpenSettings: () -> Void
  /// 标题条实测的高度。它参与「抬多少」的计算（见 ColumnTitle.lift），所以先量再画。
  @State private var titleHeight: CGFloat = 0

  // MARK: 翻更早的那些页
  //
  // 一条会话是从**末尾**读起的（新的在下），所以「更早」在顶上。这里的三件东西分别是：
  // 什么时候去要（读者到了顶上）、要的时候记住多高（好把插进来的高度补回偏移）、
  // 以及拿到之后怎么让读者的眼睛不动。

  /// 滚动位置。`defaultScrollAnchor` 管落位，这里只在**前面插进一页**时写它。
  @State private var scrollTarget = ScrollPosition(idType: String.self)
  @State private var offset: CGFloat = 0
  @State private var contentHeight: CGFloat = 0
  /// 要这一页的时候内容多高 —— 页落下来之后，差就是新插进来的高度。
  @State private var heightAtRequest: CGFloat = 0
  /// 有一页正在路上。没有它，一次滚动会连着要好几页。
  @State private var awaitingPage = false
  /// 上一次报上来的偏移。用来分「读者自己往上滚了」和「内容长了」—— 后者也会让偏移变，
  /// 而它不是要去上一页的意思（贴底、插页补位都会动它）。
  @State private var lastOffset: CGFloat?

  /// 读者离顶端多近就值得去要上一页。
  private static let earlierTrigger: CGFloat = 240

  /// 正在看的那条细节（脚本、输出、思考全文）。非 nil 就弹出来。
  ///
  /// **它挂在这一栏上，不挂在某一行上。** 行会被 LazyVStack 回收：读者读着细节时模型还在往下写，
  /// 那一行被推出视口就该销毁 —— 弹窗要是跟着那一行走，就会在他眼皮底下消失。
  /// 挂在这里，它跟的是会话，谁来谁走都不影响。
  @State private var detail: TranscriptRow.Detail?

  var body: some View {
    VStack(spacing: 0) {
      if !settings.hasWorkspace {
        setupHint
      }
      content
        .safeAreaInset(edge: .bottom, spacing: 0) {
          Composer(settings: settings, session: session, onOpenSettings: onOpenSettings)
        }
        // 标题画在这一栏内容的上沿，再抬到工具栏那一行上：条子贴着**这一栏的左边**，
        // 和它描述的那一栏对齐，而不是被推到窗口尾部去和按钮挤在一起。
        .safeAreaBar(edge: .top, alignment: .leading) { conversationTitleBar }
        .onPreferenceChange(ColumnTitleHeightKey.self) { titleHeight = $0 }
        // 一行里可能有好几处细节，但它们共用一个出口：谁被点开，谁出现在这个弹窗里。
        .sheet(item: $detail) { detail in
          DetailSheet(title: detail.title, sections: detail.sections)
        }
    }
  }

  /// 正在读的那条会话的标题：会话名一行，模型与工作区一行。
  ///
  /// 两行都限一行 + 尾部省略，而且**省略的宽度就是这一栏的宽度**（条子与栏同宽）；
  /// 全文放在 help 提示里，鼠标停一下就能读到。
  private var conversationTitleBar: some View {
    VStack(alignment: .leading, spacing: 2) {
      // 比窗口标题小一档（title3 而不是 title2）：这是**正在读的东西的名字**，
      // 不是窗口的标题，压得太重会和下面的正文抢注意力。
      Text(session.title)
        .font(.title3.weight(.semibold))
        .lineLimit(1)
        .truncationMode(.tail)
        .help(session.title)
      Text("\(settings.modelName) · \(workspaceName)")
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(settings.workspacePath)
    }
    .padding(.leading, 16)
    // 右边要给工具栏那一组控件让路（见 toolbarClearance）：条子是按这一栏的宽度画的，
    // 而工具栏尾部那一组正压在这一栏的右端上 —— 不让路，省略号会落在它们底下。
    .padding(.trailing, 16 + Self.toolbarClearance)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    // 工作区不见了的时候，上面还有一条警告；那时标题不抬，免得压在那句话上。
    .offset(y: settings.hasWorkspace ? -ColumnTitle.lift(height: titleHeight) : 0)
    .background(
      GeometryReader { proxy in
        Color.clear.preference(key: ColumnTitleHeightKey.self, value: proxy.size.height)
      }
    )
    // **抬多高，就把占的地方缩回多少。** `safeAreaBar` 拿这条子的高度当下面内容的安全区，
    // 而滚动边缘那层模糊**正是照着这块安全区画的** —— 这块地方就是它的画布。
    //
    // 所以「不留空白」和「看得见模糊」是同一块地方的两面，只能取一个平衡：
    // 照原样留一整条（约 50 点），短会话下看着就是一大块空白；全缩掉，画布就没了 ——
    // 内容直接从标题底下开始，一个字都不虚。留一条正文行的高度（34）是那个平衡点：
    // 短会话只空一点点，长会话滚起来时能清楚看到内容在标题下面化开。
    .padding(.bottom, settings.hasWorkspace ? -(ColumnTitle.lift(height: titleHeight) - Self.fade) : 0)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("会话：\(session.title)，模型 \(settings.modelName)")
  }

  /// 工具栏尾部那一组控件（分段控件 + 「更多」）占掉的宽度。
  ///
  /// **量出来的，不是推出来的**：读它们自己的 frame —— 1100 点宽的窗口上，分段控件的左缘
  /// 距尾部约 193 点。给 208 是留出省略号落脚的地方。**这一组控件换了就要重量。**
  private static let toolbarClearance: CGFloat = 192

  /// 标题下面留给「内容化开」的那条带子：滚动边缘效果就画在这块安全区里。
  ///
  /// **它就是「留白」和「模糊」共用的那块地方**，所以这个数就是这个旋钮：调大看得见内容在标题
  /// 下面化开，调小布局更紧。2 是贴着来的一档 —— 只够在正文上缘压出一道几乎看不见的过渡；
  /// 要看见明显的过渡带在 20 上下，0 则完全没有。
  private static let fade: CGFloat = 2

  private var workspaceName: String {
    let name = URL(fileURLWithPath: settings.workspacePath).lastPathComponent
    return name.isEmpty ? settings.workspacePath : name
  }

  @ViewBuilder
  private var content: some View {
    if !session.items.isEmpty {
      transcript
    } else if session.opening {
      openingState
    } else {
      emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// 还没打开：日志正在后台读。
  ///
  /// **空栏和「还没打开」是两件不同的事**，而它们在屏幕上是同一种白。一句话就够，不要转圈 ——
  /// 这里的等待是毫秒级的，一个出现又消失的转圈读起来是一次闪，而读者要的只是「它在做事」。
  private var openingState: some View {
    Text("正在打开会话…")
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - 缺工作区的提示行

  /// 这是一条**警告**，不是内容块：用橙色底把自己和对话里的灰卡片区分开。
  private var setupHint: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
        .accessibilityHidden(true)
      Text(settings.workspacePath.isEmpty
           ? "还没有工作区：Wei 需要一个文件夹才能干活。"
           : "工作区不在了：\(settings.workspacePath)")
        .font(.callout)
        .lineLimit(2)
      Spacer(minLength: 8)
      Button("选择文件夹") { onOpenSettings() }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(Color.orange.opacity(0.12))
    // `.contain`：合并会把「选择文件夹」那颗按钮吃掉，读屏的人于是只能听到一句警告。
    .accessibilityElement(children: .contain)
  }

  // MARK: - 历史

  private var transcript: some View {
    // **一份快照算到底。** 行闭包是 `LazyVStack` 在之后的布局里才求值的，那时 `session.items`
    // 已经是另一条会话的了（切会话就是换一份 Run）。行里若再读一次 `session.items`，
    // 拿到的是过期索引：轻则时间分隔画错，重则当场
    // `Index out of range`（实测：⌘N 新建会话必崩，栈落在 `showsTimeSeparator(at:)`）。
    let items = session.items
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 8) {
        if session.hasEarlier {
          earlierRow
        }
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          let showsTime = showsTimeSeparator(in: items, at: index)
          if showsTime {
            TimeSeparator(date: item.date)
          }
          TranscriptRow(item: item) { detail = $0 }
            // 一轮 = 一条目标加它引发的一切。轮与轮之间拉开，轮内收紧，
            // 一眼能看出「这几个动作属于同一句话」（时间分隔已经拉开了就不再叠）。
            .padding(.top, showsTime || !startsExchange(in: items, at: index) ? 0 : 16)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 16)
      // **行属于它那条会话，而行 id 自己没说这件事。** 行号是**每条会话各自**从 1 数起的
      // （见 SessionModel.Run.counter），于是两条会话交给这个列表的是同一批身份；而 SwiftUI
      // 对「身份没变」的视图保留它自己的 @State —— 读者在一条会话里展开的脚本，会在另一条
      // 会话里以展开的样子回来。按会话给这一叠加身份，就没有东西可以跨会话带过去。
      //
      // 挂在 LazyVStack 上、不挂在 ScrollView 上：滚动位置和贴底那条规则属于这一栏，
      // 给 ScrollView 换身份会把它们一起换掉。
      .id(session.sessionID)
    }
    // 限宽只用一个修饰符，且挂在 ScrollView 自己身上：挂在滚动内容上时，
    // 内容一旦长到真的能滚，容器宽度会被算成窗口宽 —— 整块内容居中后两侧被裁掉。
    .containerRelativeFrame(.horizontal) { width, _ in min(width, Metric.readingMeasure) }
    // 贴底：新内容和流式增量都跟着走，不用手写 scrollTo（那要额外找时机）。
    .defaultScrollAnchor(.bottom)
    .scrollPosition($scrollTarget)
    // 两个读数：滚到哪了、内容多高。分页的决定从它们做出来 —— 回调里的值是临时的，
    // 而「要不要再翻一页」是一个要和落位那一下对上的决定。
    .onScrollGeometryChange(for: TranscriptGeometry.self) { geometry in
      TranscriptGeometry(offset: geometry.contentOffset.y,
                         height: geometry.contentSize.height,
                         viewport: geometry.containerSize.height)
    } action: { _, now in
      // **只有「读者自己往上滚了」才算数。** 偏移在别的时候也会变：落到末尾、前面插进一页、
      // 内容长高 —— 那些都不是「我要看更早的」。少了这一条，打开一条长会话会在落位之前
      // 先报一次 offset≈0，于是同一帧里连着把好几页都读出来。
      let movedUp = lastOffset.map { now.offset < $0 } ?? false
      offset = now.offset
      contentHeight = now.height
      lastOffset = now.offset
      // 「已经有东西可以滚」是另一条必须的：一页装不满屏幕的会话，出口是顶上那一行按钮，
      // 而不是让自动加载一路把历史全要出来。
      if movedUp, now.height > now.viewport + 1, now.offset < Self.earlierTrigger {
        requestEarlier()
      }
    }
    // **一页落下来不该让读者的眼睛跟着走。** 在视口上方插入内容会让内容变高，而滚动视图
    // 保留它原来的偏移 —— 读者正在读的那一行于是向下滑走，滑走的量正好是新插进来的高度。
    // 把那一段加回偏移里，位置就不动。只在「有一页正在路上」时做：别的时候行数变多是
    // 新的内容从底下长出来，那时候动偏移会和贴底打架。
    .onChange(of: session.items.count) { old, new in
      guard awaitingPage, new > old else { return }
      awaitingPage = false
      let added = contentHeight - heightAtRequest
      guard added > 0 else { return }
      scrollTarget.scrollTo(y: offset + added)
    }
    .onChange(of: session.sessionID) { _, _ in
      awaitingPage = false
      // 换了一条会话，「上一次的偏移」就不再是同一份内容上的读懂了 —— 留着它，
      // 新会话的第一次报数会被当成一次「往上滚」。
      lastOffset = nil
    }
    // 内容从标题下面**淡**出去，而不是被一条硬边切断。`soft` 是这一档里最轻的那个：
    // 标题条已经把安全区缩到最小（见 conversationTitleBar），过渡就交给这层效果。
    .scrollEdgeEffectStyle(.soft, for: .top)
  }

  /// 更早的内容在顶上：能要就给一个动作，正在要就说它正在来。
  ///
  /// 它是自动翻页的**出口**而不只是提示：一页装不满屏幕的会话滚不动，于是触发不了
  /// 「到顶了再要一页」，而那时候读者仍然得有一条路能往回读。
  @ViewBuilder
  private var earlierRow: some View {
    HStack(spacing: 0) {
      Spacer(minLength: 0)
      if session.loadingEarlier {
        Text("正在载入更早的内容…")
          .font(.callout)
          .foregroundStyle(.secondary)
      } else {
        Button("载入更早的内容") { requestEarlier() }
          .buttonStyle(.link)
          .font(.callout)
      }
      Spacer(minLength: 0)
    }
    .padding(.bottom, 8)
  }

  /// 去要上一页。两处会叫它：读者往上滚到顶、以及顶上那一行按钮。
  ///
  /// **只有真的发出了请求才立 `awaitingPage`。** 立了却没人回应（比如模型那边判断这一页是空的）
  /// 就等于把后面每一次请求都锁住 —— 那是一个没有出口的状态。
  private func requestEarlier() {
    guard session.hasEarlier, !session.loadingEarlier, !awaitingPage else { return }
    let height = contentHeight
    guard session.loadEarlier() else { return }
    heightAtRequest = height
    awaitingPage = true
  }

  /// 滚动视图的三个读数。分页的决定是拿它们做出来的 —— 决定不能从回调里的临时值做。
  private struct TranscriptGeometry: Equatable {
    let offset: CGFloat
    let height: CGFloat
    let viewport: CGFloat
  }

  /// 跨度拉开或跨天才补一条时间，不逐条挂 —— 见 `TimeSeparator`。
  private func showsTimeSeparator(in items: [SessionModel.Item], at index: Int) -> Bool {
    guard index > 0, items.indices.contains(index) else { return true }
    return items[index].date.timeIntervalSince(items[index - 1].date) >= TimeSeparator.gap
  }

  /// 一条用户消息就是一轮的开始。
  private func startsExchange(in items: [SessionModel.Item], at index: Int) -> Bool {
    guard index > 0, items.indices.contains(index) else { return false }
    if case .user = items[index] { return true }
    return false
  }

  // MARK: - 空状态

  /// 空状态必须给出能点的下一步，而不是只报告「没有内容」。
  private var emptyState: some View {
    ContentUnavailableView {
      Label("说一句你想让它做的事", systemImage: "text.bubble")
    } description: {
      Text("运行中再发一条消息就是插话，不会打断当前步骤。")
    } actions: {
      VStack(spacing: 8) {
        Button("统计这个工作区里还剩多少待办") { start("统计这个工作区里还剩多少待办") }
        Button("给这个项目补一份 README") { start("给这个项目补一份 README") }
      }
      .disabled(!settings.hasWorkspace)
    }
    .padding(24)
  }

  private func start(_ goal: String) {
    session.composer = goal
    session.send()
  }
}
