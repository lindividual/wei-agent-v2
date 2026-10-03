import Foundation

/// exec 那一档：外部程序是权限面最大的原语，所以它单独走 seatbelt，
/// 而不是和其他只读能力混在一起。模型写代码能碰到的世界边界是这里，不是 QuickJS。
public struct SandboxPolicy: Sendable {
  public enum Level: String, Sendable {
    /// 只读：可以跑分析工具，不能改任何东西
    case readOnly
    /// 只能写工作区与临时目录（默认档）
    case workspaceWrite
    /// 无沙箱（需人工批准后短期生效）
    case fullAccess
  }

  public var level: Level
  public var allowNetwork: Bool

  public init(level: Level = .workspaceWrite, allowNetwork: Bool = false) {
    self.level = level; self.allowNetwork = allowNetwork
  }

  /// 生成 seatbelt profile。返回 nil 表示不加沙箱（fullAccess）。
  public func profile(workspace: URL) -> String? {
    profile(workspace: workspace, home: NSHomeDirectory())
  }

  /// `home` 可注入，便于测试针对一个临时目录验证「凭据位置读不到」。
  func profile(workspace: URL, home: String) -> String? {
    guard level != .fullAccess else { return nil }
    var rules = [
      "(version 1)",
      "(deny default)",          // 白名单模型：默认全禁，逐条放开
      "(allow process-exec)",
      "(allow process-fork)",
      "(allow file-read*)",
      "(allow sysctl-read)",
      "(allow mach-lookup)",
      // 设备与标准流的写入：漏掉 /dev/null 会让任何 `cmd > /dev/null` 直接失败，
      // 而这是 shell 里最常见的写法。真实运行中被这条卡住过。
      "(allow file-write* (literal \"/dev/null\") (literal \"/dev/zero\")"
        + " (literal \"/dev/dtracehelper\") (subpath \"/dev/fd\"))",
    ]
    if allowNetwork { rules.append("(allow network*)") }
    switch level {
    case .readOnly:
      break
    case .workspaceWrite, .fullAccess:
      let writable = [Self.realPath(workspace.path), "/private/tmp", "/private/var/folders"]
      for path in writable {
        rules.append("(allow file-write* (subpath \"\(Self.escape(path))\"))")
      }
    }
    if let deny = Self.credentialDenyLine(home: home) { rules.append(deny) }
    return rules.joined(separator: "\n")
  }

  /// 挡住 exec 读取用户的私有凭据位置（`~/.ssh`、`~/.aws`、Keychains…）——否则一条
  /// `cat ~/.ssh/id_rsa` 就能把私钥灌进 context 再发给模型 API。
  ///
  /// 为什么是「默认全读 + 定向 deny」而不是只读白名单：本机实测（2026-10-03）表明
  /// ① 只读白名单会让 shell/dyld 起不来（系统库要读的路径无法穷举）；
  /// ② seatbelt 的 deny **恒优先于 allow**，所以「deny 掉 HOME 再单独放行工作区」做不到
  ///    ——工作区通常就在 HOME 下，会被一起 deny 掉。
  /// 因此这是一个 denylist，挡住已知凭据位置，不是密闭边界。路径必须用**解析软链后的真实
  /// 路径**：`/tmp`→`/private/tmp` 这种差异会让 deny 静默失配（真实踩过）。
  static func credentialDenyLine(home: String) -> String? {
    let base = realPath(home)
    guard !base.isEmpty, base != "/" else { return nil }
    let directories = [".ssh", ".aws", ".gnupg", ".kube", ".docker", ".config", "Library/Keychains"]
    let files = [".netrc", ".git-credentials", ".npmrc", ".pypirc", ".pgpass", ".my.cnf"]
    var clauses = directories.map { "(subpath \"\(escape(base + "/" + $0))\")" }
    clauses += files.map { "(literal \"\(escape(base + "/" + $0))\")" }
    return "(deny file-read* " + clauses.joined(separator: " ") + ")"
  }

  /// 规范化到真实路径：`/var`→`/private/var`、`/tmp`→`/private/tmp` 这类系统软链必须解析，
  /// 否则 deny 的路径串与内核看到的不一致，规则会**静默失配**（真实踩过）。
  /// Foundation 的 `resolvingSymlinksInPath` 对这类系统软链不可靠，所以走 `realpath(3)`；
  /// 目标尚不存在时，对最近的已存在祖先解析后把尾段拼回。
  static func realPath(_ path: String) -> String {
    if let resolved = realpath(path, nil) {
      defer { free(resolved) }
      return String(cString: resolved)
    }
    let url = URL(fileURLWithPath: path)
    let parent = url.deletingLastPathComponent().path
    guard parent != path, parent != "/" else { return path }
    return realPath(parent) + "/" + url.lastPathComponent
  }

  /// helper 进程的 profile：它不需要文件系统、不需要网络，只需要加载自己和通过管道说话。
  /// 这是「QuickJS 被攻破也拿不到东西」的那一层。
  ///
  /// **刻意不给 `process-fork`**：helper 是单进程设计，不需要派生任何东西。
  /// 代价是 `sh -c 'cmd > file'` 这类需要 fork 的构造在里面失败 —— 那是 exec 档的活，不是这里的。
  public static func helperProfile() -> String? {
    [
      "(version 1)",
      "(deny default)",
      "(allow process-exec)",
      "(allow file-read*)",       // dyld 要读它自己和系统库
      "(allow sysctl-read)",
      "(allow mach-lookup)",
      "(allow file-write* (literal \"/dev/null\") (subpath \"/dev/fd\"))",
    ].joined(separator: "\n")
  }

  private static func escape(_ path: String) -> String {
    path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
  }
}

public struct ExecResult: Sendable {
  public let exitCode: Int32
  public let output: String
  public let timedOut: Bool
  public let sandboxed: Bool
}

public final class Executor {
  public init() {}

  /// 同步执行。输出有上限，超时先 SIGTERM 再 SIGKILL —— 「step timeout 只是协作式信号」
  /// 这条 DBOS 的坑不重演：我们真的杀进程。
  public func run(argv: [String], policy: SandboxPolicy, workspace: URL,
                  timeoutMillis: Int = 30_000, maxOutputBytes: Int = 8 * 1024) throws -> ExecResult {
    guard !argv.isEmpty else { throw ExecError.emptyCommand }
    let process = Process()
    if let profile = policy.profile(workspace: workspace) {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
      process.arguments = ["-p", profile] + argv
    } else {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = argv
    }
    process.currentDirectoryURL = workspace

    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe

    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    try process.run()

    var timedOut = false
    if finished.wait(timeout: .now() + .milliseconds(timeoutMillis)) == .timedOut {
      timedOut = true
      process.terminate()                                  // SIGTERM
      if finished.wait(timeout: .now() + .seconds(2)) == .timedOut {
        kill(process.processIdentifier, SIGKILL)           // 不合作就强杀
        _ = finished.wait(timeout: .now() + .seconds(2))
      }
    }

    let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
    let text = String(decoding: data.prefix(maxOutputBytes), as: UTF8.self)
    let truncated = data.count > maxOutputBytes
    return ExecResult(exitCode: process.terminationStatus,
                      output: truncated ? text + "\n…[输出截断]" : text,
                      timedOut: timedOut,
                      sandboxed: policy.level != .fullAccess)
  }
}

public enum ExecError: Error, CustomStringConvertible {
  case emptyCommand

  public var description: String {
    switch self {
    case .emptyCommand: return "exec requires a non-empty command"
    }
  }
}
