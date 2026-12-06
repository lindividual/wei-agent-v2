import UIKit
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


// MARK: - Mirror tree

// Mirror objects are mutable by design because they decode incremental op
// batches. They are only read and mutated on the main thread.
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

// Apply/pull closures cross the runtime boundary before dispatching back to
// the main thread; all MirrorStore state itself remains main-thread confined.
final class MirrorStore: ObservableObject, @unchecked Sendable {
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

  @discardableResult
  func apply(_ json: String) -> Int64 {
    guard let data = json.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let ops = root["ops"] as? [[String: Any]] else { return 0 }
    guard (root["version"] as? NSNumber)?.intValue == 1 else { return 0 }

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
        if parentId == 0 {
          roots.insert(node, at: min(index, roots.count))
        } else if let parent = nodes[parentId] {
          parent.children.insert(node, at: min(index, parent.children.count))
        }
      case "update":
        guard let node = nodes[id] else { continue }
        node.props = (op["props"] as? [[String: Any]]) ?? []
        node.text = (op["text"] as? String) ?? ""
        node.on = parseEvents(op["on"])
      case "remove":
        guard let node = nodes[id] else { continue }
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
    revision += 1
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

func fontSize(_ node: MirrorNode, default fallback: Double = 15) -> CGFloat {
  CGFloat(node.numberProp("font-size", default: fallback))
}

func uiContentSizeCategory(_ category: ContentSizeCategory) -> UIContentSizeCategory {
  switch category {
  case .extraSmall: return .extraSmall
  case .small: return .small
  case .medium: return .medium
  case .large: return .large
  case .extraLarge: return .extraLarge
  case .extraExtraLarge: return .extraExtraLarge
  case .extraExtraExtraLarge: return .extraExtraExtraLarge
  case .accessibilityMedium: return .accessibilityMedium
  case .accessibilityLarge: return .accessibilityLarge
  case .accessibilityExtraLarge: return .accessibilityExtraLarge
  case .accessibilityExtraExtraLarge: return .accessibilityExtraExtraLarge
  case .accessibilityExtraExtraExtraLarge: return .accessibilityExtraExtraExtraLarge
  default: return .large
  }
}

struct SemanticFont: ViewModifier {
  @Environment(\.sizeCategory) private var sizeCategory
  let baseSize: CGFloat
  let weight: Font.Weight

  func body(content: Content) -> some View {
    let traits = UITraitCollection(preferredContentSizeCategory: uiContentSizeCategory(sizeCategory))
    let size = UIFontMetrics(forTextStyle: .body).scaledValue(for: baseSize, compatibleWith: traits)
    content.font(.system(size: size, weight: weight))
  }
}

extension View {
  func semanticFont(size: CGFloat, weight: Font.Weight = .regular) -> some View {
    modifier(SemanticFont(baseSize: size, weight: weight))
  }
}

func commonView(_ base: AnyView, _ node: MirrorNode) -> AnyView {
  var view = base
  let padding = node.numberProp("padding")
  if padding > 0 {
    view = AnyView(view.padding(CGFloat(padding)))
  }
  if let bg = node.colorProp("background"), colorAlpha(bg) > 0 {
    let radius = CGFloat(node.numberProp("corner-radius"))
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    var background = AnyView(shape.fill(colorValue(bg)))
    if node.kind != "button", let handler = node.on["click"] {
      // Container clicks (notably the dock mask) live behind the children:
      // controls and selectable content above them win, empty mask closes.
      background = AnyView(
        background
          .contentShape(shape)
          .onTapGesture { sendUIEvent(handler, "") }
      )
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

// MARK: - Platform diagnostics and keyboard avoidance

private struct UnsafeSendable<Value>: @unchecked Sendable {
  let value: Value
}

func jsonString(_ object: [String: Any]) -> String {
  guard let data = try? JSONSerialization.data(withJSONObject: object),
        let string = String(data: data, encoding: .utf8) else { return "{}" }
  return string
}

@MainActor
final class PlatformDiagnostics: ObservableObject {
  @Published private(set) var bottomInset: CGFloat = 0
  var scenePhase: ScenePhase = .active
  var contentSizeCategory: ContentSizeCategory = .large
  private var token: UnsafeSendable<NSObjectProtocol>?

  init() {
    token = UnsafeSendable(value: NotificationCenter.default.addObserver(
      forName: UIResponder.keyboardWillChangeFrameNotification,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      // Extract Sendable values before entering the actor; Notification itself
      // is not Sendable even though this callback is confined to the main queue.
      let frameMinY = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.minY
      let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
      MainActor.assumeIsolated {
        self?.updateKeyboard(frameMinY: frameMinY, duration: duration)
      }
    })
  }

  deinit {
    if let token { NotificationCenter.default.removeObserver(token.value) }
  }

  private var keyWindow: UIWindow? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
  }

  private func updateKeyboard(frameMinY: CGFloat?, duration: Double) {
    guard let frameMinY else { return }
    let bounds = keyWindow?.bounds ?? CGRect.zero
    let overlap = bounds.isEmpty ? 0 : max(0, bounds.maxY - frameMinY)
    let safeBottom = keyWindow?.safeAreaInsets.bottom ?? 0
    let inset = max(0, overlap - safeBottom)
    withAnimation(.easeOut(duration: duration)) {
      bottomInset = inset
    }
    publish()
  }

  func publish() {
    let window = keyWindow
    let safe = window?.safeAreaInsets ?? .zero
    let bounds = window?.bounds ?? CGRect.zero
    let sceneName: String
    switch scenePhase {
    case .active: sceneName = "active"
    case .inactive: sceneName = "inactive"
    case .background: sceneName = "background"
    @unknown default: sceneName = "unknown"
    }
    let contentSizeName: String
    switch contentSizeCategory {
    case .extraSmall: contentSizeName = "extra-small"
    case .small: contentSizeName = "small"
    case .medium: contentSizeName = "medium"
    case .large: contentSizeName = "large"
    case .extraLarge: contentSizeName = "extra-large"
    case .extraExtraLarge: contentSizeName = "extra-extra-large"
    case .extraExtraExtraLarge: contentSizeName = "extra-extra-extra-large"
    case .accessibilityMedium: contentSizeName = "accessibility-medium"
    case .accessibilityLarge: contentSizeName = "accessibility-large"
    case .accessibilityExtraLarge: contentSizeName = "accessibility-extra-large"
    case .accessibilityExtraExtraLarge: contentSizeName = "accessibility-extra-extra-large"
    case .accessibilityExtraExtraExtraLarge: contentSizeName = "accessibility-extra-extra-extra-large"
    default: contentSizeName = "unknown"
    }
    sendPlatformInfo(jsonString([
      "version": 1,
      "os": "ios",
      "scene_phase": sceneName,
      "content_size_category": contentSizeName,
      "screen": [
        "width": Double(bounds.width),
        "height": Double(bounds.height),
        "scale": Double(window?.screen.scale ?? 1)
      ],
      "safe_area": [
        "top": Double(safe.top),
        "bottom": Double(safe.bottom),
        "left": Double(safe.left),
        "right": Double(safe.right)
      ],
      "keyboard": [
        "visible": bottomInset > 0,
        "bottom_inset": Double(bottomInset)
      ]
    ]))
  }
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

struct SemanticUITextField: UIViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let baseSize: CGFloat
  let focusDesired: Bool
  let focusToken: Int
  let onInput: (String) -> Void
  let onSubmit: () -> Void
  let onFocus: () -> Void
  @Environment(\.sizeCategory) private var sizeCategory

  final class Coordinator: NSObject, UITextFieldDelegate {
    var parent: SemanticUITextField
    var appliedFocusToken = -1

    init(_ parent: SemanticUITextField) {
      self.parent = parent
    }

    @objc func editingChanged(_ field: UITextField) {
      // Marked text is transient IME state owned by UITextField. It must not
      // cross the semantic bridge as if it were committed user input.
      guard field.markedTextRange == nil else { return }
      let value = field.text ?? ""
      if parent.text != value { parent.text = value }
      parent.onInput(value)
    }

    func textFieldDidBeginEditing(_ field: UITextField) {
      parent.onFocus()
    }

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
      parent.onSubmit()
      return false
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  func makeUIView(context: Context) -> UITextField {
    let field = UITextField()
    field.borderStyle = .roundedRect
    field.delegate = context.coordinator
    field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
    field.adjustsFontForContentSizeCategory = true
    field.setContentCompressionResistancePriority(.required, for: .vertical)
    return field
  }

  func updateUIView(_ field: UITextField, context: Context) {
    context.coordinator.parent = self
    field.placeholder = placeholder
    let traits = UITraitCollection(preferredContentSizeCategory: uiContentSizeCategory(sizeCategory))
    let font = UIFont.systemFont(ofSize: baseSize)
    field.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font, compatibleWith: traits)

    // Never rewrite a composition in progress. If an authoritative reset
    // arrives while IME marked text is active, the next committed value is
    // treated as fresh user input and reconciled through the normal echo path.
    if field.markedTextRange == nil, field.text != text {
      field.text = text
    }

    if context.coordinator.appliedFocusToken != focusToken {
      context.coordinator.appliedFocusToken = focusToken
      applyFocus(field, desired: focusDesired, retries: 20)
    }
  }

  private func applyFocus(_ field: UITextField, desired: Bool, retries: Int) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        if desired == field.isFirstResponder { return }
        if desired && field.window == nil && retries > 0 {
          applyFocus(field, desired: desired, retries: retries - 1)
          return
        }
        if desired {
          field.becomeFirstResponder()
        } else {
          field.resignFirstResponder()
        }
      }
    }
  }
}

struct SemanticTextField: View {
  let node: MirrorNode
  let revision: Int
  @State private var text = ""
  @State private var pendingEchoes: [String] = []
  @State private var focusDesired = false
  @State private var focusToken = 0

