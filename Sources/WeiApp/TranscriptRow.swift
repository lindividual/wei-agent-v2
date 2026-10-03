import AgentCore
import SwiftUI

/// 对话流里的一条。正文只讲「它说了什么、做了什么」，细节收进可展开的卡片。
///
/// 对齐规则只有两条：图标落在 0 那条**图标线**上，正文落在 `Metric.textLine`
/// 那条**正文线**上。卡片是一块缩进到正文线的方块，它内部再按自己的内边距缩进一层。
struct TranscriptRow: View {
  let item: SessionModel.Item
  @State private var expanded = false

  var body: some View {
    switch item {
    case let .user(_, _, text, isSteer):
      HStack(alignment: .top) {
        Spacer(minLength: 60)
        VStack(alignment: .trailing, spacing: Space.hairline) {
          if isSteer {
            Label("插话", systemImage: "text.append")
              .font(TypeScale.micro)
              .foregroundStyle(.secondary)
          }
          Text(text)
            .textSelection(.enabled)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .background(isSteer ? Color.orange.opacity(0.18) : Color.accentColor.opacity(0.16),
                        in: .rect(cornerRadius: Radius.large))
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(isSteer ? "你插话：\(text)" : "你：\(text)")

    case let .assistant(_, _, text, streaming):
      gutterRow {
        Image(systemName: streaming ? "ellipsis.bubble" : "bubble.left")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      } content: {
        Text(text.isEmpty ? "…" : text)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(streaming ? "Wei 正在回复：\(text)" : "Wei：\(text)")

    case let .code(_, _, source, outcome):
      card(title: "执行脚本", status: SessionModel.status(of: outcome),
           detail: runNotice(outcome)) {
        DisclosureGroup(expanded ? "收起脚本" : "展开脚本（\(source.count) 字符）", isExpanded: $expanded) {
          VStack(alignment: .leading, spacing: Space.s) {
            Text(source)
              .font(TypeScale.code)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            if !outcome.value.isEmpty, outcome.status == .ok {
              outputBlock("返回值", outcome.value)
            }
            if !outcome.log.isEmpty {
              outputBlock("打印输出", outcome.log)
            }
          }
          .padding(.top, Space.xs)
        }
        .font(TypeScale.detail)
      }

    case let .effect(_, _, title, kind, outcome):
      let parts = SessionModel.present(kind: kind, outcome: outcome)
      card(title: title, status: SessionModel.status(of: outcome.status), detail: parts.summary) {
        if !parts.output.isEmpty { outputBlock("输出", parts.output) }
      }

    case let .wait(_, _, seconds):
      card(title: "等一会儿", status: .done,
           detail: String(format: "%.0f 秒", seconds)) { EmptyView() }

    case let .approval(_, _, scope, decision):
      let name = AccessScope(rawValue: scope).map(SessionModel.scopeName) ?? scope
      card(title: decision == .approved ? "已允许\(name)" : "已拒绝\(name)",
           status: decision == .approved ? .done : .denied, detail: "") { EmptyView() }

    case let .notice(_, _, text):
      gutterRow {
        Image(systemName: "arrow.clockwise")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      } content: {
        Text(text)
          .font(TypeScale.detail)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }

    case let .error(_, _, _, message):
      card(title: "出错了", status: .failed, detail: message) { EmptyView() }
    }
  }

  // MARK: - 两条基准线

  /// 图标挂在图标线（0）上，正文落在正文线（`Metric.textLine`）上。
  private func gutterRow<Icons: View, Content: View>(
    @ViewBuilder icons: () -> Icons,
    @ViewBuilder content: () -> Content
  ) -> some View {
    HStack(alignment: .top, spacing: Metric.iconGap) {
      icons().frame(width: Metric.iconSlot)
      content()
      Spacer(minLength: 0)
    }
  }

  /// 卡片：方块左缘落在正文线上（`CardSurface` 负责），内部文字再由内边距缩进一层。
  private func card<Content: View>(title: String, status: StepStatus,
                                   detail: String, @ViewBuilder content: () -> Content) -> some View {
    CardSurface {
      VStack(alignment: .leading, spacing: Space.s) {
        // 标题与它的说明是一对，贴紧；说明与下面的内容分开一档
        VStack(alignment: .leading, spacing: Space.hairline) {
          HStack(spacing: Space.s) {
            Text(title)
              .font(TypeScale.cardTitle)
              .lineLimit(2)
            StatusBadge(status: status)
            Spacer(minLength: 0)
          }
          if !detail.isEmpty {
            Text(detail)
              .font(TypeScale.detail)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        content()
      }
    }
  }

  private func outputBlock(_ label: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      Text(label).font(TypeScale.micro).foregroundStyle(.secondary)
      Text(text)
        .font(TypeScale.code)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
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
