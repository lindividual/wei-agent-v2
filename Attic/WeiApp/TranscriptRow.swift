import AgentCore
import AgentHarness
import SwiftUI
import WeiDesign

/// 对话流里的一条。正文只讲「它说了什么、做了什么」，**细节收进弹窗**。
///
/// 对齐规则只有两条：图标落在 0 那条**图标线**上，正文落在 `Metric.textLine`
/// 那条**正文线**上。
///
/// **细节一律不在行里展开**（脚本、输出、思考全文）：那些东西动辄几百上千行，在行里展开会把
/// 对话里真正要读的下一句话顶出屏幕，收起时又会把读者正在读的位置推走。弹窗自己滚，关掉即复原 ——
/// 见 `DetailSheet`。
struct TranscriptRow: View {
  let item: SessionModel.Item
  /// 打开一条细节。**弹窗归转录所有，不归这一行。**
  ///
  /// 行是会**被回收**的：LazyVStack 把滚出视口的行销毁，读者要是正好在读它的细节
  /// （模型还在往下写，这一行被推了上去），弹窗会跟着一起消失。所以这里只往上喊一声，
  /// 由 ConversationView 拿着那个弹窗 —— 它跟的是会话，不会被回收。
  var onDetail: (Detail) -> Void = { _ in }

  var body: some View {
    content
  }

