@testable import AgentCore
@testable import AgentHarness
import XCTest

/// MCP 这一层的回归。分四头：
/// 1. 配置文件：读得出来的照读，读得出来却跑不了的**带着原因留着**；
/// 2. 协议帧与分类：一条管子里的回复 / 通知 / 读不懂的行必须分清；
/// 3. 目录与拒绝：目录在「一台服务器都没有」时逐字节为空，拒绝要点出「现在有什么」；
/// 4. 真起一个子进程走一遍 stdio —— 这是这一层最容易出错的地方（分帧、超时、收尾）。
final class MCPTests: XCTestCase {
  private func temporaryRoot(_ name: String) throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("wei-mcp-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  // MARK: - 配置

  func testConfigParsesStdioServers() throws {
    let text = """
    {
      "mcpServers": {
        "zeta": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", 42]},
        "alpha": {"command": "uvx", "args": ["mcp-server-git"], "env": {"TOKEN": "t", "PORT": 8080},
                  "description": "读 git 仓库"}
      }
    }
    """
    let entries = MCPConfig.parse(text: text)
    XCTAssertEqual(entries.map(\.name), ["alpha", "zeta"], "按名字排好：两份只差文件顺序的配置要产生同一份目录")

    guard case let .stdio(alpha) = entries[0] else { return XCTFail("alpha 该是一台 stdio 服务器") }
    XCTAssertEqual(alpha.command, "uvx")
    XCTAssertEqual(alpha.args, ["mcp-server-git"])
    XCTAssertEqual(alpha.environment, ["TOKEN": "t", "PORT": "8080"], "数字也要按另一端会读到的方式拼出来")
    XCTAssertEqual(alpha.description, "读 git 仓库")
    XCTAssertEqual(entries[0].transport, "stdio")

    guard case let .stdio(zeta) = entries[1] else { return XCTFail("zeta 该是一台 stdio 服务器") }
    XCTAssertEqual(zeta.args.last, "42", "args 里的数字要变成字符串，而不是被丢掉")
  }

  /// 读得出来却跑不了的条目**不能静默丢掉**：读者写下的配置什么也不做，是比一条错误更坏的结果。
  func testConfigKeepsUnrunnableEntriesWithAReason() {
    let text = """
    {"mcpServers": {
      "remote": {"url": "https://example.com/mcp", "headers": {"Authorization": "Bearer x"}},
      "empty": {"description": "什么都写了，就是没写怎么起"}
    }}
    """
    let entries = MCPConfig.parse(text: text)
    XCTAssertEqual(entries.count, 2)
    for entry in entries {
      guard case let .unsupported(name, reason) = entry else {
        return XCTFail("\(entry.name) 既没有 command 也没有 url，不该被读成能跑的服务器")
      }
      XCTAssertFalse(reason.isEmpty, "\(name) 要带上原因")
    }
    XCTAssertEqual(MCPConfig.startable(entries).count, 0)
  }

  func testConfigIsForgivingAboutBrokenJSON() {
    XCTAssertEqual(MCPConfig.parse(text: "{ 这不是 JSON").count, 0)
    XCTAssertEqual(MCPConfig.parse(text: "[]").count, 0)
    // 没有 mcpServers 的文件就是「没有服务器」，不是坏文件：它可能和别的客户端共用。
    XCTAssertEqual(MCPConfig.parse(text: "{\"otherClient\": {}}").count, 0)
    // 一条读不懂的条目不该带走别的条目。
    let mixed = MCPConfig.parse(text: """
    {"mcpServers": {"good": {"command": "echo"}, "bad": "这不是一个对象"}}
    """)
    XCTAssertEqual(mixed.map(\.name), ["good"])
  }

  func testMergeLetsTheLaterLayerWinByName() {
    let global = MCPConfig.parse(text: """
    {"mcpServers": {"github": {"command": "global-gh"}, "shared-only-global": {"command": "x"}}}
    """)
    let project = MCPConfig.parse(text: """
    {"mcpServers": {"github": {"command": "project-gh"}}}
    """)
    let merged = MCPConfig.merge([global, project])
    XCTAssertEqual(merged.map(\.name), ["github", "shared-only-global"])
    guard case let .stdio(github) = merged[0] else { return XCTFail("github 该是 stdio") }
    XCTAssertEqual(github.command, "project-gh", "项目文件按名字盖掉全局那个，而不必重述其他服务器")
  }

  func testConfigPathsPutTheProjectLast() {
    let paths = MCPConfig.paths(cwd: "/work/repo/", home: "/Users/x")
    XCTAssertEqual(paths, ["/Users/x/.wei/mcp.json", "/work/repo/.mcp.json"])
    XCTAssertEqual(MCPConfig.projectPath(cwd: "/"), "")
    XCTAssertEqual(MCPConfig.paths(cwd: "", home: "/Users/x"), ["/Users/x/.wei/mcp.json"])
  }

  // MARK: - 协议

  func testInitializeRequestAndFrame() throws {
    let request = MCPProtocol.initializeRequest(id: 1)
    XCTAssertEqual(request["jsonrpc"] as? String, "2.0")
    XCTAssertEqual(request["id"] as? Int, 1)
    XCTAssertEqual(request["method"] as? String, "initialize")
    let params = try XCTUnwrap(request["params"] as? [String: Any])
    XCTAssertEqual(params["protocolVersion"] as? String, MCPProtocol.version)
    XCTAssertEqual((params["clientInfo"] as? [String: Any])?["name"] as? String, "wei")
    // 客户端能力是空的，这是有意的：声明了 sampling 就等于让服务器来要一样永远回不来的东西。
    XCTAssertEqual((params["capabilities"] as? [String: Any])?.isEmpty, true)

    XCTAssertNil(MCPProtocol.notification(method: "notifications/initialized", params: [:])["id"])

    let frame = try XCTUnwrap(MCPProtocol.frame(request))
    XCTAssertEqual(frame.last, 0x0A, "stdio 传输按换行分帧")
    XCTAssertFalse(String(decoding: frame, as: UTF8.self).dropLast().contains("\n"),
                   "一行里不能再夹换行")
  }

  func testParseClassifiesReplyNotificationAndJunk() throws {
    guard case let .reply(id, result, error) =
      MCPProtocol.parse(line: "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"ok\":true}}") else {
      return XCTFail("一条带 id 的消息就是回复")
    }
    XCTAssertEqual(id, 7)
    XCTAssertNil(error)
    XCTAssertEqual((result as? [String: Any])?["ok"] as? Bool, true)

    // 服务器把 id 当字符串回过来也要认得出：认不出就会一直等到超时。
    guard case let .reply(stringID, _, _) = MCPProtocol.parse(line: "{\"id\":\"7\",\"result\":{}}") else {
      return XCTFail("字符串 id 也是回复")
    }
    XCTAssertEqual(stringID, 7)

    guard case let .reply(_, _, failure) = MCPProtocol.parse(
      line: "{\"id\":1,\"error\":{\"code\":-32601,\"message\":\"no such method\"}}") else {
      return XCTFail("带 error 的也是回复")
    }
    XCTAssertEqual(failure?.code, -32601)
    XCTAssertEqual(failure?.message, "no such method")

    // 通知：有 method、没有 id。把它当成某个请求的回答，就是一次错位。
    guard case let .notification(method) =
      MCPProtocol.parse(line: "{\"method\":\"notifications/tools/list_changed\"}") else {
      return XCTFail("有 method 没 id 是通知")
    }
    XCTAssertEqual(method, "notifications/tools/list_changed")

    for junk in ["", "  ", "不是 JSON", "[]", "{\"foo\":1}"] {
      guard case .ignored = MCPProtocol.parse(line: junk) else {
        return XCTFail("这一端做不了什么的一行要被标成 ignored，而不是丢掉：\(junk)")
      }
    }
    // 服务器反向发来的请求：这一端一个面向服务器的方法都没实现，诚实的回答是「没有处理」。
    guard case let .ignored(reason) = MCPProtocol.parse(line: "{\"id\":3,\"method\":\"roots/list\"}") else {
      return XCTFail("服务器请求要被搁下，而不是当成回复")
    }
    XCTAssertTrue(reason.contains("roots/list"))
  }

  func testHandshakeReadsHasTools() {
    let withTools = MCPProtocol.handshake(from: [
      "protocolVersion": "2024-11-05",
      "capabilities": ["tools": [String: Any]()],
      "serverInfo": ["name": "fake", "version": "1.2"],
    ])
    XCTAssertEqual(withTools.protocolVersion, "2024-11-05")
    XCTAssertEqual(withTools.serverName, "fake")
    XCTAssertEqual(withTools.serverVersion, "1.2")
    XCTAssertTrue(withTools.hasTools)

    let without = MCPProtocol.handshake(from: ["capabilities": [String: Any]()])
    XCTAssertFalse(without.hasTools, "没声明 tools 能力就是没有工具，硬去问是它可以拒绝的请求")
    XCTAssertEqual(MCPProtocol.handshake(from: nil).serverName, "")
  }

  func testToolsListDropsNamelessAndKeepsCursor() {
    let result: [String: Any] = [
      "tools": [
        ["name": "echo", "description": "回显", "inputSchema": ["type": "object"]],
        ["name": "", "description": "没有名字"],
        ["description": "也没有名字"],
        ["name": "second"],
      ],
      "nextCursor": "page-2",
    ]
    let page = MCPProtocol.tools(from: result)
    XCTAssertEqual(page.tools.map(\.name), ["echo", "second"], "没有名字的工具永远调不到，留着只花 token")
    XCTAssertEqual(page.cursor, "page-2")
    XCTAssertTrue(page.tools[0].inputSchema.contains("object"))
    XCTAssertEqual(page.tools[1].inputSchema, "{\"type\":\"object\"}", "没有 schema 时给一个空的 object")

    XCTAssertNil(MCPProtocol.tools(from: ["tools": [], "nextCursor": ""]).cursor, "空游标就是没有下一页")
    XCTAssertEqual(MCPProtocol.tools(from: nil).tools.count, 0)
  }

  /// 工具结果：文本照收，收不了的东西**说出来**而不是假装它答了。
  func testCallResultRendersTextAndExplainsWhatItCannot() {
    let text = MCPProtocol.callResult(from: [
      "content": [["type": "text", "text": "第一段"], ["type": "text", "text": "第二段"]],
    ])
    XCTAssertEqual(text.text, "第一段\n第二段")
    XCTAssertFalse(text.isError)

    let mixed = MCPProtocol.callResult(from: [
      "content": [["type": "text", "text": "正文"],
                  ["type": "image", "mimeType": "image/png", "data": "AAAA"],
                  ["type": "某种新东西"]],
    ])
    XCTAssertTrue(mixed.text.contains("正文"))
    XCTAssertTrue(mixed.text.contains("图"), "图片带不回来这件事必须说出来")
    XCTAssertTrue(mixed.text.contains("某种新东西"))

    // 只回 structuredContent 的工具也是能用的工具，不能读成空白。
    let structured = MCPProtocol.callResult(from: ["structuredContent": ["count": 3]])
    XCTAssertTrue(structured.text.contains("count"))

    let empty = MCPProtocol.callResult(from: ["content": [], "isError": true])
    XCTAssertTrue(empty.isError)
    XCTAssertFalse(empty.text.isEmpty, "报错却什么都不说的结果不该是一片空白")

    let resource = MCPProtocol.callResult(from: [
      "content": [["type": "resource", "resource": ["uri": "file:///a.txt", "text": "内容"]]],
    ])
    XCTAssertTrue(resource.text.contains("file:///a.txt"))
    XCTAssertTrue(resource.text.contains("内容"))
  }

  // MARK: - 目录与拒绝

  private func server(_ name: String, tools: [String] = ["echo"], description: String = "") -> MCPProtocol.Server {
    MCPProtocol.Server(name: name, description: description,
                       tools: tools.map { MCPProtocol.Tool(name: $0, description: "", inputSchema: "{}") })
  }

  func testCatalogIsEmptyWithoutServers() {
    XCTAssertEqual(MCPProtocol.catalogPrompt([]), "", "一台服务器都没有时必须是空串")
  }

  func testCatalogNamesServersAndSummarizesPastTheLimit() {
    var tools = (0..<(MCPProtocol.catalogToolNameLimit + 5)).map { "tool-\($0)" }
    tools.append("echo")
    let catalog = MCPProtocol.catalogPrompt([server("b", tools: tools, description: "B 服务器"),
                                             server("a")])
    XCTAssertTrue(catalog.contains("## MCP 服务器"))
    XCTAssertTrue(catalog.contains("- a"))
    XCTAssertTrue(catalog.contains("- b — B 服务器"))
    // 45 个 tool-N 加一个 echo = 46 个，上限 40：前 40 个写出名字，剩下 6 个汇总。
    XCTAssertTrue(catalog.contains("还有 6 个"), "名字超过上限就汇总，目录在每一次请求里")
    XCTAssertFalse(catalog.contains("tool-40"))
    XCTAssertTrue(catalog.contains("tool-0"))
  }

  func testDescribeMessageCarriesTheSchemaAndAnExample() {
    let described = MCPProtocol.describeMessage(
      MCPProtocol.Server(name: "fake", description: "假的",
                         tools: [MCPProtocol.Tool(
                          name: "echo", description: "回显",
                          inputSchema: "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}}}")]))
    XCTAssertTrue(described.contains("fake — 假的"))
    XCTAssertTrue(described.contains("echo — 回显"))
    XCTAssertTrue(described.contains("\"text\""))
    XCTAssertTrue(described.contains("\"server\":\"fake\""), "网关的参数深一层，示例比让模型猜一轮便宜")

    let none = MCPProtocol.describeMessage(server("empty", tools: []))
    XCTAssertTrue(none.contains("没有工具"))
  }

  func testRefusalsNameWhatIsThere() {
    let servers = [server("github"), server("files")]
    let unknown = MCPProtocol.unknownServerMessage("gitlab", servers: servers)
    XCTAssertTrue(unknown.contains("gitlab"))
    XCTAssertTrue(unknown.contains("github"))
    XCTAssertTrue(unknown.contains("files"))

    let noTool = MCPProtocol.unknownToolMessage(server("github", tools: ["create_issue", "list_issues"]),
                                                name: "delete_repo")
    XCTAssertTrue(noTool.contains("delete_repo"))
    XCTAssertTrue(noTool.contains("create_issue"))
    XCTAssertTrue(MCPProtocol.unknownServerMessage("x", servers: []).contains("没有配置"))

    // 网关的工具 schema 只在有服务器时才发出去，而它必须点明「只给 server 会发生什么」。
    let schema = MCPProtocol.schema()
    let function = try! XCTUnwrap(schema["function"] as? [String: Any])
    XCTAssertEqual(function["name"] as? String, "mcp")
    let parameters = try! XCTUnwrap(function["parameters"] as? [String: Any])
    XCTAssertEqual(parameters["required"] as? [String], ["server"])
  }

  // MARK: - 提示词不许漂移

  /// 没有技能、没有服务器时，system prompt 必须与这个功能出现之前**逐字节**相同。
  func testSystemPromptIsUnchangedWhenNothingIsConfigured() {
    let base = SystemPrompt.text(workspace: URL(fileURLWithPath: "/tmp/ws"),
                                 surfaceDoc: "grep(pattern, path)", policy: SandboxPolicy(level: .workspaceWrite))
    let extended = SystemPrompt.text(workspace: URL(fileURLWithPath: "/tmp/ws"),
                                     surfaceDoc: "grep(pattern, path)",
                                     policy: SandboxPolicy(level: .workspaceWrite),
                                     skills: [], mcpServers: [])
    XCTAssertEqual(base, extended)
    XCTAssertFalse(base.contains("MCP"), "没配服务器却让模型读到第五个动作，是在教它去够不存在的东西")
    XCTAssertFalse(base.contains("available_skills"))
  }

  func testSystemPromptCarriesBothCatalogsWhenPresent() {
    let prompt = SystemPrompt.text(workspace: URL(fileURLWithPath: "/tmp/ws"),
                                   surfaceDoc: "mcp(server, tool, arguments)",
                                   policy: SandboxPolicy(level: .workspaceWrite),
                                   skills: [Skill(name: "pdf", description: "抽表", path: "/s/SKILL.md")],
                                   mcpServers: [server("github", tools: ["create_issue"])])
    XCTAssertTrue(prompt.contains("<available_skills>"))
    XCTAssertTrue(prompt.contains("<name>pdf</name>"))
    XCTAssertTrue(prompt.contains("- mcp："))
    XCTAssertTrue(prompt.contains("## MCP 服务器"))
    XCTAssertTrue(prompt.contains("create_issue"))
  }

  // MARK: - 网关只在有服务器时声明

  func testGatewaySchemaIsDeclaredOnlyWhenServersAreConfigured() throws {
    let root = try temporaryRoot("gateway")
    let plainRoot = root.appendingPathComponent("plain")
    try FileManager.default.createDirectory(at: plainRoot, withIntermediateDirectories: true)
    let plain = try Toolkit(workspace: Workspace(root: plainRoot),
                            journal: try Journal(path: root.appendingPathComponent("plain.sqlite")),
                            policy: SandboxPolicy(level: .workspaceWrite), sessionID: "plain")
    XCTAssertFalse(plain.toolSchemas().contains { $0["function"].flatMap { ($0 as? [String: Any])?["name"] as? String } == "mcp" },
                   "没配服务器就不该声明网关")
    XCTAssertFalse(plain.capabilities.contains { $0.name == "mcp" })

    let workspace = root.appendingPathComponent("ws")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    let configText = #"{"mcpServers": {"fake": {"command": "echo"}}}"#
    try configText.write(to: workspace.appendingPathComponent(".mcp.json"),
                         atomically: true, encoding: .utf8)
    let hub = MCPHub(workspace: workspace.path, home: root.appendingPathComponent("home").path)
    let withMCP = try Toolkit(workspace: Workspace(root: workspace),
                              journal: try Journal(path: root.appendingPathComponent("mcp.sqlite")),
                              policy: SandboxPolicy(level: .workspaceWrite), sessionID: "mcp",
                              mcp: hub)
    XCTAssertTrue(withMCP.toolSchemas().contains { $0["function"].flatMap { ($0 as! [String: Any])["name"] as? String } == "mcp" })
    XCTAssertTrue(withMCP.capabilities.contains { $0.name == "mcp" }, "网关也是一个能在 run_code 里调的能力")
  }

  // MARK: - 真的起一个子进程走一遍

  /// 一个最小的 MCP 服务器：按行读 JSON-RPC，按行回。它就是协议本身，没有别的东西。
  private static let fakeServer = """
  import json, sys

  def send(message):
      sys.stdout.write(json.dumps(message) + "\\n")
      sys.stdout.flush()

  for line in sys.stdin:
      line = line.strip()
      if not line:
          continue
      message = json.loads(line)
      method = message.get("method")
      if method == "initialize":
          send({"jsonrpc": "2.0", "id": message["id"], "result": {
              "protocolVersion": "2024-11-05",
              "capabilities": {"tools": {}},
              "serverInfo": {"name": "fake", "version": "1.0"}}})
      elif method == "notifications/initialized":
          pass
      elif method == "tools/list":
          send({"jsonrpc": "2.0", "id": message["id"], "result": {"tools": [
              {"name": "echo", "description": "回显", "inputSchema": {"type": "object"}}]}})
      elif method == "tools/call":
          if message["params"].get("name") != "echo":
              send({"jsonrpc": "2.0", "id": message["id"],
                    "error": {"code": -32602, "message": "no such tool"}})
          else:
              arguments = message["params"].get("arguments") or {}
              send({"jsonrpc": "2.0", "id": message["id"], "result": {"content": [
                  {"type": "text", "text": "echo:" + str(arguments.get("text", ""))}]}})
      else:
          send({"jsonrpc": "2.0", "id": message["id"],
                "error": {"code": -32601, "message": "no such method"}})
  """

  private func makeFakeServer(_ root: URL) throws -> (MCPStdioServer, String) {
    let script = root.appendingPathComponent("fake_mcp.py")
    try Self.fakeServer.write(to: script, atomically: true, encoding: .utf8)
    let workspace = root.appendingPathComponent("ws")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    return (MCPStdioServer(name: "fake", command: "/usr/bin/python3", args: [script.path],
                           description: "一个假的服务器"), workspace.path)
  }

  /// 握手 → tools/list → tools/call，整条 stdio 通路走一遍（分帧、id 对应、收尾）。
  func testStdioServerRoundTrip() throws {
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"),
                      "这条通路要一个真的子进程来测：没有 python3 就跳过")
    let root = try temporaryRoot("stdio")
    let (config, workspace) = try makeFakeServer(root)
    let connection = try MCPConnection.connect(config, workspace: workspace)
    defer { connection.close() }

    XCTAssertEqual(connection.info.serverName, "fake")
    XCTAssertTrue(connection.info.hasTools)
    XCTAssertEqual(connection.tools.map(\.name), ["echo"])

    let (text, isError) = try connection.call(tool: "echo", argumentsJSON: #"{"text":"你好"}"#)
    XCTAssertEqual(text, "echo:你好")
    XCTAssertFalse(isError)

    // 调一个不存在的工具：服务器回 error，这里要把它变成一句能读的话，而不是一个崩溃。
    XCTAssertThrowsError(try connection.call(tool: "没有这个", argumentsJSON: "{}")) { error in
      XCTAssertTrue("\(error)".contains("no such tool"), "服务器的错误要原样传上来：\(error)")
    }
  }

  func testHubStartsServersFromTheWorkspaceConfigAndDisposesThem() throws {
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"),
                      "这条通路要一个真的子进程来测：没有 python3 就跳过")
    let root = try temporaryRoot("hub")
    let (config, workspace) = try makeFakeServer(root)
    let argumentsJSON = try jsonArray(config.args)
    let configJSON = """
    {"mcpServers": {"fake": {"command": "\(config.command)", "args": \(argumentsJSON), \
                             "description": "一个假的服务器"}}}
    """
    try configJSON.write(to: URL(fileURLWithPath: workspace).appendingPathComponent(".mcp.json"),
                         atomically: true, encoding: .utf8)

    let hub = MCPHub(workspace: workspace, home: root.appendingPathComponent("home").path)
    XCTAssertTrue(hub.hasConfiguredServers, "还没启动就要能回答，工具 schema 在握手之前就发出去了")
    defer { hub.dispose() }
    hub.startIfNeeded()
    hub.startIfNeeded()   // 幂等：第二次不该再起一个进程

    XCTAssertEqual(hub.servers.map(\.name), ["fake"])
    XCTAssertEqual(hub.servers.first?.tools.map(\.name), ["echo"])
    XCTAssertTrue(hub.failureList.isEmpty)

    let statuses = MCPHub.statuses(entries: hub.entries, disabled: [], live: hub)
    XCTAssertEqual(statuses.map(\.name), ["fake"])
    XCTAssertEqual(statuses.first?.toolCount, 1)
    XCTAssertEqual(statuses.first?.note, "")

    // 关掉之后不再进目录，但仍然列出来 —— 一个读者看不见的开关，就是他撤不掉的开关。
    let disabled = MCPHub.statuses(entries: hub.entries, disabled: ["fake"], live: hub)
    XCTAssertEqual(disabled.first?.enabled, false)
    XCTAssertEqual(disabled.first?.note, "", "关掉不是一个故障，不该配一句像故障的话")
  }

