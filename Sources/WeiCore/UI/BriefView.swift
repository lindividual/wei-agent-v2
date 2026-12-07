import SwiftUI
import WeiDesign

/// 简报页：一屏由沙箱 JS cell 构造的 UINode 渲染出来。
/// 代码能循环/过滤/算数，但只能通过 ui.* 产出节点；外形仍由原生渲染器决定。
struct BriefPage: View {
  @Bindable var model: WeiModel
  @State private var showCode = false

  /// cell 的渲染/错误/运行中状态都在 runner 里；视图只发指令。
  private var runner: BriefRunner { model.briefRunner }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        actions
        ForEach(model.briefCells) { cell in
          cellView(cell)
        }
        if model.briefCells.isEmpty {
          Text("还没有简报。").font(.callout).foregroundStyle(.secondary).padding(.top, 40)
        }
      }
      .frame(maxWidth: 760, alignment: .leading)
      .padding(.horizontal, 16)
      .padding(.vertical, 16)
      .frame(maxWidth: .infinity, alignment: .top)
    }
    .onAppear {
      if LaunchFlags.has("--brief-two-cells") {
        model.saveBriefCells(Self.twoCellDemo)
      }
      if LaunchFlags.has("--brief-pipeline") {
        model.saveBriefCells(Self.pipelineDemo)
      }
      runner.bootstrap()
      if LaunchFlags.has("--show-brief-code") { showCode = true }
      if LaunchFlags.has("--brief-generate") { model.generateBrief() }
    }
    .onChange(of: model.tasks.map(\.status)) {
      runner.invalidate(["tasks", "status", "outputs"])
    }
    .onChange(of: model.deskEntries.count) {
      runner.invalidate(["files"])
    }
    .onChange(of: model.deskEntries.map(\.modifiedAt)) {
      runner.invalidate(["files"])
    }
    .onChange(of: model.briefCells) {
      runner.runAll()
    }
    .sheet(isPresented: $showCode) {
      BriefCodeSheet(model: model) {
        showCode = false
      }
    }
  }

  private var actions: some View {
    HStack(spacing: 8) {
      Button {
        model.generateBrief()
      } label: {
        Label("让 Wei 重写", systemImage: "sparkles")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(!model.canGenerateBrief)
      .help(model.settings.offline ? "示例模式不能调用模型" : "让模型重新组织这一组 cell")

      Button("编辑代码") { showCode = true }
        .buttonStyle(.bordered)
        .controlSize(.small)

      Button {
        runner.runAll()
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.borderless)
      .disabled(!runner.runningCells.isEmpty)
      .help("重新运行所有 cell")
      .accessibilityLabel("重新运行所有 cell")

      Spacer()

      if model.briefBusy {
        HStack(spacing: 5) {
          ProgressView().controlSize(.small)
          Text("在想…").font(.caption).foregroundStyle(.secondary)
        }
      }
      if let at = model.briefGeneratedAt {
        Text(at, style: .time).font(.caption2).foregroundStyle(.tertiary)
      }
    }
  }

  @ViewBuilder private func cellView(_ cell: BriefDocumentCell) -> some View {
    if let message = runner.errors[cell.id] {
      errorCard(cell, message)
    } else if let run = runner.rendered[cell.id] {
      BriefNodeView(node: run.node)
        .frame(maxWidth: .infinity, alignment: .leading)
    } else if runner.runningCells.contains(cell.id) {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("组织 " + cell.title + "…").font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  private func errorCard(_ cell: BriefDocumentCell, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "exclamationmark.triangle")
          .foregroundStyle(.red)
        Text(cell.title + " 没画出来")
          .font(.headline)
      }
      Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
      HStack(spacing: 8) {
        Button("重试") { runner.runCells([cell]) }
          .buttonStyle(.bordered)
          .controlSize(.small)
        Button("编辑代码") { showCode = true }
          .platformLinkButtonStyle()
          .font(.caption)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.orange.opacity(0.08))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
  }


  /// 仅用于演示/截图：两个独立 cell，分别依赖 status 和 tasks。
  private static var twoCellDemo: [BriefDocumentCell] {
    [
      BriefDocumentCell(id: "status", title: "今天", code: """
      const s = state.status();
      return JSON.stringify(ui.stack([
        ui.lede(s.total ? s.done + " 个已完成，" + s.running + " 个在跑。" : "今天还没有任务。"),
        ui.text("这一格只看状态；任务变了它会自己重跑。")
      ]));
      """),
      BriefDocumentCell(id: "tasks", title: "任务", code: """
      const t = state.tasks().slice(0, 5);
      return JSON.stringify(ui.stack([
        ui.section("最近任务", t.length
          ? [ui.table(["任务", "状态"], t.map(x => [x.title, x.statusLabel]))]
          : [ui.text("还没有任务。说一句，或点「派任务」。")])
      ]));
      """)
    ]
  }


  /// 仅用于演示/截图：前一个 cell 导出数据，后一个 cell 读。
  private static var pipelineDemo: [BriefDocumentCell] {
    [
      BriefDocumentCell(id: "counts", title: "计数", code: """
      const t = state.tasks();
      const done = t.filter(x => x.status === "done").length;
      cellExport({ total: t.length, done: done });
      return JSON.stringify(ui.stack([
        ui.lede("共 " + t.length + " 个任务，" + done + " 个完成。")
      ]));
      """),
      BriefDocumentCell(id: "ratio", title: "完成率", code: """
      const c = cellData("counts");
      if (!c) {
        return JSON.stringify(ui.stack([ui.text("上游还没有数据。")]));
      }
      const rate = c.total ? Math.round(c.done / c.total * 100) : 0;
      return JSON.stringify(ui.stack([
        ui.section("完成率", [
          ui.badge(rate + "%", "green"),
          ui.text("来自 counts cell 导出的数据。")
        ])
      ]));
      """)
    ]
  }

}

