import AgentCore
import SwiftUI

/// 对话流里的一条。正文只讲「它说了什么、做了什么」，细节收进可展开的卡片。
struct TranscriptRow: View {
  let item: SessionModel.Item
  @State private var expanded = false

  var body: some View {
    switch item {
    case let .user(_, _, text, isSteer):
      HStack(alignment: .top) {
        Spacer(minLength: 60)
        VStack(alignment: .trailing, spacing: 3) {
          if isSteer {
            Label("插话", systemImage: "text.append")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          Text(text)
            .textSelection(.enabled)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(isSteer ? Color.orange.opacity(0.18) : Color.accentColor.opacity(0.16),
                        in: .rect(cornerRadius: 14))
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(isSteer ? "你插话：\(text)" : "你：\(text)")

    case let .assistant(_, _, text, streaming):
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: streaming ? "ellipsis.bubble" : "bubble.left")
          .foregroundStyle(.secondary)
          .frame(width: 18)
          .accessibilityHidden(true)
        Text(text.isEmpty ? "…" : text)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(streaming ? "Wei 正在回复：\(text)" : "Wei：\(text)")

    case let .code(_, _, source, outcome):
      card(title: "执行脚本", symbol: "chevron.left.forwardslash.chevron.right",
           status: SessionModel.status(of: outcome), detail: runNotice(outcome)) {
        DisclosureGroup(expanded ? "收起脚本" : "展开脚本（\(source.count) 字符）", isExpanded: $expanded) {
          VStack(alignment: .leading, spacing: 6) {
            Text(source)
              .font(.system(.caption, design: .monospaced))
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            if !outcome.value.isEmpty, outcome.status == .ok {
              outputBlock("返回值", outcome.value)
            }
            if !outcome.log.isEmpty {
              outputBlock("打印输出", outcome.log)
            }
          }
          .padding(.top, 4)
        }
        .font(.caption)
      }

    case let .effect(_, _, title, kind, outcome):
      let parts = SessionModel.present(kind: kind, outcome: outcome)
      card(title: title, symbol: symbol(for: kind),
           status: SessionModel.status(of: outcome.status), detail: parts.summary) {
        if !parts.output.isEmpty { outputBlock("输出", parts.output) }
      }

    case let .wait(_, _, seconds):
      card(title: "等一会儿", symbol: "clock", status: .done,
           detail: String(format: "%.0f 秒", seconds)) { EmptyView() }

    case let .approval(_, _, scope, decision):
      let name = AccessScope(rawValue: scope).map(SessionModel.scopeName) ?? scope
      card(title: decision == .approved ? "已允许\(name)" : "已拒绝\(name)",
           symbol: decision == .approved ? "checkmark.shield" : "hand.raised",
           status: decision == .approved ? .done : .denied, detail: "") { EmptyView() }

    case let .notice(_, _, text):
      HStack(spacing: 6) {
        Image(systemName: "arrow.clockwise").foregroundStyle(.secondary).frame(width: 18)
          .accessibilityHidden(true)
        Text(text)
          .font(.caption)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)

    case let .error(_, _, _, message):
      card(title: "出错了", symbol: "exclamationmark.triangle", status: .failed, detail: message) { EmptyView() }
    }
  }

  // MARK: - 卡片

  private func card<Content: View>(title: String, symbol: String, status: StepStatus,
                                   detail: String, @ViewBuilder content: () -> Content) -> some View {
    CardSurface {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Label(title, systemImage: symbol)
            .font(.callout.weight(.semibold))
            .lineLimit(2)
          StatusBadge(status: status)
          Spacer(minLength: 0)
        }
        if !detail.isEmpty {
          Text(detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        content()
      }
    }
  }

  private func outputBlock(_ label: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.caption2).foregroundStyle(.secondary)
      Text(text)
        .font(.system(.caption, design: .monospaced))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func symbol(for kind: String) -> String {
    switch kind {
    case "read", "list": return "doc.text"
    case "write": return "square.and.arrow.down"
    case "edit": return "pencil.and.outline"
    case "grep": return "magnifyingglass"
    case "exec": return "terminal"
    case "request_access": return "lock.shield"
    default: return "gearshape"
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
