import AppKit

// MARK: - Display list model

struct DrawCmd {
  let kind: String
  let x: Double, y: Double, w: Double, h: Double
  let color: Int
  let radius: Double
  let text: String
  let size: Double
  let bold: Bool
  let maxW: Double
}

struct OverlaySpec {
  let x: Double, y: Double, w: Double, h: Double
  let value: String
  let placeholder: String
}

func utf16String(_ ptr: UnsafePointer<UInt16>?) -> String {
  guard let ptr else { return "" }
  let len = moonbitStringLen(ptr)
  return String(utf16CodeUnits: ptr, count: len)
}

// Copy a MoonBit string out and release the returned reference.
func takeMoonbitString(_ ptr: UnsafePointer<UInt16>?) -> String {
  guard let ptr else { return "" }
  let s = utf16String(ptr)
  moonbit_decref(UnsafeMutablePointer(mutating: ptr))
  return s
}

// Create a real MoonBit string object the runtime can own/refcount.
func makeMoonbitString(_ s: String) -> moonbit_string_t? {
  let units = Array(s.utf16)
  guard let ptr = moonbit_make_string_raw(Int32(units.count)) else { return nil }
  for (i, u) in units.enumerated() { ptr[i] = u }
  return ptr
}

func parseCommands(_ json: String) -> ([DrawCmd], OverlaySpec?) {
  guard let data = json.data(using: .utf8),
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let cmds = root["commands"] as? [[String: Any]] else {
    return ([], nil)
  }
  func d(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
  func s(_ v: Any?) -> String { (v as? String) ?? "" }
  let parsed = cmds.map { c in
    DrawCmd(
      kind: s(c["cmd"]),
      x: d(c["x"]), y: d(c["y"]), w: d(c["w"]), h: d(c["h"]),
      color: (c["color"] as? NSNumber)?.intValue ?? 0,
      radius: d(c["radius"]),
      text: s(c["text"]),
      size: d(c["size"]),
      bold: (c["bold"] as? NSNumber)?.boolValue ?? false,
      maxW: d(c["maxW"])
    )
  }
  var overlay: OverlaySpec? = nil
  if let o = root["input"] as? [String: Any] {
    overlay = OverlaySpec(
      x: d(o["x"]), y: d(o["y"]), w: d(o["w"]), h: d(o["h"]),
      value: s(o["value"]), placeholder: s(o["placeholder"])
    )
  }
  return (parsed, overlay)
}

func nsColor(_ rgb: Int) -> NSColor {
  NSColor(
    calibratedRed: CGFloat((rgb >> 16) & 0xff) / 255,
    green: CGFloat((rgb >> 8) & 0xff) / 255,
    blue: CGFloat(rgb & 0xff) / 255,
    alpha: 1
  )
}

// MARK: - The view

final class DengView: NSView, NSTextFieldDelegate {
  var commands: [DrawCmd] = []
  let input = NSTextField()

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    input.delegate = self
    input.isBezeled = true
    input.bezelStyle = .roundedBezel
    input.font = NSFont.systemFont(ofSize: 15)
    input.target = self
    input.action = #selector(inputAction(_:))
    addSubview(input)
  }

  required init?(coder: NSCoder) { fatalError() }

  func refresh() {
    let width = Double(bounds.width)
    guard width > 1 else { return }
    let json = takeMoonbitString(deng_frame(width, Double(bounds.height)))
    applyFrame(json)
  }

  func applyFrame(_ json: String) {
    let (cmds, overlay) = parseCommands(json)
    commands = cmds
    if let o = overlay {
      input.isHidden = false
      input.frame = NSRect(x: o.x, y: o.y, width: o.w, height: o.h)
      input.placeholderString = o.placeholder
      if input.stringValue != o.value, window?.firstResponder !== input.currentEditor() {
        input.stringValue = o.value
      }
      // keep model and view in sync after submit clears the draft
      if input.stringValue != o.value, o.value.isEmpty {
        input.stringValue = ""
      }
    } else {
      input.isHidden = true
    }
    needsDisplay = true
  }

  @objc func inputAction(_ sender: NSTextField) {
    // action fires on Enter (and focus loss): submit
    submitInput()
  }

  func controlTextDidChange(_ obj: Notification) {
    guard let field = obj.object as? NSTextField, field === input else { return }
    let width = Double(bounds.width)
    let height = Double(bounds.height)
    if let mstr = makeMoonbitString(field.stringValue) {
      let json = takeMoonbitString(deng_input(mstr, width, height))
      moonbit_decref(mstr)
      applyFrame(json)
    }
  }

  func submitInput() {
    let width = Double(bounds.width)
    let json = takeMoonbitString(deng_submit(width, Double(bounds.height)))
    applyFrame(json)
  }

  override func mouseDown(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    let width = Double(bounds.width)
    let json = takeMoonbitString(deng_tap(Double(pt.x), Double(pt.y), width, Double(bounds.height)))
    applyFrame(json)
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.white.setFill()
    dirtyRect.fill()
    var clipDepth = 0
    for cmd in commands {
      switch cmd.kind {
      case "rect":
        let rect = NSRect(x: cmd.x, y: cmd.y, width: cmd.w, height: cmd.h)
        nsColor(cmd.color).setFill()
        if cmd.radius > 0 {
          NSBezierPath(roundedRect: rect, xRadius: cmd.radius, yRadius: cmd.radius).fill()
        } else {
          rect.fill()
        }
      case "text":
        let weight: NSFont.Weight = cmd.bold ? .semibold : .regular
        let font = NSFont.systemFont(ofSize: cmd.size, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [
          .font: font,
          .foregroundColor: nsColor(cmd.color),
        ]
        let rect = NSRect(x: cmd.x, y: cmd.y, width: max(cmd.maxW, 1), height: 10000)
        // draw at the exact line-box origin; AppKit wraps within width
        let size = (cmd.text as NSString).boundingRect(
          with: NSSize(width: rect.width, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: attrs
        )
        (cmd.text as NSString).draw(
          with: NSRect(x: cmd.x, y: cmd.y, width: rect.width, height: size.height),
          options: [.usesLineFragmentOrigin],
          attributes: attrs
        )
      case "clipPush":
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: cmd.x, y: cmd.y, width: cmd.w, height: cmd.h)).addClip()
        clipDepth += 1
      case "clipPop":
        NSGraphicsContext.restoreGraphicsState()
        clipDepth -= 1
      default:
        break
      }
    }
    while clipDepth > 0 {
      NSGraphicsContext.restoreGraphicsState()
      clipDepth -= 1
    }
  }
}

// MARK: - App bootstrap

final class AppDelegate: NSObject, NSApplicationDelegate {
  var window: NSWindow!
  var dengView: DengView!

  func applicationDidFinishLaunching(_ notification: Notification) {
    moonbit_init()
    window = NSWindow(
      contentRect: NSRect(x: 200, y: 200, width: 480, height: 640),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "deng — mini chat"
    dengView = DengView(frame: window.contentView!.bounds)
    dengView.autoresizingMask = [.width, .height]
    window.contentView!.addSubview(dengView)
    window.makeKeyAndOrderFront(nil)
    dengView.refresh()
    NSApp.activate(ignoringOtherApps: true)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
