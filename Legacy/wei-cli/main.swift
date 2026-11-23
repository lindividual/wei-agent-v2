import AgentCore
import AgentHarness
import Foundation

// wei —— 最小可跑的 agent 入口。
//   wei run    "<目标>" [--workspace PATH] [--session ID] [--offline]
//                       [--max-turns N] [--max-cost USD] [--max-seconds S]
//   wei show   --session ID          查看事件流与 journal
//   wei replay --session ID          用已有 journal 重跑同一目标，验证「零重放」
//
// 三条上限与界面用的是同一套值（`SessionLimits`），默认也同一份（100 轮 / $1 / 20 分钟）。

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
  print("""
  wei —— MoonBit/Pi/DeepSeek Harness/DBOS 调研结论的最小实现

  用法:
    wei run "<目标>" [--workspace PATH] [--session ID] [--offline]
                     [--max-turns N] [--max-cost USD] [--max-seconds S]
    wei show   [--session ID]
    wei replay [--session ID] [--max-turns N]
  """)
  exit(0)
}

func flag(_ name: String) -> String? {
  guard let index = arguments.firstIndex(of: "--\(name)"), index + 1 < arguments.count else { return nil }
  return arguments[index + 1]
}

/// 第一个位置参数（跳过命令本身，以及所有 flag 的值）
func positional() -> String? {
  let flagsWithValues: Set<String> = ["workspace", "session", "max-turns", "max-cost", "max-seconds"]
  var index = 1
  while index < arguments.count {
    let argument = arguments[index]
    if argument.hasPrefix("--") {
      index += flagsWithValues.contains(String(argument.dropFirst(2))) ? 2 : 1
      continue
    }
    return argument
  }
  return nil
}

let home = FileManager.default.homeDirectoryForCurrentUser
// WEI_HOME 覆盖运行时目录：测试与演示不该写进用户真实的 Application Support
let runtimeRoot = ProcessInfo.processInfo.environment["WEI_HOME"].map { URL(fileURLWithPath: $0) }
  ?? home.appendingPathComponent("Library/Application Support/wei")
let workspaceRoot = URL(fileURLWithPath: flag("workspace") ?? FileManager.default.currentDirectoryPath)
let sessionID = flag("session") ?? "default"
// key 与界面共用同一份：界面里配好的 key，命令行直接能用
let credentials = CredentialStore(runtimeRoot: runtimeRoot)

/// 三条上限，没给 flag 就用出厂默认。
///
/// **没有「不限制」这个写法**：`0` 或负数是写错的数，报错退出而不是静默换成默认值 ——
/// 命令行上「我明明写了 0」必须有一个回答。（「上限关不掉」在 `SessionLimits` 里已经是
/// 类型层面的事实，这里只是把**输入错误**也说出来。）
func limits() -> SessionLimits {
  func reject(_ name: String, _ raw: String) -> Never {
    let note = "--\(name) 要一个大于 0 的数，\(raw) 不是。上限关不掉；不写就用默认值。\n"
    FileHandle.standardError.write(Data(note.utf8))
    exit(2)
  }
  func positiveInt(_ name: String) -> Int? {
    guard let raw = flag(name) else { return nil }
    guard let value = Int(raw), value > 0 else { reject(name, raw) }
    return value
  }
  func positiveDouble(_ name: String) -> Double? {
    guard let raw = flag(name) else { return nil }
    guard let value = Double(raw), value > 0 else { reject(name, raw) }
    return value
  }
  return SessionLimits(maxTurns: positiveInt("max-turns"),
                       maxCostUSD: positiveDouble("max-cost"),
                       maxSeconds: positiveInt("max-seconds"))
}

/// 这次运行用的是哪个模型。窗口与单价都按它解析 —— 两处问的是同一个名字。
func modelName() -> String {
  ProcessInfo.processInfo.environment["WEI_MODEL"]
    ?? OpenAICompatProvider.Config.defaultModel
}

/// 这次运行按哪份单价算钱。认不出的模型就是 nil —— 花费上限随之不生效。
func pricing() -> ModelPricing? {
  ModelPricing.catalog(for: modelName())
}

func makeStack(offline: Bool) throws -> (TurnLoop, Toolkit, EventLog, Journal) {
  let workspace = try Workspace(root: workspaceRoot)
  let log = try EventLog(directory: runtimeRoot.appendingPathComponent("sessions"), sessionID: sessionID)
  let journal = try Journal(path: runtimeRoot.appendingPathComponent("journals/\(sessionID).sqlite"))
  let toolkit = Toolkit(workspace: workspace, journal: journal,
                        policy: SandboxPolicy(level: .workspaceWrite,
                                              readDeniedPaths: [runtimeRoot.path]),
                        sessionID: sessionID,
                        budget: ContextBudget.fromEnvironment(model: modelName()),
                        // 命令行与界面用同一套发现规则：技能与 MCP 服务器都按工作目录找。
                        mcp: MCPHub(workspace: workspaceRoot.path),
                        skills: SkillLibrary.discover(cwd: workspaceRoot.path, home: home.path))

  let env = ProcessInfo.processInfo.environment
  let provider: Provider
  if offline {
    provider = ScriptedProvider(ScriptedProvider.demoScript())
  } else if let key = try credentials.resolve(env: env),
            let url = OpenAICompatProvider.Config.endpoint(
              from: env["WEI_BASE_URL"] ?? OpenAICompatProvider.Config.defaultEndpoint) {
    provider = OpenAICompatProvider(config: .init(endpoint: url, apiKey: key,
                                                  model: env["WEI_MODEL"] ?? OpenAICompatProvider.Config.defaultModel),
                                    tools: toolkit.toolSchemas())
  } else {
    FileHandle.standardError.write(Data("""
      未找到 API key。用界面填一次，或设置 WEI_API_KEY / DEEPSEEK_API_KEY。离线演示加 --offline。

      """.utf8))
    exit(2)
  }
  let loop = TurnLoop(provider: provider, toolkit: toolkit, log: log)
  return (loop, toolkit, log, journal)
}

