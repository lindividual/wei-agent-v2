import AgentHarness
import AppKit
import SwiftUI
import WeiMarkdown

/// 把 markdown 的块画出来。
///
/// 走这条路的只有**回答**（见 TranscriptRow 里那一条）。读者自己写的话、思考过程、工具输出
/// 都有自己的排版或本来就是原样的字 —— 给它们再做一次解析，只是多一层可能出错的翻译。
///
/// 每一块都画：认得出但这里画不了的写法（表格里的图片、超过三级的标题）由解析层降级成
/// 文字落进块里，而不是消失 —— 一块画不出来就是答案少了一段。
struct MarkdownText: View {
  let text: String
  /// 这一行写完了吗。
  ///
  /// 只有写完的行进缓存：流式那一行每来一个 token 就是一段新文本，缓存它只会把有用的那些
  /// 挤出去，而它下一秒就被下一段取代。
  var settled: Bool = true

  var body: some View {
    let blocks = settled ? MarkdownCache.blocks(of: text) : Markdown.blocks(text)
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        MarkdownBlock(block: block)
      }
    }
    .textSelection(.enabled)
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// 一个块。
private struct MarkdownBlock: View {
  let block: Markdown.Block

  var body: some View {
    switch block {
    case let .paragraph(spans):
      Text(Styled.spans(spans))
        .font(.body)
        .fixedSize(horizontal: false, vertical: true)

    case let .heading(level, spans):
      Text(Styled.spans(spans))
        .font(Self.headingFont(level))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, level <= 2 ? 4 : 2)

    case let .code(lang, text):
      MarkdownCode(lang: lang, text: text)

    case let .bullets(items):
      MarkdownList(items: items, ordered: false)

    case let .numbers(start, items):
      MarkdownList(items: items, ordered: true, start: start)

    case let .quote(blocks):
      MarkdownQuote(blocks: blocks)

    case .rule:
      Rectangle()
        .fill(.quaternary)
        .frame(height: 1)
        .padding(.vertical, 2)

    case let .table(header, rows, align):
      MarkdownTable(header: header, rows: rows, align: align)
    }
  }

  /// 标题用系统文字样式排，不写死字号（AGENTS §4）：一级是这一屏最大的一档，
  /// 往下递减，最后落在正文那一档上 —— 再深的标题也不该比它下面的段落还小。
  private static func headingFont(_ level: Int) -> Font {
    switch level {
    case 1: return .title3.weight(.semibold)
    case 2: return .headline
    default: return .subheadline.weight(.semibold)
    }
  }
}

/// 围栏代码：语言标签 + 等宽的正文。
///
/// 代码**横向滚，不折行**：折了行的代码，缩进就不再是它写的意思。语言只有写了才画标签 ——
/// 一个空标签是一个什么都没说的标签。
private struct MarkdownCode: View {
  let lang: String
  let text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !lang.isEmpty {
        Text(lang)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        Text(text)
          .font(.system(.body, design: .monospaced))
          .textSelection(.enabled)
          .padding(8)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary, in: .rect(cornerRadius: 8))
  }
}

/// 列表。项目符号由这里画，不用 markdown 原文 —— 列表项是一个**容器**，
/// 它里面第二段话属于这一项，直接画原文会把那段话排到列表外面去。
private struct MarkdownList: View {
  let items: [[Markdown.Block]]
  let ordered: Bool
  var start: Int = 1

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(ordered ? "\(start + index)." : "•")
            .font(.system(.body, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(minWidth: 18, alignment: .trailing)
          VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(item.enumerated()), id: \.offset) { _, block in
              MarkdownBlock(block: block)
            }
          }
        }
      }
    }
  }
}

private struct MarkdownQuote: View {
  let blocks: [Markdown.Block]

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        MarkdownBlock(block: block)
      }
    }
    .padding(.leading, 10)
    .foregroundStyle(.secondary)
    .overlay(alignment: .leading) {
      Rectangle().fill(.quaternary).frame(width: 2)
    }
  }
}

