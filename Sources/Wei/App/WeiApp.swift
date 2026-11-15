import AppKit
import SwiftUI
import WeiDesign

@main
struct WeiApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var model = WeiModel()

  var body: some Scene {
    WindowGroup("Wei") {
      RootView(model: model)
    }
    .defaultSize(width: 1180, height: 780)
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    NSApp.applicationIconImage = Wei.Icon.image(size: 512)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
