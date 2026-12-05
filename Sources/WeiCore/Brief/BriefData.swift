import Foundation
import os

struct BriefFile: Codable, Sendable {
  var path: String
  var name: String
  var size: Int
  var modifiedAt: Double
}

struct BriefTableData: Codable, Sendable {
  var columns: [String]
  var rows: [[String]]
  var error: String?
  /// 行数超过 cell 上限时只给前 2000 行；重计算应该放到任务里。
  var truncated: Bool? = nil
}

struct BriefMetric: Codable, Sendable {
  var column: String
  var op: String
}

struct BriefAggregateSpec: Codable, Sendable {
  var groupBy: [String]
  var metrics: [BriefMetric]
  var limit: Int

  enum CodingKeys: String, CodingKey { case groupBy, metrics, limit }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if let one = try? container.decode(String.self, forKey: .groupBy) {
      groupBy = [one]
    } else {
      groupBy = (try? container.decode([String].self, forKey: .groupBy)) ?? []
    }
    metrics = (try? container.decode([BriefMetric].self, forKey: .metrics)) ?? []
    limit = (try? container.decode(Int.self, forKey: .limit)) ?? 100
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(groupBy, forKey: .groupBy)
    try container.encode(metrics, forKey: .metrics)
    try container.encode(limit, forKey: .limit)
  }
}

private struct Accumulator {
  let metric: BriefMetric
  let columnIndex: Int?
  var rows = 0
  var sum = 0.0
  var numericCount = 0
  var minValue: Double?
  var maxValue: Double?
  var distinct = Set<String>()

  mutating func add(row: [String]) {
    rows += 1
    let value = columnIndex.flatMap { $0 < row.count ? row[$0] : nil } ?? ""
    switch metric.op {
    case "count":
      break
    case "sum", "avg":
      if let number = Self.number(value) {
        sum += number
        numericCount += 1
      }
    case "min":
      if let number = Self.number(value) {
        minValue = min(minValue ?? number, number)
      }
    case "max":
      if let number = Self.number(value) {
        maxValue = max(maxValue ?? number, number)
      }
    case "distinct":
      let trimmed = value.trimmingCharacters(in: .whitespaces)
      if !trimmed.isEmpty { distinct.insert(trimmed) }
    default:
      break
    }
  }

  var display: String {
    switch metric.op {
    case "count": return String(rows)
    case "distinct": return String(distinct.count)
    case "sum": return Self.format(sum)
    case "avg": return numericCount == 0 ? "" : Self.format(sum / Double(numericCount))
    case "min": return minValue.map(Self.format) ?? ""
    case "max": return maxValue.map(Self.format) ?? ""
    default: return ""
    }
  }

  private static func number(_ value: String) -> Double? {
    let cleaned = value
      .replacingOccurrences(of: ",", with: "")
      .replacingOccurrences(of: "¥", with: "")
      .replacingOccurrences(of: "$", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return Double(cleaned)
  }

  private static func format(_ value: Double) -> String {
    if value.rounded() == value, abs(value) < 1e15 {
      return String(Int(value))
    }
    return String(format: "%.2f", value)
  }
}

/// cell 的只读数据面。
///
/// 代码没有文件系统；它只能通过这里读「工作台里已有的文件」。
/// 路径先过 Desk.resolve（任务文件夹内、拒绝绝对路径/越界/软链），
/// 大小有上限，表格/CSV/Markdown 由宿主解析成对象再交给 JS。
final class BriefDataSource: @unchecked Sendable {
  private static let log = Logger(subsystem: "dev.wei.app", category: "brief-data")

  let files: [BriefFile]
  private let desk: Desk
  private let lock = NSLock()
  private var textCache: [String: String] = [:]

  init(desk: Desk, entries: [DeskEntry]) {
    self.desk = desk
    self.files = entries
      .filter { !$0.isDirectory }
      .map { BriefFile(path: $0.relativePath, name: $0.name, size: $0.size,
                        modifiedAt: $0.modifiedAt?.timeIntervalSince1970 ?? 0) }
  }