  private func handleInput(_ value: String) {
    if value != node.text, let handler = node.on["input"] {
      pendingEchoes.append(value)
      sendUIEvent(handler, value)
    }
  }

  var body: some View {
    SemanticUITextField(
      text: $text,
      placeholder: node.stringProp("placeholder"),
      baseSize: fontSize(node),
      focusDesired: focusDesired,
      focusToken: focusToken,
      onInput: handleInput,
      onSubmit: {
        if let handler = node.on["submit"] { sendUIEvent(handler, "") }
      },
      onFocus: sendInputFocused
    )
    .frame(minHeight: 44)
    .onAppear {
      text = node.text
      focusDesired = node.boolProp("focused")
      focusToken += 1
    }
    .onChange(of: revision) { _, _ in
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
    .onChange(of: node.boolProp("focused")) { _, desired in
      focusDesired = desired
      focusToken += 1
    }
  }
}

struct MirrorNodeView: View {
  let node: MirrorNode
  let revision: Int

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
        MirrorChildren(node: node, revision: revision)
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
          .semanticFont(size: fontSize(node), weight: node.boolProp("bold") ? .semibold : .regular)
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
        .semanticFont(size: 14, weight: .medium)
        .foregroundStyle(transparent ? Color.primary : Color.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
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
    commonView(content, node)
  }
}

struct SemanticRootView: View {
  @ObservedObject var store: MirrorStore
  @ObservedObject var platform: PlatformDiagnostics
  @Environment(\.sizeCategory) private var sizeCategory

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(store.roots) { node in
        MirrorNodeView(node: node, revision: store.revision)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color(uiColor: .systemBackground))
    .safeAreaInset(edge: .bottom, spacing: 0) {
      Color.clear.frame(height: platform.bottomInset)
    }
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
    .onAppear {
      platform.contentSizeCategory = sizeCategory
      platform.publish()
    }
    .onChange(of: sizeCategory) { _, category in
      platform.contentSizeCategory = category
      platform.publish()
    }
  }
}


// MARK: - Runtime-thread command bridge

// UIKit owns the main thread on iOS, so the MoonBit runtime cannot borrow it
// the way the macOS shell does. It runs on a dedicated thread instead. Every
// FFI call that touches MoonBit state is marshalled through this queue and is
// executed inside wei_shell_poll on that runtime thread. SwiftUI only posts
// commands and applies copied JSON back on the main thread.
enum ShellCommand {
  case uiEvent(Int32, String)
  case key(String)
  case inputFocused
  case platformInfo(String)
  case pull((String) -> Void)
  case ack(Int64)
}

final class MoonbitRuntime: @unchecked Sendable {
  // Queue and wake flags are protected by `condition`; the singleton is
  // deliberately shared between UIKit and the MoonBit runtime thread. SwiftUI
  // object references crossing that boundary are dispatched back to main.
  static let shared = MoonbitRuntime()

