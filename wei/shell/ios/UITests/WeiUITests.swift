import XCTest

private enum DebugBridgeError: Error {
  case connectFailed
  case invalidResponse
}

private final class DebugBridge {
  private let fd: Int32

  init(port: Int, timeout: TimeInterval = 10) throws {
    let deadline = Date().addingTimeInterval(timeout)
    var connected: Int32 = -1
    while Date() < deadline {
      let candidate = socket(AF_INET, SOCK_STREAM, 0)
      var address = sockaddr_in()
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = in_port_t(port).bigEndian
      address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
      let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
          Darwin.connect(candidate, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
      if result == 0 {
        connected = candidate
        break
      }
      close(candidate)
      Thread.sleep(forTimeInterval: 0.1)
    }
    guard connected >= 0 else { throw DebugBridgeError.connectFailed }
    var receiveTimeout = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(connected, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))
    fd = connected
  }

  deinit { close(fd) }

  func command(_ fields: [String: Any]) throws -> [String: Any] {
    var payload = try JSONSerialization.data(withJSONObject: fields)
    payload.append(10)
    try payload.withUnsafeBytes { bytes in
      guard let base = bytes.baseAddress else { return }
      var sent = 0
      while sent < payload.count {
        let count = Darwin.send(fd, base.advanced(by: sent), payload.count - sent, 0)
        if count <= 0 { throw DebugBridgeError.invalidResponse }
        sent += count
      }
    }

    var response = Data()
    var byte = UInt8(0)
    while true {
      let count = recv(fd, &byte, 1, 0)
      if count <= 0 { throw DebugBridgeError.invalidResponse }
      if byte == 10 { break }
      response.append(byte)
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
  }
}

final class WeiUITests: XCTestCase {
  private var app: XCUIApplication!
  private var debugPort = 0

  override func setUpWithError() throws {
    continueAfterFailure = false
    debugPort = Int.random(in: 20000...50000)
    app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(en)"]
    app.launchEnvironment["WEI_DEBUG_PORT"] = String(debugPort)
    app.launch()
  }

  private func composerField() -> XCUIElement {
    let field = app.textFields["composer.input"]
    XCTAssertTrue(field.waitForExistence(timeout: 10), "semantic composer text field missing")
    return field
  }

  func testNativeTypingReachesControlledField() throws {
    let field = composerField()
    field.tap()
    field.typeText("hello native")
    XCTAssertEqual(field.value as? String, "hello native")
  }

  func testSystemPasteboardPasteReachesControlledField() throws {
    UIPasteboard.general.string = "粘贴板输入"
    let field = composerField()
    field.tap()
    field.press(forDuration: 1.1)
    let paste = app.menuItems["Paste"]
    XCTAssertTrue(paste.waitForExistence(timeout: 3), "system edit menu did not offer Paste")
    paste.tap()
    XCTAssertEqual(field.value as? String, "粘贴板输入")
  }

  func testPinyinIMECompositionCommitsThroughNativeEditor() throws {
    let field = composerField()
    field.tap()
    XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 3), "software keyboard missing")
    // The test runner configures Pinyin as the active input mode before this
    // test starts. XCUITest typeText can bypass multi-stage input methods,
    // so tap the visible software keys and let UIKit own marked text and the
    // candidate commit.
    for character in "nihao" {
      let key = app.keys[String(character)]
      XCTAssertTrue(key.waitForExistence(timeout: 2), "missing software key \(character)")
      key.tap()
    }
    Thread.sleep(forTimeInterval: 0.5)
    let bridge = try DebugBridge(port: debugPort)
    var response = try bridge.command(["cmd": "state"])
    var state = try XCTUnwrap(response["state"] as? [String: Any])
    XCTAssertEqual(state["draft_len"] as? Int, 0, "marked IME text leaked into the semantic model before commit")

    let space = app.keys["space"]
    XCTAssertTrue(space.waitForExistence(timeout: 2), "missing software space key")
    space.tap()
    XCTAssertEqual(field.value as? String, "你好")
    var committedLength: Int?
    let commitDeadline = Date().addingTimeInterval(3)
    while Date() < commitDeadline {
      response = try bridge.command(["cmd": "state"])
      state = try XCTUnwrap(response["state"] as? [String: Any])
      if let length = state["draft_len"] as? Int, length > 0 {
        committedLength = length
        break
      }
      Thread.sleep(forTimeInterval: 0.1)
    }
    XCTAssertEqual(committedLength, 2, "committed Pinyin text did not reach the semantic model")
  }

  func testNativeSelectionAndCutUseSystemEditing() throws {
    let field = composerField()
    field.tap()
    field.typeText("selectme")

    field.press(forDuration: 1.1)
    let selectAll = app.menuItems["Select All"]
    XCTAssertTrue(selectAll.waitForExistence(timeout: 3), "system edit menu did not offer Select All")
    selectAll.tap()

    // On iOS the edit menu remains open after Select All and is replaced by
    // actions for the new selection. Pressing the field again would dismiss it.
    let cut = app.menuItems["Cut"]
    XCTAssertTrue(cut.waitForExistence(timeout: 3), "system edit menu did not offer Cut")
    cut.tap()

    let cutValue = try XCTUnwrap(field.value as? String)
    XCTAssertNotEqual(cutValue, "selectme")
    XCTAssertLessThan(cutValue.count, "selectme".count)

    field.press(forDuration: 1.1)
    let paste = app.menuItems["Paste"]
    XCTAssertTrue(paste.waitForExistence(timeout: 3), "cut text was not available on the system pasteboard")
    paste.tap()
    var pastedValue: String?
    let pasteDeadline = Date().addingTimeInterval(3)
    while Date() < pasteDeadline {
      pastedValue = field.value as? String
      if pastedValue == "selectme" { break }
      Thread.sleep(forTimeInterval: 0.1)
    }
    XCTAssertEqual(pastedValue, "selectme")
  }

}
