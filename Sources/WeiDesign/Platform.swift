#if os(macOS)
import AppKit
public typealias PlatformColor = NSColor
public extension NSColor {
  static var weiTextBackgroundColor: NSColor { .textBackgroundColor }
  static var weiControlBackgroundColor: NSColor { .controlBackgroundColor }
  static var weiWindowBackgroundColor: NSColor { .windowBackgroundColor }
  static var weiSeparatorColor: NSColor { .separatorColor }
}
#else
import UIKit
public typealias PlatformColor = UIColor
public extension UIColor {
  static var weiTextBackgroundColor: UIColor { .systemBackground }
  static var weiControlBackgroundColor: UIColor { .secondarySystemBackground }
  static var weiWindowBackgroundColor: UIColor { .systemBackground }
  static var weiSeparatorColor: UIColor { .separator }
}
#endif
import SwiftUI

public extension Color {
  init(platformColor: PlatformColor) {
    #if os(macOS)
    self.init(nsColor: platformColor)
    #else
    self.init(uiColor: platformColor)
    #endif
  }
}
