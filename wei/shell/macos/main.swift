import AppKit

// The shell in one paragraph: it paints what it is told, reports
// coordinates and keys, provides the system text engine, and pumps
// the event loop it does not own. Every decision lives in MoonBit.
// If a line of code here starts making a semantic judgment, it is wrong.

// MARK: - MoonBit string interop (object model: 8-byte header, meta = length)

func utf16String(_ ptr: UnsafePointer<UInt16>?) -> String {
  guard let ptr else { return "" }
  return String(utf16CodeUnits: ptr, count: moonbitStringLen(ptr))
}

// Copy a MoonBit string out and release the returned reference.
func takeMoonbitString(_ ptr: UnsafePointer<UInt16>?) -> String {
  guard let ptr else { return "" }
  let s = utf16String(ptr)
  moonbit_decref(UnsafeMutablePointer(mutating: ptr))
  return s
}

func makeMoonbitString(_ s: String) -> moonbit_string_t? {
  let units = Array(s.utf16)
  guard let ptr = moonbit_make_string_raw(Int32(units.count)) else { return nil }
  for (i, u) in units.enumerated() { ptr[i] = u }
  return ptr
}

// MARK: - Frame model

struct DrawCmd {
  let kind: String
  let x: Double, y: Double, w: Double, h: Double
  let color: Int32   // ARGB in bit pattern, interpreted signed — pure bits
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
  let focused: Bool
}

func parseFrame(_ json: String) -> (Int64, [DrawCmd], OverlaySpec?) {
  guard let data = json.data(using: .utf8),
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let cmds = root["commands"] as? [[String: Any]] else {
    return (0, [], nil)
  }
  func d(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
  func s(_ v: Any?) -> String { (v as? String) ?? "" }
  let parsed = cmds.map { c in
    DrawCmd(
      kind: s(c["cmd"]),
      x: d(c["x"]), y: d(c["y"]), w: d(c["w"]), h: d(c["h"]),
      color: (c["color"] as? NSNumber)?.int32Value ?? 0,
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
      value: s(o["value"]), placeholder: s(o["placeholder"]),
      focused: (o["focused"] as? NSNumber)?.boolValue ?? false
    )
  }
  return ((root["seq"] as? NSNumber)?.int64Value ?? 0, parsed, overlay)
}

// Colors are ARGB. The bits arrive as a signed int32; the alpha byte
// is the high byte either way.
func nsColor(_ argb: Int32) -> NSColor {
  let u = UInt32(bitPattern: argb)
  return NSColor(
    calibratedRed: CGFloat((u >> 16) & 0xff) / 255,
    green: CGFloat((u >> 8) & 0xff) / 255,
    blue: CGFloat(u & 0xff) / 255,
    alpha: CGFloat((u >> 24) & 0xff) / 255
  )
}

// MARK: - The view

// controlTextDidBeginEditing is unreliable as an activation signal:
// on click-focus it often arrives only after the first keystroke.
// becomeFirstResponder is exact — it fires however focus arrives.
final class WeiInputField: NSTextField {
  var onFocus: (() -> Void)?

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { onFocus?() }
    return became
  }
}

