import AppKit
import SwiftUI

// Experimental semantic SwiftUI shell. Unlike the production AppKit
// canvas shell, this backend consumes widget-tree ops and mirrors them as
// native SwiftUI controls. MoonBit still owns the model and all effects.

// MARK: - MoonBit string interop

func utf16String(_ ptr: UnsafePointer<UInt16>?) -> String {
  guard let ptr else { return "" }
  return String(utf16CodeUnits: ptr, count: moonbitStringLen(ptr))
}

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

func sendUIEvent(_ handler: Int32, _ payload: String) {
  guard let text = makeMoonbitString(payload) else { return }
  deng_ui_event(handler, text)
  moonbit_decref(text)
}

func sendKey(_ name: String) {
  guard let text = makeMoonbitString(name) else { return }
  deng_key(text)
  moonbit_decref(text)
}

// MARK: - Mirror tree

final class MirrorNode: Identifiable {
  let id: Int32
  var parentId: Int32
  var kind: String
  var key: String
  var props: [[String: Any]]
  var text: String
  var on: [String: Int32]
  var children: [MirrorNode] = []

  init(id: Int32, parentId: Int32, kind: String, key: String, props: [[String: Any]], text: String, on: [String: Int32]) {
    self.id = id
    self.parentId = parentId
    self.kind = kind
    self.key = key
    self.props = props
    self.text = text
    self.on = on
  }

  func prop(_ type: String) -> [String: Any]? {
    props.first { ($0["type"] as? String) == type }
  }

  func numberProp(_ type: String, default fallback: Double = 0) -> Double {
    (prop(type)?["value"] as? NSNumber)?.doubleValue ?? fallback
  }

  func boolProp(_ type: String) -> Bool {
    (prop(type)?["value"] as? NSNumber)?.boolValue ?? false
  }

  func stringProp(_ type: String) -> String {
    (prop(type)?["value"] as? String) ?? ""
  }

  func colorProp(_ type: String) -> Int32? {
    (prop(type)?["value"] as? NSNumber)?.int32Value
  }

  func sizeProp(_ type: String) -> (String, Double)? {
    guard let size = prop(type)?["size"] as? [String: Any],
          let kind = size["type"] as? String else { return nil }
    return (kind, (size["value"] as? NSNumber)?.doubleValue ?? 0)
  }
}

final class MirrorStore: ObservableObject {
  @Published var revision = 0
  var roots: [MirrorNode] = []
  var nodes: [Int32: MirrorNode] = [:]

  private func parseEvents(_ value: Any?) -> [String: Int32] {
    var events: [String: Int32] = [:]
    guard let pairs = value as? [Any] else { return events }
    for pair in pairs {
      guard let parts = pair as? [Any], parts.count == 2,
            let name = parts[0] as? String,
            let id = (parts[1] as? NSNumber)?.int32Value else { continue }
      events[name] = id
    }
    return events
  }

  private func removeSubtree(_ node: MirrorNode) {
    for child in node.children { removeSubtree(child) }
    nodes[node.id] = nil
  }

  private func fadeEnabled(_ props: [[String: Any]]) -> Bool {
    props.contains {
      ($0["type"] as? String) == "fade-transition" &&
        (($0["value"] as? NSNumber)?.boolValue ?? false)
    }
  }

