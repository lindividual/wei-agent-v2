import AgentCore
import Foundation
import os

/// 简报的一屏，由一段沙箱 JS 构造出来。
///
/// 这和 typed blocks 共用同一条思路：模型/代码只决定「有哪些块、什么顺序」，
/// 真正长什么样由原生渲染器决定。这里多给一层表达力：cell 里可以循环、过滤、算数，
/// 但只能通过 ui.* 产出节点，拿不到 DOM、文件、网络或系统控件。
struct UINode: Codable, Sendable {
  var type: String
  var text: String?
  var title: String?
  var tone: String?
  var columns: [String]?
  var rows: [[BriefCell]]?
  var items: [BriefCell]?
  var children: [UINode]?
}

/// 表格/列表里的一格：普通文字，或一个块（例如 badge）。
/// 这样模型可以在表格里放状态胶囊，而不会被 String(...) 变成 [object Object]。
enum BriefCell: Codable, Sendable {
  case text(String)
  case node(UINode)

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let text = try? container.decode(String.self) {
      self = .text(text)
    } else {
      self = .node(try container.decode(UINode.self))
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case let .text(text): try container.encode(text)
    case let .node(node): try container.encode(node)
    }
  }
}

/// cell 能读到的只读状态。只给摘要，不把整段对话塞进去。
struct BriefSnapshot: Codable, Sendable {
  struct Task: Codable, Sendable {
    var id: String
    var title: String
    var status: String
    var statusLabel: String
    var text: String
    var steps: [String]
    var createdAt: Double
  }

  struct Output: Codable, Sendable {
    var taskID: String
    var title: String
    var name: String
  }

  struct Status: Codable, Sendable {
    var running: Int
    var queued: Int
    var done: Int
    var total: Int
    var offline: Bool
    var model: String
  }

  var tasks: [Task]
  var outputs: [Output]
  var status: Status
}

struct BriefFailure: Error, CustomStringConvertible, Sendable {
  let message: String
  var description: String { message }
}

/// 简报文档里的一个 cell。和表格里的 BriefCell 不是一回事。
struct BriefDocumentCell: Codable, Identifiable, Sendable, Equatable {
  var id: String
  var title: String
  var code: String

  init(id: String = UUID().uuidString, title: String, code: String) {
    self.id = id
    self.title = title
    self.code = code
  }

  enum CodingKeys: String, CodingKey { case id, title, code }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? container.decode(String.self, forKey: .id)) ?? UUID().uuidString
    title = (try? container.decode(String.self, forKey: .title)) ?? "简报"
    code = (try? container.decode(String.self, forKey: .code)) ?? ""
  }
}

struct BriefCellRun: Sendable {
  let cell: BriefDocumentCell
  let node: UINode
  let deps: Set<String>
  /// 这个 cell 通过 cellExport 导出的 JSON；没有就是 nil。
  let dataJSON: String?
}

private final class BriefDepBox: @unchecked Sendable {
  private let lock = NSLock()
  private var values: Set<String> = []

  func add(_ value: String) {
    lock.lock(); values.insert(value); lock.unlock()
  }

  var snapshot: Set<String> {
    lock.lock(); defer { lock.unlock() }
    return values
  }
}

private final class BriefValueBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: String?

  func set(_ value: String) {
    lock.lock(); stored = value; lock.unlock()
  }

  var value: String? {
    lock.lock(); defer { lock.unlock() }
    return stored
  }
}

enum BriefEngine {
  private static let log = Logger(subsystem: "dev.wei.app", category: "brief-engine")
  static let defaultCode = """
  const tasks = state.tasks();
  const outputs = state.outputs();
  const status = state.status();
  const files = state.files();
  const resultFile = files.find(f => f.name === "RESULT.md");
  const active = tasks.filter(t => t.status === "running" || t.status === "queued");
  const done = tasks.filter(t => t.status === "done").slice(-3).reverse();

  return JSON.stringify(ui.stack([
    ui.lede(status.total ? "今天 " + status.done + " 个已完成，" + status.running + " 个在跑。" : "先说说你现在手上的事。"),
    active.length
      ? ui.section("我在做", [
          ui.table(["任务", "状态"], active.map(t => [t.title, t.status === "running" ? "在跑" : "排队"]))
        ])
      : ui.text("现在没有在跑的任务。说一句，或点「派任务」。"),
    done.length
      ? ui.section("刚完成", done.map(t => ui.text(t.title)))
      : ui.text(""),
    outputs.length
      ? ui.section("产出", [
          ui.list(outputs.slice(-5).reverse().map(o => o.title))
        ])
      : ui.text(""),
    resultFile
      ? ui.section("结果摘录", [
          ui.text(state.readText(resultFile.path, 600))
        ])
      : ui.text(""),
    ui.divider(),
    ui.text("这一屏由一段沙箱 JS 画出来；点「编辑代码」可以改，点「让 Wei 重写」让它自己组织。")
  ]));
  """

