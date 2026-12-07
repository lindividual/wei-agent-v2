import SwiftUI

extension View {
  @ViewBuilder
  func platformLinkButtonStyle() -> some View {
    #if os(macOS)
    buttonStyle(.link)
    #else
    buttonStyle(.plain)
    #endif
  }

  @ViewBuilder
  func platformBorderlessMenuStyle() -> some View {
    #if os(macOS)
    menuStyle(.borderlessButton)
    #else
    self
    #endif
  }

  @ViewBuilder
  func platformHiddenWindowToolbarBackground() -> some View {
    #if os(macOS)
    toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    #else
    self
    #endif
  }
}
