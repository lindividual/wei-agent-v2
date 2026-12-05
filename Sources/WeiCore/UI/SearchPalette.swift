import SwiftUI
import WeiDesign

struct SearchPalette: View {
  let model: WeiModel
  let onSelect: (WeiModel.SearchHit) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query: String
  @State private var results: [WeiModel.SearchHit] = []
  @State private var searching = false
  /// ↑/↓ 选择、Return 打开；不 Tab 也能全键盘操作（AGENTS §6）。
  @State private var selection = 0
  @State private var scrollTarget: String?
  @FocusState private var focused: Bool

  init(model: WeiModel, onSelect: @escaping (WeiModel.SearchHit) -> Void) {
    self.model = model
    self.onSelect = onSelect
    _query = State(initialValue: LaunchFlags.value("search") ?? "")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索消息、话题、任务、产出", text: $query)
          .textFieldStyle(.plain)
          .font(.body)
          .focused($focused)
          .onSubmit { activate(selection) }
          .onKeyPress(.upArrow) { moveSelection(-1) }
          .onKeyPress(.downArrow) { moveSelection(1) }
        Button("关闭") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(14)
      Divider()

      resultsArea
    }
    #if os(macOS)
    .frame(width: 640, height: 460)
    #endif
    .onAppear { focused = true }
    .onChange(of: results.map(\.id)) { _, _ in
      selection = min(selection, max(0, results.count - 1))
    }
    // 查询只读（不重建索引）；防抖后取结果，绝不在 body 里做 IO。
    .task(id: query) { await runSearch() }
  }

  @ViewBuilder private var resultsArea: some View {
    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      Text("输入关键词；⌘K 随时打开搜索。")
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(20)
    } else if results.isEmpty {
      if searching {
        Text("搜索中…")
          .font(.callout)
          .foregroundStyle(.secondary)
          .padding(20)
      } else {
        VStack(alignment: .leading, spacing: 4) {
          Text("没有找到「" + query + "」")
            .font(.callout)
            .foregroundStyle(.primary)
          Text("换个关键词，或检查是否有拼写错误。")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(20)
      }
    } else {
      List(results) { hit in
        SearchResultRow(
          hit: hit,
          selected: results.firstIndex(where: { $0.id == hit.id }) == selection
        ) {
          if let index = results.firstIndex(where: { $0.id == hit.id }) {
            activate(index)
          }
        }
      }
      .listStyle(.sidebar)
      .scrollPosition(id: $scrollTarget)
    }
  }

  private func moveSelection(_ delta: Int) -> KeyPress.Result {
    guard !results.isEmpty else { return .ignored }
    selection = (selection + delta + results.count) % results.count
    scrollTarget = results[selection].id
    return .handled
  }

  private func activate(_ index: Int) {
    guard results.indices.contains(index) else { return }
    onSelect(results[index])
    dismiss()
  }

  /// 防抖 150ms 后查一次；查询本身只读，索引在写入时已经维护好。
  private func runSearch() async {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else {
      results = []
      searching = false
      return
    }
    try? await Task.sleep(nanoseconds: 150_000_000)
    guard !Task.isCancelled else { return }
    searching = true
    results = model.search(needle)
    searching = false
  }

}

/// 搜索结果行：选中态高亮 + VoiceOver 读「类型：标题」。
private struct SearchResultRow: View {
  let hit: WeiModel.SearchHit
  let selected: Bool
  let onActivate: () -> Void

  var body: some View {
    Button(action: onActivate) {
      HStack(spacing: 10) {
        Image(systemName: symbol)
          .font(.system(size: 13))
          .foregroundStyle(Wei.Palette.accent)
          .frame(width: 18)
        VStack(alignment: .leading, spacing: 2) {
          Text(hit.title).font(.callout).lineLimit(1)
          Text(hit.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
      }
      .contentShape(Rectangle())
      .padding(.horizontal, 6)
      .padding(.vertical, 4)
      .background(selected ? Wei.Palette.accent.opacity(0.18) : Color.clear)
      .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(kindLabel + "：" + hit.title)
  }

  private var symbol: String {
    switch hit.kind {
    case .message: return "bubble.left"
    case .topic: return "text.bubble"
    case .task: return "checklist"
    case .output: return "doc.text"
    }
  }

  private var kindLabel: String {
    switch hit.kind {
    case .message: return "对话"
    case .topic: return "话题"
    case .task: return "任务"
    case .output: return "产出"
    }
  }
}
