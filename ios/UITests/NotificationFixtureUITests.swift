import XCTest

// Opt-in: run only after fixture pairing, with the fake host's 20-second window.
final class NotificationFixtureUITests: XCTestCase {
  @MainActor func testResetNotificationDelivery() async throws {
    #if !targetEnvironment(simulator)
    throw XCTSkip("Notification fixture is simulator-only")
    #endif
    guard Bundle(for: Self.self).object(forInfoDictionaryKey: "MACRCNotificationFixture") as? String == "1" else {
      throw XCTSkip("Enable only for the short-window loopback fixture")
    }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["macRC Fixture Mac"].waitForExistence(timeout: 15))
    app.tabBars.buttons["Connection"].tap()
    XCTAssertEqual(app.textFields["pair.primary"].value as? String, "127.0.0.2")
    XCTAssertEqual(app.textFields["pair.reserve"].value as? String, "127.0.0.1")
    if !app.textFields["pair.port"].exists { app.buttons["Advanced"].tap() }
    XCTAssertEqual(app.textFields["pair.port"].value as? String, "18443")
    let pin = Bundle(for: Self.self).object(forInfoDictionaryKey: "MACRCFixturePin") as? String ?? ""
    XCTAssertNotNil(pin.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
    app.swipeUp()
    XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "pair.fingerprint").firstMatch.value as? String, pin)
    app.tabBars.buttons["Dashboard"].tap()
    let enable = app.buttons["Enable quota reset notifications"]
    for _ in 0..<8 { if enable.isHittable { break }; app.swipeUp() }
    XCTAssertTrue(enable.isHittable)
    enable.tap()
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let allow = springboard.buttons["Allow"]
    if allow.waitForExistence(timeout: 5) { allow.tap() }
    let trigger = app.buttons["quota.start.codex"]
    for _ in 0..<8 { if trigger.isHittable { break }; app.swipeDown() }
    XCTAssertTrue(trigger.isHittable)
    trigger.tap() // Endpoint/port and ephemeral pin verified before any trigger.
    XCTAssertTrue(app.staticTexts["Estimated countdown"].firstMatch.waitForExistence(timeout: 8))
    try await Task.sleep(nanoseconds: 2_000_000_000)
    XCUIDevice.shared.press(.home)
    let notification = springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "Codex window reset")).firstMatch
    XCTAssertTrue(notification.waitForExistence(timeout: 30), "Expected the fixture countdown's actual iOS notification")
    let screenshot = XCTAttachment(screenshot: springboard.screenshot())
    screenshot.name = "macRC fixture quota notification"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }
}
