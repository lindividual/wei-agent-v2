import Foundation
import AgentCore

/// MCP：读者配置的服务器上的工具，按需取用。
///
/// 它解决的是 token 预算问题。一个声明在请求里的工具，**每一次**请求都要付它的 schema，
/// 不管这一轮用不用得上。内置的那几个付得起 —— 它们只有四个，说明本身也是值得付的提示词；
/// 但插件生态付不起：一个 GitHub MCP 服务器就是三十几个工具、一轮几千 token，
/// 而绝大多数轮次根本碰不到 GitHub。所以服务器的 schema **不进请求**。
///
/// 进请求的是一份**目录**（一台服务器一行，加上它的工具名）和**一个**网关工具。
/// 模型读目录、发现对得上，就通过网关把那几个 schema 拉下来。这与技能的名单是同一个形状：
/// 便宜的名字常在，贵的正文按需读，而正文一旦进了对话就留在那儿 —— 一台服务器只为用到它的
/// 那一轮付一次钱。
///
/// **拉什么由模型决定，这正是要点。** 一个在主进程里按关键词匹配提示词的做法是开环的：
/// 漏了不会有人知道，模型永远不知道这台服务器存在，系统里也没有任何东西观察得到这次漏掉。
/// 模型手上有整段对话，它比宿主更会判断相关性 —— 宿主的活只是说清有什么能碰到，
/// 以及在一通够向不存在的东西的调用上纠正它。
///
/// 还有一个结构性的好处：服务器的工具是作为网关的**参数**进来的，而不是自己的声明，
/// 所以这一轮的工具集永远是原来那几个加一个。没有哪台服务器能遮蔽 exec，
/// 两台服务器重名也只是调用里 `server` 字段的区别。
///
/// 这里全是纯逻辑 —— 帧、握手、目录、拒绝 —— 所以能拿固定字节来测，协议的决定也该待在那种地方。
public enum MCPProtocol {
  /// 这个客户端要的协议版本。
  ///
  /// 用 `2024-11-05` 而不是最新的一版，是因为它被支持得最广，而这里也不需要更新的东西：
  /// tools、`tools/list`、`tools/call` 在每一版里都是稳定的。服务器回答它愿意说哪一版，
  /// 客户端再决定要不要继续（见 `handshake(from:)`）；为了一串版本号拒绝一次本来能跑的会话不划算。
  public static let version = "2024-11-05"
  public static let clientName = "wei"
  public static let clientVersion = "0.1.0"
  /// 目录里最多写出多少个工具名。目录在每一次请求里，所以报几百个工具的服务器不能自己吃掉提示词。
  public static let catalogToolNameLimit = 40

  // MARK: - 协议

  public static func request(id: Int, method: String, params: [String: Any]) -> [String: Any] {
    ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
  }

  /// 一条通知：同样的形状，没有 id，也不期待回复。
  public static func notification(method: String, params: [String: Any]) -> [String: Any] {
    ["jsonrpc": "2.0", "method": method, "params": params]
  }

  /// `initialize` 请求。
  ///
  /// `capabilities` 是空的，这是有意的。那几个可选的客户端能力 —— roots、sampling、elicitation ——
  /// 各自承诺了一件这个客户端还没做的事，声明了任何一个都等于告诉服务器来要一样永远回不来的东西。
  /// 真的需要其中之一的服务器会去查能力表，于是它知道不该要。
  public static func initializeRequest(id: Int) -> [String: Any] {
    request(id: id, method: "initialize", params: [
      "protocolVersion": version,
      "capabilities": [String: Any](),
      "clientInfo": ["name": clientName, "version": clientVersion],
    ])
  }

  /// 结束握手的那条通知。`initialize` 有回答之后、别的事情之前就发出去，
  /// 因为服务器有权在见到它之前拒绝后面每一个请求。
  public static func initializedNotification() -> [String: Any] {
    notification(method: "notifications/initialized", params: [:])
  }