struct BriefNodeView: View {
  let node: UINode

  var body: some View {
    switch node.type {
    case "stack":
      VStack(alignment: .leading, spacing: 12) { children }
    case "section":
      VStack(alignment: .leading, spacing: 8) {
        if let title = node.title, !title.isEmpty {
          Text(title).font(.headline)
        }
        children
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(platformColor: .weiControlBackgroundColor))
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color(platformColor: .weiSeparatorColor))
      )
    case "lede":
      Text(node.text ?? "")
        .font(.title2.weight(.semibold))
        .fixedSize(horizontal: false, vertical: true)
    case "text":
      Text(node.text ?? "")
        .font(.body)
        .lineSpacing(3)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    case "table":
      BriefTable(columns: node.columns ?? [], rows: node.rows ?? [])
    case "divider":
      Divider()
    case "badge":
      // 同 statusPill：caption 级别的彩色文字在淡底上对比度不够，
      // 颜色信号留在底色，文字用 primary 保证可读。
      Text(node.text ?? "")
        .font(.caption)
        .foregroundStyle(.primary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(toneColor.opacity(0.12))
        .clipShape(Capsule())
    case "columns":
      HStack(alignment: .top, spacing: 16) { children }
    case "list":
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array((node.items ?? []).enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("•").foregroundStyle(.secondary)
            BriefCellView(cell: item)
          }
        }
      }
    default:
      if let children = node.children, !children.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(Array(children.enumerated()), id: \.offset) { _, child in
            BriefNodeView(node: child)
          }
        }
      } else {
        Text(node.text ?? node.type)
          .font(.body)
          .foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private var children: some View {
    let list = node.children ?? []
    ForEach(Array(list.enumerated()), id: \.offset) { _, child in
      BriefNodeView(node: child)
    }
  }

  private var toneColor: Color {
    switch node.tone {
    case "green": return .green
    case "orange": return .orange
    case "red": return .red
    case "accent": return Wei.Palette.accent
    default: return .secondary
    }
  }
}