  private let condition = NSCondition()
  private var commands: [ShellCommand] = []
  private var wakePending = false
  private var pullPending = false
  private var started = false
  private var store: MirrorStore?

  func start() {
    condition.lock()
    if started {
      condition.unlock()
      return
    }
    started = true
    condition.unlock()

    Thread.detachNewThread {
      moonbit_init()
      let code = wei_run()
      NSLog("MoonBit runtime exited: \(code)")
    }
  }

  func attach(_ store: MirrorStore) {
    condition.lock()
    self.store = store
    condition.unlock()
    requestPull()
  }

  private func enqueueLocked(_ command: ShellCommand) {
    commands.append(command)
    wakePending = true
    condition.signal()
  }

  func enqueue(_ command: ShellCommand) {
    condition.lock()
    enqueueLocked(command)
    condition.unlock()
  }

  func signalWakeup() {
    condition.lock()
    wakePending = true
    condition.signal()
    condition.unlock()
  }

  func waitForCommands(timeoutMs: Int32) -> [ShellCommand] {
    condition.lock()
    if commands.isEmpty && !wakePending && timeoutMs != 0 {
      if timeoutMs < 0 {
        while commands.isEmpty && !wakePending {
          condition.wait()
        }
      } else {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while commands.isEmpty && !wakePending {
          if !condition.wait(until: deadline) { break }
        }
      }
    }
    wakePending = false
    let pending = commands
    commands.removeAll()
    condition.unlock()
    return pending
  }

