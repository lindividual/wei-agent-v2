import CoreGraphics
import Foundation
import AgentCore

/// 一次截图是三件事之一：拿到了图、读者改主意了、有人拒绝了。
///
/// 截图不是一个函数调用，而是一个**读者在回路里的子进程**（`/usr/sbin/screencapture`，
/// 平台自带的那一个，见 `Screenshot.take`）。它的回答是「字节 + 一句话 + 退出码」，
/// 而把这三样判成上面那三种结局，是这个功能唯一会出错的地方 —— 错的方式也正是截图功能
/// 让人烦的方式：**把一次取消报成一次失败**，于是读者每按一次 Escape 都要关一个对话框。
///
/// 所以规则在这里，不在视图里：测试能把每种组合喂给它，不需要一块屏幕。
public enum ScreenshotOutcome: Equatable, Sendable {
  /// 一张图，就是工具写下来的那些字节。
  case taken(Data)
  /// 读者改主意了：Escape，或者框了个空。
  case cancelled
  /// 没有图，而且有话要说。
  case refused(ScreenshotTrouble)

  /// 三样回答一起读，得到一种结局。
  ///
  /// 四种组合是**量出来的**，不是猜的（参考项目在 macOS 26.5 上量过）：
  ///
  /// | 情形 | 退出码 | 工具说了什么 | 文件 |
  /// |---|---|---|---|
  /// | 框了区域，有权限 | `0` | — | 写下了 |
  /// | 框了区域，**没有权限** | `1` | `could not create image from rect` | 没有 |
  /// | 按了 Escape，有权限 | `0` | — | 没有 |
  /// | 按了 Escape，**没有权限** | `0` | — | 没有 |
  ///
  /// 三条规则从这张表里掉出来：
  /// - **字节说了算。** 写下图的截图就是成功，不管工具顺带打印了什么 —— 文件是全部答案，
  ///   那句话只在**失败**的时候用来解释。
  /// - **取消是安静的且退出 0；拒绝会说话且退出非 0。** 所以退出码和「有没有文件」各自都不够：
  ///   只看退出码会把取消当成功，只看文件会把取消和拒绝都当失败。只有取消会产生
  ///   （什么都没说，`0`）这一对 —— 这就是「读者改主意不会挨一个对话框」的全部依据。
  /// - **取消先于权限判断。** 表里最后一行就是理由：一个**没有权限**的读者按 Escape 同样是
  ///   安静且 `0`，而告诉他「你的 Escape 是权限问题」是在他决定不拍照的那一刻，
  ///   说了一句错的话。权限只能解释一次**已经发生的**失败。
  public static func of(bytes: Data?, said: String, status: Int32,
                        screenAccess: Bool) -> ScreenshotOutcome {
    if let bytes, !bytes.isEmpty { return .taken(bytes) }
    if isCancellation(said) { return .cancelled }
    if said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, status == 0 {
      return .cancelled
    }
    if !screenAccess { return .refused(.permission) }
    return .refused(.other(said.trimmingCharacters(in: .whitespacesAndNewlines)))
  }

  /// 工具是不是在说「读者什么都没选」。
  ///
  /// 它自己的措辞是 `No selection to capture. Cancelling` 和那个词本身，
  /// 所以只匹配扛着意思的两个短语，让句子里不翻译的部分（路径、某个语言的标点）不参与判断。
  /// 实测 macOS 26.5 上 Escape 什么都**不**打印 —— 见上表，安静才是真信号，这一条是那道保险
  /// （哪天工具又开始说 "cancelling"，它仍然是一次取消）。
  static func isCancellation(_ said: String) -> Bool {
    let words = said.lowercased()
    return words.contains("cancel") || words.contains("no selection")
  }
}

/// 一次没拍成的截图，该说什么。
///
/// 两种情况而不是一句文案，因为它们是两个不同的**动作**：一个有开关可以打开（系统设置里的
/// 屏幕录制），另一个只有它自己那句话。是哪一种，在只知道「失败了」的地方判不出来 ——
/// 这就是它是一个值而不是一个字符串的原因。
public enum ScreenshotTrouble: Equatable, Identifiable, Sendable {
  /// 这个 App 不被允许读屏幕。
  case permission
  /// 工具说了句话，那句话就是关于它唯一能说的东西。
  case other(String)

  public var id: String {
    switch self {
    case .permission: return "permission"
    case let .other(said): return said
    }
  }
}

