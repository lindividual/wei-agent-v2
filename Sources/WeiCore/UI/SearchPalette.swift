import SwiftUI
import WeiDesign

struct SearchPalette: View {
  let model: WeiModel
  let onSelect: (WeiModel.SearchHit) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query: String
  @State private var results: [WeiModel.SearchHit] = []
  @State private var searching = false
  @FocusState private var focused: Bool

  init(model: WeiModel, onSelect: @escaping (WeiModel.SearchHit) -> Void) {
    self.model = model
    self.onSelect = onSelect
    let prefix = "--search="
    let initial = ProcessInfo.processInfo.arguments
      .first(where: { $0.hasPrefix(prefix) })
      .map { String($0.dropFirst(prefix.count)) } ?? ""
    _query = State(initialValue: initial)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索消息、话题、任务、产出", text: $query)
          .textFieldStyle(.plain)
          .font(.body)
          .focused($focused)
        Button("关闭") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(14)
      Divider()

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
          Button {
            onSelect(hit)
            dismiss()
          } label: {
            HStack(spacing: 10) {
              Image(systemName: symbol(hit.kind))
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
          }
          .buttonStyle(.plain)
        }
        .listStyle(.sidebar)
      }
    }
    .frame(width: 640, height: 460)
    .onAppear { focused = true }
    // 查询只读（不重建索引）；防抖后取结果，绝不在 body 里做 IO。
    .task(id: query) { await runSearch() }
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

  private func symbol(_ kind: WeiModel.SearchHit.Kind) -> String {
    switch kind {
    case .message: return "bubble.left"
    case .topic: return "text.bubble"
    case .task: return "checklist"
    case .output: return "doc.text"
    }
  }
}
