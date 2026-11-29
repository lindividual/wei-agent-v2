import Foundation
import Observation

/// 简报 cell 的运行器：持有渲染结果 / 错误 / 运行中集合，负责缓存回填与重跑。
/// 从 BriefView 拆出 —— 并发边界在这里收口，视图只读状态、发指令。
///
/// 并发模型：每个 cell 有一个 epoch，runCells 开批时给目标 cell +1 并快照；
/// 批次在后台算完后回到主线程，**逐 cell** 按「epoch 没被更新的批次接管」合并。
/// 旧实现用单个 runToken 整批丢弃：invalidate 触发的子集运行与全量运行交错时，
/// 旧批次里不与新批次重叠的 cell 结果也会被一起丢掉。
@MainActor
@Observable
final class BriefRunner {
  struct Deps {
    /// 当前 cell 列表（BriefCenter 的权威数据）。
    var cells: @MainActor () -> [BriefDocumentCell] = { [] }
    /// 状态/文件指纹的输入。
    var snapshot: @MainActor () -> BriefSnapshot = {
      BriefSnapshot(tasks: [], outputs: [],
                    status: .init(running: 0, queued: 0, done: 0, total: 0, offline: true, model: ""))
    }
    /// cell 的只读数据面（列表文件、读文本、解析表格）。
    var source: @MainActor () -> BriefDataSource
    /// 读运行缓存；写缓存由 persistCache 一次替换。
    var loadCache: @MainActor () -> [String: BriefCacheEntry] = { [:] }
    var persistCache: @MainActor ([BriefCacheEntry]) -> Void = { _ in }
  }

  private(set) var rendered: [String: BriefCellRun] = [:]
  private(set) var errors: [String: String] = [:]
  private(set) var runningCells: Set<String> = []

  /// cell 间的数据流（cellExport → cellData）。只在主线程读写。
  @ObservationIgnored private var dataByCell: [String: String] = [:]
  /// 每个 cell 的代次；新批次接管某 cell 时 +1，旧批次结果按此判定是否过期。
  @ObservationIgnored private var epochs: [String: Int] = [:]
  @ObservationIgnored var deps: Deps

  init(deps: Deps) {
    self.deps = deps
  }

  /// 打开时先读缓存：代码 hash + 状态/文件指纹都没变，就直接显示，不发一次 JS。
  func bootstrap() {
    let snapshot = deps.snapshot()
    let source = deps.source()
    let fingerprint = BriefFingerprint.make(snapshot: snapshot, files: source.files)
    let cached = deps.loadCache()
    var loadedData: [String: String] = [:]

    for cell in deps.cells() {
      guard let entry = cached[cell.id],
            entry.codeHash == BriefFingerprint.codeHash(cell.code),
            entry.fingerprint == fingerprint,
            let node = BriefEngine.decodeNode(entry.nodeJSON) else { continue }
      rendered[cell.id] = BriefCellRun(cell: cell, node: node,
                                       deps: Set(entry.deps), dataJSON: entry.dataJSON)
      if let data = entry.dataJSON { loadedData[cell.id] = data }
    }
    dataByCell = loadedData

    let missing = deps.cells().filter { rendered[$0.id] == nil }
    if !missing.isEmpty {
      runCells(missing)
    }
  }

  func runAll() {
    runCells(deps.cells(), resetData: true)
  }

  func invalidate(_ changed: Set<String>) {
    let dirty = deps.cells().filter { cell in
      guard let run = rendered[cell.id] else { return true }
      if !changed.isDisjoint(with: run.deps) { return true }
      if changed.contains("files"), run.deps.contains(where: { $0.hasPrefix("file:") }) {
        return true
      }
      return false
    }
    if !dirty.isEmpty { runCells(dirty) }
  }

  func runCells(_ cells: [BriefDocumentCell], resetData: Bool = false) {
    guard !cells.isEmpty else { return }
    let snapshot = deps.snapshot()
    let source = deps.source()
    let fingerprint = BriefFingerprint.make(snapshot: snapshot, files: source.files)
    let document = deps.cells()
    let initialData = resetData ? [:] : dataByCell
    let knownDeps = rendered.mapValues(\.deps)
    let ids = Set(cells.map(\.id))
    for id in ids {
      epochs[id, default: 0] += 1
      runningCells.insert(id)
    }
    // 在 bump 之后快照：之后任何 cell 若被更新的批次接管，epoch 就对不上，结果不合并。
    let startEpochs = epochs

    Task.detached(priority: .userInitiated) {
      var data = initialData
      var queue = cells
      var ran = Set<String>()
      var successes: [String: BriefCellRun] = [:]
      var failures: [String: String] = [:]

      while !queue.isEmpty {
        let cell = queue.removeFirst()
        if ran.contains(cell.id) { continue }
        ran.insert(cell.id)

        switch BriefEngine.run(cell: cell, snapshot: snapshot, source: source, upstream: data) {
        case let .success(run):
          successes[cell.id] = run
          let old = data[cell.id]
          if let exported = run.dataJSON {
            data[cell.id] = exported
          } else {
            data.removeValue(forKey: cell.id)
          }
          if old != run.dataJSON {
            for candidate in document {
              guard !ran.contains(candidate.id),
                    !queue.contains(where: { $0.id == candidate.id }),
                    let deps = knownDeps[candidate.id],
                    deps.contains("cell:" + cell.id) else { continue }
              queue.append(candidate)
            }
          }
        case let .failure(failure):
          failures[cell.id] = failure.message
          data.removeValue(forKey: cell.id)
        }
      }

      let successSnapshot = successes
      let failureSnapshot = failures
      await MainActor.run { [weak self] in
        guard let self else { return }
        for (id, run) in successSnapshot where self.epochs[id] == startEpochs[id] {
          self.rendered[id] = run
          self.errors.removeValue(forKey: id)
          if let exported = run.dataJSON {
            self.dataByCell[id] = exported
          } else {
            self.dataByCell.removeValue(forKey: id)
          }
        }
        for (id, message) in failureSnapshot where self.epochs[id] == startEpochs[id] {
          self.errors[id] = message
          self.rendered.removeValue(forKey: id)
          self.dataByCell.removeValue(forKey: id)
        }
        for id in ids where self.epochs[id] == startEpochs[id] {
          self.runningCells.remove(id)
        }
        self.saveCache(fingerprint: fingerprint)
      }
    }
  }

  private func saveCache(fingerprint: String) {
    var entries: [BriefCacheEntry] = []
    for cell in deps.cells() {
      guard let run = rendered[cell.id],
            let nodeJSON = BriefEngine.encodeNode(run.node) else { continue }
      entries.append(BriefCacheEntry(
        cellID: cell.id,
        codeHash: BriefFingerprint.codeHash(cell.code),
        fingerprint: fingerprint,
        deps: Array(run.deps).sorted(),
        nodeJSON: nodeJSON,
        dataJSON: run.dataJSON,
        updatedAt: Date()
      ))
    }
    deps.persistCache(entries)
  }
}
