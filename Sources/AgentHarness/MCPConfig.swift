import Foundation
import AgentCore

/// 一台能不能启动的 MCP 服务器，从配置文件里读出来的样子。
public struct MCPStdioServer: Equatable, Sendable {
  /// 配置文件里的那个键。调用时用它点名，目录里也用它列出。
  public let name: String
  public let command: String
  public let args: [String]
  /// 加在继承来的环境之上的那些变量。服务器的凭据放这儿。
  public let environment: [String: String]
  /// 一行说明这个服务器什么时候值得去问。文件里可以不写，这里也就可以是空的。
  public let description: String

  public init(name: String, command: String, args: [String] = [],
              environment: [String: String] = [:], description: String = "") {
    self.name = name
    self.command = command
    self.args = args
    self.environment = environment
    self.description = description
  }
}

/// 配置文件里的一条，按这个客户端能不能照它行动来分。
public enum MCPConfigEntry: Equatable, Sendable {
  /// 一台能启动、能用 stdio 说话的服务器。
  case stdio(MCPStdioServer)
  /// 一条说得清楚、却跑不起来的条目，带原因。**有名有姓地留着而不是丢掉** ——
  /// 设置页要能把它显示出来，否则读者写了一条什么也不做的配置，却没有地方看到这件事。
  case unsupported(name: String, reason: String)

  public var name: String {
    switch self {
    case let .stdio(server): return server.name
    case let .unsupported(name, _): return name
    }
  }

  /// 界面里怎么写它的传输方式。认不出来的那条是空串。
  public var transport: String {
    switch self {
    case .stdio: return "stdio"
    case .unsupported: return ""
    }
  }

  public var summary: String {
    switch self {
    case let .stdio(server): return server.description
    case .unsupported: return ""
    }
  }
}

/// 服务器是从哪儿来的，以及一条条目是什么意思。
///
/// 格式就是 `.mcp.json` 那个（MCP 客户端们收敛到的那一个），所以给别的客户端写的文件在这里
/// 原样可用。这和 `SkillFile` 讲上游的技能格式是同一个性质，也是它为什么是一个解析器、
/// 而不是我们自己的一套 schema。
///
/// 读的时候一头宽容、一头明确：整个文件解析不了、或者某一条读不出来，都不影响文件里别的条目
/// 继续生效 —— 文件是个方便，为一个功能把整个程序卡住不划算。但**一条读得出来却跑不了的**
/// 条目会带着原因留下，因为「读者写下的配置悄无声息地什么也不做」，是比一条错误信息更坏的结果。
public enum MCPConfig {
  /// 配置文件把服务器放在哪个键下面。名字是格式的，不是这里选的。
  static let serversKey = "mcpServers"
  /// 一个配置文件最多读多少字节。理由与技能扫描相同：文件是用户说了算的。
  static let configBytes = 262_144

  /// 读者自己的服务器，不管他在哪个仓库里。
  public static func globalPath(home: String) -> String { home + "/.wei/mcp.json" }

  /// 正在干活的那个仓库自己的服务器。
  public static func projectPath(cwd: String) -> String {
    guard !cwd.isEmpty, cwd != "/" else { return "" }
    let trimmed = cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
    return trimmed + "/.mcp.json"
  }

  /// 搜索配置文件的顺序：**由外到内**。后读的那一层赢，于是项目文件能盖掉全局的同名服务器，
  /// 也能在不动全局配置的前提下**新增**一台。
  public static func paths(cwd: String, home: String) -> [String] {
    [globalPath(home: home), projectPath(cwd: cwd)].filter { !$0.isEmpty }
  }

  /// 读一个配置文件的内容。解析不了就是「没有服务器」，不是错误。
  public static func parse(text: String) -> [MCPConfigEntry] {
    guard let data = text.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
    guard let servers = root[serversKey] as? [String: Any] else {
      // 没有 `mcpServers` 的文件就是「没有服务器」，不是坏文件：它可能和别的客户端共用，
      // 而那个客户端的格式把服务器放在别处。
      return []
    }
    var entries: [MCPConfigEntry] = []
    for name in servers.keys.sorted() {
      guard !name.isEmpty, let entry = servers[name] as? [String: Any] else { continue }
      entries.append(decode(name: name, entry: entry))
    }
    return entries
  }

