import AgentCore
import Foundation
import Observation

/// 记忆库中心：remember 原始条目 → 编译成 wiki 页面 → 进 system prompt / 检索。
///
/// 和 TopicCenter 同一条纪律：
/// - 模型输出先解析，解析失败什么都不写（nil ≠ []）；
/// - 写库/写文件逐条应用，单条失败不拖垮整批；
/// - 编译是后台批处理，不挡对话。
///
/// 页面是 `Documents/Wei/memory/` 下的 markdown 文件，人可读可改；
/// 搜索走 search_doc（type='wiki'），和消息/任务/产出同一个索引。
@MainActor
@Observable
final class WikiCenter {
  struct Deps {
    var settings: @MainActor () -> WeiSettings = { WeiSettings() }
    var provider: @MainActor () throws -> Provider = { throw WeiError.setupIncomplete }
    var persist: @MainActor (String, () throws -> Void) -> Void = { _, _ in }
    var tasks: @MainActor () -> [TaskRecord] = { [] }
  }

  private(set) var pages: [WikiPage] = []
  private(set) var busy = false
  private(set) var error: String?
  /// 还没被编译器沉淀的 remember 条目数。界面以后可以拿它显示「有 N 条待整理」。
  private(set) var pendingCount = 0

  @ObservationIgnored private let store: SQLiteStore
  @ObservationIgnored private let wiki: WikiStore
  @ObservationIgnored var deps = Deps()

  /// 上次编译的水位：这之后结束的任务才会作为编译素材。
  private static let compiledAtKey = "wei.memory.compiledAt"
  /// 自动编译的水位：攒够这么多条未编译记忆，或这么多个新完成任务，就跑一次。
  private static let memoryThreshold = 3
  private static let taskThreshold = 2

  init(store: SQLiteStore, wiki: WikiStore) {
    self.store = store
    self.wiki = wiki
  }

  /// 启动装载：刷新页面清单、待编译计数，并把现有页面重新塞进搜索索引
  /// （search_doc 重建后 wiki 行会丢，因为它们是手工 upsert 的）。
  func load() {
    refresh()
    reindexSearch()
  }

  private func refresh() {
    pages = wiki.list()
    pendingCount = (try? store.pendingMemories().count) ?? 0
  }

  private func reindexSearch() {
    for page in pages {
      if let content = try? wiki.read(page.path), !content.isEmpty {
        store.upsertSearchDoc(type: "wiki", refID: page.path,
                              title: page.title, body: content)
      }
    }
  }

  // MARK: - remember（前台工具调用）

  /// remember 工具的落点：原始条目先进 memory 表，编译器稍后沉淀成页面。
  /// 不返回错误给用户 —— 记忆失败不该打断对话。
  func remember(_ text: String, source: String) {
    deps.persist("保存记忆") {
      _ = try store.addMemory(text: text, source: source)
    }
    pendingCount = (try? store.pendingMemories().count) ?? pendingCount
  }

  // MARK: - 进 prompt 的两段

  /// 「记忆库目录」：每页一行标题+一句话，按预算截断。
  /// 放在长期记忆锚点后面 —— 目录是地图，详情靠 relevantSection 或 search_history。
  func indexSection(maxChars: Int = 700) -> String {
    guard !pages.isEmpty else { return "" }
    var lines: [String] = []
    var used = 0
    for page in pages.sorted(by: { $0.path < $1.path }) {
      let line = "- \(page.path)：\(page.title) — \(page.excerpt)"
      if used + line.count > maxChars { break }
      lines.append(line)
      used += line.count
    }
    guard !lines.isEmpty else { return "" }
    return "记忆库目录（要点可以用 search_history 查原文）：\n" + lines.joined(separator: "\n")
  }

  /// 与当前 query 相关的记忆页正文。top-k、每页限长；没有命中返回空串。
  func relevantSection(query: String, limit: Int = 2, maxChars: Int = 1_600) -> String {
    let candidates = pages.map {
      ContextAssembler.MemoryCandidate(refID: $0.path, title: $0.title, excerpt: $0.excerpt)
    }
    let ids = ContextAssembler.relevantIDs(query: query, candidates: candidates, limit: limit)
    guard !ids.isEmpty else { return "" }

    var sections: [String] = []
    var used = 0
    for path in ids {
      guard let content = try? wiki.read(path), !content.isEmpty else { continue }
      let page = pages.first { $0.path == path }
      let title = page?.title ?? path
      let body = content.count > 1_200 ? String(content.prefix(1_200)) + "…" : content
      let block = "「\(title)」（\(path)）\n" + body
      if used + block.count > maxChars { break }
      sections.append(block)
      used += block.count
    }
    guard !sections.isEmpty else { return "" }
    return "与本次相关的记忆：\n" + sections.joined(separator: "\n\n")
  }

