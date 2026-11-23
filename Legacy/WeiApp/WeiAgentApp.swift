import AgentHarness
import AppKit
import SwiftUI
import WeiDesign

@main
struct WeiAgentApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var settings: AppSettings
  @State private var session: SessionModel

  init() {
    // 设置与会话共用同一个实例：设置的唯一真源只有一处。
    let settings = AppSettings()
    _settings = State(initialValue: settings)
    _session = State(initialValue: SessionModel(settings: settings))
  }

  var body: some Scene {
    WindowGroup("Wei") {
      RootView(settings: settings, session: session)
        // 品牌色加在窗口根上：这是平台自己的机制 —— 系统的选中、焦点环、默认按钮
        // 都会跟着走，不用逐个控件去说。
        .tint(Wei.Palette.accent)
    }
    // 首屏可能是窄而高的向导，也可能是宽的主窗口：给一个偏窄的起点，
    // 主窗口再按自己的最小宽度撑开（见 MainWindow 的 frame）。
    .defaultSize(width: 720, height: 620)
    .windowToolbarStyle(.unified)
    .commands {
      CommandGroup(replacing: .newItem) {
        // 别的那条会话在跑，也可以新建：新建的会话是空的，不欠谁什么。
        Button("新建会话") { session.newSession() }
          .keyboardShortcut("n", modifiers: .command)
          .disabled(!settings.hasCompletedOnboarding)
      }
      CommandGroup(after: .newItem) {
        // 这三条讲的都是**屏幕上这条会话**：它在跑就别再起一轮、别再重跑上一目标；
        // 它没跑就没什么可取消的。别的会话跑着，不影响这三条。
        Button("重新执行上一目标") { session.start(goal: session.lastGoal) }
          .keyboardShortcut("r", modifiers: [.command, .shift])
          .disabled(session.running || session.lastGoal.isEmpty)
        Button("取消当前运行") { session.cancel() }
          .keyboardShortcut(".", modifiers: .command)
          .disabled(!session.running)
      }
    }

    Settings {
      SettingsView(settings: settings, session: session)
    }
  }
}

/// 初次使用先走向导，走完才进主窗口。
///
/// 切换刻意不做动画：这一层同时挂着 `NavigationSplitView` / 工具栏，在同一个窗口里边淡出边插入，
/// 会让 AppKit 的约束更新无法收敛（实测崩在 "more Update Constraints in Window passes…"）。
private struct RootView: View {
  @Bindable var settings: AppSettings
  @Bindable var session: SessionModel

  var body: some View {
    if settings.hasCompletedOnboarding {
      MainWindow(settings: settings, session: session)
    } else {
      OnboardingView(settings: settings, onFinish: {
        session.newSession()
        session.refreshSessions()
      })
    }
  }
}

/// `swift run` 启动的可执行文件没有 app bundle，需要手动把自己变成前台应用，
/// 否则窗口不会前置、也不出现在 Dock。
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    // swift run 出的可执行文件没有 bundle，Info.plist 里的 CFBundleIconFile 也就没人读 ——
    // 没有这一行 Dock 里就是空白的默认图标。打包成 .app 后它只是重复了 .icns 已经做的事。
    NSApp.applicationIconImage = Wei.Icon.image(size: 512)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