  public static func listToolsRequest(id: Int, cursor: String) -> [String: Any] {
    request(id: id, method: "tools/list", params: cursor.isEmpty ? [:] : ["cursor": cursor])
  }

  public static func callRequest(id: Int, tool: String, arguments: [String: Any]) -> [String: Any] {
    request(id: id, method: "tools/call", params: ["name": tool, "arguments": arguments])
  }

  /// 一条消息压成一行。stdio 传输按换行分帧，并且不允许一行里再夹换行 ——
  /// 所以这里是紧凑输出，不是好看的输出。
  public static func frame(_ message: [String: Any]) -> Data? {
    guard let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
    var line = data
    line.append(0x0A)
    return line
  }

  // MARK: - 读回来的东西

  /// 服务器的一条错误回复。
  public struct Failure: Equatable, Sendable {
    public let code: Int
    public let message: String
    public init(code: Int, message: String) { self.code = code; self.message = message }
  }

  /// 同一根管子里下来的三类东西之一，分开认。
  ///
  /// 服务器会往同一根管子里发三件互不相干的事，把它们同等对待，正是一条通知被当成某个请求的
  /// 回答的方式。所以由形状决定：有 `id` 就是回复，有 `method` 就是服务器自己的话，
  /// 两样都没有就是这一端做不了什么的一行。
  public enum Incoming {
    /// 我们发出去那个请求的回答。`result` / `error` 恰好有一个。
    case reply(id: Int, result: Any?, error: Failure?)
    /// 服务器自己说的话，比如 `notifications/tools/list_changed`。
    case notification(method: String)
    /// 这一端不当回事的一行：不是 JSON、不是对象、服务器反向发来的请求（我们一个都不实现）、
    /// 或者既没有 `id` 也没有 `method`。**有名字而不是丢掉**，这样读者能看到一行为什么被搁下，
    /// 而不是盯着一个永远不超时的请求。
    case ignored(String)
  }