  func requestPull() {
    condition.lock()
    guard !pullPending else {
      condition.unlock()
      return
    }
    pullPending = true
    let attachedStore = store
    enqueueLocked(.pull { [weak self] json in
      guard !json.isEmpty else { return }
      DispatchQueue.main.async { [weak self] in
        guard let attachedStore else { return }
        let seq = attachedStore.apply(json)
        if seq > 0 { self?.enqueue(.ack(seq)) }
      }
    })
    condition.unlock()
  }

  private func clearPullPending() {
    condition.lock()
    pullPending = false
    condition.unlock()
  }

  func execute(_ command: ShellCommand) {
    switch command {
    case .uiEvent(let handler, let payload):
      guard let text = makeMoonbitString(payload) else { return }
      deng_ui_event(handler, text)
      moonbit_decref(text)
    case .key(let name):
      guard let text = makeMoonbitString(name) else { return }
      deng_key(text)
      moonbit_decref(text)
    case .inputFocused:
      deng_input_focused()
    case .platformInfo(let json):
      guard let text = makeMoonbitString(json) else { return }
      deng_platform_info(text)
      moonbit_decref(text)
    case .pull(let completion):
      clearPullPending()
      guard deng_dirty() != 0 else {
        completion("")
        return
      }
      completion(takeMoonbitString(deng_ops()))
    case .ack(let seq):
      deng_draw_ack(seq)
    }
  }
}

func sendUIEvent(_ handler: Int32, _ payload: String) {
  MoonbitRuntime.shared.enqueue(.uiEvent(handler, payload))
}

func sendKey(_ name: String) {
  MoonbitRuntime.shared.enqueue(.key(name))
}

func sendInputFocused() {
  MoonbitRuntime.shared.enqueue(.inputFocused)
}

func sendPlatformInfo(_ json: String) {
  MoonbitRuntime.shared.enqueue(.platformInfo(json))
}

@_cdecl("wei_shell_init")
public func wei_shell_init() -> Int32 { 0 }

@_cdecl("wei_shell_poll")
public func wei_shell_poll(_ timeoutMs: Int32) -> Int32 {
  autoreleasepool {
    for command in MoonbitRuntime.shared.waitForCommands(timeoutMs: timeoutMs) {
      MoonbitRuntime.shared.execute(command)
    }
  }
  return 0
}

@_cdecl("wei_shell_wakeup")
public func wei_shell_wakeup() {
  MoonbitRuntime.shared.signalWakeup()
}

@_cdecl("wei_shell_terminate")
public func wei_shell_terminate() {
  MoonbitRuntime.shared.signalWakeup()
}

// MARK: - iOS app

@main
struct WeiIOSShellApp: App {
  @StateObject private var store = MirrorStore()
  @StateObject private var platform = PlatformDiagnostics()
  @Environment(\.scenePhase) private var scenePhase
  private let pullTimer = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

  init() {
    if let caCert = Bundle.main.path(forResource: "cacert", ofType: "pem") {
      setenv("SSL_CERT_FILE", caCert, 1)
    }
    MoonbitRuntime.shared.start()
  }

  var body: some Scene {
    WindowGroup {
      SemanticRootView(store: store, platform: platform)
        .onAppear { MoonbitRuntime.shared.attach(store) }
        .onReceive(pullTimer) { _ in
          if scenePhase == .active { MoonbitRuntime.shared.requestPull() }
        }
        .onChange(of: scenePhase) { _, phase in
          platform.scenePhase = phase
          platform.publish()
          if phase == .active { MoonbitRuntime.shared.requestPull() }
        }
    }
  }
}