  /// 起不来的服务器**不在目录里、但不在记录之外**：配置里一个打错的命令，
  /// 曾经会变成一个静默什么也不做的功能。
  func testAFailedServerIsRecordedButNotInTheCatalog() throws {
    let root = try temporaryRoot("failed")
    let workspace = root.appendingPathComponent("ws")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    let configText = #"{"mcpServers": {"broken": {"command": "这个命令不存在-wei-test"}}}"#
    try configText.write(to: workspace.appendingPathComponent(".mcp.json"),
                         atomically: true, encoding: .utf8)

    let hub = MCPHub(workspace: workspace.path, home: root.appendingPathComponent("home").path)
    hub.startIfNeeded()
    defer { hub.dispose() }
    XCTAssertTrue(hub.servers.isEmpty, "名字写进目录，就给了模型一个够不到的东西")
    XCTAssertEqual(hub.failureList.map(\.name), ["broken"])
    XCTAssertFalse(hub.failureList.first?.reason.isEmpty ?? true)

    let statuses = MCPHub.statuses(entries: hub.entries, disabled: [], live: hub)
    XCTAssertEqual(statuses.first?.note, hub.failureList.first?.reason)
  }

  /// 网关从模型那一头走到服务器那一头：工具 schema、system prompt 的目录、原语路由、写进日志的结果。
  func testGatewayRunsThroughTheTurnLoop() throws {
    try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"),
                      "这条通路要一个真的子进程来测：没有 python3 就跳过")
    let root = try temporaryRoot("loop")
    let (config, workspace) = try makeFakeServer(root)
    let workspaceURL = URL(fileURLWithPath: workspace)
    let argumentsJSON = try jsonArray(config.args)
    let configText = """
    {"mcpServers": {"fake": {"command": "\(config.command)", "args": \(argumentsJSON)}}}
    """
    try configText.write(to: workspaceURL.appendingPathComponent(".mcp.json"),
                         atomically: true, encoding: .utf8)