/// 系统自己的截图工具，按这个 App 的方式跑它。
///
/// **截图不是这个 App 自己画的。** `/usr/sbin/screencapture` 是平台自带、读者从 ⌘⇧4 和 ⌘⇧5
/// 就认识的那一个，而走它才可能有**区域**和**窗口**：准星、框选、窗口高亮、空格切换两种模式，
/// 全是系统画的，这里一行都不用重写。这个 App 加的是工具不做的那半 —— 图回到输入区，
/// 跟着下一句话一起发出去。
///
/// 用工具而不是 ScreenCaptureKit，理由一样：读者已经会用的那条命令、不用再写一层浮层、
/// 权限也是同一个（读屏幕是一次 TCC 授权，谁读都一样，而它**可以被拒绝、也可以被收回**）。
public enum Screenshot {
  /// 平台把它放在哪。绝对路径而不是按名字查：这个进程由 Finder 启动，继承的是 launchd 的 PATH，
  /// 而不是读者的 —— 查不到的结果是「菜单项点了没反应」。
  static let executable = "/usr/sbin/screencapture"

  /// 这次能读屏幕吗。在截图**之前**问，这样事后解释失败时说的是这次尝试当时的权限，
  /// 而不是读者被对话框引着去开之后的那一个。
  public static var allowed: Bool { CGPreflightScreenCaptureAccess() }

  /// 请系统把这个 App 加进「屏幕录制」那一列。
  ///
  /// **只在被拒之后调用。** 提前调用是启动即索权 —— 读者还没见到这个功能有什么用，
  /// 先吃一个权限框。而且没有这一步，被拒的读者在那个面板里找不到这一行可勾
  /// （bundle 不在 /Applications 时，面板自己的 + 号也找不到它）。
  public static func requestAccess() { CGRequestScreenCaptureAccess() }

  /// 截一张。`hiding` 之外的一切都在这里，隐藏与恢复由调用方做（那要碰 AppKit）。
  ///
  /// `-i` 是交互式截图（指针框区域，按空格改框窗口），**刻意不加 `-x`**：
  /// 那个开关是静音快门，而快门是平台对「有人截图了」的回答，不该由这个 App 拿掉。
  /// 也刻意不用 `-c`（写剪贴板）：剪贴板是读者的，一个吃掉里面东西的截图功能，
  /// 得先想清楚才敢点。
  public static func take() async -> ScreenshotOutcome {
    let access = allowed
    guard let file = temporaryPath() else {
      // 临时目录写不了，这不是这个 App 能补的一句话：给一个调用方能处理的形状，而不是崩。
      return .refused(.other(""))
    }
    defer { try? FileManager.default.removeItem(at: file) }
    let answer = await run(["-i", "-t", "png", file.path])
    // 图在文件里，读出来交给上层；读不到就是取消或失败，由规则去分。
    return ScreenshotOutcome.of(bytes: try? Data(contentsOf: file),
                                said: answer.words, status: answer.status,
                                screenAccess: access)
  }

  private static func temporaryPath() -> URL? {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("wei-shots", isDirectory: true)
    guard (try? FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)) != nil
    else { return nil }
    return directory.appendingPathComponent("shot-\(UUID().uuidString).png")
  }

  /// 工具说了什么、怎么退出的。
  ///
  /// 两样都要，因为规则两样都用（见 `ScreenshotOutcome.of`）：取消是安静且 `0`，
  /// 拒绝会说话且非 `0`。只回一个字符串的实现，分不出「什么都没发生」和「什么都没说」。
  struct Answer {
    let words: String
    let status: Int32
  }

  /// 跑工具并等它。**等待期间不阻塞主线程** —— 框选要多久由读者决定，
  /// 而块在信号量上的一整个窗口，和卡死的窗口长得一模一样。
  static func run(_ arguments: [String]) async -> Answer {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: executable)
        tool.arguments = arguments
        let pipe = Pipe()
        // 收起来而不是继承：这个进程由 Finder 启动，它的标准错误不是终端，
        // 往里写的话那句话哪儿都不去 —— 而那句话是非取消类失败唯一要说的东西。
        tool.standardError = pipe
        tool.standardOutput = pipe
        do {
          try tool.run()
        } catch {
          // 工具不在或者不可执行：没有东西可读，调用方有「完全不知道发生了什么」的形状。
          continuation.resume(returning: Answer(words: "", status: -1))
          return
        }
        // **先把管道读到尾，再等退出。** 子进程写满管道缓冲区时父进程却在等它退出，就是死锁，
        // 而一句截图报错长到足以碰到这个边界。
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        tool.waitUntilExit()
        continuation.resume(returning: Answer(words: String(decoding: data, as: UTF8.self),
                                              status: tool.terminationStatus))
      }
    }
  }
}