  // MARK: - 编译

  /// 攒够材料才自动编译；手动 compile() 不走这里。
  func compileIfNeeded() {
    guard !busy else { return }
    let watermark = Date(timeIntervalSince1970:
      UserDefaults.standard.double(forKey: Self.compiledAtKey))
    let newTasks = deps.tasks().filter {
      ($0.status == .done || $0.status == .partial || $0.status == .failed)
        && ($0.finishedAt ?? .distantPast) > watermark
    }.count
    guard pendingCount >= Self.memoryThreshold || newTasks >= Self.taskThreshold else { return }
    compile(silent: true)
  }

  /// 把未编译的 remember 条目 + 水位之后完成的任务，编译成记忆库页面。
  /// silent=true 时失败不打扰用户（自动触发）；手动编译把错误显示出来。
  func compile(silent: Bool = false) {
    guard !busy else { return }
    refresh()
    let watermark = Date(timeIntervalSince1970:
      UserDefaults.standard.double(forKey: Self.compiledAtKey))

    let memories = (try? store.pendingMemories()) ?? []
    let finishedTasks = deps.tasks()
      .filter { ($0.status == .done || $0.status == .partial || $0.status == .failed)
        && ($0.finishedAt ?? .distantPast) > watermark }
      .sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
      .prefix(8)

    guard !memories.isEmpty || !finishedTasks.isEmpty else { return }

    if deps.settings().offline {
      // 离线不编译：记忆条目留在 pending，页面不动。
      return
    }

    let provider: Provider
    do {
      provider = try deps.provider()
    } catch {
      if !silent { self.error = ErrorCopy.userFacing(error) }
      return
    }

    busy = true
    if !silent { error = nil }

    let materials = WikiMemory.materials(memories: memories, tasks: Array(finishedTasks),
                                         pages: pages)
    let prompt = WikiMemory.compilePrompt(materials: materials)

    Task.detached(priority: .utility) {
      do {
        let reply = try await provider.complete(
          messages: [.system(WikiMemory.systemPrompt), .user(text: prompt, images: [])],
          onTextDelta: { _ in }, onReasoningDelta: nil, onNotice: nil
        )
        guard let ops = WikiMemory.parseOps(reply.text) else {
          await MainActor.run {
            if !silent { self.error = "记忆编译返回的不是约定格式，已保留现有记忆库。" }
            self.busy = false
          }
          return
        }
        await MainActor.run {
          self.apply(ops, memoryIDs: memories.map(\.id), silent: silent)
        }
      } catch {
        await MainActor.run {
          if !silent { self.error = ErrorCopy.userFacing(error) }
          self.busy = false
        }
      }
    }
  }

  /// 应用编译结果：逐条写/删页面 + 同步搜索索引；任何一步失败只影响那一条。
  private func apply(_ ops: WikiMemory.ParsedOps, memoryIDs: [String], silent: Bool) {
    defer { busy = false }
    var failures = 0
    var applied = 0
    for op in ops.ops.prefix(20) {
      do {
        switch op.action {
        case "write":
          guard let content = op.content, !content.isEmpty else { failures += 1; continue }
          _ = try wiki.write(op.path, content: content)
          let title = op.title ?? WikiStore.title(from: content,
                                                  fallback: URL(fileURLWithPath: op.path))
          store.upsertSearchDoc(type: "wiki", refID: op.path, title: title, body: content)
        case "delete":
          try wiki.delete(op.path)
          store.removeSearchDoc(type: "wiki", refID: op.path)
        default:
          failures += 1
          continue
        }
        applied += 1
      } catch {
        failures += 1
      }
    }

    // 目录页重建：编译后的页面清单是 index.md 的唯一来源。
    refresh()
    let lines = pages.map { "- \($0.path)：\($0.title) — \($0.excerpt)" }
    try? wiki.writeIndex(lines)

    if applied > 0 {
      deps.persist("保存记忆编译") { try store.consumeMemories(ids: memoryIDs) }
      refresh()
      UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.compiledAtKey)
    }
    if !silent, failures > 0 {
      error = "有 \(failures) 条记忆操作没能应用，其余已写入。"
    }
  }
}

