import XCTest
import CryptoKit
import Security

private final class FixturePin: NSObject, URLSessionDelegate {
  let pin: String
  init(_ pin: String) { self.pin = pin }
  func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
      SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map({ String(format: "%02x", $0) }).joined() == pin
    else { completionHandler(.cancelAuthenticationChallenge, nil); return }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
}

private func fixtureRecordsMatch(_ data: Data, _ expected: [[String: Any]]) throws -> Bool {
  let actual = try JSONSerialization.jsonObject(with: data)
  let a = try JSONSerialization.data(withJSONObject: actual, options: .sortedKeys)
  let b = try JSONSerialization.data(withJSONObject: expected, options: .sortedKeys)
  return a == b
}

// Select a fresh, disposable simulator explicitly. This test pairs only with
// the loopback no-hardware fixture. Guarded execution checks press Shortcuts or
// widget controls; the fixture records requests and never executes hardware actions.
final class FixtureUITests: XCTestCase {
  @MainActor func testShortcutsFixtureExecution() async throws {
    #if !targetEnvironment(simulator)
    throw XCTSkip("Fixture Shortcuts execution is simulator-only")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["macRC Fixture Mac"].waitForExistence(timeout: 15), "Run fixture pairing first")
    app.tabBars.buttons["Connection"].tap()
    XCTAssertEqual(app.textFields["pair.primary"].value as? String, "127.0.0.2")
    XCTAssertEqual(app.textFields["pair.reserve"].value as? String, "127.0.0.1")
    if !app.textFields["pair.port"].exists { app.buttons["Advanced"].tap() }
    XCTAssertEqual(app.textFields["pair.port"].value as? String, "18443")
    let pin = Bundle(for: Self.self).object(forInfoDictionaryKey: "MACRCFixturePin") as? String ?? ""
    XCTAssertNotNil(pin.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
    app.swipeUp()
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "pair.fingerprint").firstMatch.value as? String, pin)
    let session = URLSession(configuration: .ephemeral, delegate: FixturePin(pin), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let recordsURL = URL(string: "https://127.0.0.1:18443/fixture/commands")!
    let (before, _) = try await session.data(from: recordsURL)
    let baselineObject = try JSONSerialization.jsonObject(with: before)
    let baseline = try XCTUnwrap(baselineObject as? [[String: Any]])
    let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
    shortcuts.launch()
    if shortcuts.buttons["Continue"].waitForExistence(timeout: 3) { shortcuts.buttons["Continue"].tap() }
    if shortcuts.buttons["Library"].exists { shortcuts.buttons["Library"].tap() }
    XCTAssertTrue(shortcuts.buttons["macRC"].waitForExistence(timeout: 10))
    shortcuts.buttons["macRC"].tap()
    XCTAssertTrue(shortcuts.staticTexts["Lock Mac"].waitForExistence(timeout: 5))
    shortcuts.buttons["lock"].tap() // Guarded fixture connection; never tap Wake.
    var delivered = false
    for _ in 0..<20 {
      let (data, _) = try await session.data(from: recordsURL)
      if try fixtureRecordsMatch(data, baseline + [["type": "power", "action": "lock"]]) { delivered = true; break }
      try await Task.sleep(nanoseconds: 500_000_000)
    }
    let screenshot = XCTAttachment(screenshot: shortcuts.screenshot())
    screenshot.name = "macRC fixture Shortcuts execution"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    XCTAssertTrue(delivered, "Shortcuts did not deliver exactly one request to the pinned fake host: " + shortcuts.debugDescription)
    try await Task.sleep(nanoseconds: 8_000_000_000)
    XCTAssertTrue(shortcuts.buttons["speaker.wave.2"].waitForExistence(timeout: 5))
    shortcuts.buttons["speaker.wave.2"].tap()
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let percent = system.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Volume percent")).firstMatch
    XCTAssertTrue(percent.waitForExistence(timeout: 10))
    percent.tap()
    if let value = percent.value as? String, value != percent.placeholderValue {
      for _ in value { percent.typeText(XCUIKeyboardKey.delete.rawValue) }
    }
    percent.typeText("55")
    system.buttons["Done"].tap()
    var volumeDelivered = false
    let expected = baseline + [["type": "power", "action": "lock"], ["type": "volume", "value": 0.55]]
    for _ in 0..<20 {
      let (data, _) = try await session.data(from: recordsURL)
      if try fixtureRecordsMatch(data, expected) { volumeDelivered = true; break }
      try await Task.sleep(nanoseconds: 500_000_000)
    }
    let parameterScreen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    parameterScreen.name = "Volume shortcut fixture result"
    parameterScreen.lifetime = .keepAlways
    add(parameterScreen)
    XCTAssertTrue(volumeDelivered, "Volume shortcut did not deliver the selected 55 percent to the pinned fake host")
    var routed = expected
    for (symbol, action) in [("lock.open", "unlock"), ("moon", "sleep")] {
      try await Task.sleep(nanoseconds: 8_000_000_000)
      XCTAssertTrue(shortcuts.buttons[symbol].waitForExistence(timeout: 5))
      shortcuts.buttons[symbol].tap()
      routed.append(["type": "power", "action": action])
      var received = false
      for _ in 0..<20 {
        let (data, _) = try await session.data(from: recordsURL)
        if try fixtureRecordsMatch(data, routed) { received = true; break }
        try await Task.sleep(nanoseconds: 500_000_000)
      }
      XCTAssertTrue(received, "Shortcuts must route \(action) only to the pinned fake host")
    }
    try await Task.sleep(nanoseconds: 8_000_000_000)
    shortcuts.buttons["timer"].tap()
    for (index, choice) in [("codex", "Codex"), ("antigravity", "Antigravity")] {
      XCTAssertTrue(system.staticTexts["Codex"].waitForExistence(timeout: 10))
      XCTAssertTrue(system.staticTexts["Antigravity"].exists)
      system.staticTexts[choice].tap()
      routed.append(["fixture_trigger": index])
      var received = false
      for _ in 0..<20 {
        let (data, _) = try await session.data(from: recordsURL)
        if try fixtureRecordsMatch(data, routed) { received = true; break }
        try await Task.sleep(nanoseconds: 500_000_000)
      }
      XCTAssertTrue(received, "Shortcuts must resolve \(choice) to the correct fake provider route")
      if index == "codex" {
        try await Task.sleep(nanoseconds: 8_000_000_000)
        shortcuts.buttons["timer"].tap()
      }
    }
    let final = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    final.name = "Shortcuts fixture routing complete"
    final.lifetime = .keepAlways
    add(final)
  }
  @MainActor func testShortcutsCatalog() throws {
    #if !targetEnvironment(simulator)
    throw XCTSkip("Shortcuts checks are simulator-only")
    #endif
    continueAfterFailure = false
    XCUIApplication().launch()
    let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
    shortcuts.launch()
    if shortcuts.buttons["Continue"].waitForExistence(timeout: 3) { shortcuts.buttons["Continue"].tap() }
    if shortcuts.buttons["Library"].exists { shortcuts.buttons["Library"].tap() }
    XCTAssertTrue(shortcuts.buttons["macRC"].waitForExistence(timeout: 10))
    shortcuts.buttons["macRC"].tap()
    for title in ["Lock Mac", "Unlock Mac", "Sleep Mac", "Wake Mac", "Mac Volume", "Start AI Window"] {
      XCTAssertTrue(shortcuts.staticTexts[title].waitForExistence(timeout: 5), "Shortcuts must expose \(title)")
    }
    let screenshot = XCTAttachment(screenshot: shortcuts.screenshot())
    screenshot.name = "macRC Shortcuts catalog"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }
  @MainActor func testWidgetLockScreenGallery() throws {
    #if !targetEnvironment(simulator)
    throw XCTSkip("Lock Screen checks are simulator-only")
    #endif
    continueAfterFailure = false
    XCUIApplication().launch()
    XCUIDevice.shared.press(.home)
    let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.01))
      .press(forDuration: 0.1, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.8)))
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(forDuration: 2)
    let customize = home.buttons["posterboard-customize-button"]
    XCTAssertTrue(customize.waitForExistence(timeout: 5))
    customize.tap()
    XCTAssertTrue(home.buttons["editing-done"].waitForExistence(timeout: 15))
    let widgets = home.buttons["grouped-widgets-reticle-view"].firstMatch
    XCTAssertTrue(widgets.waitForExistence(timeout: 10))
    widgets.tap()
    let macRC = home.cells["macRC"]
    XCTAssertTrue(macRC.waitForExistence(timeout: 30), "Allow WidgetKit to register extensions after a fresh simulator boot")
    macRC.tap()
    let status = home.buttons.matching(NSPredicate(format: "label == %@ AND value CONTAINS %@", "macRC, Mac & AI Quotas", "Rectangular")).firstMatch
    XCTAssertTrue(status.waitForExistence(timeout: 5))
    status.tap()
    home.scrollViews["complicationGalleryScrollView"].swipeLeft()
    let actions = home.buttons["macRC, Mac Actions"]
    XCTAssertTrue(actions.waitForExistence(timeout: 5))
    actions.tap()
    home.buttons["close"].tap()
    let sheet = home.buttons["Sheet Grabber"]
    XCTAssertTrue(sheet.waitForExistence(timeout: 5))
    sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .press(forDuration: 0.1, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
    XCTAssertTrue(home.buttons["editing-done"].waitForExistence(timeout: 5))
    home.buttons["editing-done"].tap()
    XCTAssertTrue(home.buttons["posterboard-customize-button"].waitForExistence(timeout: 5))
    home.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "posterboard-posteruuid-")).firstMatch.tap()
    XCTAssertTrue(home.buttons["Lock Mac"].firstMatch.waitForExistence(timeout: 10))
    for label in ["Sleep Mac", "Start Codex five-hour countdown", "Start Antigravity five-hour countdown"] {
      XCTAssertTrue(home.buttons[label].firstMatch.waitForExistence(timeout: 5), "Lock Screen must render \(label)")
    }
    let screenshot = XCTAttachment(screenshot: home.screenshot())
    screenshot.name = "macRC installed Lock Screen widgets"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }
  @MainActor func testWidgetFixtureAction() async throws {
    #if !targetEnvironment(simulator)
    throw XCTSkip("Fixture widget checks are simulator-only")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["macRC Fixture Mac"].waitForExistence(timeout: 15), "Run the reserve-pairing test first")
    app.tabBars.buttons["Connection"].tap()
    XCTAssertEqual(app.textFields["pair.primary"].value as? String, "127.0.0.2")
    XCTAssertEqual(app.textFields["pair.reserve"].value as? String, "127.0.0.1")
    if !app.textFields["pair.port"].exists { app.buttons["Advanced"].tap() }
    XCTAssertEqual(app.textFields["pair.port"].value as? String, "18443")
    let pin = Bundle(for: Self.self).object(forInfoDictionaryKey: "MACRCFixturePin") as? String ?? ""
    XCTAssertNotNil(pin.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
    app.swipeUp()
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "pair.fingerprint").firstMatch.value as? String, pin)
    XCUIDevice.shared.press(.home)
    let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 2)
    XCTAssertTrue(home.buttons["Edit"].waitForExistence(timeout: 5))
    home.buttons["Edit"].tap()
    home.buttons["Add Widget"].tap()
    XCTAssertTrue(home.cells["macRC"].waitForExistence(timeout: 5))
    home.cells["macRC"].tap()
    let preview = home.buttons["macRC, Mac & AI Quotas"]
    XCTAssertTrue(preview.waitForExistence(timeout: 10))
    preview.swipeLeft()
    home.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "Add Widget")).firstMatch.tap()
    XCTAssertTrue(home.buttons["Done"].waitForExistence(timeout: 10))
    home.buttons["Done"].tap()
    let lock = home.buttons["Lock Mac"].firstMatch
    XCTAssertTrue(lock.waitForExistence(timeout: 10), "Medium widget must expose its Lock intent")
    let screenshot = XCTAttachment(screenshot: home.screenshot())
    screenshot.name = "macRC medium fixture widget"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    let session = URLSession(configuration: .ephemeral, delegate: FixturePin(pin), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (before, _) = try await session.data(from: URL(string: "https://127.0.0.1:18443/fixture/commands")!)
    let baselineObject = try JSONSerialization.jsonObject(with: before)
    let baseline = try XCTUnwrap(baselineObject as? [[String: Any]])
    lock.tap() // All connection fields and the ephemeral fixture pin were checked above.
    func waitForRecords(_ expected: [[String: Any]]) async throws {
      var recorded = false
      for _ in 0..<12 {
        let (data, _) = try await session.data(from: URL(string: "https://127.0.0.1:18443/fixture/commands")!)
        if try fixtureRecordsMatch(data, expected) { recorded = true; break }
        try await Task.sleep(nanoseconds: 500_000_000)
      }
      XCTAssertTrue(recorded, "Widget intent did not reach the pinned no-hardware fixture")
      // Receipt precedes WidgetKit finishing its intent animation and restoring
      // interaction. Let that system transaction settle before the next tap.
      try await Task.sleep(nanoseconds: 8_000_000_000)
    }
    var expected = baseline + [["type": "power", "action": "lock"]]
    try await waitForRecords(expected)
    let actions: [(String, [String: Any])] = [
      ("Sleep Mac", ["type": "power", "action": "sleep"]),
      ("Start Codex five-hour countdown", ["fixture_trigger": "codex"]),
      ("Start Antigravity five-hour countdown", ["fixture_trigger": "antigravity"]),
    ]
    for (label, record) in actions {
      let button = home.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      button.tap()
      expected.append(record)
      try await waitForRecords(expected)
    }
  }
  @MainActor func testWidgetGalleryRegistration() throws {
    #if !targetEnvironment(simulator)
    throw XCTSkip("Widget checks are simulator-only")
    #endif
    continueAfterFailure = false
    XCUIApplication().launch()
    XCUIDevice.shared.press(.home)
    let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 2)
    let edit = home.buttons["Edit"]
    XCTAssertTrue(edit.waitForExistence(timeout: 5))
    edit.tap()
    let addWidget = home.buttons["Add Widget"]
    XCTAssertTrue(addWidget.waitForExistence(timeout: 5))
    addWidget.tap()
    let macRC = home.cells["macRC"]
    XCTAssertTrue(macRC.waitForExistence(timeout: 5))
    macRC.tap()
    XCTAssertTrue(home.staticTexts["Mac & AI Quotas"].waitForExistence(timeout: 10))
    let preview = XCTAttachment(screenshot: home.screenshot())
    preview.name = "macRC Home Screen widget gallery"
    preview.lifetime = .keepAlways
    add(preview)
    let installWidget = home.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "Add Widget")).firstMatch
    XCTAssertTrue(installWidget.waitForExistence(timeout: 5))
    installWidget.tap()
    let done = home.buttons["Done"]
    XCTAssertTrue(done.waitForExistence(timeout: 10))
    done.tap()
    let widget = home.icons.matching(NSPredicate(format: "identifier == %@ AND value == %@", "macRC", "Widget")).firstMatch
    XCTAssertTrue(widget.waitForExistence(timeout: 5))
    for provider in ["Codex", "Antigravity"] {
      XCTAssertTrue(widget.otherElements[provider].exists, "Installed widget must render its \(provider) quota ring")
    }
    let installed = XCTAttachment(screenshot: home.screenshot())
    installed.name = "macRC installed Home Screen widget"
    installed.lifetime = .keepAlways
    add(installed)
  }
  @MainActor func testReservePairDashboardNavigationAndPersistence() throws {
    #if !targetEnvironment(simulator)
    throw XCTSkip("Fixture UI checks are simulator-only")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.textFields["pair.primary"].waitForExistence(timeout: 10), "Use a fresh unpaired test simulator")
    let certificate = Bundle(for: Self.self).url(forResource: "mac-cert", withExtension: "pem")!
    let pem = try String(contentsOf: certificate)
    let der = Data(base64Encoded: pem.replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "").replacingOccurrences(of: "-----END CERTIFICATE-----", with: "").filter { !$0.isWhitespace })!
    let certificatePin = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    let suppliedPin = Bundle(for: Self.self).object(forInfoDictionaryKey: "MACRCFixturePin") as? String ?? ""
    let pin = suppliedPin.isEmpty ? certificatePin : suppliedPin
    XCTAssertNotNil(pin.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
    func fill(_ field: XCUIElement, _ value: String) {
      field.tap()
      if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
        // Let each edit settle; rapid repeated deletion can outrun Simulator input.
        for _ in current { field.typeText(XCUIKeyboardKey.delete.rawValue) }
      }
      field.typeText(value)
    }
    // The fixture binds only 127.0.0.1. Pairing and the relaunched client must
    // recover from the unreachable primary through the configured reserve.
    fill(app.textFields["pair.primary"], "127.0.0.2")
    fill(app.textFields["pair.reserve"], "127.0.0.1")
    app.buttons["Advanced"].tap()
    fill(app.textFields["pair.port"], "18443")
    XCTAssertEqual(app.textFields["pair.port"].value as? String, "18443", "Port must support clearing and replacing all digits")
    app.swipeUp()
    app.buttons["Pair with Mac"].tap()
    let confirm = app.buttons["Codes match"]
    XCTAssertTrue(confirm.waitForExistence(timeout: 12))
    XCTAssertFalse(app.staticTexts["macRC Fixture Mac"].exists, "Pairing must wait for phone confirmation")
    if !confirm.isHittable { app.swipeUp() }
    confirm.tap()
    XCTAssertTrue(app.staticTexts["macRC Fixture Mac"].waitForExistence(timeout: 20), "Pairing must reach only the fixture: " + app.debugDescription)
    XCTAssertTrue(app.staticTexts["Ready (Unlocked)"].exists)
    app.tabBars.buttons["Connection"].tap()
    if !app.textFields["pair.port"].exists { app.buttons["Advanced"].tap() }
    app.swipeUp()
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "pair.fingerprint").firstMatch.value as? String, pin)
    app.tabBars.buttons["Dashboard"].tap()

    app.buttons["dashboard.processes"].tap()
    XCTAssertTrue(app.navigationBars["Processes"].waitForExistence(timeout: 5))
    let processList = app.collectionViews.firstMatch
    XCTAssertTrue(processList.cells.containing(.staticText, identifier: "Fixture Editor").firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(processList.cells.firstMatch.staticTexts["Fixture Editor"].exists)
    app.segmentedControls.buttons["Memory"].tap()
    XCTAssertTrue(processList.cells.firstMatch.staticTexts["Fixture Browser"].exists, "Memory sort must reorder processes")
    let search = app.searchFields.firstMatch
    if !search.isHittable { app.swipeDown() }
    search.tap()
    search.typeText("Daemon")
    XCTAssertTrue(processList.cells.staticTexts["Fixture Daemon"].exists)
    XCTAssertFalse(processList.cells.staticTexts["Fixture Browser"].exists)
    // Active system search temporarily replaces the navigation toolbar.
    if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
    else if app.buttons["close"].exists { app.buttons["close"].tap() }
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
    app.buttons["Done"].tap()
    app.swipeUp()
    XCTAssertTrue(app.staticTexts["AI QUOTA CENTER"].waitForExistence(timeout: 5))
    app.tabBars.buttons["Trackpad"].tap()
    XCTAssertTrue(app.staticTexts["One finger to move\nTwo fingers to scroll"].waitForExistence(timeout: 5))
    let keyboardButton = app.buttons["trackpad.keyboard"]
    let keyboard = app.keyboards.firstMatch
    keyboardButton.tap()
    XCTAssertTrue(keyboard.waitForExistence(timeout: 6))
    XCTAssertEqual(keyboardButton.label, "Hide keyboard")
    XCTAssertTrue(keyboardButton.isHittable)
    keyboardButton.tap()
    let gone = NSPredicate(format: "exists == false")
    wait(for: [expectation(for: gone, evaluatedWith: keyboard)], timeout: 6)
    XCTAssertEqual(keyboardButton.label, "Keyboard")
    // No text is typed through the forwarding field or sent to the host.
    app.terminate()
    app.launch()
    XCTAssertTrue(app.tabBars.buttons["Dashboard"].waitForExistence(timeout: 15), "Pairing credentials must survive app relaunch")
    XCTAssertTrue(app.staticTexts["macRC Fixture Mac"].waitForExistence(timeout: 15))
  }
}
