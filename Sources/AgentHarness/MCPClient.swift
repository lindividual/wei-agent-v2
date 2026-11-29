import Darwin
import Foundation
import AgentCore

/// 一台已经握手的 MCP 服务器：怎么跟它说话，以及它声明了什么。
///
/// 传输是 stdio：起一个子进程，按行发 JSON-RPC，按行收。**子进程不过我们的 seatbelt** ——
/// 它是读者自己配置的一个独立程序（npx 起的、装在本机的），把它关进「只能写工作区」的沙箱里，
/// 它多半连自己该读的配置都读不到。这一条与 exec 不同，因为 exec 跑的是模型写的命令，
/// 而这里跑的是读者写下的东西。
public final class MCPConnection: @unchecked Sendable {
  public let config: MCPStdioServer
  /// 握手之后才知道：服务器是谁、说哪一版协议。
  public private(set) var info: MCPProtocol.Handshake
  /// 由 `tools/list` 抄回来的清单。
  public private(set) var tools: [MCPProtocol.Tool]

  private let process: Process
  private let input: FileHandle
  private let lock = NSLock()
  private var nextID = 1
  private var closed = false

  /// 等待回答的那些请求。键是 JSON-RPC 的 id。
  private final class Slot: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stored: MCPProtocol.Incoming?
    var incoming: MCPProtocol.Incoming? {
      get { lock.lock(); defer { lock.unlock() }; return stored }
      set { lock.lock(); stored = newValue; lock.unlock() }
    }
  }
  private var pending: [Int: Slot] = [:]
  /// 正在读的那两根管子（stdout 与 stderr）。收尾时要把它们的事件回调摘掉。
  private var readHandles: [FileHandle] = []
  /// 子进程 stderr 的尾巴。它起来失败了，理由通常只在这里 —— 一句「没能启动」等于什么都没说。
  private var stderrTail = ""

  /// 握手的时限。一台卡住的服务器只该在第一次调用上赔掉这点时间。
  public static let handshakeTimeout: TimeInterval = 12
  public static let listTimeout: TimeInterval = 20
  /// 调一次工具的时限。服务器那边的工具可能很慢（跑一次构建、问一次远端），给宽一点。
  public static let callTimeout: TimeInterval = 300
  /// 一台服务器最多列多少页工具：分页是防「一台服务器用无限页把一次启动拖住」。
  static let maxToolPages = 20

  private init(config: MCPStdioServer, process: Process, input: FileHandle,
               info: MCPProtocol.Handshake, tools: [MCPProtocol.Tool]) {
    self.config = config
    self.process = process
    self.input = input
    self.info = info
    self.tools = tools
  }

  public var server: MCPProtocol.Server {
    MCPProtocol.Server(name: config.name, description: config.description, tools: tools)
  }

  /// 起一个子进程，完成握手，列出工具。
  public static func connect(_ config: MCPStdioServer, workspace: String) throws -> MCPConnection {
    let process = Process()
    // 经 `/usr/bin/env` 起，这样 npx、uvx 这些靠 PATH 找的命令不必写绝对路径 ——
    // 在配置文件里写绝对路径的人本来就是少数。
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [config.command] + config.args
    process.currentDirectoryURL = URL(fileURLWithPath: workspace)
    var environment = ProcessInfo.processInfo.environment
    for (key, value) in config.environment { environment[key] = value }
    process.environment = environment

    let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    do {
      try process.run()
    } catch {
      throw MCPFailure.launch("\(config.command) 起不来：\(error)")
    }

    let empty = MCPProtocol.Handshake(protocolVersion: "", serverName: "",
                                      serverVersion: "", hasTools: false)
    // **往一根已经断掉的管子里写会让整个进程收到 SIGPIPE 而当场死掉**，而不是抛一个错。
    // 服务器起来就退出（命令打错了、包没装）是最常见的一种失败，所以这一条必须挡住：
    // 在这个 fd 上关掉 SIGPIPE，write 就会老老实实返回 EPIPE，由下面 catch 成一条可读的错误。
    let input = stdinPipe.fileHandleForWriting
    _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
    let connection = MCPConnection(config: config, process: process,
                                   input: input,
                                   info: empty, tools: [])
    // 读走 `readabilityHandler` 而不是自己开线程阻塞在 read 上：那是平台给的「有数据了叫我」，
    // 每台服务器少一条常驻线程，也不必先发请求再等一条线程醒来。
    connection.read(from: stdoutPipe.fileHandleForReading)
    connection.drainStderr(stderrPipe.fileHandleForReading)

    // `initialize` 的 params 就是从一开始那份请求里取出来的 —— 请求的形状只有一个地方在写。
    let initialize = MCPProtocol.initializeRequest(id: 0)
    let handshake = try connection.request("initialize",
                                           params: initialize["params"] as? [String: Any] ?? [:],
                                           timeout: handshakeTimeout)
    connection.info = MCPProtocol.handshake(from: handshake)
    try? connection.notify("notifications/initialized", params: [:])

    var tools: [MCPProtocol.Tool] = []
    if connection.info.hasTools {
      var cursor = ""
      var page = 0
      repeat {
        let result = try connection.request("tools/list",
                                            params: cursor.isEmpty ? [:] : ["cursor": cursor],
                                            timeout: listTimeout)
        let listing = MCPProtocol.tools(from: result)
        tools.append(contentsOf: listing.tools)
        cursor = listing.cursor ?? ""
        page += 1
      } while !cursor.isEmpty && page < maxToolPages
    }
    connection.tools = tools
    return connection
  }

  /// 发一个请求并等它的回答。
  private func request(_ method: String, params: [String: Any],
                       timeout: TimeInterval) throws -> [String: Any] {
    lock.lock()
    if closed { lock.unlock(); throw MCPFailure.closed(config.name) }
    let id = nextID
    nextID += 1
    let slot = Slot()
    pending[id] = slot
    lock.unlock()

    guard let frame = MCPProtocol.frame(MCPProtocol.request(id: id, method: method, params: params)) else {
      throw MCPFailure.encoding
    }
    do {
      try input.write(contentsOf: frame)
    } catch {
      throw MCPFailure.closed(config.name)
    }
    if slot.semaphore.wait(timeout: .now() + timeout) == .timedOut {
      lock.lock(); pending.removeValue(forKey: id); lock.unlock()
      throw MCPFailure.timeout(method: method, seconds: timeout, stderr: stderrTail)
    }
    guard let incoming = slot.incoming else { throw MCPFailure.closed(config.name) }
    if case let .reply(_, result, error) = incoming {
      if let error { throw MCPFailure.remote(error) }
      return result as? [String: Any] ?? [:]
    }
    throw MCPFailure.unexpected("等 \(method) 的回答时收到了别的东西")
  }

  private func notify(_ method: String, params: [String: Any]) throws {
    guard let frame = MCPProtocol.frame(MCPProtocol.notification(method: method, params: params)) else { return }
    try input.write(contentsOf: frame)
  }

  /// 调一个工具，拿回模型能读的那段输出。
  public func call(tool: String, argumentsJSON: String) throws -> (text: String, isError: Bool) {
    var arguments: [String: Any] = [:]
    let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty, trimmed != "{}" {
      guard let data = trimmed.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw MCPFailure.arguments(argumentsJSON)
      }
      arguments = object
    }
    let result = try request("tools/call",
                             params: ["name": tool, "arguments": arguments],
                             timeout: Self.callTimeout)
    return MCPProtocol.callResult(from: result)
  }

  /// 收掉子进程。**不留下孤儿**：窗口是这个机器上唯一能停掉它的地方（见 `MCPHub.dispose`）。
  public func close() {
    lock.lock()
    if closed { lock.unlock(); return }
    closed = true
    let waiting = pending
    pending.removeAll()
    lock.unlock()
    for (_, slot) in waiting {
      slot.incoming = .ignored("连接已收掉")
      slot.semaphore.signal()
    }
    // 回调持有 handle、handle 又持有回调：不摘就是一个不会自己断开的环。
    readHandles.forEach { $0.readabilityHandler = nil }
    readHandles.removeAll()
    try? input.close()
    if process.isRunning { process.terminate() }
  }

  // MARK: - 读

  /// 按行收：stdio 传输按换行分帧，一行就是一条消息。
  ///
  /// 用 `readabilityHandler`（平台给的「有数据了叫我」）而不是自己开一条线程阻塞在 read 上：
  /// 每台服务器少一条常驻线程，也不必先发请求再等一条线程醒来。
  /// 同一个 handle 的回调是串行的，所以在里面攒 buffer 不需要再加锁。
  private func read(from handle: FileHandle) {
    readHandles.append(handle)
    // readabilityHandler 是 @Sendable；同一 handle 的回调按平台保证串行，
    // 所以 buffer 不需要锁，@unchecked Sendable 是对这个保证的声明。
    final class LineBuffer: @unchecked Sendable {
      var data = Data()
    }
    let buffer = LineBuffer()
    handle.readabilityHandler = { [weak self] handle in
      let chunk = handle.availableData
      guard let self else { return }
      guard !chunk.isEmpty else {
        // 管子那头没了：把所有还在等的请求叫醒，否则它们要各自等到超时。
        handle.readabilityHandler = nil
        self.failPending(reason: "服务器关闭了输出")
        return
      }
      buffer.data.append(chunk)
      while let newline = buffer.data.firstIndex(of: 0x0A) {
        let line = String(decoding: buffer.data[buffer.data.startIndex..<newline], as: UTF8.self)
        buffer.data.removeSubrange(buffer.data.startIndex...newline)
        self.deliver(line)
      }
      // 一条永远不换行的巨行不该把内存吃光。
      if buffer.data.count > 8 << 20 { buffer.data.removeAll() }
    }
  }

  /// 把所有还在等的请求叫醒，并说明为什么。
  private func failPending(reason: String) {
    lock.lock()
    let waiting = pending
    pending.removeAll()
    lock.unlock()
    for (_, slot) in waiting {
      slot.incoming = .ignored(reason)
      slot.semaphore.signal()
    }
  }

  /// 一行进来：只有「回复」是这一端要转交的，通知与读不懂的行都不该把某个请求叫醒。
  private func deliver(_ line: String) {
    let incoming = MCPProtocol.parse(line: line)
    guard case let .reply(id, _, _) = incoming else { return }
    lock.lock()
    let slot = pending.removeValue(forKey: id)
    lock.unlock()
    guard let slot else { return }
    slot.incoming = incoming
    slot.semaphore.signal()
  }

  /// stderr 只是拿来解释失败的，所以只留尾巴。同一个机制，不必为它再开一条线程。
  private func drainStderr(_ handle: FileHandle) {
    readHandles.append(handle)
    handle.readabilityHandler = { [weak self] handle in
      let chunk = handle.availableData
      guard let self else { return }
      guard !chunk.isEmpty else {
        handle.readabilityHandler = nil
        return
      }
      self.lock.lock()
      self.stderrTail = String((self.stderrTail + String(decoding: chunk, as: UTF8.self)).suffix(4096))
      self.lock.unlock()
    }
  }
}

public enum MCPFailure: Error, CustomStringConvertible {
  case launch(String)
  case closed(String)
  case encoding
  case timeout(method: String, seconds: TimeInterval, stderr: String)
  case remote(MCPProtocol.Failure)
  case unexpected(String)
  case arguments(String)

  public var description: String {
    switch self {
    case let .launch(reason): return reason
    case let .closed(name): return "\(name) 已经不在了"
    case .encoding: return "这条请求拼不出 JSON"
    case let .timeout(method, seconds, stderr):
      let tail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      return "\(method) 等了 \(Int(seconds)) 秒没有回答" + (tail.isEmpty ? "" : "；它最后说：\(tail)")
    case let .remote(error): return "服务器报错 \(error.code)：\(error.message)"
    case let .unexpected(reason): return reason
    case let .arguments(raw): return "工具参数不是一组合法的 JSON 对象：\(raw.prefix(120))"
    }
  }
}
