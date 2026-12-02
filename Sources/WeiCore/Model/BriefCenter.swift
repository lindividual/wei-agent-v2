import AgentCore
import Foundation
import Observation

/// 简报中心：cell 源码、生成防抖、运行缓存。
/// 从 WeiModel 拆出 —— 它只需要「当前设置 / 快照 / provider / 存储」，
/// 由 WeiModel 在 init 里用闭包注入，视图仍走 model.briefCells 等转发。
@MainActor
@Observable
final class BriefCenter {
  struct Deps {
    /// 当前设置（offline 决定能不能生成；model 进快照）。
    var settings: @MainActor () -> WeiSettings = { WeiSettings() }
    /// 生成简报用的 provider；离线模式下 factory 会回放演示回复。
    var provider: @MainActor () throws -> Provider = { throw WeiError.setupIncomplete }
    /// 读侧快照：任务/产出/桌面条目由 model 组装。
    var snapshot: @MainActor () -> BriefSnapshot = { BriefSnapshot(tasks: [], outputs: [], status: .init(running: 0, queued: 0, done: 0, total: 0, offline: true, model: "")) }
  }

  private(set) var cells: [BriefDocumentCell] = BriefEngine.defaultCells
  private(set) var busy = false
  private(set) var error: String?
  private(set) var generatedAt: Date?

  @ObservationIgnored private var jobTask: Task<Void, Never>?
  @ObservationIgnored private let store: SQLiteStore
  @ObservationIgnored var deps = Deps()

  @ObservationIgnored private let cellsKey = "wei.mvp.brief.cells"
  @ObservationIgnored private let legacyCodeKey = "wei.mvp.brief.code"

  init(store: SQLiteStore) {
    self.store = store
    if let data = UserDefaults.standard.data(forKey: cellsKey),
       let saved = try? JSONDecoder().decode([BriefDocumentCell].self, from: data),
       !saved.isEmpty {
      cells = saved
    } else if let legacy = UserDefaults.standard.string(forKey: legacyCodeKey), !legacy.isEmpty {
      cells = [BriefDocumentCell(id: "main", title: "概览", code: legacy)]
    }
  }

  func saveCells(_ cells: [BriefDocumentCell]) {
    let cleaned = cells
      .filter { !$0.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .prefix(8)
      .map { cell -> BriefDocumentCell in
        var copy = cell
        copy.code = cell.code.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { copy.title = "简报" }
        return copy
      }
    self.cells = cleaned.isEmpty ? BriefEngine.defaultCells : Array(cleaned)
    if let data = try? JSONEncoder().encode(self.cells) {
      UserDefaults.standard.set(data, forKey: cellsKey)
    }
  }

  func resetCells() {
    saveCells(BriefEngine.defaultCells)
  }

  var canGenerate: Bool {
    !deps.settings().offline && !busy
  }

  func loadCache() -> [String: BriefCacheEntry] {
    (try? store.loadBriefCache()) ?? [:]
  }

  func saveCache(_ entries: [BriefCacheEntry], persist: @MainActor (String, () throws -> Void) -> Void) {
    persist("保存简报缓存") { try store.saveBriefCache(entries) }
  }

  func clearCache(persist: @MainActor (String, () throws -> Void) -> Void) {
    persist("保存简报缓存") { try store.clearBriefCache() }
  }

  /// 简报 agent 的防抖队列：任务/话题变化后合并成一次请求。
  func scheduleRefresh() {
    guard !deps.settings().offline else { return }
    jobTask?.cancel()
    jobTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      guard !Task.isCancelled, let self else { return }
      self.generate()
    }
  }

  func generate() {
    guard !busy, !deps.settings().offline else { return }
    busy = true
    error = nil

    let provider: Provider
    do {
      provider = try deps.provider()
    } catch {
      self.error = String(describing: error)
      busy = false
      return
    }

    let prompt = BriefEngine.writerPrompt(snapshot: deps.snapshot())
    Task.detached(priority: .userInitiated) {
      do {
        let reply = try await provider.complete(
          messages: [.system(prompt), .user(text: "组织这一屏。", images: [])],
          onTextDelta: { _ in },
          onReasoningDelta: nil,
          onNotice: nil
        )
        let cells = BriefEngine.extractCells(reply.text)
        Task { @MainActor in
          self.saveCells(cells)
          self.busy = false
          self.generatedAt = Date()
        }
      } catch {
        Task { @MainActor in
          self.error = String(describing: error)
          self.busy = false
        }
      }
    }
  }
}
