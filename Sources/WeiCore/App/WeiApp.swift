#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import SwiftUI
import WeiDesign

struct WeiApp: App {
  #if os(macOS)
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  #endif
  @State private var model = WeiModel()

  var body: some Scene {
    #if os(macOS)
    WindowGroup("Wei") {
      RootView(model: model)
    }
    .defaultSize(width: 1180, height: 780)
    #else
    WindowGroup {
      RootView(model: model)
    }
    #endif
  }
}

/// 可执行壳唯一入口：App target 只留一个 main.swift，其余全部在 WeiCore（可测）。
public enum WeiAppMain {
  @MainActor
  public static func run() {
    WeiApp.main()
  }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    NSApp.applicationIconImage = Wei.Icon.image(size: 512)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif
