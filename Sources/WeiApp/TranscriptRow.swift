import AgentCore
import SwiftUI

struct TranscriptRow: View {
  let item: SessionModel.Item
  @State private var expanded = false

  var body: some View {
    switch item {
    case let .user(_, text, isSteer):
      HStack {
        Spacer(minLength: 60)
        VStack(alignment: .trailing, spacing: 2) {
          if isSteer { Text("插话").font(.caption2).foregroundStyle(.secondary) }
          Text(text)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isSteer ? Color.orange.opacity(0.18) : Color.accentColor.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: 8))
            .textSelection(.enabled)
        }
      }

    case let .assistant(_, text, streaming):
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: streaming ? "ellipsis.bubble" : "bubble.left")
          .foregroundStyle(.secondary)
          .frame(width: 18)
        Text(text.isEmpty ? "…" : text)
          .textSelection(.enabled)
          .animation(.default, value: text)
        Spacer(minLength: 0)
      }

    case let .code(_, source, outcome):
      card(icon: "chevron.left.forwardslash.chevron.right",
           title: "run_code",
           subtitle: summary(of: outcome),
           tint: tint(of: outcome.status)) {
        VStack(alignment: .leading, spacing: 6) {
          DisclosureGroup(expanded ? "收起脚本" : "展开脚本（\(source.count) 字符）", isExpanded: $expanded) {
            Text(source)
              .font(.system(.caption, design: .monospaced))
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          if !outcome.value.isEmpty {
            Text(outcome.value)
              .font(.system(.caption, design: .monospaced))
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          if !outcome.log.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
              Text("[print]").font(.caption2).foregroundStyle(.secondary)
              Text(outcome.log)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          if !outcome.effects.isEmpty {
            Text("本次调用的能力：\(outcome.effects.count) 次")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
        }
      }

    case let .effect(_, kind, outcome):
      card(icon: "pencil.and.outline", title: kind,
           subtitle: "\(outcome.status.rawValue)：\(outcome.detail.prefix(160))",
           tint: tint(of: outcome.status)) { EmptyView() }

    case let .wait(_, seconds):
      card(icon: "clock", title: "wait", subtitle: "等待 \(String(format: "%.1f", seconds))s",
           tint: .secondary) { EmptyView() }

    case let .notice(_, text):
      HStack(spacing: 6) {
        Image(systemName: "arrow.clockwise").foregroundStyle(.secondary).frame(width: 18)
        Text(text).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)

    case let .error(_, kind, message):
      card(icon: "exclamationmark.triangle", title: "错误 · \(kind)", subtitle: message, tint: .red) { EmptyView() }
    }
  }

  @ViewBuilder
  private func card<Content: View>(icon: String, title: String, subtitle: String, tint: Color,
                                   @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(systemName: icon).foregroundStyle(tint).frame(width: 18)
        Text(title).font(.callout.weight(.semibold))
        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        Spacer(minLength: 0)
      }
      content().padding(.leading, 26)
    }
    .padding(10)
    .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
  }

  private func summary(of outcome: RunOutcome) -> String {
    switch outcome.status {
    case .ok: return "成功"
    case .syntaxError: return "语法错误（未执行）"
    case .runtimeError: return "运行时报错"
    case .timeout: return "超时被中断"
    case .outOfMemory: return "超出内存上限"
    case .cancelled: return "已取消"
    }
  }

  private func tint(of status: RunOutcome.Status) -> Color {
    switch status {
    case .ok: return .green
    case .syntaxError, .runtimeError: return .red
    case .timeout, .outOfMemory: return .orange
    case .cancelled: return .secondary
    }
  }

  private func tint(of status: EffectOutcome.Status) -> Color {
    switch status {
    case .applied: return .green
    case .replayed: return .blue
    case .deniedByPolicy, .deniedByHuman: return .red
    case .failed: return .orange
    }
  }
}