  @discardableResult
  func apply(_ json: String) -> Int64 {
    guard let data = json.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let ops = root["ops"] as? [[String: Any]] else { return 0 }
    guard (root["version"] as? NSNumber)?.intValue == 1 else { return 0 }

    var animatesFade = false
    for op in ops {
      guard let kind = op["op"] as? String,
            let id = (op["id"] as? NSNumber)?.int32Value else { continue }
      switch kind {
      case "create":
        let parentId = (op["parent"] as? NSNumber)?.int32Value ?? 0
        let index = max(0, (op["index"] as? NSNumber)?.intValue ?? 0)
        let node = MirrorNode(
          id: id,
          parentId: parentId,
          kind: (op["kind"] as? String) ?? "column",
          key: (op["key"] as? String) ?? "",
          props: (op["props"] as? [[String: Any]]) ?? [],
          text: (op["text"] as? String) ?? "",
          on: parseEvents(op["on"])
        )
        nodes[id] = node
        animatesFade = animatesFade || fadeEnabled(node.props)
        if parentId == 0 {
          roots.insert(node, at: min(index, roots.count))
        } else if let parent = nodes[parentId] {
          parent.children.insert(node, at: min(index, parent.children.count))
        }
      case "update":
        guard let node = nodes[id] else { continue }
        node.props = (op["props"] as? [[String: Any]]) ?? []
        animatesFade = animatesFade || fadeEnabled(node.props)
        node.text = (op["text"] as? String) ?? ""
        node.on = parseEvents(op["on"])
      case "remove":
        guard let node = nodes[id] else { continue }
        animatesFade = animatesFade || fadeEnabled(node.props)
        if node.parentId == 0 {
          roots.removeAll { $0.id == id }
        } else if let parent = nodes[node.parentId] {
          parent.children.removeAll { $0.id == id }
        }
        removeSubtree(node)
      case "move":
        guard let node = nodes[id] else { continue }
        let parentId = (op["parent"] as? NSNumber)?.int32Value ?? node.parentId
        let index = max(0, (op["index"] as? NSNumber)?.intValue ?? 0)
        if node.parentId == 0 {
          roots.removeAll { $0.id == id }
        } else if let oldParent = nodes[node.parentId] {
          oldParent.children.removeAll { $0.id == id }
        }
        node.parentId = parentId
        if parentId == 0 {
          roots.insert(node, at: min(index, roots.count))
        } else if let parent = nodes[parentId] {
          parent.children.insert(node, at: min(index, parent.children.count))
        }
      default:
        break
      }
    }
    if animatesFade {
      withAnimation(.easeInOut(duration: 0.18)) {
        revision += 1
      }
    } else {
      revision += 1
    }
    return (root["seq"] as? NSNumber)?.int64Value ?? 0
  }
}

// MARK: - Style decoding

func colorValue(_ argb: Int32) -> Color {
  let bits = UInt32(bitPattern: argb)
  return Color(
    .sRGB,
    red: Double((bits >> 16) & 0xff) / 255,
    green: Double((bits >> 8) & 0xff) / 255,
    blue: Double(bits & 0xff) / 255,
    opacity: Double((bits >> 24) & 0xff) / 255
  )
}

func colorAlpha(_ argb: Int32) -> Double {
  Double((UInt32(bitPattern: argb) >> 24) & 0xff) / 255
}

func materialForBlur(_ radius: Double) -> Material {
  if radius < 8 { return .ultraThinMaterial }
  if radius < 16 { return .thinMaterial }
  if radius < 28 { return .regularMaterial }
  return .thickMaterial
}

func fontSize(_ node: MirrorNode, default fallback: Double = 15) -> CGFloat {
  CGFloat(node.numberProp("font-size", default: fallback))
}

func commonView(_ base: AnyView, _ node: MirrorNode, materialBackdrop: Bool = true) -> AnyView {
  var view = base
  let padding = node.numberProp("padding")
  if padding > 0 {
    view = AnyView(view.padding(CGFloat(padding)))
  }
  // Inside an overlay the siblings behind are blurred directly (see
  // OverlayChildren); a Material would wash them out to flat gray.
  let blurRadius = materialBackdrop ? node.numberProp("backdrop-blur") : 0
  let explicitBackground = node.colorProp("background").flatMap { colorAlpha($0) > 0 ? $0 : nil }
  if blurRadius > 0 || explicitBackground != nil {
    let radius = CGFloat(node.numberProp("corner-radius"))
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    var layers: [AnyView] = []
    if blurRadius > 0 {
      layers.append(AnyView(shape.fill(materialForBlur(blurRadius))))
    }
    if let bg = explicitBackground {
      var colorLayer = AnyView(shape.fill(colorValue(bg)))
      if node.kind != "button", let handler = node.on["click"] {
        // Container clicks (notably the dock mask) live behind the children:
        // controls and selectable content above them win, empty mask closes.
        colorLayer = AnyView(
          colorLayer
            .contentShape(shape)
            .onTapGesture { sendUIEvent(handler, "") }
        )
      }
      layers.append(colorLayer)
    }
    let background: AnyView
    if layers.count == 1 {
      background = layers[0]
    } else {
      background = AnyView(ZStack {
        layers[0]
        layers[1]
      })
    }
    view = AnyView(view.background(background))
  }

  var width: CGFloat? = nil
  var height: CGFloat? = nil
  var maxWidth: CGFloat? = nil
  var maxHeight: CGFloat? = nil
  if let (kind, value) = node.sizeProp("width") {
    if kind == "px" { width = CGFloat(value) }
    if kind == "fill" { maxWidth = .infinity }
  }
  if let (kind, value) = node.sizeProp("height") {
    if kind == "px" { height = CGFloat(value) }
    if kind == "fill" { maxHeight = .infinity }
  }
  if width != nil || height != nil {
    view = AnyView(view.frame(width: width, height: height, alignment: .topLeading))
  }
  if maxWidth != nil || maxHeight != nil {
    view = AnyView(view.frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .topLeading))
  }
  let testId = node.stringProp("test-id")
  if !testId.isEmpty {
    view = AnyView(view.accessibilityIdentifier(testId))
  }
  let label = node.stringProp("accessibility-label")
  if !label.isEmpty {
    view = AnyView(view.accessibilityLabel(Text(label)))
  }
  let hint = node.stringProp("accessibility-hint")
  if !hint.isEmpty {
    view = AnyView(view.accessibilityHint(Text(hint)))
  }
  return view
}