  /// cell 的固定前缀：把宿主能力包成两个好用的对象。
  /// ui.* 只返回普通的 JS 对象，不返回 HTML；state.* 只读。
  static let prelude = """
  const state = {
    tasks: () => JSON.parse(stateTasks()),
    outputs: () => JSON.parse(stateOutputs()),
    status: () => JSON.parse(stateStatus()),
    files: () => JSON.parse(stateFiles()),
    readText: (path, maxChars) => stateReadText(String(path), String(maxChars || 12000)),
    readTable: (path) => JSON.parse(stateReadTable(String(path))),
    aggregate: (path, spec) => JSON.parse(stateAggregate(String(path), JSON.stringify(spec || {})))
  };
  const cellExport = (value) => { cellExportJSON(JSON.stringify(value)); };
  const cellData = (id) => JSON.parse(readCellData(String(id)));
  const ui = {
    stack: (children) => ({ type: "stack", children }),
    section: (title, children) => ({ type: "section", title, children }),
    lede: (text) => ({ type: "lede", text: String(text) }),
    text: (text) => ({ type: "text", text: String(text) }),
    table: (columns, rows) => ({
      type: "table",
      columns: columns.map(String),
      rows
    }),
    divider: () => ({ type: "divider" }),
    badge: (text, tone) => ({ type: "badge", text: String(text), tone: tone || "secondary" }),
    columns: (children) => ({ type: "columns", children }),
    list: (items) => ({ type: "list", items })
  };
  """

  static let blankCellCode = "return JSON.stringify(ui.stack([ui.lede(\"新的 cell\")]));"

  static var defaultCells: [BriefDocumentCell] {
    [BriefDocumentCell(id: "overview", title: "概览", code: defaultCode)]
  }

