import AgentCore
import Foundation

// wei —— 最小可跑的 agent 入口。
//   wei run    "<目标>" [--workspace PATH] [--session ID] [--offline] [--max-turns N]
//   wei show   --session ID          查看事件流与 journal
//   wei replay --session ID          用已有 journal 重跑同一目标，验证「零重放」

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
  print("""
  wei —— MoonBit/Pi/DeepSeek Harness/DBOS 调研结论的最小实现

  用法:
    wei run "<目标>" [--workspace PATH] [--session ID] [--offline] [--max-turns N]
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
  let flagsWithValues: Set<String> = ["workspace", "session", "max-turns"]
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

func makeStack(offline: Bool) throws -> (TurnLoop, Toolkit, EventLog, Journal) {
  let workspace = try Workspace(root: workspaceRoot)
  let log = try EventLog(directory: runtimeRoot.appendingPathComponent("sessions"), sessionID: sessionID)
  let journal = try Journal(path: runtimeRoot.appendingPathComponent("journals/\(sessionID).sqlite"))
  let toolkit = Toolkit(workspace: workspace, journal: journal,
                        policy: SandboxPolicy(level: .workspaceWrite,
                                              readDeniedPaths: [runtimeRoot.path]),
                        sessionID: sessionID,
                        budget: ContextBudget.fromEnvironment())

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
  let goal = positional() ?? "统计工作区里的 TODO 注释，写入 SUMMARY.md"
  let (loop, toolkit, _, _) = try makeStack(offline: arguments.contains("--offline"))
  let report = try loop.run(goal: goal, maxTurns: Int(flag("max-turns") ?? "") ?? 24)
  toolkit.jobs.stopAll()   // 不留孤儿进程
  let verdict = report.finished ? "已完成"
    : report.turnsExhausted ? "未完成：达到 --max-turns 上限" : "未完成"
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
  let report = try loop.run(goal: goal, maxTurns: Int(flag("max-turns") ?? "") ?? 24)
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
