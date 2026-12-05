import SwiftUI
import WeiMarkdown

/// 把 WeiMarkdown 解析出的块树画成 SwiftUI。
/// 之前三处界面用 `AttributedString(markdown:)` 只渲染行内语法 —— 代码块没有底色、
/// 列表没有项目符号、引用没有竖线。块级结构（围栏代码/列表/引用/表格）在这里补上。
struct MarkdownView: View {
  let text: String

  var body: some View {
    MarkdownBlocks(blocks: Markdown.blocks(text))
  }
}

private struct MarkdownBlocks: View {
  let blocks: [Markdown.Block]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        BlockView(block: block)
      }
    }
  }
}

private struct BlockView: View {
  let block: Markdown.Block

  var body: some View {
    switch block {
    case .paragraph(let spans):
      Text(MarkdownInline.attributed(spans))
        .font(.body)
        .lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)

    case .heading(let level, let spans):
      Text(MarkdownInline.attributed(spans))
        .font(Self.headingFont(level))
        .fixedSize(horizontal: false, vertical: true)

    case .code(let lang, let code):
      codeBlock(lang: lang, code: code)

    case .bullets(let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").foregroundStyle(.secondary)
            MarkdownBlocks(blocks: item)
          }
        }
      }

    case .numbers(let start, let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(start + index).")
              .foregroundStyle(.secondary)
              .monospacedDigit()
            MarkdownBlocks(blocks: item)
          }
        }
      }

    case .quote(let inner):
      HStack(alignment: .top, spacing: 10) {
        RoundedRectangle(cornerRadius: 1.5)
          .fill(Color(platformColor: .weiSeparatorColor))
          .frame(width: 3)
        MarkdownBlocks(blocks: inner)
      }
      .padding(.vertical, 2)

    case .rule:
      Divider()

    case .table(let header, let rows, let align):
      table(header: header, rows: rows, align: align)
    }
  }

  private static func headingFont(_ level: Int) -> Font {
    switch level {
    case 1: return .title3.weight(.semibold)
    case 2: return .headline
    default: return .callout.weight(.semibold)
    }
  }

  private func codeBlock(lang: String, code: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if !lang.isEmpty {
        Text(lang)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 10)
          .padding(.top, 6)
      }
      ScrollView(.horizontal, showsIndicators: false) {
        Text(code)
          .font(.callout.monospaced())
          .lineSpacing(2)
          .textSelection(.enabled)
          .padding(10)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(platformColor: .weiTextBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .stroke(Color(platformColor: .weiSeparatorColor))
    )
  }

  private func table(header: [[Markdown.Span]], rows: [[[Markdown.Span]]],
                     align: [Markdown.Align]) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
      GridRow {
        ForEach(Array(header.enumerated()), id: \.offset) { index, cell in
          Text(MarkdownInline.attributed(cell))
            .font(.callout.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: Self.gridAlignment(align, at: index))
        }
      }
      if !rows.isEmpty {
        Divider().gridCellColumns(max(header.count, 1))
      }
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        GridRow {
          ForEach(Array(header.indices), id: \.self) { index in
            Text(MarkdownInline.attributed(row[index]))
              .font(.callout)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: Self.gridAlignment(align, at: index))
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private static func gridAlignment(_ align: [Markdown.Align], at index: Int) -> Alignment {
    switch index < align.count ? align[index] : .left {
    case .left: return .leading
    case .center: return .center
    case .right: return .trailing
    }
  }
}

/// 行内 span → AttributedString：意图（code/emph/strong/strike）用系统的
/// inlinePresentationIntent 表达，链接用 .link —— 样式和点击行为都交给系统。
enum MarkdownInline {
  static func attributed(_ spans: [Markdown.Span],
                         intents: InlinePresentationIntent = []) -> AttributedString {
    var out = AttributedString()
    for span in spans {
      switch span {
      case .text(let text):
        var piece = AttributedString(text)
        piece.inlinePresentationIntent = intents
        out.append(piece)
      case .code(let code):
        var piece = AttributedString(code)
        piece.inlinePresentationIntent = intents.union(.code)
        out.append(piece)
      case .emph(let inner):
        out.append(attributed(inner, intents: intents.union(.emphasized)))
      case .strong(let inner):
        out.append(attributed(inner, intents: intents.union(.stronglyEmphasized)))
      case .strike(let inner):
        out.append(attributed(inner, intents: intents.union(.strikethrough)))
      case .link(let target, let inner):
        var piece = attributed(inner, intents: intents)
        if let url = URL(string: target) { piece.link = url }
        out.append(piece)
      }
    }
    return out
  }
}