  @ViewBuilder
  private var content: some View {
    switch item {
    case let .user(_, _, text, images, isSteer):
      HStack(alignment: .top) {
        Spacer(minLength: 60)
        VStack(alignment: .trailing, spacing: 6) {
          if isSteer {
            Label("插话", systemImage: "text.append")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
          // 图片在气泡**上面**：先看是什么，再看说了什么。写这句话的人，
          // 那句话通常是关于这张图的。
          if !images.isEmpty {
            SentPictures(images: images)
          }
          // 点了名的技能：日志里存的是**模型真正读到的那一段**（一份可能上万字的说明书），
          // 而读者自己敲的只有两个词。所以按当初写出去的那个形状拆回去再画（见 SkillExpansion.parts）。
          if let skill = SkillExpansion.parts(of: text) {
            skillBubble(skill)
          } else if !text.isEmpty {
            // 只发一张图、一个字都不写，是很正常的一句话 —— 那时不该有一个空气泡。
            Text(text)
              .textSelection(.enabled)
              .padding(.horizontal, 12)
              .padding(.vertical, 8)
              // 用户气泡的底走品牌洗色 token（插话是另一件事，保留橙色的警示语义）
              .background(isSteer ? Color.orange.opacity(0.18) : Wei.Palette.highlightWash,
                          in: .rect(cornerRadius: 14))
          }
        }
      }
      // 有图时不能 `.combine`：那会把缩略图那几个按钮并成一个元素，
      // 读屏的人于是打不开任何一张。没有图时保持一条完整的「你：……」。
      .accessibilityElement(children: images.isEmpty ? .combine : .contain)
      .accessibilityLabel(userLabel(text: text, images: images, isSteer: isSteer))

    case let .assistant(_, _, text, streaming):
      gutterRow {
        Image(systemName: streaming ? "ellipsis.bubble" : "bubble.left")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      } content: {
        // 回答是唯一走 markdown 的一行：它通常带代码、列表和标题，而别的行要么是读者
        // 自己写的原话，要么有自己的排版（见 MarkdownText 开头那段）。
        if text.isEmpty {
          Text("…").textSelection(.enabled)
        } else {
          MarkdownText(text: text, settled: !streaming)
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(streaming ? "Wei 正在回复：\(text)" : "Wei：\(text)")

    case let .thinking(_, _, text, streaming):
      // 思考**到达时画末尾三行**（正在写的那几个字才是读者想看的），停下来之后折成一行。
      // 实时渲染整段思考等于把读者不该读的文本按「正在读」的规格排版。
      //
      // **但流式期间那三行必须是一个定高的槽，不能是「长出来的三行」。** 从前它是自由高度：
      // 行数随内容在 1~3 之间变，同一个槽的高低还会因为换行位置差出几十点；而画面钉在底部
      // （见 ConversationView 的 defaultScrollAnchor），它每高一像素，上面一整列字就被推一像素 ——
      // 于是模型每想一个字，整屏抖一次。原型里量过：同一段流，自由高度那一版尾部在 62~142 点之间跳，
      // 定高槽是 82 点，一点不动（docs/conversation-prototype.html 的「思考尾部」对照）。
      gutterRow {
        Image(systemName: "brain")
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      } content: {
        VStack(alignment: .leading, spacing: 4) {
          if streaming {
            Text("思考中…")
              .font(.callout)
              .foregroundStyle(.secondary)
            liveThinkingSlot(text)
          } else if text.isEmpty {
            Text("思考过程")
              .font(.callout)
              .foregroundStyle(.secondary)
          } else {
            // 想完之后折成一行：那一段推理不在行里摊开 —— 它可能上万字，
            // 而读者要的是「它想过什么」，随时可以打开看（见 DetailSheet）。
            detailLink("查看思考过程（\(text.count) 字）", icon: "text.alignleft") {
              Detail(title: "思考过程", sections: [
                .init(text: text, monospaced: false),
              ])
            }
          }
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(streaming ? "Wei 正在思考" : "Wei 的思考过程")

    case let .code(_, _, source, outcome):
      actionRow(title: "执行脚本", kind: "code",
                status: SessionModel.status(of: outcome), detail: runNotice(outcome)) {
        // 脚本、返回值、打印输出说的是同一步，所以开在**同一个**弹窗里，分小节。
        // 标签要说清弹窗里有什么：只写「查看脚本」，读者就不知道输出也在里面。
        let hasOutput = !outcome.value.isEmpty || !outcome.log.isEmpty
        detailLink(hasOutput ? "查看脚本与输出" : "查看脚本（\(source.count) 字符）",
                   icon: "chevron.left.forwardslash.chevron.right") {
          Detail(title: "执行脚本", sections: scriptSections(source: source, outcome: outcome))
        }
      }

    case let .effect(_, _, title, kind, outcome):
      let parts = SessionModel.present(kind: kind, outcome: outcome)
      // **行里只留一句话。** 一步的结果常常是整篇文件、整段输出：把开头两百字铺在行里，
      // 一屏就只剩下这些字。所以 ——
      //   说得完的（「命令已完成（退出码 0）」）照说；
      //   说不完的只报**规模**（「577 行 · 2.9 KB」），全文进弹窗。
      //
      // 判断与规模都拿**原始结果**算，而不是 `parts.summary`：那一份被截到 200 字，
      // 拿它量出来的行数和字节数是错的（文件越大量得越不像）。
      let raw = parts.output.isEmpty ? outcome.detail : parts.output
      let contentLike = !SessionModel.fitsOneLine(raw)
      // exec 是唯一的例外：它的那句摘要是「退出码 0」——**那才是这一步的结论**，
      // 永远留在行里；输出多大是次要的。别的能力返回的是内容本身，一行说不完就只报规模。
      let gist = kind == "exec" ? parts.summary
                                 : (contentLike ? SessionModel.sizeText(raw) : parts.summary)
      actionRow(title: title, kind: kind,
                status: SessionModel.status(of: outcome.status),
                detail: gist) {
        if contentLike || !parts.output.isEmpty {
          detailLink("查看详情（\(lineCount(raw)) 行）", icon: "text.alignleft") {
            Detail(title: title, sections: effectSections(raw: raw, output: parts.output,
                                                          contentLike: contentLike))
          }
        }
      }

    case let .wait(_, _, seconds):
      actionRow(title: "等一会儿", kind: "wait", status: .done,
                detail: String(format: "%.0f 秒", seconds)) { EmptyView() }

    case let .approval(_, _, scope, decision):
      let name = AccessScope(rawValue: scope).map(SessionModel.scopeName) ?? scope
      actionRow(title: decision == .approved ? "已允许\(name)" : "已拒绝\(name)", kind: "approval",
                status: decision == .approved ? .done : .denied, detail: "") { EmptyView() }

    case let .notice(_, _, text):
      gutterRow {
        Image(systemName: "arrow.clockwise")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      } content: {
        Text(text)
          .font(.callout)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }

    case let .error(_, _, kind, message):
      // 错误那句话说在行里（就近、可行动），但它也可能是整段服务端返回：
      // 一行放得下就照说，放不下就只留第一行，全文进弹窗。
      let roomy = SessionModel.fitsOneLine(message)
      card(title: SessionModel.errorTitle(kind), status: .failed,
           detail: roomy ? message : firstLine(message)) {
        if !roomy {
          detailLink("查看详情（\(lineCount(message)) 行）", icon: "text.alignleft") {
            Detail(title: SessionModel.errorTitle(kind),
                   sections: [.init(text: message, monospaced: false)])
          }
        }
      }
    }
  }

  /// 读者这条消息的读屏文案。**意图，不是外观**（AGENTS §6）：说的是谁、说了什么、附了几张图，
  /// 而不是「气泡」。一个只发了图没写字的读者，也要能被听成一句话。
  private func userLabel(text: String, images: [ImagePart], isSteer: Bool) -> String {
    var parts: [String] = []
    if let skill = SkillExpansion.parts(of: text) {
      // 读屏的人不该听到一万字的说明书：说的是**意图**（用了哪个技能），不是它的内容。
      parts.append("载入技能「\(skill.name)」")
      if !skill.args.isEmpty { parts.append(skill.args) }
    } else if !text.isEmpty {
      parts.append(text)
    }
    if !images.isEmpty { parts.append("附 \(images.count) 张图") }
    return "\(isSteer ? "你插话" : "你")：\(parts.joined(separator: "，"))"
  }

  /// 一条点名技能的消息怎么画：一个标签说出用的是哪个技能，读者自己的话照旧是气泡，
  /// 说明书折起来。
  ///
  /// 折起来不是「省地方」：正文是一份可能一万两千字的文档，摊开会把对话里真正要读的下一句话
  /// 顶出屏幕；而限了行数就得给读全文的路（AGENTS §6），所以标题上带着字数、点开就是全文。
  private func skillBubble(_ skill: (name: String, args: String, body: String)) -> some View {
    VStack(alignment: .trailing, spacing: 6) {
      Label("技能「\(skill.name)」", systemImage: "book.closed")
        .font(.subheadline)
        .foregroundStyle(.secondary)
      if !skill.args.isEmpty {
        Text(skill.args)
          .textSelection(.enabled)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(Wei.Palette.highlightWash, in: .rect(cornerRadius: 14))
      }
      // 技能正文也是一份可能上万字的文档：查看看全文走弹窗，与一步的细节同一个出口。
      detailLink("查看技能内容（\(skill.body.count) 字）", icon: "book.closed") {
        Detail(title: "技能「\(skill.name)」", sections: [.init(text: skill.body, monospaced: false)])
      }
    }
  }

  /// 流式思考的**三行定高槽**。
  ///
  /// **高度是版式，不是内容。** 槽高由一根看不见的尺子顶出来（`liveThinkingLines` 行同样字号的文字），
  /// 里面的字只决定「显示的是哪几个字」，永远决定不了这一块多高。这样每来一个 token，
  /// 画面都不会重排 —— 上面的内容也就不会跟着动。
  ///
  /// 取的是**末尾**那几个字：正在写的那几个字才是读者想看的。字多了从**头部**截（`truncationMode(.head)`），
  /// 因为要留住的是最新那一头，而不是最旧那一头。
  ///
  /// 文字贴底：新字从槽底往上顶，跟终端里 tail 的观感一致，也是「还在写」的动感来源。
  /// 尺子三行是跟着系统字号长的，读者把字号调大，槽跟着长（AGENTS §4）。
  private func liveThinkingSlot(_ text: String) -> some View {
    ZStack(alignment: .bottomLeading) {
      // 尺子：看不见，但占着三行的高度。
      Text(Array(repeating: "尺", count: Self.liveThinkingLines).joined(separator: "\n"))
        .font(.callout)
        .lineLimit(Self.liveThinkingLines)
        .hidden()
        .accessibilityHidden(true)
      Text(String(text.suffix(Self.liveThinkingCharacters)))
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(Self.liveThinkingLines)
        .truncationMode(.head)
        .frame(maxWidth: .infinity, alignment: .bottomLeading)
    }
    // 一秒变八次的东西对读屏是噪声：它跟不上，只会把别的话淹掉。
    // 入口是上面那一行「思考中…」（以及整行的 accessibilityLabel）。
    .accessibilityHidden(true)
  }

  /// 槽有几行。
  private static let liveThinkingLines = 3
  /// 槽里最多从末尾取多少个字。取多了也只是被 `.head` 截掉，取少了槽会显得没在动。
  private static let liveThinkingCharacters = 160

  // MARK: - 两条基准线

  /// 图标挂在图标线（0）上，正文落在正文线（`Metric.textLine`）上。
  ///
  /// 对齐用的是**首行基线**，不是顶边。顶边对齐看着「差不多」，量出来差 2~3 个点：
  /// 图标是 12 点的 SF Symbol、旁边的字是 13 点，两个行盒一样高，**字形的墨却不一样高** ——
  /// 于是图标看起来往上飘。改成基线对齐之后，4 倍渲染下实测差在 1 个点以内
  /// （剩下的那点差是字形本身不对称：doc.text 这种带折角的图标，墨本来就不居中）。
  private func gutterRow<Icons: View, Content: View>(
    @ViewBuilder icons: () -> Icons,
    @ViewBuilder content: () -> Content
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Metric.iconGap) {
      icons().frame(width: Metric.iconSlot)
      content()
      Spacer(minLength: 0)
    }
  }

  /// 一条动作：**轻行，不是卡片**。
  ///
  /// 卡片那套（有底、有边、有内边距）是给**正文**的排版；而正文是「说了什么」、动作是「做了什么」，
  /// 两条线不该长得一样。一屏里动作往往比正文多，每个都立成一个方块，读下来是一堆盒子，
  /// 还会让人以为「做」和「说」是同一个层级的东西。
  ///
  /// 所以平时它是一行：图标在图标线（回答「读、写还是运行」）、标题与状态在正文线、
  /// 上面一条发丝把它和上一条分开；输出本来就折着，想看就点开 —— 不必再立一个盒子。
  /// 对照见 docs/conversation-prototype.html 的「动作块 卡片 / 轻行」。
  private func actionRow<Content: View>(title: String, kind: String, status: StepStatus,
                                        detail: String, @ViewBuilder content: () -> Content) -> some View {
    // **发丝在图标行外面。** 它曾经画在正文那一列里，于是图标是对齐到「发丝那一行的顶」，
    // 而标题在发丝下面隔着一档 —— 图标就比文字高了几个点。图标要和**文字**对齐，
    // 所以发丝自己占一行，图标和标题从同一条顶线开始。
    VStack(alignment: .leading, spacing: 4) {
      // 发丝从正文线开始，到右缘结束：它分开的是「两条动作」，不是「两个盒子」。
      Divider().padding(.leading, Metric.textLine)
      gutterRow {
        Image(systemName: SessionModel.kindSymbol(kind))
          .font(.callout)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      } content: {
        VStack(alignment: .leading, spacing: 4) {
          // 标题在前、状态在**右缘**：一列动作扫下来，状态是一条对齐的列，
          // 而不是跟在每句话后面的一个尾巴（对照见原型的「动作块 轻行」）。
          HStack(spacing: 8) {
            Text(title)
              .font(.body.weight(.medium))
              .lineLimit(2)
            Spacer(minLength: 8)
            StatusBadge(status: status)
          }
          if !detail.isEmpty {
            Text(detail)
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  /// 卡片：方块左缘落在正文线上（`CardSurface` 负责），内部文字再由内边距缩进一层。
  ///
  /// 现在只有**出错**走这条路：错误是少数、且需要被一眼看到的东西，值得一个盒子；
  /// 日常动作是多数，它们走 `actionRow`（AGENTS §5：用空白与分隔线做分组，相关控件聚在一组）。
  private func card<Content: View>(title: String, status: StepStatus,
                                   detail: String, @ViewBuilder content: () -> Content) -> some View {
    CardSurface {
      VStack(alignment: .leading, spacing: 8) {
        // 标题与它的说明是一对，贴紧；说明与下面的内容分开一档
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 8) {
            Text(title)
              .font(.headline)
              .lineLimit(2)
            Spacer(minLength: 8)
            StatusBadge(status: status)
          }
          if !detail.isEmpty {
            Text(detail)
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        content()
      }
    }
  }

  // MARK: - 细节（弹窗里看）

  /// 一步的细节：打开弹窗看，**不在行里展开**。
  ///
  /// 按钮上带**规模**（多少字符、多少行）：读者得先知道自己要点开多大的东西，
  /// 否则「查看输出」和「查看输出（400 行）」在按下之前长得一模一样。
  private func detailLink(_ label: String, icon: String,
                          _ detail: @escaping () -> Detail) -> some View {
    Button { onDetail(detail()) } label: {
      Label(label, systemImage: icon)
    }
    .buttonStyle(.link)
    .font(.callout)
  }

  /// 弹窗里的内容。`title` 是弹窗标题，`sections` 是里面那几节。
  struct Detail: Identifiable {
    let id = UUID()
    let title: String
    let sections: [DetailSheet.Section]
  }

  /// 一步脚本的全部细节：脚本自己，加上它回传的返回值与打印输出。
  /// 三样说的是同一步，所以放在一个弹窗里分节，而不是各开一个。
  private func scriptSections(source: String, outcome: RunOutcome) -> [DetailSheet.Section] {
    var sections: [DetailSheet.Section] = [.init(text: source, monospaced: true)]
    if !outcome.value.isEmpty, outcome.status == .ok {
      sections.append(.init(title: "返回值", text: outcome.value, monospaced: true))
    }
    if !outcome.log.isEmpty {
      sections.append(.init(title: "打印输出", text: outcome.log, monospaced: true))
    }
    return sections
  }

  /// 一段文字有几行。给按钮上的规模提示用。
  private func lineCount(_ text: String) -> Int {
    text.split(separator: "\n", omittingEmptySubsequences: false).count
  }

  /// 长结果只留第一行在行里（错误那类：它必须就近可读，不能只剩一个规模数字）。
  private func firstLine(_ text: String) -> String {
    let line = text.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
    return line.count > 96 ? String(line.prefix(96)) + "…" : line
  }

  /// 一步结果进弹窗时的分节：**返回**（当它长得一行说不完）与**输出**。
  ///
  /// `raw` 是这一行真正拿到的那份结果（读文件时就是文件内容本身，会被工具箱按预算截过），
  /// 不是 `present` 截到 200 字的那一份 —— 弹窗存在的意义就是「看全部」，再截一次就白开了。
  private func effectSections(raw: String, output: String,
                              contentLike: Bool) -> [DetailSheet.Section] {
    var sections: [DetailSheet.Section] = []
    if contentLike {
      // 读文件、列目录、搜代码的结果都是机器排过版的文本，按等宽排。
      sections.append(.init(title: "返回", text: raw, monospaced: true))
    }
    if !output.isEmpty {
      sections.append(.init(title: "输出", text: output, monospaced: true))
    }
    return sections
  }

  /// 完成态的细节和绿色对勾说的是同一件事，不必重复；只有出问题才留一句解释。
  private func runNotice(_ outcome: RunOutcome) -> String {
    switch outcome.status {
    case .ok: return ""
    case .syntaxError: return "脚本有语法错误，没有执行"
    case .runtimeError: return "脚本运行出错"
    case .timeout: return "脚本超时被中断"
    case .outOfMemory: return "脚本超出内存上限"
    case .cancelled: return "脚本已取消"
    }
  }
}
