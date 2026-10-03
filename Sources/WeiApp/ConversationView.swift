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

  /// 这是一条**警告**，不是内容块：用橙色底把自己和对话里的灰卡片区分开。
  private var setupHint: some View {
    HStack(spacing: Space.s) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
        .accessibilityHidden(true)
      Text(settings.workspacePath.isEmpty
           ? "还没有工作区：Wei 需要一个文件夹才能干活。"
           : "工作区不在了：\(settings.workspacePath)")
        .font(TypeScale.detail)
        .lineLimit(2)
      Spacer(minLength: Space.s)
      Button("选择文件夹") { onOpenSettings() }
    }
    .padding(.horizontal, Space.l)
    .padding(.vertical, Space.m)
    .background(Color.orange.opacity(0.12))
    .accessibilityElement(children: .combine)
  }

  // MARK: - 历史

  private var transcript: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Space.s) {
        ForEach(Array(session.items.enumerated()), id: \.element.id) { index, item in
          let showsTime = showsTimeSeparator(at: index)
          if showsTime {
            TimeSeparator(date: item.date)
          }
          TranscriptRow(item: item)
            // 一轮 = 一条目标加它引发的一切。轮与轮之间拉开，轮内收紧，
            // 一眼能看出「这几个动作属于同一句话」（时间分隔已经拉开了就不再叠）。
            .padding(.top, showsTime || !startsExchange(at: index) ? 0 : Space.l)
        }
      }
      .padding(.horizontal, Space.l)
      .padding(.vertical, Space.l)
    }
    // 限宽只用一个修饰符，且挂在 ScrollView 自己身上：挂在滚动内容上时，
    // 内容一旦长到真的能滚，容器宽度会被算成窗口宽 —— 整块内容居中后两侧被裁掉。
    .containerRelativeFrame(.horizontal) { width, _ in min(width, Metric.readingMeasure) }
    // 贴底：新内容和流式增量都跟着走，不用手写 scrollTo（那要额外找时机）。
    .defaultScrollAnchor(.bottom)
  }

  /// 跨度拉开或跨天才补一条时间，不逐条挂 —— 见 `TimeSeparator`。
  private func showsTimeSeparator(at index: Int) -> Bool {
    let items = session.items
    guard index > 0 else { return true }
    return items[index].date.timeIntervalSince(items[index - 1].date) >= TimeSeparator.gap
  }

  /// 一条用户消息就是一轮的开始。
  private func startsExchange(at index: Int) -> Bool {
    guard index > 0, session.items.indices.contains(index) else { return false }
    if case .user = session.items[index] { return true }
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
      VStack(spacing: Space.s) {
        Button("统计这个工作区里还剩多少待办") { start("统计这个工作区里还剩多少待办") }
        Button("给这个项目补一份 README") { start("给这个项目补一份 README") }
      }
      .disabled(!settings.hasWorkspace)
    }
    .padding(Space.xl)
  }

  private func start(_ goal: String) {
    session.composer = goal
    session.send()
  }

  // MARK: - 输入区

  private var composer: some View {
    VStack(spacing: Space.s) {
      HStack(spacing: Space.s) {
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
    .padding(.horizontal, Space.l)
    .padding(.vertical, Space.m)
    .background(.bar)
  }

  /// 一条状态行只报一次数：运行中看轮次，结束后看总结，同一个数不说两遍。
  private var statusBar: some View {
    HStack(spacing: Space.s) {
      if session.running {
        ProgressView().controlSize(.small)
        Text(session.statusMessage)
          .font(TypeScale.detail)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: Space.s)
        Text("第 \(session.turn) 轮")
          .font(TypeScale.detail.monospacedDigit())
          .foregroundStyle(.secondary)
      } else {
        Label(session.statusMessage, systemImage: "checkmark.circle")
          .font(TypeScale.detail)
          .foregroundStyle(.secondary)
          .labelStyle(.titleAndIcon)
          .lineLimit(1)
        Spacer(minLength: Space.s)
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
        .font(TypeScale.detail)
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