  /// 多层配置合成一层，同名时后面的赢。
  ///
  /// **按名字而不是按路径**，因为读者想事情用的是名字这个颗粒度：项目里的 `github` 该替换掉
  /// 他家目录里那个，而他不该需要知道是哪个文件赢了。后一层里某个前面没有的名字就是新增，
  /// 这正是「项目文件能新增一台服务器而不必重述全局那些」的意思。
  public static func merge(_ layers: [[MCPConfigEntry]]) -> [MCPConfigEntry] {
    var byName: [String: MCPConfigEntry] = [:]
    for layer in layers {
      for entry in layer { byName[entry.name] = entry }
    }
    return byName.values.sorted { $0.name < $1.name }
  }

  /// 一个工作目录能看到的全部配置，全局在前、项目在后。
  public static func read(cwd: String, home: String) -> [MCPConfigEntry] {
    var layers: [[MCPConfigEntry]] = []
    for path in paths(cwd: cwd, home: home) {
      guard let text = readPrefix(path, bytes: configBytes) else { continue }
      layers.append(parse(text: text))
    }
    return merge(layers)
  }

  /// 能启动的那些，连接就是从它们建起来的。
  /// `unsupported` 不是要在这里报的错 —— 那是设置页的事，在这个边界上丢掉它们，
  /// 是为了让每个「启动点什么」的调用点都不必再问一遍。
  public static func startable(_ entries: [MCPConfigEntry]) -> [MCPStdioServer] {
    entries.compactMap { entry in
      if case let .stdio(server) = entry { return server }
      return nil
    }
  }

  static func decode(name: String, entry: [String: Any]) -> MCPConfigEntry {
    // 先看 `command`：万一一条entry两样都有，它就该被读成它点名的那个 stdio 服务器 ——
    // 命令是更具体的声明，也是压倒性多数的形状。
    let command = string(entry, "command").trimmingCharacters(in: .whitespacesAndNewlines)
    if !command.isEmpty {
      return .stdio(MCPStdioServer(name: name,
                                   command: command,
                                   args: stringList(entry, "args"),
                                   environment: stringMap(entry, "env"),
                                   description: string(entry, "description")))
    }
    let url = string(entry, "url").trimmingCharacters(in: .whitespacesAndNewlines)
    if !url.isEmpty {
      // 一条读得出来、这个客户端却跑不了的配置。留着名字与原因，是因为「我写的这条什么也没做」
      // 必须有个地方能看到 —— 静默丢掉它比报错更坏。
      return .unsupported(name: name,
                          reason: "这是 HTTP 传输的服务器（\(url)），这个版本只支持本机命令。"
                            + "把它换成一个 command 条目，或换一个能用命令启动的服务器。")
    }
    return .unsupported(name: name,
                        reason: "既没有可启动的 command，也没有可访问的 url —— 没有东西能跑")
  }

  static func string(_ entry: [String: Any], _ key: String) -> String {
    if let text = entry[key] as? String { return text }
    return ""
  }

  static func stringList(_ entry: [String: Any], _ key: String) -> [String] {
    (entry[key] as? [Any])?.compactMap { value in
      if let text = value as? String { return text }
      // 数字或布尔写在 `args` 里，是有人把 `8080` 原样写上去了。命令行参数本来就是字符串，
      // 所以按另一端会读到的方式拼出来。
      if let number = value as? NSNumber { return number.stringValue }
      return nil
    } ?? []
  }

  static func stringMap(_ entry: [String: Any], _ key: String) -> [String: String] {
    guard let fields = entry[key] as? [String: Any] else { return [:] }
    var out: [String: String] = [:]
    for (name, value) in fields {
      if let text = value as? String { out[name] = text }
      else if let number = value as? NSNumber { out[name] = number.stringValue }
    }
    return out
  }

  static func readPrefix(_ path: String, bytes: Int) -> String? {
    guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: bytes), !data.isEmpty else { return nil }
    return String(decoding: data, as: UTF8.self)
  }
}
