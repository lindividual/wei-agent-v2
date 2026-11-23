import Foundation
import AgentCore

/// 一个工作目录的 MCP 服务器，以及它们的生死。
///
/// **什么时候起。** 按需，在一个目录里的会话第一次真的要用它们之前 —— 但**不在这条会话的请求里**：
/// 服务器要在这一轮的工具集与目录被拼出来之前就位，否则模型拿到的目录描述的是一个还不存在的东西。
/// 一台卡住的服务器只赔掉它自己的握手时限，之后不再赔。
///
/// **什么时候停。** 一次运行结束时全部收掉。它们是一次运行的一部分，而窗口之外没有任何地方
/// 能停掉一个进程 —— 让它活过一次运行，就是留一个没人看得见的进程在这台机器上。
///
/// **起不来的服务器不在目录里，但不在记录之外。** 目录只写回答了的东西（一个模型调不到的名字，
/// 比没有这个名字更坏），原因留在 `failureList` 里给设置页看。不然配置里一个打错的命令，
/// 就会变成一个静默什么也不做的功能。
public final class MCPHub: @unchecked Sendable {
  public let workspace: String
  /// 这个工作目录读到的配置条目（已按名字排序、已合并全局与项目两层）。
  /// 关掉的那些也在里面 —— 设置页要能把它显示出来才谈得上打开。
  public let entries: [MCPConfigEntry]
  public let disabled: Set<String>

  private let lock = NSLock()
  private var connections: [MCPConnection] = []
  private var failures: [String: String] = [:]
  private var started = false

  public init(workspace: String, home: String = NSHomeDirectory(), disabled: Set<String> = []) {
    self.workspace = workspace
    self.entries = MCPConfig.read(cwd: workspace, home: home)
    self.disabled = disabled
  }

  /// 有没有配置过能启动的服务器。**在服务器起来之前**就要能回答：网关工具是否发给模型、
  /// system prompt 要不要多一节，都取决于它，而这两件事发生在握手之前。
  public var hasConfiguredServers: Bool { !MCPConfig.startable(entries).isEmpty }

  /// 把该起的服务器起起来。幂等，**连失败也幂等**：一个配置坏掉的目录会被标成「看过了、
  /// 一台也没有」，于是这个目录里的下一次运行不会去重试一次刚刚失败的握手 ——
  /// 每轮重试等于让一台坏服务器成为每一个问题的又一个超时。
  public func startIfNeeded() {
    lock.lock()
    if started { lock.unlock(); return }
    // 先标记再动手：读配置、起进程，这中间要是重入（第二条会话在这中间开跑），
    // 每台服务器都会被起两次。
    started = true
    lock.unlock()

    var fresh: [MCPConnection] = []
    var trouble: [String: String] = [:]
    for entry in entries {
      switch entry {
      case let .unsupported(name, reason):
        // 读得出来却跑不了的条目，和「试过、失败了」在读者眼里是同一件事：
        // 他配置里的一台服务器不工作。两种原因里只有一种是可行动的，而原因自己会说是哪一种。
        trouble[name] = reason
      case let .stdio(server):
        // 关掉的服务器**不起进程**。设置页因此看不到它里面有什么，但它本来也不会被调用 ——
        // 为一件不会发生的事常驻一个进程，代价比「看不到」大。
        if disabled.contains(server.name) { continue }
        do {
          fresh.append(try MCPConnection.connect(server, workspace: workspace))
        } catch {
          trouble[server.name] = "\(error)"
        }
      }
    }
    lock.lock()
    connections = fresh
    failures = trouble
    lock.unlock()
  }

  /// 这一轮够得到的服务器（起着，且没被关掉）。
  public var servers: [MCPProtocol.Server] {
    lock.lock(); defer { lock.unlock() }
    return connections.filter { !disabled.contains($0.config.name) }
      .map(\.server)
      .sorted { $0.name < $1.name }
  }

  /// 起着的那些，不管开关。设置页要的是这一份：一台被关掉的服务器也仍然是一个起着的进程。
  public var allServers: [MCPProtocol.Server] {
    lock.lock(); defer { lock.unlock() }
    return connections.map(\.server).sorted { $0.name < $1.name }
  }

  public var failureList: [(name: String, reason: String)] {
    lock.lock(); defer { lock.unlock() }
    return failures.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
  }

  public func connection(named name: String) -> MCPConnection? {
    lock.lock(); defer { lock.unlock() }
    return connections.first { $0.config.name == name }
  }

  /// 全部收掉。调用点是**一次运行的收尾**（成功、失败、被取消都算）。
  public func dispose() {
    lock.lock()
    let live = connections
    connections = []
    lock.unlock()
    for connection in live { connection.close() }
  }
}

/// 一台服务器在设置页里的一行。
///
/// 它由四样输入拼出来，而不是从任何一个活物上读，因为读者的问题比其中任何一样都宽：
/// 它**配置**了吗、**开着**吗、**起着**吗，没起又是为什么。只照其中一样拼出来的行，
/// 在另外三件事上都会说错 —— 一台关掉的服务器和一台坏掉的，从连接上看一模一样，
/// 而这个差别正是这一行存在的理由。
public struct MCPStatus: Equatable, Sendable {
  public let name: String
  public let transport: String
  public let summary: String
  public let toolCount: Int
  public let enabled: Bool
  /// 起不来时那句读者能行动的原因。起着、或按开关关掉时是空串 ——
  /// 关掉不是一个故障，不该配一句像故障的话。
  public let note: String

  public init(name: String, transport: String, summary: String,
              toolCount: Int, enabled: Bool, note: String) {
    self.name = name
    self.transport = transport
    self.summary = summary
    self.toolCount = toolCount
    self.enabled = enabled
    self.note = note
  }
}

public extension MCPHub {
  /// 每一台配置过的服务器，开着关着都要，最后一行的顺序按名字。
  ///
  /// 名字已经不在配置里、却还在「关掉」那份名单上的，也补一行 —— 和技能那边同一条规矩：
  /// 一个读者看不见的设置，就是一个他撤不掉的设置。
  static func statuses(entries: [MCPConfigEntry], disabled: Set<String>,
                       live: MCPHub?) -> [MCPStatus] {
    var out: [MCPStatus] = []
    var known: Set<String> = []
    for entry in entries {
      let name = entry.name
      guard !name.isEmpty else { continue }
      known.insert(name)
      let enabled = !disabled.contains(name)
      let up = live?.connection(named: name)
      let note: String
      if !enabled {
        note = ""
      } else if up != nil {
        note = ""
      } else if let reason = live?.failureList.first(where: { $0.name == name })?.reason {
        note = reason
      } else {
        // 开着、没起、也没有失败记录：就是还没看过。说清楚而不是留白，
        // 于是一行既不是「开着」也不是「坏掉」的状态自己解释了自己。
        note = "还没有启动；下一次运行会启动它"
      }
      out.append(MCPStatus(name: name, transport: entry.transport, summary: entry.summary,
                           toolCount: up?.tools.count ?? 0, enabled: enabled, note: note))
    }
    for name in disabled.sorted() where !name.isEmpty && !known.contains(name) {
      out.append(MCPStatus(name: name, transport: "", summary: "",
                           toolCount: 0, enabled: false, note: ""))
    }
    return out
  }
}
