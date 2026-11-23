import Darwin
import Foundation
import AgentCore

/// 自成进程组的子进程：收尾时 `killpg` 能一次收掉整棵进程树。
///
/// 为什么不用 `Process`：它不暴露 setpgid，`terminate()` 只杀直接子进程 ——
/// `sh -c "npm run build"` 派生的 node/esbuild 等孙进程会变成孤儿继续跑。
/// 这里用 `posix_spawn` + `POSIX_SPAWN_SETPGROUP` 让子进程自任组长
/// （实测：一条命令派生 3 个孙进程，`kill -pgid` 后剩 0）。
///
/// stdout 与 stderr 合并到同一个管道，读端由 `outputFD` 暴露。
public final class GroupedProcess {
  public let pid: pid_t
  private let readFD: Int32
  private var exited = false
  private var exitStatus: Int32 = 0
  private let lock = NSLock()

  public init(executable: String, arguments: [String], currentDirectory: URL) throws {
    var fds: [Int32] = [-1, -1]
    guard pipe(&fds) == 0 else { throw ProcessLaunchError.pipeFailed(errno) }
    let readEnd = fds[0], writeEnd = fds[1]

    var actions: UnsafeMutableRawPointer? = nil
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, writeEnd, STDOUT_FILENO)
    posix_spawn_file_actions_adddup2(&actions, writeEnd, STDERR_FILENO)
    posix_spawn_file_actions_addclose(&actions, readEnd)
    if writeEnd > STDERR_FILENO { posix_spawn_file_actions_addclose(&actions, writeEnd) }
    currentDirectory.path.withCString { _ = posix_spawn_file_actions_addchdir(&actions, $0) }

    var attr: UnsafeMutableRawPointer? = nil
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
    posix_spawnattr_setpgroup(&attr, 0)          // 0 = 子进程自任组长，pgid == pid

    var pid: pid_t = 0
    var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) }
    argv.append(nil)
    let rc = argv.withUnsafeMutableBufferPointer { buffer in
      posix_spawn(&pid, executable, &actions, &attr, buffer.baseAddress, environ)
    }
    for case let pointer? in argv { free(pointer) }
    guard rc == 0 else {
      close(readEnd); close(writeEnd)
      throw ProcessLaunchError.spawnFailed(rc)
    }
    close(writeEnd)                               // 父进程不留写端，否则读端等不到 EOF
    self.pid = pid
    self.readFD = readEnd
  }

  deinit { close(readFD) }

  /// 合并后的输出管道读端。
  public var outputFD: Int32 { readFD }

  /// 非阻塞回收。已退出返回 (true, exitCode)；未退出返回 (false, 0)。
  public func poll() -> (exited: Bool, status: Int32) {
    lock.lock(); defer { lock.unlock() }
    if exited { return (true, exitStatus) }
    var raw: Int32 = 0
    guard waitpid(pid, &raw, WNOHANG) == pid else { return (false, 0) }
    exited = true
    exitStatus = (raw & 0x7f) == 0 ? (raw >> 8) : (raw & 0x7f) + 128   // 正常退出 / 信号致死
    return (true, exitStatus)
  }

  public var isRunning: Bool { !poll().exited }

  /// 阻塞等到退出或超时，返回是否超时。超时则 TERM 整组、再 KILL 整组。
  public func wait(timeoutMillis: Int) -> Bool {
    let deadline = Date().addingTimeInterval(Double(max(timeoutMillis, 0)) / 1000)
    while Date() < deadline {
      if poll().exited { return false }
      usleep(20_000)
    }
    if poll().exited { return false }
    terminate()
    return true
  }

  /// 先 SIGTERM 整组、给宽限期，再 SIGKILL 整组，最后回收 —— 孙进程一起走。
  public func terminate(graceSeconds: Double = 2) {
    guard !poll().exited else { return }
    kill(-pid, SIGTERM)
    let deadline = Date().addingTimeInterval(graceSeconds)
    while Date() < deadline {
      if poll().exited { return }
      usleep(20_000)
    }
    kill(-pid, SIGKILL)
    _ = poll()
  }
}

public enum ProcessLaunchError: Error, CustomStringConvertible {
  case pipeFailed(Int32)
  case spawnFailed(Int32)

  public var description: String {
    switch self {
    case let .pipeFailed(code): return "无法创建输出管道（errno \(code)）"
    case let .spawnFailed(code): return "无法启动子进程（spawn 错误码 \(code)）"
    }
  }
}