struct BriefTable: View {
  let columns: [String]
  let rows: [[BriefCell]]

  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
      if !columns.isEmpty {
        GridRow {
          ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
            Text(column).font(.caption).foregroundStyle(.secondary)
          }
        }
        Divider().gridCellColumns(max(columns.count, 1))
      }
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        GridRow {
          ForEach(Array(columns.enumerated()), id: \.offset) { index, _ in
            if index < row.count {
              BriefCellView(cell: row[index])
            } else {
              Text("").font(.callout)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct BriefCellView: View {
  let cell: BriefCell

  var body: some View {
    switch cell {
    case let .text(text):
      Text(text)
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    case let .node(node):
      BriefNodeView(node: node)
    }
  }
}

struct BriefCodeSheet: View {
  let model: WeiModel
  let onRun: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var cells: [BriefDocumentCell] = []
  @State private var selectedID: String?

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        HStack {
          Text("简报 cells").font(.headline)
          Spacer()
        }
        .padding(12)
        List(selection: $selectedID) {
          ForEach(cells) { cell in
            Text(cell.title).tag(cell.id)
          }
        }
        .listStyle(.sidebar)
        HStack(spacing: 6) {
          Button {
            let cell = BriefDocumentCell(title: "新 cell", code: BriefEngine.blankCellCode)
            cells.append(cell)
            selectedID = cell.id
          } label: {
            Image(systemName: "plus")
          }
          .help("新建 cell")
          .accessibilityLabel("新建 cell")
          Button {
            deleteSelected()
          } label: {
            Image(systemName: "minus")
          }
          .disabled(cells.count <= 1)
          .help("删除选中的 cell")
          .accessibilityLabel("删除选中的 cell")
          Spacer()
          Button("恢复默认") {
            cells = BriefEngine.defaultCells
            selectedID = cells.first?.id
          }
          .platformLinkButtonStyle()
          .font(.caption)
        }
        .padding(8)
      }
      .frame(width: 200)

      Divider()

      VStack(alignment: .leading, spacing: 10) {
        HStack {
          TextField("cell 标题", text: titleBinding)
            .textFieldStyle(.roundedBorder)
          Spacer()
          Button("关闭") { dismiss() }
        }
        Text("每个 cell 独立；只能通过 state.* 读、ui.* 产出；最后一行 return JSON.stringify(...)。cell 之间不要互相引用。")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)

        TextEditor(text: codeBinding)
          .font(.system(.body, design: .monospaced))
          .scrollContentBackground(.hidden)
          .padding(8)
          .background(Color(platformColor: .weiTextBackgroundColor))
          .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .stroke(Color(platformColor: .weiSeparatorColor))
          )

        HStack {
          Text("依赖 state.* 自动记录；文件/表格读的是宿主对象。")
            .font(.caption2)
            .foregroundStyle(.tertiary)
          Spacer()
          Button("保存并运行") {
            model.saveBriefCells(cells)
            onRun()
            dismiss()
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(16)
      .frame(minWidth: 640)
    }
    .frame(minWidth: 900, minHeight: 600)
    .onAppear {
      cells = model.briefCells
      selectedID = cells.first?.id
    }
  }

  private var selectedIndex: Int? {
    cells.firstIndex { $0.id == selectedID }
  }

  private var titleBinding: Binding<String> {
    Binding(
      get: { selectedIndex.map { cells[$0].title } ?? "" },
      set: { value in if let index = selectedIndex { cells[index].title = value } }
    )
  }

  private var codeBinding: Binding<String> {
    Binding(
      get: { selectedIndex.map { cells[$0].code } ?? "" },
      set: { value in if let index = selectedIndex { cells[index].code = value } }
    )
  }

  private func deleteSelected() {
    guard cells.count > 1, let index = selectedIndex else { return }
    cells.remove(at: index)
    selectedID = cells.first?.id
  }
}