  static func run(cell: BriefDocumentCell, snapshot: BriefSnapshot,
                  source: BriefDataSource, upstream: [String: String] = [:]) -> Result<BriefCellRun, BriefFailure> {
    let encoder = JSONEncoder()
    guard let tasksData = try? encoder.encode(snapshot.tasks),
          let outputsData = try? encoder.encode(snapshot.outputs),
          let statusData = try? encoder.encode(snapshot.status),
          let tasksJSON = String(data: tasksData, encoding: .utf8),
          let outputsJSON = String(data: outputsData, encoding: .utf8),
          let statusJSON = String(data: statusData, encoding: .utf8) else {
      return .failure(BriefFailure(message: "无法序列化简报状态"))
    }

    let deps = BriefDepBox()
    let exportBox = BriefValueBox()
    // 信任边界在这里：cell 是模型可写的 JS，QuickJS 不是内存安全沙箱，
    // 真正的隔离是这份能力白名单 —— 只有下列 handler 能把数据带进沙箱，
    // 全部只读（Desk.resolve 限制在任务文件夹内，单次 8MB，6s/32MB 上限）。
    // 没有写文件、网络、进程能力；JS 只能产出 UINode JSON，外观由原生渲染器定。
    // 以后往 capabilities/handlers 里加能力等于扩大边界，评审时按此对待。
    let capabilities: [CodeRuntime.Capability] = [
      .init("cellExportJSON", ["json"], summary: "导出这个 cell 的数据给后面的 cell"),
      .init("readCellData", ["id"], summary: "读前面 cell 导出的 JSON"),
      .init("stateTasks", [], summary: "只读：任务数组 JSON"),
      .init("stateOutputs", [], summary: "只读：产出数组 JSON"),
      .init("stateStatus", [], summary: "只读：总状态 JSON"),
      .init("stateFiles", [], summary: "只读：工作台文件列表 JSON"),
      .init("stateReadText", ["path", "maxChars"], summary: "只读：读任务文件夹里的文本"),
      .init("stateReadTable", ["path"], summary: "只读：把 CSV/TSV/JSON/Markdown 表格解析成对象"),
      .init("stateAggregate", ["path", "spec"], summary: "只读：在宿主里做 groupBy / sum / avg 等聚合")
    ]
    let cachedFiles = source.filesJSON()
    let tableEncoder = JSONEncoder()
    let handlers: [String: CodeRuntime.Handler] = [
      "cellExportJSON": { args in
        exportBox.set(args.first ?? "null")
        return "ok"
      },
      "readCellData": { args in
        let id = args.first ?? ""
        deps.add("cell:" + id)
        return upstream[id] ?? "null"
      },
      "stateTasks": { _ in deps.add("tasks"); return tasksJSON },
      "stateOutputs": { _ in deps.add("outputs"); return outputsJSON },
      "stateStatus": { _ in deps.add("status"); return statusJSON },
      "stateFiles": { _ in deps.add("files"); return cachedFiles },
      "stateReadText": { args in
        let path = args.first ?? ""
        deps.add("file:" + path)
        return source.readText(path: path, maxChars: Int(args.dropFirst().first ?? "") ?? 12_000)
      },
      "stateReadTable": { args in
        let path = args.first ?? ""
        deps.add("file:" + path)
        let table = source.readTable(path: path)
        guard let data = try? tableEncoder.encode(table),
              let text = String(data: data, encoding: .utf8) else {
          log.error("stateReadTable encode failed for \(path, privacy: .private)")
          return "{}"
        }
        return text
      },
      "stateAggregate": { args in
        let path = args.first ?? ""
        deps.add("file:" + path)
        let table = source.aggregate(path: path, specJSON: args.dropFirst().first ?? "{}")
        guard let data = try? tableEncoder.encode(table),
              let text = String(data: data, encoding: .utf8) else {
          log.error("stateAggregate encode failed for \(path, privacy: .private)")
          return "{}"
        }
        return text
      }
    ]
    let runtime = CodeRuntime(
      limits: .init(memoryBytes: 32 * 1024 * 1024, timeoutMillis: 6_000,
                    stackBytes: 256 * 1024, maxOutputBytes: 512 * 1024),
      capabilities: capabilities,
      handlers: handlers
    )

    // 代码包在 IIFE 里，允许写 return；最后返回的是 JSON 字符串。
    let source = prelude + "\n(function(){\n" + cell.code + "\n})()"
    let outcome = runtime.execute(source)
    guard outcome.status == .ok else {
      log.error("cell \(cell.id, privacy: .public) runtime \(String(describing: outcome.status), privacy: .public): \(outcome.value.prefix(200), privacy: .private)")
      let detail = outcome.value.isEmpty ? "沙箱 JS 执行失败" : outcome.value
      return .failure(BriefFailure(message: detail))
    }
    guard let data = outcome.value.data(using: .utf8),
          let node = try? JSONDecoder().decode(UINode.self, from: data) else {
      // cell 的返回原文是定位「代码哪里写错了」的唯一线索，落日志（UI 只给通用提示）。
      log.error("cell \(cell.id, privacy: .public) returned invalid UINode JSON: \(outcome.value.prefix(300), privacy: .private)")
      return .failure(BriefFailure(message: "cell 没有返回合法的 UINode JSON。最后一行要 return JSON.stringify(ui.stack([...]))。"))
    }
    let dataJSON = exportBox.value.flatMap { value -> String? in
      guard let data = value.data(using: .utf8),
            (try? JSONSerialization.jsonObject(with: data)) != nil else { return nil }
      return value
    }
    return .success(BriefCellRun(cell: cell, node: node, deps: deps.snapshot, dataJSON: dataJSON))
  }

  static func decodeNode(_ json: String) -> UINode? {
    guard let data = json.data(using: .utf8) else { return nil }
    guard let node = try? JSONDecoder().decode(UINode.self, from: data) else {
      log.debug("brief cache node decode failed")
      return nil
    }
    return node
  }

  static func encodeNode(_ node: UINode) -> String? {
    guard let data = try? JSONEncoder().encode(node) else {
      log.error("brief node encode failed")
      return nil
    }
    return String(data: data, encoding: .utf8)
  }

  static func writerPrompt(snapshot: BriefSnapshot) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let stateJSON = (try? encoder.encode(snapshot))
      .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