/// 编译器的输入拼装与输出解析。纯逻辑，和 TopicMemory 同一层可测。
enum WikiMemory {
  struct Materials {
    var memories: [MemoryEntry]
    var tasks: [TaskRecord]
    var pages: [WikiPage]
  }

  /// 给编译模型看的素材。截断在这里做，prompt 不承担预算。
  static func materials(memories: [MemoryEntry], tasks: [TaskRecord],
                        pages: [WikiPage]) -> String {
    var lines: [String] = []
    if !memories.isEmpty {
      lines.append("## 待沉淀的记忆条目")
      for memory in memories.prefix(30) {
        lines.append("- [\(memory.source)] \(memory.text)")
      }
    }
    if !tasks.isEmpty {
      lines.append("\n## 最近完成的任务")
      for task in tasks {
        let body = task.text.isEmpty ? task.brief : task.text
        let clipped = body.count > 1_200 ? String(body.prefix(1_200)) + "…" : body
        lines.append("- 「\(task.title)」（\(task.status.label)）：\(clipped)")
      }
    }
    if !pages.isEmpty {
      lines.append("\n## 现有记忆库页面（更新而不是重复建）")
      for page in pages.prefix(50) {
        lines.append("- \(page.path)：\(page.title) — \(page.excerpt)")
      }
    }
    return lines.joined(separator: "\n")
  }

  static let systemPrompt = "你是长期记忆编译器：把零散的记忆条目和任务结果沉淀成一份可复用的记忆库。只输出 JSON，不要解释。"

  static func compilePrompt(materials: String) -> String {
    return """
    把下面的素材编译进记忆库。记忆库是 Markdown 页面集合，按主题分区。

    分区与用途：
    - entities/<名字>.md：关于某个人/项目/供应商的稳定事实（偏好、角色、约定）
    - decisions/<主题>.md：做过的决定与约定（含日期、来源）
    - topics/<主题>.md：一段工作的来龙去脉与结论
    - open-loops/<主题>.md：未完成事项、待确认的问题

    页面格式约定：
    - 第一行是 `# 标题`；正文分 `## 事实` 与 `## 待确认` 两节；
    - 末尾一行 `来源:` 指回素材里的条目或任务名，方便核对；
    - 只写素材里有的事实，不补全、不推测；不确定的放「待确认」。

    输出 JSON，格式：
    {"ops":[
      {"action":"write","path":"entities/lin-yi.md","title":"林一","content":"# 林一\n\n## 事实\n..."},
      {"action":"delete","path":"topics/old.md"}
    ]}

    规则：
    - path 必须是 分区/英文或拼音短横线.md，例如 entities/lin-yi.md；
    - 同一主题更新已有页面用 write（给完整新内容，不是追加）；
    - 素材太少不值得建页就返回 {"ops":[]}；
    - 一次最多 20 个 op。

    素材：
    """ + materials
  }

  // MARK: - 输出解析

  struct WikiOp: Codable {
    var action: String
    var path: String
    var title: String?
    var content: String?
  }
  struct ParsedOps: Codable { var ops: [WikiOp] }

  /// 解析编译输出。**nil 表示解析失败** —— 和 TopicMemory.parseDrafts 同一条纪律：
  /// 失败时什么都不写，不能让一次坏输出清空记忆库。
  static func parseOps(_ text: String) -> ParsedOps? {
    var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let fence = String(repeating: String(UnicodeScalar(96)!), count: 3)
    if let start = body.range(of: fence),
       let end = body.range(of: fence, range: start.upperBound..<body.endIndex) {
      body = String(body[start.upperBound..<end.lowerBound])
      if body.hasPrefix("json") { body.removeFirst(4) }
      body = body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let data = body.data(using: .utf8),
          let parsed = try? JSONDecoder().decode(ParsedOps.self, from: data) else {
      return nil
    }
    // 路径不合法的 op 直接丢弃：宁可少写一页，不写到 memory/ 外面。
    let valid = parsed.ops.filter { WikiStore.isValidPagePath($0.path) }
    return ParsedOps(ops: valid)
  }
}
