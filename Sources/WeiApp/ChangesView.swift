import AgentCore
import SwiftUI

/// 「它改了什么」。一条记录对应世界的一次改动。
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
    let outcome = SessionModel.outcomeSummary(kind: entry.kind, raw: entry.outcome)
    let symbol = status?.symbol ?? "circle"
    let label = status?.label ?? entry.status
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        // 完成是常态，只留一个对勾；有问题才把话说出来（和对话卡片同一套语言）。
        if let status, !status.needsAttention {
          Image(systemName: symbol)
            .foregroundStyle(status.tint)
        } else {
          Label(label, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(status?.tint ?? Color.secondary)
        }
        Text(SessionModel.kindLabel(entry.kind)).font(.callout.weight(.medium))
        Spacer(minLength: 0)
      }
      if !outcome.isEmpty {
        Text(outcome)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(label)：\(SessionModel.kindLabel(entry.kind))，\(outcome)")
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
            HStack(spacing: 8) {
              ProgressView().controlSize(.small)
              Text("正在继续…").font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
      .listStyle(.inset)
    }
  }

  private func row(_ step: SessionModel.Step) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: step.status.symbol)
        .foregroundStyle(step.status.tint)
        .frame(width: 18)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(step.title)
        if !step.detail.isEmpty {
          Text(step.detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(step.status.label)：\(step.title)\(step.detail.isEmpty ? "" : "，\(step.detail)")")
  }
}