/// 表格。列宽由 Grid 自己对齐，每列的对齐方式是源里写的那一个（冒号的位置）。
private struct MarkdownTable: View {
  let header: [[Markdown.Span]]
  let rows: [[[Markdown.Span]]]
  let align: [Markdown.Align]

  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
      GridRow {
        ForEach(Array(header.enumerated()), id: \.offset) { index, cell in
          Text(Styled.spans(cell))
            .font(.headline)
            .gridColumnAlignment(alignment(at: index))
        }
      }
      Divider().gridCellColumns(max(header.count, 1))
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        GridRow {
          ForEach(Array(row.enumerated()), id: \.offset) { index, cell in
            Text(Styled.spans(cell))
              .gridColumnAlignment(alignment(at: index))
          }
        }
      }
    }
  }

  private func alignment(at index: Int) -> HorizontalAlignment {
    guard index < align.count else { return .leading }
    switch align[index] {
    case .left: return .leading
    case .center: return .center
    case .right: return .trailing
    }
  }
}


/// markdown 的解析结果，按**原文**留着。
///
/// 一条回答停下来之后它的字就不再变，而滚动会让同一行反复进出屏幕 —— 每进出一次就重新解析
/// 一遍 markdown 是白花的钱。缓存只留最近用到的那些：一条会话里几百条回答的解析结果全留着，
/// 是拿内存换一次本来就很便宜的重复。
///
/// 带锁而不是 `@MainActor`：`View.body` 没有主线程隔离的保证，而这里只是几个字典操作。
private enum MarkdownCache {
  /// 留多少条。比任何一屏能同时看见的行数大几倍，也远小于一条长会话的行数。
  private static let limit = 128
  private static let lock = NSLock()
  // 两个 var 的所有读写都在 lock 内；nonisolated(unsafe) 声明这个事实。
  nonisolated(unsafe) private static var entries: [String: [Markdown.Block]] = [:]
  nonisolated(unsafe) private static var order: [String] = []

  static func blocks(of text: String) -> [Markdown.Block] {
    lock.lock()
    if let hit = entries[text] {
      lock.unlock()
      return hit
    }
    lock.unlock()
    // 解析在锁外：它是这里唯一花时间的部分，而同一个 key 被两条线程各解析一次是无害的。
    let parsed = Markdown.blocks(text)
    lock.lock()
    if entries.updateValue(parsed, forKey: text) == nil {
      order.append(text)
      while order.count > limit { entries.removeValue(forKey: order.removeFirst()) }
    }
    lock.unlock()
    return parsed
  }
}

/// 行内 span 变属性文本。
///
/// 累加而不是递归下降：解析层交出来的就是扁平的 span 列表，所以
/// 「粗体里套斜体」是一层叠一层地应用属性，一遍就够。
private enum Styled {
  static func spans(_ spans: [Markdown.Span]) -> AttributedString {
    var out = AttributedString()
    for span in spans { out.append(one(span)) }
    return out
  }

  private static func one(_ span: Markdown.Span) -> AttributedString {
    switch span {
    case let .text(value):
      return AttributedString(value)

    case let .code(value):
      var out = AttributedString(value)
      out.font = .system(.body, design: .monospaced)
      // 具体颜色而不是层级样式：属性里放的是 Color，而层级样式只在视图里解析得出。
      out.backgroundColor = Color(nsColor: .quaternaryLabelColor).opacity(0.18)
      return out

    case let .emph(inner):
      var out = spans(inner)
      out.inlinePresentationIntent = .emphasized
      return out

    case let .strong(inner):
      var out = spans(inner)
      out.inlinePresentationIntent = .stronglyEmphasized
      return out

    case let .strike(inner):
      var out = spans(inner)
      out.strikethroughStyle = .single
      return out

    case let .link(target, inner):
      var out = spans(inner)
      // 只认能打开的 scheme：模型可以写 javascript:，那种链接画成一个按不动的按钮
      // 还不如画成一个词。
      if let url = URL(string: target), let scheme = url.scheme?.lowercased(),
         ["http", "https", "mailto"].contains(scheme) {
        out.link = url
      }
      out.foregroundColor = .accentColor
      out.underlineStyle = .single
      return out
    }
  }
}