  /// 把按行分隔的一行分类。
  public static func parse(line: String) -> Incoming {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .ignored("空行") }
    guard let data = trimmed.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .ignored("不是 JSON 对象")
    }
    let method = root["method"] as? String
    let id = integer(root["id"])
    switch (method, id) {
    case let (name?, someID?):
      // 两样都有：服务器朝我们发来的请求。这个客户端一个面向服务器的方法都没实现，
      // 所以诚实的回答是「没有处理」。
      return .ignored("服务器请求 \(name) 没有处理（id \(someID)）")
    case let (name?, nil):
      return .notification(method: name)
    case let (nil, someID?):
      guard let error = root["error"] as? [String: Any] else {
        guard root["result"] != nil else { return .ignored("回复里既没有 result 也没有 error") }
        return .reply(id: someID, result: root["result"], error: nil)
      }
      return .reply(id: someID, result: nil,
                    error: Failure(code: integer(error["code"]) ?? 0,
                                   message: error["message"] as? String ?? ""))
    default:
      return .ignored("既没有 id 也没有 method")
    }
  }

  // MARK: - 握手

  /// `initialize` 回答回来的东西。
  ///
  /// `hasTools` 是读出来的，不是假设的：声明没有 tools 能力的服务器就是没有工具，
  /// 硬去问是一个它有权拒绝的请求。
  public struct Handshake: Equatable, Sendable {
    public let protocolVersion: String
    public let serverName: String
    public let serverVersion: String
    public let hasTools: Bool
  }

  public static func handshake(from result: Any?) -> Handshake {
    let root = result as? [String: Any] ?? [:]
    let info = root["serverInfo"] as? [String: Any] ?? [:]
    let capabilities = root["capabilities"] as? [String: Any] ?? [:]
    return Handshake(protocolVersion: root["protocolVersion"] as? String ?? "",
                     serverName: info["name"] as? String ?? "",
                     serverVersion: info["version"] as? String ?? "",
                     hasTools: capabilities["tools"] != nil)
  }

  // MARK: - 工具

  /// 服务器声明的一个工具，就是 `tools/list` 描述的那个样子。
  public struct Tool: Equatable, Sendable {
    public let name: String
    public let description: String
    /// 服务器自己的 JSON Schema，**原样留着**：它是服务器对参数的说法，不是我们要有意见的东西，
    /// 而且它就这样原封不动地到达模型。留成文本是故意的 —— 它是线上格式，
    /// 解成我们自己的结构再拼回去，只会在中间多一层会漂移的东西。
    public let inputSchema: String

    public init(name: String, description: String, inputSchema: String) {
      self.name = name
      self.description = description
      self.inputSchema = inputSchema
    }
  }

  /// `tools/list` 一页声明的东西，以及还有下一页时的游标。
  ///
  /// 没有名字的工具会被丢掉而不是留着：它永远也调不到，留着就只是一条花 token 的死路。
  public static func tools(from result: Any?) -> (tools: [Tool], cursor: String?) {
    let root = result as? [String: Any] ?? [:]
    var tools: [Tool] = []
    for item in root["tools"] as? [[String: Any]] ?? [] {
      let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
      if name.isEmpty { continue }
      tools.append(Tool(name: name,
                        description: item["description"] as? String ?? "",
                        inputSchema: text(item["inputSchema"]) ?? "{\"type\":\"object\"}"))
    }
    let cursor = (root["nextCursor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    return (tools, cursor)
  }

  /// 把 `tools/call` 的结果变成内置工具会产生的那种输出。
  ///
  /// 文本块直接取文本。**图片块只能留一句说明** —— 这个客户端的工具结果是纯文本，
  /// 一张图没法带回去；说清楚比假装没有强，否则模型会以为这个工具答了、而它答的是一张看不见的图。
  public static func callResult(from result: Any?) -> (text: String, isError: Bool) {
    guard let root = result as? [String: Any] else {
      return (text(result) ?? "（服务器没有返回可读的结果）", false)
    }
    var pieces: [String] = []
    var notes: [String] = []
    for block in root["content"] as? [[String: Any]] ?? [] {
      switch block["type"] as? String {
      case "text":
        pieces.append(block["text"] as? String ?? "")
      case "image":
        notes.append("（服务器返回了一张图；工具结果这里只回文字，图没有带回来）")
      case "resource":
        if let resource = block["resource"] as? [String: Any],
           let resourceText = resource["text"] as? String {
          let uri = resource["uri"] as? String ?? ""
          pieces.append(uri.isEmpty ? resourceText : "\(uri)\n\(resourceText)")
        } else {
          notes.append("（服务器返回了一个二进制资源，这个客户端读不了）")
        }
      case let other?:
        notes.append("（有一种内容这个客户端读不了：\(other)）")
      case nil:
        notes.append("（有一个内容块没有说明类型）")
      }
    }
    let isError = root["isError"] as? Bool ?? false
    // `structuredContent` 是结果里更新、更机器化的那一半。工具可能只回它，
    // 丢掉它会把一次能用的调用变成一个空白的结果。
    if pieces.isEmpty, let structured = root["structuredContent"], !(structured is NSNull) {
      pieces.append(text(structured) ?? "")
    }
    if pieces.isEmpty {
      notes.append(isError ? "（服务器报了一个错，除此之外什么也没说）" : "（这个工具没有返回内容）")
    }
    if !notes.isEmpty { pieces.append(notes.joined(separator: "\n")) }
    return (pieces.joined(separator: "\n"), isError)
  }

  // MARK: - 目录

  /// 一台服务器，按目录与网关需要的样子：叫什么、是干什么的、`tools/list` 说它有什么。
  ///
  /// 它由配置加那次回答拼出来，没有别的 —— 没有连接、没有句柄、没有会变的状态。
  /// 这就是目录能被和技能同一套纯逻辑渲染的原因，也是「哪些服务器碰得到」是一个值而不是一次查询的原因。
  public struct Server: Equatable, Sendable {
    public let name: String
    /// 一行说明这台服务器什么时候值得问。可以是空的。
    public let description: String
    /// 它声明的东西。**空是一个真回答**（一台没有工具的服务器），目录会把这件事说出来。
    public let tools: [Tool]

    public init(name: String, description: String, tools: [Tool]) {
      self.name = name
      self.description = description
      self.tools = tools
    }
  }

  /// 按名字排好，于是只差文件里顺序的两份配置产生同一份目录 —— 也就是同样的请求字节。
  public static func sorted(_ servers: [Server]) -> [Server] {
    servers.sorted { $0.name < $1.name }
  }

  /// 模型读的那份目录，用来判断一台服务器值不值得问。
  ///
  /// **只有名字，没有 schema。** 一个工具的名字通常就够认出任务需要哪个动词，而名字花几个 token、
  /// schema 花几十个。空名单不渲染任何一节 —— 与技能名单同一条规则，
  /// 也正是「没有服务器的机器发出去的提示词和 MCP 出现之前一模一样」的原因。
  public static func catalogPrompt(_ servers: [Server]) -> String {
    guard !servers.isEmpty else { return "" }
    var out = "## MCP 服务器\n\n"
    out += "下面这些服务器上有更多工具，通过 mcp 工具去够。这里只列出名字 ——\n"
    out += "先问一台服务器它的工具各要什么参数，再调用。两件事都走 mcp。\n\n"
    for server in sorted(servers) {
      out += "- \(server.name)"
      if !server.description.isEmpty { out += " — \(server.description)" }
      out += "\n"
      if !server.tools.isEmpty { out += "  \(toolNamesLine(server))\n" }
    }
    return out
  }

  /// 一台服务器的工具名，一行；超过上限就汇总。
  static func toolNamesLine(_ server: Server) -> String {
    var shown: [String] = []
    var hidden = 0
    for (index, tool) in server.tools.enumerated() {
      if index < catalogToolNameLimit { shown.append("\(tool.name)") } else { hidden += 1 }
    }
    let list = shown.joined(separator: ", ")
    return hidden == 0
      ? "工具：\(list)"
      : "工具：\(list)（还有 \(hidden) 个 —— 问 \(server.name) 要剩下的）"
  }

  /// 一台服务器有什么，就是模型通过网关读回来的那段文字。这是那一次「拉」：
  /// 说明和完整的参数 schema，只在任务真的够向这台服务器时才花。
  ///
  /// 末尾那个例子不是装饰。网关拿到的工具参数比一个声明的工具深一层，
  /// 把确切的形状摆出来，比让模型猜一轮便宜。
  public static func describeMessage(_ server: Server) -> String {
    var out = server.name
    if !server.description.isEmpty { out += " — \(server.description)" }
    out += "\n"
    guard !server.tools.isEmpty else {
      return out + "\n这台服务器没有工具，这里没有东西可以调。\n"
    }
    for tool in server.tools {
      out += "\n\(tool.name)"
      if !tool.description.isEmpty { out += " — \(tool.description)" }
      out += "\n  参数：\n"
      out += indent(pretty(tool.inputSchema), prefix: "    ")
      out += "\n"
    }
    out += "\n用 mcp 调其中一个，例如 {\"server\":\"\(server.name)\",\"tool\":\"\(server.tools[0].name)\",\"arguments\":{}}"
    out += " —— arguments 是那个工具自己的，就按上面 schema 说的给。\n"
    return out
  }

  /// 够向一台这一轮没有的服务器时的回答。
  ///
  /// 写成一句**可照着改**的话，而不是错误消息：读者是模型，一句点了「这里有什么」的拒绝，
  /// 是它能行动的那种。这也正是按需加载安全的原因 —— 目录没提到的一台服务器，
  /// 模型仍然可以问出来，所以一次落空只花一次调用，不赔上整个任务。
  public static func unknownServerMessage(_ name: String, servers: [Server]) -> String {
    let known = sorted(servers).map { "\($0.name)" }
    let list = known.isEmpty ? "这个会话没有配置任何 MCP 服务器" : "现在有 \(known.joined(separator: "、"))"
    return "没有执行：没有一台叫 \(name) 的 MCP 服务器。据这个会话所知，\(list)。"
  }

  /// 够向一台服务器没有的工具时的回答 —— 服务器那一半，也是「写错一个工具名只花一次调用」的原因。
  public static func unknownToolMessage(_ server: Server, name: String) -> String {
    let known = server.tools.map { "\($0.name)" }
    let tail = known.isEmpty ? "它一个工具都没有。" : "它的工具是 \(known.joined(separator: "、"))。"
    return "没有执行：\(server.name) 上没有叫 \(name) 的工具。\(tail)"
      + "只给 server、不给 tool 再问一次，可以看到每个工具要什么参数。"
  }

  // MARK: - 网关

  /// 网关工具。
  ///
  /// **一个**工具而不是每台服务器一个，这正是把服务器的工具挡在请求之外、也挡在命名空间之外的原因：
  /// 服务器取什么名字都撞不上 exec，两台服务器有同名工具也只是调用里 `server` 字段的事。
  ///
  /// 网关本身要过 journal，理由与 exec 相同：服务器那边的工具是任意代码，它可能写、可能取、可能问人。
  public static func capability() -> CodeRuntime.Capability {
    .init("mcp", ["server", "tool", "arguments"], summary: summary)
  }

  /// 网关在能力说明里那一行。**要写清「只给 server 会发生什么」** ——
  /// 没写清的语义，模型会按常识用，然后静默错。
  public static let summary =
    "调用某个 MCP 服务器上的工具。server 是 system prompt 里列出的服务器名；"
    + "给 server + tool + arguments 就是调用；只给 server 则返回那台服务器的工具清单与各自的参数 schema。"
    + "参数不确定时先只给 server 问一次。没有配置服务器时调用会失败并说明这一点"

  /// 网关发给模型的 schema。
  public static func schema() -> [String: Any] {
    [
      "type": "function",
      "function": [
        "name": "mcp",
        "description": "调用 system prompt 里 MCP 服务器一节列出的服务器上的工具。"
          + "给 server 与 tool 就是调用；只给 server 就是先问清楚它有什么、每个工具要哪些参数。"
          + "参数拿不准就先问一次，不要猜。",
        "parameters": [
          "type": "object",
          "properties": [
            "server": ["type": "string", "description": "服务器名，见 system prompt 里的 MCP 服务器一节"],
            "tool": ["type": "string", "description": "要跑的工具名；不填就列出这台服务器有什么"],
            "arguments": ["type": "object", "description": "那个工具自己的参数，按它给出的 schema 传；不需要参数就省略"],
          ],
          "required": ["server"],
        ],
      ],
    ]
  }

  // MARK: - 小工具

  static func integer(_ value: Any?) -> Int? {
    if let number = value as? NSNumber { return number.intValue }
    // JSON-RPC 允许字符串 id。我们的请求用数字，但服务器把 id 原样回过来时可能是字符串 ——
    // 认不出来就会把它当成「做不了什么的一行」，然后那个请求一直等到超时。
    if let text = value as? String { return Int(text) }
    return nil
  }

  static func text(_ value: Any?) -> String? {
    guard let value, !(value is NSNull) else { return nil }
    if let text = value as? String { return text }
    guard JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  static func pretty(_ json: String) -> String {
    guard let data = json.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data),
          let pretty = try? JSONSerialization.data(withJSONObject: object,
                                                   options: [.prettyPrinted, .sortedKeys]) else {
      return json
    }
    return String(decoding: pretty, as: UTF8.self)
  }

  /// 每一行都加上前缀，于是一段缩进的 schema 读起来是一整块，而不是模型可能当成周围正文的散文。
  static func indent(_ text: String, prefix: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .map { prefix + $0 }
      .joined(separator: "\n")
  }
}