// MARK: - SwiftUI mirror renderer

struct MirrorChildren: View {
  let node: MirrorNode
  let revision: Int

  var body: some View {
    ForEach(node.children) { child in
      MirrorNodeView(node: child, revision: revision)
    }
  }
}

/// Overlay layers stack back to front; a layer with `backdrop-blur`
/// blurs every layer behind it, so the strength is the real radius.
struct OverlayChildren: View {
  let node: MirrorNode
  let revision: Int
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let children = node.children
    ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
      MirrorNodeView(node: child, revision: revision, materialBackdrop: index == 0)
        .blur(radius: reduceTransparency ? 0 : backdropBlur(above: index, in: children))
    }
  }
}

func backdropBlur(above index: Int, in children: [MirrorNode]) -> CGFloat {
  CGFloat(children[(index + 1)...].map { $0.numberProp("backdrop-blur") }.max() ?? 0)
}

struct SemanticTextField: View {
  let node: MirrorNode
  let revision: Int
  @State private var text = ""
  @State private var pendingEchoes: [String] = []
  @FocusState private var focused: Bool

  var body: some View {
    TextField(node.stringProp("placeholder"), text: $text)
      .textFieldStyle(.roundedBorder)
      .font(.system(size: fontSize(node)))
      .focused($focused)
      .frame(height: 36)
      .onAppear {
        text = node.text
        focused = node.boolProp("focused")
      }
      .onSubmit {
        if let handler = node.on["submit"] { sendUIEvent(handler, "") }
      }
      .onChange(of: text) { value in
        if value != node.text, let handler = node.on["input"] {
          pendingEchoes.append(value)
          sendUIEvent(handler, value)
        }
      }
      .onChange(of: revision) { _ in
        // node.text is mutable class state, so keying onChange directly to it
        // is unreliable. Each applied op batch is the authoritative sync point.
        let value = node.text
        if let echoIndex = pendingEchoes.lastIndex(of: value) {
          // Acknowledged echo: discard it and every older in-flight echo.
          pendingEchoes.removeFirst(echoIndex + 1)
        } else if value != text {
          // Not an acknowledgement of local echo, so this is an authoritative
          // reset/transform. Local typing is only echo until MoonBit accepts it.
          pendingEchoes.removeAll()
          text = value
        }
      }
      .onChange(of: node.boolProp("focused")) { desired in
        if desired != focused { focused = desired }
      }
      .onChange(of: focused) { isFocused in
        if isFocused { deng_input_focused() }
      }
  }
}

struct MirrorNodeView: View {
  let node: MirrorNode
  let revision: Int
  var materialBackdrop = true