final class WeiView: NSView, NSTextFieldDelegate {
  var commands: [DrawCmd] = []
  var frameSeq: Int64 = 0
  let input = WeiInputField()
  var overlayFocused = false

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    input.onFocus = { deng_input_focused() }
    input.delegate = self
    input.isBezeled = true
    input.bezelStyle = .roundedBezel
    input.font = NSFont.systemFont(ofSize: 15)
    input.target = self
    input.action = #selector(inputAction(_:))
    addSubview(input)
  }

  required init?(coder: NSCoder) { fatalError() }

  func pullFrame() {
    let w = Double(bounds.width), h = Double(bounds.height)
    guard w > 1, h > 1 else { return }
    applyFrame(takeMoonbitString(deng_frame(w, h)))
  }

  func applyFrame(_ json: String) {
    let (seq, cmds, overlay) = parseFrame(json)
    frameSeq = seq
    commands = cmds
    if let o = overlay {
      input.isHidden = false
      let nextFrame = NSRect(x: o.x, y: o.y, width: o.w, height: o.h)
      if input.frame != nextFrame {
        input.frame = nextFrame
      }
      input.placeholderString = o.placeholder
      // Never write into an in-progress IME composition: the marked
      // text is the user's, not the model's. For committed text the
      // round-trip is synchronous (controlTextDidChange fires inside
      // the keystroke), so the model is never behind the field and
      // this overwrite is a no-op — except exactly when it should
      // fire, such as the field clearing after a submit.
      let composing = (input.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
      if input.stringValue != o.value, !composing {
        input.stringValue = o.value
      }
      // declarative focus, applied on transitions only — fighting the
      // window manager every frame would break the user's keyboard
      if o.focused != overlayFocused {
        overlayFocused = o.focused
        if o.focused {
          window?.makeFirstResponder(input)
        } else if window?.firstResponder === input.currentEditor() {
          window?.makeFirstResponder(self)
        }
      }
    } else {
      input.isHidden = true
    }
    needsDisplay = true
  }

  @objc func inputAction(_ sender: NSTextField) {
    deng_submit()
  }

  func controlTextDidChange(_ obj: Notification) {
    guard let field = obj.object as? NSTextField, field === input else { return }
    if let mstr = makeMoonbitString(field.stringValue) {
      deng_input(mstr)
      moonbit_decref(mstr)
    }
  }

  // Semantic key routing: the shell decides what is intercepted
  // (this function), the app decides what it means (deng_key).
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      sendKey("escape")
      return true
    }
    return false
  }

  func sendKey(_ name: String) {
    if let mstr = makeMoonbitString(name) {
      deng_key(mstr)
      moonbit_decref(mstr)
    }
  }

  override func keyDown(with event: NSEvent) {
    // keys reach the view when the input is not first responder —
    // the dock must still close on escape from anywhere
    if event.keyCode == 53 {
      sendKey("escape")
      return
    }
    super.keyDown(with: event)
  }

  override func mouseDown(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    deng_tap(Double(pt.x), Double(pt.y))
  }

  override func scrollWheel(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    var dy = event.scrollingDeltaY
    if !event.hasPreciseScrollingDeltas {
      dy *= 20.0 // line scrolls arrive as small integers; scale to pixels
    }
    // natural scrolling already applied by the system: positive deltaY
    // is a downward swipe, which pulls content down — offset decreases
    deng_wheel(Double(pt.x), Double(pt.y), -dy)
  }

  // input focus activation: clicking into the composer expands the dock
  func controlTextDidBeginEditing(_ obj: Notification) {
    deng_input_focused()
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
        let width = max(cmd.maxW, 1)
        let size = (cmd.text as NSString).boundingRect(
          with: NSSize(width: width, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: attrs
        )
        (cmd.text as NSString).draw(
          with: NSRect(x: cmd.x, y: cmd.y, width: width, height: size.height),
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
    if frameSeq > 0 {
      deng_draw_ack(frameSeq)
    }
  }
}

// MARK: - Shared shell state (one window, one view — one app per process)

final class ShellState {
  var window: NSWindow?
  var view: WeiView?
}

final class WindowDelegate: NSObject, NSWindowDelegate {
  func windowWillClose(_ notification: Notification) {
    // the journal is crash-safe by construction (transactional writes),
    // so process exit here loses nothing — this is the designed
    // end-of-life path, not a shortcut
    exit(0)
  }
}
let windowDelegate = WindowDelegate()
let shell = ShellState()

// MARK: - The four primitives wei_run drives

@_cdecl("wei_shell_init")
public func wei_shell_init() -> Int32 {
  autoreleasepool {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    // NSApp.run() calls this internally before its loop; we drive the
    // loop ourselves, so the launching sequence is our responsibility —
    // without it activation, window ordering and menu setup never happen
    app.finishLaunching()
    let window = NSWindow(
      contentRect: NSRect(x: 200, y: 200, width: 520, height: 680),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Wei"
    let view = WeiView(frame: window.contentView!.bounds)
    view.autoresizingMask = [.width, .height]
    window.contentView!.addSubview(view)
    window.delegate = windowDelegate
    window.makeKeyAndOrderFront(nil)
    shell.window = window
    shell.view = view
    app.activate(ignoringOtherApps: true)
  }
  return 0
}

// Pump AppKit events, then service the frame if the model is dirty.
// The first wait may block until the deadline; once input has arrived,
// drain only the events already queued and repaint immediately. Waiting
// for the rest of the slice here batches 60 Hz input into roughly 45 fps
// frames even when rasterization itself is sub-millisecond.
@_cdecl("wei_shell_poll")
public func wei_shell_poll(_ timeoutMs: Int32) -> Int32 {
  autoreleasepool {
    // Cap the indefinite wait: a spurious return costs one cheap loop
    // cycle, but a missed wakeup costs a stuck async runtime. AppKit's
    // posted-event wakeup is not reliable from foreign threads even
    // with CFRunLoopWakeUp; 20 ms is imperceptible for UI purposes and
    // keeps streamed deltas responsive. Revisit if idle power matters.
    let cappedMs = timeoutMs >= 0 ? min(timeoutMs, 20) : 20
    let deadline = Date().addingTimeInterval(Double(cappedMs) / 1000.0)
    var eventWait = deadline
    while true {
      let event = NSApp.nextEvent(matching: .any, until: eventWait, inMode: .default, dequeue: true)
      guard let event else { break }
      NSApp.sendEvent(event)
      eventWait = .distantPast
      if Date() >= deadline { break }
    }
    if deng_dirty() != 0 {
      shell.view?.pullFrame()
    }
    NSApp.updateWindows()
  }
  return 0
}

// Called from the async runtime's waiting thread. Posting events is
// one of the few thread-safe AppKit operations — nothing else may
// happen here, and no MoonBit object may be touched.
@_cdecl("wei_shell_wakeup")
public func wei_shell_wakeup() {
  let ev = NSEvent.otherEvent(
    with: .applicationDefined,
    location: .zero,
    modifierFlags: [],
    timestamp: 0,
    windowNumber: 0,
    context: nil,
    subtype: 0,
    data1: 0,
    data2: 0
  )
  if let ev {
    NSApp.postEvent(ev, atStart: false)
  }
  // postEvent only enqueues in memory — it does NOT signal the mach
  // port set a quiet main thread is blocked on inside nextEvent.
  // CFRunLoopWakeUp is the thread-safe primitive for exactly this.
  // The posted event is still required: it persists, so a wakeup that
  // races ahead of the wait still makes the next poll return at once.
  CFRunLoopWakeUp(CFRunLoopGetMain())
}

@_cdecl("wei_shell_terminate")
public func wei_shell_terminate() {
  // the window is gone or the runtime is shutting down; nothing to
  // persist shell-side by design — all state lives in the journal
}

// MARK: - Process entry

moonbit_init()
exit(wei_run())
