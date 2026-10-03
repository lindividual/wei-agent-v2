import AgentCore
import SwiftUI

/// 「它改了什么」。一条记录对应世界的一次改动。
///
/// 行语法和「会话」「步骤」两处共用：图标槽 + 主行 + 次行（`ListRowText`）。
struct ChangesView: View {
  let entries: [Journal.Entry]

  var body: some View {
    if entries.isEmpty {
      ContentUnavailableView("还没有改动", systemImage: "doc.text.magnifyingglass",
                             description: Text("Wei 每改一处文件，都会记在这里。"))
    } else {
      List(Array(entries.enumerated()), id: \.offset) { _, entry in
        row(entry)
      }
      .listStyle(.inset)
    }
  }

  private func row(_ entry: Journal.Entry) -> some View {
    let status = SessionModel.status(ofRecord: entry.status)
    let symbol = status?.symbol ?? "circle"
    return HStack(alignment: .firstTextBaseline, spacing: Metric.iconGap) {
      Image(systemName: symbol)
        .foregroundStyle(status?.tint ?? Color.secondary)
        .frame(width: Metric.iconSlot)
        .accessibilityHidden(true)
      ListRowText(title: SessionModel.kindLabel(entry.kind),
                  detail: SessionModel.outcomeSummary(kind: entry.kind, raw: entry.outcome),
                  emphasized: true)
      Spacer(minLength: Space.s)
      // 完成是常态，不再重复说一遍；有问题才把话说出来。
      if let status, status.needsAttention {
        StatusBadge(status: status)
      }
    }
    .padding(.vertical, Space.xs)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(status?.label ?? entry.status)：\(SessionModel.kindLabel(entry.kind))，\(SessionModel.outcomeSummary(kind: entry.kind, raw: entry.outcome))")
  }
}

/// 「它怎么做到的」。按轮次分组，一步一行。
struct StepsView: View {
  let steps: [SessionModel.Step]
  let running: Bool

  private var turns: [Int] {
    Array(Set(steps.map(\.turn))).sorted()
  }

  var body: some View {
    if steps.isEmpty && !running {
      ContentUnavailableView("还没有步骤", systemImage: "list.bullet.rectangle",
                             description: Text("开始一次运行后，这里会按轮次列出它做过的每一步。"))
    } else {
      List {
        ForEach(turns, id: \.self) { turn in
          Section("第 \(turn) 轮") {
            ForEach(steps.filter { $0.turn == turn }) { step in
              row(step)
            }
          }
        }
        if running {
          Section {
            HStack(spacing: Space.s) {
              ProgressView().controlSize(.small)
              Text("正在继续…").font(TypeScale.detail).foregroundStyle(.secondary)
            }
          }
        }
      }
      .listStyle(.inset)
    }
  }

  private func row(_ step: SessionModel.Step) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Metric.iconGap) {
      Image(systemName: step.status.symbol)
        .foregroundStyle(step.status.tint)
        .frame(width: Metric.iconSlot)
        .accessibilityHidden(true)
      ListRowText(title: step.title, detail: step.detail, emphasized: true)
      Spacer(minLength: 0)
    }
    .padding(.vertical, Space.xs)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(step.status.label)：\(step.title)\(step.detail.isEmpty ? "" : "，\(step.detail)")")
  }
}