  func filesJSON() -> String {
    let encoder = JSONEncoder()
    guard let data = try? encoder.encode(files),
          let text = String(data: data, encoding: .utf8) else { return "[]" }
    return text
  }

  func readText(path: String, maxChars: Int) -> String {
    let limit = max(1, min(maxChars, 40_000))
    guard let text = text(path: path) else { return "" }
    if text.count <= limit { return text }
    return String(text.prefix(limit)) + "\n…（已截断）"
  }

  func readTable(path: String) -> BriefTableData {
    var table = parsedTable(path: path)
    guard table.error == nil else { return table }
    let limit = 2_000
    if table.rows.count > limit {
      table.rows = Array(table.rows.prefix(limit))
      table.truncated = true
    }
    return table
  }

  /// 宿主侧聚合：groupBy + sum/avg/min/max/count/distinct。
  /// 返回的是几十行结果，不是整表；大 CSV 不会进入 JS。
  func aggregate(path: String, specJSON: String) -> BriefTableData {
    guard let data = specJSON.data(using: .utf8),
          let spec = try? JSONDecoder().decode(BriefAggregateSpec.self, from: data) else {
      Self.log.error("aggregate spec is not valid JSON: \(specJSON.prefix(160), privacy: .private)")
      return BriefTableData(columns: [], rows: [], error: "aggregate 参数不是合法 JSON")
    }
    let table = parsedTable(path: path)
    guard table.error == nil else { return table }

    let header = table.columns
    let groupIndexes = spec.groupBy.map { name in header.firstIndex(of: name) }
    if groupIndexes.contains(where: { $0 == nil }) {
      return BriefTableData(columns: [], rows: [], error: "找不到 groupBy 列：" + spec.groupBy.joined(separator: ", "))
    }

    let metrics = spec.metrics.isEmpty
      ? [BriefMetric(column: "", op: "count")]
      : spec.metrics
    var metricIndexes: [Int?] = []
    for metric in metrics {
      if metric.op == "count" && metric.column.isEmpty {
        metricIndexes.append(nil)
      } else {
        guard let index = header.firstIndex(of: metric.column) else {
          return BriefTableData(columns: [], rows: [], error: "找不到列：" + metric.column)
        }
        metricIndexes.append(index)
      }
    }

    var groups: [String: [Accumulator]] = [:]
    var order: [String] = []

    for row in table.rows {
      let key = groupIndexes.compactMap { $0 }.map { index in
        index < row.count ? row[index] : ""
      }.joined(separator: "\u{1f}")

      if groups[key] == nil {
        groups[key] = metrics.enumerated().map { index, metric in
          Accumulator(metric: metric, columnIndex: metricIndexes[index])
        }
        order.append(key)
      }
      for index in groups[key, default: []].indices {
        groups[key]![index].add(row: row)
      }
    }

    let limit = max(1, min(spec.limit, 500))
    let shown = Array(order.prefix(limit))
    let outputColumns = spec.groupBy + metrics.map { metric in
      metric.op + "(" + (metric.column.isEmpty ? "rows" : metric.column) + ")"
    }
    let outputRows: [[String]] = shown.map { key in
      let groupValues = key.isEmpty ? [] : key.components(separatedBy: "\u{1f}")
      let values = groups[key, default: []].map { $0.display }
      return groupValues + values
    }
    return BriefTableData(columns: outputColumns, rows: outputRows, error: nil,
                          truncated: order.count > limit)
  }

  private func parsedTable(path: String) -> BriefTableData {
    guard let text = text(path: path) else {
      return BriefTableData(columns: [], rows: [], error: "读不到这个文件")
    }
    let ext = path.split(separator: ".").last.map(String.init)?.lowercased() ?? ""
    switch ext {
    case "json":
      return Self.parseJSON(text)
    case "md", "markdown":
      return Self.parseMarkdownTable(text)
    default:
      return Self.parseDelimited(text, delimiter: ext == "tsv" ? "\t" : ",")
    }
  }

