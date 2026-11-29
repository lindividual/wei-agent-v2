import Foundation
import AgentCore

/// 后台进程监管：让 agent 能起一条长命令（build / test / dev server）再轮询，
/// 而不是被 exec 的短超时卡住。
///
/// 不持久化，也不进 journal：进程是宿主的子进程，宿主没了它就没了，重启后无从重放；
/// 而且内容寻址去重会挡住合法的重复启动（同一命令起两个服务）。所以能力层把它归为 `session`。
public final class JobManager {
  /// 可变状态（buffer/drained/stopped）都由 lock 保护；GroupedProcess 自带同步。
  /// readabilityHandler 是 @Sendable，需要这个声明。
  public final class Job: @unchecked Sendable {
    public let id: String
    fileprivate let process: GroupedProcess
    fileprivate let handle: FileHandle
    fileprivate let lock = NSLock()
    fileprivate var buffer = Data()
    fileprivate var drained = 0
    fileprivate var stopped = false

    fileprivate init(id: String, process: GroupedProcess, handle: FileHandle) {
      self.id = id; self.process = process; self.handle = handle
    }

    private var isStopped: Bool {
      lock.lock(); defer { lock.unlock() }
      return stopped
    }

    public var running: Bool { !isStopped && process.isRunning }

    public var status: String {
      if isStopped { return "stopped" }
      let polled = process.poll()
      return polled.exited ? "exited \(polled.status)" : "running"
    }

    fileprivate func markStopped() {
      lock.lock(); stopped = true; lock.unlock()
    }

    fileprivate func append(_ data: Data) {
      lock.lock(); defer { lock.unlock() }
      buffer.append(data)
    }

    /// 取「自上次读取以来」的增量输出，并把整体缓冲压到上限内（避免长跑命令吃光内存）。
    fileprivate func drain(maxBytes: Int) -> String {
      lock.lock(); defer { lock.unlock() }
      let text = String(decoding: buffer.dropFirst(drained), as: UTF8.self)
      drained = buffer.count
      if buffer.count > maxBytes {
        buffer = buffer.suffix(maxBytes)
        drained = buffer.count
      }
      return text.trimmingCharacters(in: .newlines)
    }
  }

  private let maxOutputBytes: Int
  private var jobs: [String: Job] = [:]
  private var counter = 0
  private let lock = NSLock()

  public init(maxOutputBytes: Int = 64 * 1024) {
    self.maxOutputBytes = maxOutputBytes
  }

  deinit { stopAll() }

  /// 起一条命令，立即返回 job id。命令走和 exec 相同的 seatbelt 策略、自成进程组。
  public func start(command: String, policy: SandboxPolicy, workspace: URL) throws -> String {
    let executable: String, arguments: [String]
    if let profile = policy.profile(workspace: workspace) {
      executable = "/usr/bin/sandbox-exec"
      arguments = ["-p", profile, "/bin/sh", "-c", command]
    } else {
      executable = "/usr/bin/env"
      arguments = ["/bin/sh", "-c", command]
    }
    let process = try GroupedProcess(executable: executable, arguments: arguments,
                                     currentDirectory: workspace)
    let handle = FileHandle(fileDescriptor: process.outputFD, closeOnDealloc: false)

    lock.lock()
    counter += 1
    let id = "job-\(counter)"
    let job = Job(id: id, process: process, handle: handle)
    jobs[id] = job
    lock.unlock()

    // 弱引用：否则 handler 会被 job 持有、job 又被 handler 持有，形成环
    handle.readabilityHandler = { [weak job] handle in
      let data = handle.availableData
      if data.isEmpty { handle.readabilityHandler = nil; return }   // EOF
      job?.append(data)
    }
    return id
  }

  public func output(id: String) throws -> String {
    let job = try job(id)
    let text = job.drain(maxBytes: maxOutputBytes)
    return text.isEmpty ? "[\(job.status)]" : "[\(job.status)]\n\(text)"
  }

  /// 最多等 `seconds` 秒直到 job 结束，返回状态与增量输出。
  public func wait(id: String, seconds: Double) throws -> String {
    let job = try job(id)
    let deadline = Date().addingTimeInterval(min(max(seconds, 0), 300))
    while job.running, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    return try output(id: id)
  }

  public func stop(id: String) throws -> String {
    let job = try job(id)
    job.markStopped()
    job.process.terminate()          // 整组：孙进程一起走
    let text = job.drain(maxBytes: maxOutputBytes)
    return text.isEmpty ? "[\(job.status)]" : "[\(job.status)]\n\(text)"
  }

  /// 结束所有 job。宿主退出前必须调用，否则会留下孤儿进程。
  public func stopAll() {
    lock.lock()
    let all = Array(jobs.values)
    jobs.removeAll()
    lock.unlock()
    for job in all { job.markStopped(); job.process.terminate() }
  }

  private func job(_ id: String) throws -> Job {
    lock.lock(); defer { lock.unlock() }
    guard let job = jobs[id] else { throw JobError.unknown(id) }
    return job
  }
}

public enum JobError: Error, CustomStringConvertible {
  case unknown(String)

  public var description: String {
    switch self {
    case let .unknown(id): return "未知的后台 job：\(id)"
    }
  }
}