    return """
    你是 Wei 的简报编辑。用 1–4 个 cell 组织「此刻该让用户看到什么」的一屏简报。

    只输出 JSON 数组，不要解释，不要 markdown 代码围栏。数组项：
    { "id": "overview", "title": "概览", "code": "一段 JS，最后 return JSON.stringify(...)" }

    cell 之间不要互相引用；每个 cell 独立从 state 读数据；一个 cell 一个主题（例如：结论、在跑、产出、需要你决定）。
    如果需要把计算结果交给后面的 cell，用 cellExport(value)；后面的 cell 用 cellData("前面的 id") 读。不要反向引用。
    每个 cell 仍然只能输出 ui.* 构造的 UINode，不要 HTML/CSS。

    可用：
    state.tasks() -> [{ id, title, status, statusLabel, text, steps, createdAt }]
    state.outputs() -> [{ taskID, title, name }]
    state.status() -> { running, queued, done, total, offline, model }
    state.files() -> [{ path, name, size }]                     // 工作台任务文件夹里的文件
    state.readText(path, maxChars) -> string                   // 读不到时返回 ""
    state.readTable(path) -> { columns, rows, error, truncated } // CSV/TSV/JSON/Markdown 表格；超过 2000 行只给前 2000 行
    state.aggregate(path, { groupBy: ["列"], metrics: [{ column: "列", op: "sum" }], limit: 100 })
      -> { columns, rows, error, truncated }   // op: count / sum / avg / min / max / distinct

    ui.stack(children)
    ui.section(title, children)
    ui.lede(text)
    ui.text(text)
    ui.table(columns, rows)
    ui.divider()
    ui.badge(text, tone)   // tone: "accent" | "green" | "orange" | "red" | "secondary"
    ui.columns(children)
    ui.list(items)

    cellExport(value)                 // 把这个 cell 的数据导出给后面的 cell
    cellData(id) -> any | null        // 读前面 cell 导出的数据

    规则：
    - 一屏只解决一个问题；先给结论，再给依据。
    - 一个 cell 最多 16 个顶层块；不要重复同一件事；cell 总数不超过 4。
    - 中文，简洁；不要客套。
    - 不要输出 HTML、CSS、fetch、文件系统或任何 import。
    - 如果状态里没有任务，就给一个能开始下一步的空状态。
    - 用户可见文案不要出现 task id、文件路径、工具名（update_context / write_file 等）或英文状态；用 statusLabel。
    - 步骤只在必要时展示，并改写成用户能懂的话。
    - 需要文件内容时用 state.files() + state.readText()/readTable()，不要假装读文件；表格优先 readTable。
    - cell 只做展示和轻量变换（过滤、排序、简单比例）；大数据统计/join/全量扫描应该由任务先算成 summary，再读 summary。
    - 需要 groupBy/sum/avg/min/max 时优先用 state.aggregate，让宿主算完再返回几十行，不要把整表拉进 JS。
    - 二进制/Excel/PDF 不在这里解析；让任务先转成 CSV/JSON 或 Markdown。

    """ + "\n当前状态：\n" + stateJSON
  }

  static func extractCells(_ text: String) -> [BriefDocumentCell] {
    var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let start = body.range(of: "```"),
       let end = body.range(of: "```", range: start.upperBound..<body.endIndex) {
      body = String(body[start.upperBound..<end.lowerBound])
      if body.hasPrefix("json") { body.removeFirst(4) }
      body = body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let data = body.data(using: .utf8) {
      if let cells = try? JSONDecoder().decode([BriefDocumentCell].self, from: data),
         !cells.isEmpty {
        return normalized(cells)
      }
      if let envelope = try? JSONDecoder().decode(CellsEnvelope.self, from: data),
         !envelope.cells.isEmpty {
        return normalized(envelope.cells)
      }
    }
    let code = extractCode(text)
    return [BriefDocumentCell(id: "main", title: "概览", code: code)]
  }

  private struct CellsEnvelope: Codable {
    var cells: [BriefDocumentCell]
  }

  private static func normalized(_ cells: [BriefDocumentCell]) -> [BriefDocumentCell] {
    var seen = Set<String>()
    return cells.prefix(4).compactMap { cell in
      let trimmed = cell.code.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      var copy = cell
      if copy.id.isEmpty || seen.contains(copy.id) { copy.id = UUID().uuidString }
      seen.insert(copy.id)
      if copy.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        copy.title = "简报"
      }
      copy.code = trimmed
      return copy
    }
  }

  static func extractCode(_ text: String) -> String {
    if let start = text.range(of: "```"),
       let end = text.range(of: "```", range: start.upperBound..<text.endIndex) {
      var body = String(text[start.upperBound..<end.lowerBound])
      if body.hasPrefix("js") { body.removeFirst(2) }
      if body.hasPrefix("javascript") { body.removeFirst(10) }
      return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
