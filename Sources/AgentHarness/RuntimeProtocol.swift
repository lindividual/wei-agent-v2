import Foundation
import AgentCore

/// 父子进程之间的帧。按行分隔的 JSON —— 脚本源码里必然有换行，
/// 所以必须让 JSON 负责转义，不能自己切分隔符。
public enum RuntimeFrame: Codable, Sendable, Equatable {
  /// 父 -> 子：跑一段脚本。能力面完整传过去，父子两侧的 surface 因此不可能不一致。
  case run(source: String, capabilities: [CodeRuntime.Capability], limits: RuntimeLimits)
  /// 子 -> 父：脚本调用了某个能力，等父进程给结果（这一步子进程是阻塞的，
  /// 所以 JS 侧看到的仍是同步调用，journal 的同步 claim 约束得以保留）
  case invoke(name: String, arguments: [String])
  /// 父 -> 子：能力调用的结果
  case invokeResult(text: String)
  /// 父 -> 子：请优雅收尾。脚本在能力边界或下一个中断点看到它就中止，
  /// 回一条 `.done(cancelled)` 并带上已 print 的日志 —— 硬杀只作兜底，
  /// 免得取消时丢掉脚本产生的证据。
  case cancel
  /// 子 -> 父：脚本结束
  case done(status: RunOutcome.Status, value: String, log: String, invocations: [String])
  /// 子 -> 父：连脚本都没跑起来
  case failure(message: String)
}

/// 按行读写的同步通道。用 POSIX read/poll 而不是 FileHandle 的异步接口：
/// 父进程需要在「等子进程产出」时带超时阻塞，poll 是唯一直接的办法。
public final class LineChannel {
  private let readFD: Int32
  private let writeFD: Int32
  private var buffer = Data()

  public init(readFD: Int32, writeFD: Int32) {
    self.readFD = readFD
    self.writeFD = writeFD
    // **helper 死掉之后往它的 stdin 写，会让宿主进程收到 SIGPIPE 当场结束**，而不是抛一个错。
    // 场景很常见：sandbox-exec 应用 profile 失败、系统内存压力、QuickJS 崩溃。
    // 那直接否定了「最坏情况只是子进程死掉」。在这个 fd 上关掉 SIGPIPE，write 就只返回 EPIPE，
    // 由 send 抛成一条可读的错误。MCPClient 的 stdin 早已这么做，这里是同一条规矩的另一半。
    _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
  }

  public func send(_ frame: RuntimeFrame) throws {
    var data = try JSONEncoder().encode(frame)
    data.append(0x0A)
    try data.withUnsafeBytes { raw in
      var offset = 0
      while offset < raw.count {
        let written = write(writeFD, raw.baseAddress!.advanced(by: offset), raw.count - offset)
        guard written > 0 else { throw RuntimeChannelError.writeFailed(errno) }
        offset += written
      }
    }
  }

  /// 阻塞读一帧。`timeoutMillis` 为 nil 时不限时。
  public func receive(timeoutMillis: Int? = nil) throws -> RuntimeFrame {
    while true {
      if let newline = buffer.firstIndex(of: 0x0A) {
        let line = buffer[buffer.startIndex..<newline]
        buffer.removeSubrange(buffer.startIndex...newline)
        do {
          return try JSONDecoder().decode(RuntimeFrame.self, from: Data(line))
        } catch {
          throw RuntimeChannelError.malformedFrame(String(decoding: line, as: UTF8.self).prefix(200).description)
        }
      }
      guard try fill(timeoutMillis: timeoutMillis) else {
        throw RuntimeChannelError.timedOut
      }
    }
  }

  /// 非阻塞看一眼：管道里若有完整的 `cancel` 帧就吃掉并返回 true。
  /// 只在 JS 执行期间（没有未决的 invokeResult）由中断钩子调用，所以此时
  /// 唯一会到达的帧就是 `cancel`，不必担心误吃别的帧。
  public func pollCancel() -> Bool {
    _ = try? fill(timeoutMillis: 0)
    guard let newline = buffer.firstIndex(of: 0x0A) else { return false }
    let line = buffer[buffer.startIndex..<newline]
    buffer.removeSubrange(buffer.startIndex...newline)
    return (try? JSONDecoder().decode(RuntimeFrame.self, from: Data(line))) == .cancel
  }

  /// 读一段进缓冲。返回 false 表示超时；对端关闭则抛错。
  private func fill(timeoutMillis: Int?) throws -> Bool {
    if let timeoutMillis {
      var descriptor = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
      let ready = poll(&descriptor, 1, Int32(timeoutMillis))
      if ready == 0 { return false }
      if ready < 0 { throw RuntimeChannelError.readFailed(errno) }
    }
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    let count = read(readFD, &chunk, chunk.count)
    if count == 0 { throw RuntimeChannelError.closed }
    if count < 0 { throw RuntimeChannelError.readFailed(errno) }
    buffer.append(contentsOf: chunk[0..<count])
    return true
  }
}

public enum RuntimeChannelError: Error, CustomStringConvertible {
  case writeFailed(Int32)
  case readFailed(Int32)
  case closed
  case timedOut
  case malformedFrame(String)
  case helperNotFound([String])

  public var description: String {
    switch self {
    case let .writeFailed(code): return "写入 helper 失败（errno \(code)）"
    case let .readFailed(code): return "读取 helper 失败（errno \(code)）"
    case .closed: return "helper 提前退出"
    case .timedOut: return "等待 helper 超时"
    case let .malformedFrame(text): return "helper 发来无法解析的帧：\(text)"
    case let .helperNotFound(searched): return "找不到 wei-runtime 可执行文件，已查找：\(searched.joined(separator: ", "))"
    }
  }
}

/// 跨进程传递的资源上限。作为顶层类型而不是 CodeRuntime 的嵌套类型，
/// 因为 Swift 不允许在嵌套类型的 extension 里再声明嵌套类型。
public struct RuntimeLimits: Codable, Sendable, Equatable {
  public let memoryBytes: Int
  public let timeoutMillis: Int
  public let stackBytes: Int
  public let maxOutputBytes: Int

  public init(memoryBytes: Int, timeoutMillis: Int, stackBytes: Int, maxOutputBytes: Int) {
    self.memoryBytes = memoryBytes
    self.timeoutMillis = timeoutMillis
    self.stackBytes = stackBytes
    self.maxOutputBytes = maxOutputBytes
  }

  public init(_ limits: CodeRuntime.Limits) {
    self.init(memoryBytes: limits.memoryBytes, timeoutMillis: limits.timeoutMillis,
              stackBytes: limits.stackBytes, maxOutputBytes: limits.maxOutputBytes)
  }

  public var asLimits: CodeRuntime.Limits {
    CodeRuntime.Limits(memoryBytes: memoryBytes, timeoutMillis: timeoutMillis,
                       stackBytes: stackBytes, maxOutputBytes: maxOutputBytes)
  }
}