  private func text(path: String) -> String? {
    lock.lock()
    if let cached = textCache[path] { lock.unlock(); return cached }
    lock.unlock()

    let parts = path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
    guard parts.count == 2 else { return nil }
    guard let text = try? desk.readForData(taskID: String(parts[0]), path: String(parts[1])) else {
      Self.log.error("brief data read failed: \(path, privacy: .private)")
      return nil
    }

    lock.lock()
    textCache[path] = text
    lock.unlock()
    return text
  }

  // MARK: - 解析

  private static func parseDelimited(_ text: String, delimiter: Character) -> BriefTableData {
    let rows = CSV.parse(text, delimiter: delimiter)
      .filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    guard let header = rows.first, !header.isEmpty else {
      return BriefTableData(columns: [], rows: [], error: "空表格")
    }
    return BriefTableData(columns: header, rows: Array(rows.dropFirst()), error: nil)
  }

  private static func parseMarkdownTable(_ text: String) -> BriefTableData {
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
      .filter { $0.contains("|") }
    guard lines.count >= 2 else {
      return BriefTableData(columns: [], rows: [], error: "没找到 Markdown 表格")
    }
    func cells(_ line: String) -> [String] {
      var value = line.trimmingCharacters(in: .whitespaces)
      if value.hasPrefix("|") { value.removeFirst() }
      if value.hasSuffix("|") { value.removeLast() }
      return value.split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
    }
    let header = cells(lines[0])
    guard !header.isEmpty else {
      return BriefTableData(columns: [], rows: [], error: "表头为空")
    }
    let body = lines.dropFirst().filter { line in
      !cells(line).allSatisfy { $0.allSatisfy { $0 == "-" || $0 == ":" } }
    }.map(cells)
    return BriefTableData(columns: header, rows: Array(body), error: nil)
  }

  private static func parseJSON(_ text: String) -> BriefTableData {
    guard let data = text.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) else {
      log.error("brief table source is not valid JSON")
      return BriefTableData(columns: [], rows: [], error: "不是合法 JSON")
    }

    if let dict = object as? [String: Any],
       let columns = dict["columns"] as? [Any],
       let rows = dict["rows"] as? [[Any]] {
      return BriefTableData(columns: columns.map { stringValue($0) },
                            rows: rows.map { $0.map { stringValue($0) } }, error: nil)
    }

    if let list = object as? [[Any]] {
      let columnCount = list.map(\.count).max() ?? 0
      let columns = (0..<columnCount).map { index in "第 \(index + 1) 列" }
      return BriefTableData(columns: columns,
                            rows: list.map { $0.map { stringValue($0) } }, error: nil)
    }

    if let list = object as? [[String: Any]] {
      var keys: [String] = []
      for row in list {
        for key in row.keys where !keys.contains(key) { keys.append(key) }
      }
      let rows = list.map { row in keys.map { stringValue(row[$0] ?? "") } }
      return BriefTableData(columns: keys, rows: rows, error: nil)
    }

    return BriefTableData(columns: [], rows: [], error: "JSON 需要是对象数组或 {columns, rows}")
  }

  private static func stringValue(_ value: Any) -> String {
    if value is NSNull { return "" }
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return String(describing: value)
  }
}

private enum CSV {
  static func parse(_ text: String, delimiter: Character) -> [[String]] {
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    var index = text.startIndex

    while index < text.endIndex {
      let character = text[index]
      if quoted {
        if character == "\"" {
          let next = text.index(after: index)
          if next < text.endIndex, text[next] == "\"" {
            field.append("\"")
            index = text.index(after: next)
            continue
          }
          quoted = false
        } else {
          field.append(character)
        }
      } else if character == "\"" {
        quoted = true
      } else if character == delimiter {
        row.append(field)
        field = ""
      } else if character == "\n" {
        row.append(field)
        rows.append(row)
        row = []
        field = ""
      } else if character == "\r" {
        // 兼容 CRLF
      } else {
        field.append(character)
      }
      index = text.index(after: index)
    }

    if !field.isEmpty || !row.isEmpty {
      row.append(field)
      rows.append(row)
    }
    return rows
  }
}