switch command {
case "run":
  // 一个空的目标落进日志就是一条空消息，而有的服务端会当场拒掉它。命令行里给了空串，
  // 意思和「没给」一样：用默认目标。
  let goal = positional().flatMap { $0.isEmpty ? nil : $0 }
    ?? "统计工作区里的 TODO 注释，写入 SUMMARY.md"
  let (loop, toolkit, _, _) = try makeStack(offline: arguments.contains("--offline"))
  let report = try loop.run(goal: goal, limits: limits(), pricing: pricing())
  toolkit.jobs.stopAll()   // 不留孤儿进程
  toolkit.mcp?.dispose()   // MCP 服务器同样不留
  let verdict = report.finished ? "已完成"
    : report.stop != nil ? "未完成：\(report.stopNote ?? "达到上限")"
    : report.cancelled ? "未完成：已取消" : "未完成：出错了（见事件流）"
  print("""

  —— 结束（\(verdict)）——
  轮次: \(report.turns)   真执行: \(report.liveEffects)   重放命中: \(report.replayedEffects)
  模型最后说: \(report.lastText.prefix(400))
  """)
  exit(report.finished ? 0 : 1)

case "replay":
  // 用已有 journal 重跑同一目标：期望所有写操作都命中记录，零真执行
  let goal = "统计工作区里的 TODO 注释，写入 SUMMARY.md"
  let (loop, toolkit, _, _) = try makeStack(offline: true)
  let before = toolkit.journal.executions
  let report = try loop.run(goal: goal, limits: limits(), pricing: pricing())
  toolkit.mcp?.dispose()
  print("""

  —— 重放结束 ——
  轮次: \(report.turns)
  本次新增真执行: \(toolkit.journal.executions - before)（期望 0）
  重放命中: \(report.replayedEffects)
  模型最后说: \(report.lastText.prefix(200))
  """)

case "show":
  // 查看历史是只读操作：走无锁读，这样 app 正开着会话时也能查，不用抢锁
  let sessionsDir = runtimeRoot.appendingPathComponent("sessions")
  let records = try EventLog.readWithoutLock(directory: sessionsDir, sessionID: sessionID)
  print("事件流（\(records.count) 条）: \(sessionsDir.appendingPathComponent("\(sessionID).jsonl").path)")
  for record in records {
    print(String(describing: record.event).prefix(220).description)
  }
  let journal = try Journal(path: runtimeRoot.appendingPathComponent("journals/\(sessionID).sqlite"))
  let entries = try journal.entries(sessionID: sessionID)
  print("\njournal（\(entries.count) 条）:")
  for entry in entries {
    print("  [\(entry.status)] \(entry.kind) \(entry.key.prefix(60)) -> \(entry.outcome.prefix(60))")
  }

default:
  FileHandle.standardError.write(Data("未知命令: \(command)\n".utf8))
  exit(2)
}

extension ScriptedProvider {
  /// 离线演示脚本：一轮高扇出聚合 + 一次写入，一轮验证，一轮收尾。
  /// 参数用 JSONSerialization 编码，避免在 Swift/JSON/JS 三层转义里手写出错。
  static func demoScript() -> [ModelReply] {
    let js = """
    (() => {
      const hits = grep('TODO', 'src')
      const lines = hits.split('\\n')
      print('找到 ' + lines.length + ' 处')
      write('SUMMARY.md', '# TODO 统计\\n\\n' + hits + '\\n')
      return 'wrote SUMMARY.md'
    })()
    """
    let runCodeArguments = encode(["source": js])
    let execArguments = encode(["command": "wc -l SUMMARY.md"])
    return [
      ModelReply(text: "先从工作区里把 TODO 统计出来。", requests: [
        PrimitiveRequest(id: "call-1", primitive: .runCode, arguments: runCodeArguments),
      ]),
      ModelReply(text: "确认产物在。", requests: [
        PrimitiveRequest(id: "call-2", primitive: .exec, arguments: execArguments),
      ]),
      ModelReply(text: "完成：TODO 已统计并写入 SUMMARY.md。", requests: []),
    ]
  }

  private static func encode(_ object: [String: Any]) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
    return String(decoding: data, as: UTF8.self)
  }
}