  private var content: AnyView {
    switch node.kind {
    case "column":
      return AnyView(VStack(alignment: .leading, spacing: CGFloat(node.numberProp("gap"))) {
        MirrorChildren(node: node, revision: revision)
      })
    case "row":
      return AnyView(HStack(alignment: .center, spacing: CGFloat(node.numberProp("gap"))) {
        MirrorChildren(node: node, revision: revision)
      })
    case "overlay":
      return AnyView(ZStack {
        OverlayChildren(node: node, revision: revision)
      })
    case "scroll":
      let scroll = ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          MirrorChildren(node: node, revision: revision)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if node.boolProp("anchor-bottom") {
        return AnyView(scroll.defaultScrollAnchor(.bottom))
      }
      return AnyView(scroll)
    case "text":
      return AnyView(
        Text(node.text)
          .font(.system(size: fontSize(node), weight: node.boolProp("bold") ? .semibold : .regular))
          .foregroundStyle(node.colorProp("color").map(colorValue) ?? .primary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      )
    case "button":
      let explicit = node.colorProp("background")
      let transparent = explicit.map { colorAlpha($0) == 0 } ?? false
      let background = explicit.flatMap { colorAlpha($0) > 0 ? colorValue($0) : nil } ?? Color.accentColor
      return AnyView(
        Button(node.text) {
          if let handler = node.on["click"] { sendUIEvent(handler, "") }
        }
        .buttonStyle(.plain)
        .font(.system(size: 14))
        .foregroundStyle(transparent ? Color.primary : Color.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(transparent ? Color.clear : background)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      )
    case "text-input":
      return AnyView(SemanticTextField(node: node, revision: revision))
    case "spacer":
      return AnyView(Spacer())
    case "image":
      return AnyView(Image(systemName: "photo").frame(width: 40, height: 40))
    default:
      return AnyView(
        Text(node.text.isEmpty ? node.kind : node.text)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, minHeight: 40)
      )
    }
  }

  var body: some View {
    var view = commonView(content, node, materialBackdrop: materialBackdrop)
    if node.boolProp("fade-transition") {
      view = AnyView(view.transition(.opacity))
    }
    return view
  }
}

struct SemanticRootView: View {
  @ObservedObject var store: MirrorStore

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(store.roots) { node in
        MirrorNodeView(node: node, revision: store.revision)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.white)
    .onKeyPress(.escape) {
      sendKey("escape")
      return .handled
    }
    .onKeyPress(phases: .down) { press in
      if press.key == KeyEquivalent("k") && press.modifiers.contains(.command) {
        sendKey("cmd+k")
        return .handled
      }
      return .ignored
    }
  }
}

// MARK: - Shell state and event loop

final class ShellState {
  var window: NSWindow?
  var hosting: NSHostingView<SemanticRootView>?
  let store = MirrorStore()
}

final class WindowDelegate: NSObject, NSWindowDelegate {
  func windowWillClose(_ notification: Notification) {
    exit(0)
  }
}

let windowDelegate = WindowDelegate()
let shell = ShellState()

func pullSemanticOps() {
  guard deng_dirty() != 0, let hosting = shell.hosting else { return }
  let json = takeMoonbitString(deng_ops())
  let seq = shell.store.apply(json)
  hosting.needsLayout = true
  hosting.layoutSubtreeIfNeeded()
  hosting.displayIfNeeded()
  if seq > 0 { deng_draw_ack(seq) }
}

@_cdecl("wei_shell_init")
public func wei_shell_init() -> Int32 {
  autoreleasepool {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let window = NSWindow(
      contentRect: NSRect(x: 200, y: 200, width: 520, height: 680),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "Wei"
    let hosting = NSHostingView(rootView: SemanticRootView(store: shell.store))
    hosting.autoresizingMask = [.width, .height]
    hosting.frame = window.contentView!.bounds
    window.contentView = hosting
    window.delegate = windowDelegate
    window.makeKeyAndOrderFront(nil)
    shell.window = window
    shell.hosting = hosting
    app.activate(ignoringOtherApps: true)
  }
  return 0
}

@_cdecl("wei_shell_poll")
public func wei_shell_poll(_ timeoutMs: Int32) -> Int32 {
  autoreleasepool {
    let cappedMs = timeoutMs >= 0 ? min(timeoutMs, 20) : 20
    let deadline = Date().addingTimeInterval(Double(cappedMs) / 1000.0)
    var eventWait = deadline
    while true {
      let event = NSApp.nextEvent(matching: .any, until: eventWait, inMode: .default, dequeue: true)
      guard let event else { break }
      if event.type == .keyDown {
        if event.keyCode == 53 {
          sendKey("escape")
          eventWait = .distantPast
          continue
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "k" {
          sendKey("cmd+k")
          eventWait = .distantPast
          continue
        }
      }
      NSApp.sendEvent(event)
      eventWait = .distantPast
      if Date() >= deadline { break }
    }
    pullSemanticOps()
    NSApp.updateWindows()
  }
  return 0
}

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
  if let ev { NSApp.postEvent(ev, atStart: false) }
  CFRunLoopWakeUp(CFRunLoopGetMain())
}

@_cdecl("wei_shell_terminate")
public func wei_shell_terminate() {
}

moonbit_init()
exit(wei_run())
