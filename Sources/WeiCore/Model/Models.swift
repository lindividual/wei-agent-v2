import AgentCore
import Foundation

// 领域模型：任务、话题、时间线、产出、设置。
// 全部是值类型 + Sendable —— 服务层（Conversation/TaskBoard/TopicCenter/BriefCenter）
// 和存储层都只通过这些类型交换数据，不共享可变状态。

// MARK: - 数据

enum TaskStatus: String, Codable, Sendable {
  case queued, running, done, failed, cancelled
  /// 模型自己声明「做了一部分」或步数用完：有产出但不能算完成。
  /// 与 done 分开是因为「跑满步数」和「交付结果」是两件事。
  case partial

  var label: String {
    switch self {
    case .queued: return "排队"
    case .running: return "运行中"
    case .done: return "完成"
    case .failed: return "失败"
    case .cancelled: return "已取消"
    case .partial: return "部分完成"
    }
  }
}

struct TaskRecord: Identifiable, Codable, Sendable {
  let id: String
  let title: String
  var brief: String
  var status: TaskStatus
  var text: String
  var steps: [String]
  var error: String?
  let folderPath: String
  let createdAt: Date
  var startedAt: Date?
  var finishedAt: Date?
  var topicID: String? = nil
}

struct TopicRange: Codable, Hashable, Sendable {
  /// 区间两端存的是 `TimelineItem.id`，不是 `items` 数组下标：
  /// 启动时 items 会过滤掉没写完的 assistant 占位，下标会永久漂移，
  /// 而话题标注、精炼摘要、任务归属全都依赖它。
  var startID: String
  var endID: String
}

struct TopicRecord: Identifiable, Codable, Sendable {
  let id: String
  var title: String
  var summary: String
  var ranges: [TopicRange]
  let createdAt: Date
  var updatedAt: Date
  var isArchived: Bool
  var compactedSummary: String

  init(
    id: String,
    title: String,
    summary: String,
    ranges: [TopicRange],
    createdAt: Date,
    updatedAt: Date,
    isArchived: Bool = false,
    compactedSummary: String = ""
  ) {
    self.id = id
    self.title = title
    self.summary = summary
    self.ranges = ranges
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.isArchived = isArchived
    self.compactedSummary = compactedSummary
  }
}

struct TimelineItem: Identifiable, Codable, Sendable {
  enum Kind: String, Codable, Sendable { case user, assistant, task }
  let id: String
  let kind: Kind
  var text: String
  let taskID: String?
  let date: Date
  var context: String? = nil
}

struct OutputRecord: Identifiable, Codable, Sendable {
  let id: String
  let taskID: String
  var topicID: String?
  var title: String
  let path: String
  let kind: String
  let createdAt: Date
}

/// `remember` 工具留下的原始记忆条目。编译器把它们沉淀进记忆库页面后标记 consumed。
struct MemoryEntry: Identifiable, Sendable {
  let id: String
  let text: String
  /// 谁记下的："user"（前台对话）或 "task:<id>"。
  let source: String
  let createdAt: Date
  var consumedAt: Date?
}

struct WeiSettings: Codable, Sendable {
  var endpoint: String
  var model: String
  var offline: Bool

  init(endpoint: String = OpenAICompatProvider.Config.defaultEndpoint,
       model: String = OpenAICompatProvider.Config.defaultModel,
       offline: Bool = false) {
    self.endpoint = endpoint
    self.model = model
    self.offline = offline
  }
}

enum WeiError: Error, CustomStringConvertible {
  case missingKey
  case badEndpoint(String)
  case emptyModel
  case setupIncomplete

  var description: String {
    switch self {
    case .missingKey: return "还没有填 API key。点右上角设置填一个，或切到示例模式。"
    case let .badEndpoint(value): return "服务地址不可用：" + value
    case .emptyModel: return "模型名不能为空。"
    case .setupIncomplete: return "先完成设置，再开始。"
    }
  }
}

enum ErrorCopy {
  static func userFacing(_ error: Error) -> String {
    if let providerError = error as? ProviderError {
      return providerError.description
    }
    let nsError = error as NSError
    guard nsError.domain == NSURLErrorDomain else { return String(describing: error) }

    let host = (nsError.userInfo["NSErrorFailingURLKey"] as? URL)?.host
      ?? (nsError.userInfo["NSErrorFailingURLStringKey"] as? String).flatMap { URL(string: $0)?.host }
    let service = host.map { "模型服务（\($0)）" } ?? "模型服务"

    switch nsError.code {
    case NSURLErrorSecureConnectionFailed:
      return service + "的安全连接被中断。检查代理、VPN 或网络后重试。"
    case NSURLErrorTimedOut:
      return "连接" + service + "超时。检查网络后重试。"
    case NSURLErrorNotConnectedToInternet:
      return "网络已断开。恢复网络后重试。"
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
      return "找不到" + service + "。检查服务地址和网络后重试。"
    case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
      return "连接" + service + "中断。检查代理、VPN 或网络后重试。"
    default:
      return "连不上" + service + "。检查网络后重试。"
    }
  }
}