    let hub = MCPHub(workspace: workspace, home: root.appendingPathComponent("home").path)
    defer { hub.dispose() }
    let toolkit = try Toolkit(workspace: Workspace(root: workspaceURL),
                              journal: try Journal(path: root.appendingPathComponent("journal.sqlite")),
                              policy: SandboxPolicy(level: .workspaceWrite), sessionID: "loop",
                              mcp: hub)
    let provider = ScriptedProvider([
      ModelReply(text: "先问一下。", requests: [
        PrimitiveRequest(id: "c1", primitive: .mcp,
                         arguments: #"{"server": "fake", "tool": "echo", "arguments": {"text": "你好"}}"#),
      ]),
      ModelReply(text: "做完了。", requests: []),
    ])
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: "loop")
    let loop = TurnLoop(provider: provider, toolkit: toolkit, log: log)
    let events = EventCollector()
    loop.observer = TurnLoop.Observer(onEvent: { events.append($0) })

    _ = try loop.run(goal: "试试 MCP", limits: .init(maxTurns: 4))
    defer { hub.dispose() }

    // 目录进了提示词：模型得先知道有这么一台服务器。
    let firstPrompt = try XCTUnwrap(provider.promptsSeen.first?.first)
    guard case let .system(text) = firstPrompt else { return XCTFail("第一条消息该是 system prompt") }
    XCTAssertTrue(text.contains("## MCP 服务器"))
    XCTAssertTrue(text.contains("- fake"))
    XCTAssertTrue(text.contains("echo"))

