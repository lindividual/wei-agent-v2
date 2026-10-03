import AppKit
import SwiftUI

@main
struct WeiAgentApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @StateObject private var model = SessionModel()

  var body: some Scene {
    WindowGroup("Wei Agent") {
      ContentView(model: model)
        .frame(minWidth: 960, minHeight: 600)
    }
    .windowToolbarStyle(.unified)
    .commands {
      CommandGroup(after: .newItem) {
        Button("重放上一目标") { model.start(goal: model.lastGoal) }
          .keyboardShortcut("r", modifiers: [.command, .shift])
          .disabled(model.running || model.lastGoal.isEmpty)
        Button("取消当前运行") { model.cancel() }
          .keyboardShortcut(".", modifiers: .command)
          .disabled(!model.running)
      }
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
