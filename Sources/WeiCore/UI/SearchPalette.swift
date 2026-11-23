import SwiftUI
import WeiDesign

struct SearchPalette: View {
  let model: WeiModel
  let onSelect: (WeiModel.SearchHit) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query: String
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

  private var results: [WeiModel.SearchHit] {
    model.search(query)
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
        VStack(alignment: .leading, spacing: 4) {
          Text("没有找到「" + query + "」")
            .font(.callout)
            .foregroundStyle(.primary)
          Text("换个关键词，或检查是否有拼写错误。")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(20)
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