    // 调用的结果落了盘，而且是**服务器真的回的那句话**。
    let effects = events.all.compactMap { event -> SessionEvent? in
      if case let .effect(_, kind, _, _) = event, kind == "mcp" { return event }
      return nil
    }
    XCTAssertEqual(effects.count, 1)
    guard case let .effect(_, kind, identity, outcome) = effects[0] else { return XCTFail("该是一条 effect") }
    XCTAssertEqual(kind, "mcp")
    XCTAssertEqual(identity, Toolkit.mcpIdentity(server: "fake", tool: "echo",
                                                 arguments: #"{"text":"你好"}"#))
    XCTAssertTrue(outcome.detail.contains("echo:你好"), "实际拿到的是：\(outcome.detail)")
    XCTAssertEqual(outcome.status, .applied)
  }

  /// 一条 `/skill:` 命令走完 TurnLoop：模型读到的是展开后的正文，日志里存的也是它。
  func testSkillCommandExpandsBeforeTheModelSeesIt() throws {
    let root = try temporaryRoot("skill-loop")
    let workspace = root.appendingPathComponent("ws")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    let skillFile = workspace.appendingPathComponent(".wei/skills/pdf/SKILL.md")
    try FileManager.default.createDirectory(at: skillFile.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    let skillText = """
    ---
    name: pdf-report
    description: 把 PDF 里的表格抽成 CSV
    ---

    # 步骤
    先打开文件，再抽表。
    """
    try skillText.write(to: skillFile, atomically: true, encoding: .utf8)

    let library = SkillLibrary.discover(cwd: workspace.path, home: root.appendingPathComponent("home").path)
    let toolkit = try Toolkit(workspace: Workspace(root: workspace),
                              journal: try Journal(path: root.appendingPathComponent("journal.sqlite")),
                              policy: SandboxPolicy(level: .workspaceWrite), sessionID: "skill",
                              skills: library)
    let provider = ScriptedProvider([ModelReply(text: "照着做。", requests: [])])
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: "skill")
    let loop = TurnLoop(provider: provider, toolkit: toolkit, log: log)

    _ = try loop.run(goal: "/skill:pdf-report 用 data.csv 里的数", limits: .init(maxTurns: 2))

    // 名单在提示词里：模型平时看到名字，任务对得上才读正文。
    let system = try XCTUnwrap(provider.promptsSeen.first?.first)
    guard case let .system(promptText) = system else { return XCTFail("第一条消息该是 system prompt") }
    XCTAssertTrue(promptText.contains("<name>pdf-report</name>"))
    XCTAssertTrue(promptText.contains("把 PDF 里的表格抽成 CSV"))

    // 提问被换成了展开后的那一整块，读者自己的话跟在后面。
    let user = try XCTUnwrap(provider.promptsSeen.first?.last)
    guard case let .user(sent, _) = user else { return XCTFail("最后一条该是提问") }
    XCTAssertTrue(sent.hasPrefix("<skill name=\"pdf-report\""))
    XCTAssertTrue(sent.hasSuffix("用 data.csv 里的数"))
    XCTAssertEqual(SkillExpansion.parts(of: sent)?.body.contains("# 步骤"), true)
  }

  /// 点名一个不存在的技能：**不调用模型**，而是回一句点了「现在有什么」的话。
  func testUnknownSkillCommandDoesNotCallTheModel() throws {
    let root = try temporaryRoot("skill-missing")
    let workspace = root.appendingPathComponent("ws")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    let toolkit = try Toolkit(workspace: Workspace(root: workspace),
                              journal: try Journal(path: root.appendingPathComponent("journal.sqlite")),
                              policy: SandboxPolicy(level: .workspaceWrite), sessionID: "missing",
                              skills: SkillLibrary.empty)
    let provider = ScriptedProvider([ModelReply(text: "不该被调用", requests: [])])
    let log = try EventLog(directory: root.appendingPathComponent("sessions"), sessionID: "missing")
    let loop = TurnLoop(provider: provider, toolkit: toolkit, log: log)

    let report = try loop.run(goal: "/skill:不存在", limits: .init(maxTurns: 2))
    XCTAssertTrue(provider.promptsSeen.isEmpty, "一条没找到出口的命令不该变成一次模型调用")
    XCTAssertFalse(report.finished)
    XCTAssertTrue(report.stopNote?.contains("不存在") ?? false)

    // 会话归属仍然写下来了 —— 它排在任何别的记录之前。
    let records = try log.load()
    guard case .sessionStarted = records.first?.event else {
      return XCTFail("第一条记录该是会话归属，实际是：\(String(describing: records.first?.event))")
    }
  }

  // MARK: - 小工具

  /// 把一组命令行参数写成 JSON 数组（测试自己拼配置文件时用）。
  private func jsonArray(_ values: [String]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: values)
    return String(decoding: data, as: UTF8.self)
  }
}

/// 收集观察者事件。观察者回调在 agent 线程上，测试在主线程上读 —— 所以要上锁。
private final class EventCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [SessionEvent] = []

  func append(_ event: SessionEvent) {
    lock.lock(); events.append(event); lock.unlock()
  }

  var all: [SessionEvent] {
    lock.lock(); defer { lock.unlock() }
    return events
  }
}
