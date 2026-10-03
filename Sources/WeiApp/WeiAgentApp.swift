import AppKit
import SwiftUI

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
    }
    // 首屏可能是窄而高的向导，也可能是宽的主窗口：给一个偏窄的起点，
    // 主窗口再按自己的最小宽度撑开（见 MainWindow 的 frame）。
    .defaultSize(width: 720, height: 620)
    .windowToolbarStyle(.unified)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("新建会话") { session.newSession() }
          .keyboardShortcut("n", modifiers: .command)
          .disabled(session.running || !settings.hasCompletedOnboarding)
      }
      CommandGroup(after: .newItem) {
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
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
