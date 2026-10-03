import AgentCore
import SwiftUI

/// 对话区：提示行 + 历史 + 输入区，就是一个 `VStack` 里的三段。
///
/// 不用 `safeAreaInset` 做底部输入区：它改的是窗口的安全区，和同层的其它容器叠在一起
/// 会让约束更新不收敛。空状态也放在滚动容器**外面** —— `ContentUnavailableView` 会去撑满
/// 可用空间，套在 `LazyVStack` 里会和视口尺寸互相追着要。
struct ConversationView: View {
  @Bindable var settings: AppSettings
  @Bindable var session: SessionModel
  let onOpenSettings: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      if !settings.hasWorkspace {
        setupHint
      }
      if session.items.isEmpty {
        emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        transcript
      }
      Divider()
      composer
    }
  }

  // MARK: - 缺工作区的提示行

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
    .padding(.horizontal, 18)
    .padding(.vertical, 10)
    .background(.quaternary)
    .accessibilityElement(children: .combine)
  }

  // MARK: - 历史

  private var transcript: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        ForEach(Array(session.items.enumerated()), id: \.element.id) { index, item in
          if showsTimeSeparator(at: index) {
            TimeSeparator(date: item.date)
          }
          TranscriptRow(item: item)
        }
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 16)
      // 限宽只用一个修饰符，宽度只由容器算出 —— 长行读起来累，但不能再叠第二层 frame。
      .containerRelativeFrame(.horizontal) { width, _ in min(width, 800) }
    }
    // 贴底：新内容和流式增量都跟着走，不用手写 scrollTo（那要额外找时机）。
    .defaultScrollAnchor(.bottom)
  }

  /// 跨度拉开或跨天才补一条时间，不逐条挂 —— 见 `TimeSeparator`。
  private func showsTimeSeparator(at index: Int) -> Bool {
    let items = session.items
    guard index > 0 else { return true }
    return items[index].date.timeIntervalSince(items[index - 1].date) >= TimeSeparator.gap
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

  // MARK: - 输入区

  private var composer: some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        TextField(session.running ? "插话（下一轮生效）" : "想让 Wei 做什么？",
                  text: $session.composer)
          .textFieldStyle(.roundedBorder)
          .onSubmit { session.send() }
          .accessibilityLabel(session.running ? "插话内容" : "目标")
        Button(session.running ? "插话" : "执行") { session.send() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.return, modifiers: [])
          .disabled(!session.canSend)
        if session.running {
          Button("取消") { session.cancel() }.tint(.red)
        }
      }
      statusBar
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 10)
    .background(.bar)
  }

  /// 一条状态行只报一次数：运行中看轮次，结束后看总结，同一个数不说两遍。
  private var statusBar: some View {
    HStack(spacing: 10) {
      if session.running {
        ProgressView().controlSize(.small)
        Text(session.statusMessage)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: 8)
        Text("第 \(session.turn) 轮")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      } else {
        Label(session.statusMessage, systemImage: "checkmark.circle")
          .font(.caption)
          .foregroundStyle(.secondary)
          .labelStyle(.titleAndIcon)
          .lineLimit(1)
        Spacer(minLength: 8)
      }
      accessMenu
    }
  }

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
      Label(accessLabel, systemImage: settings.allowNetwork ? "network" : "lock.shield")
        .font(.caption)
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .help("改动范围：\(settings.access.help)")
    .accessibilityLabel("改动范围：\(settings.access.label)\(settings.allowNetwork ? "，允许联网" : "")")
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
