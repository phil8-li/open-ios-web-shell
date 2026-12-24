// NOTE: Written without Xcode or an iOS Simulator on the development machine.
// This UI test file has NOT been compiled or executed locally; CI on macos-15
// (`simulator` job in .github/workflows/test.yml) compiles and runs it.
import XCTest

@MainActor
final class DemoUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private func launchDemo(extraArguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = extraArguments
    app.launch()
    return app
  }

  private func clearAndType(_ text: String, into element: XCUIElement) {
    element.tap()
    if let existing = element.value as? String, !existing.isEmpty {
      let selectAll = XCUIApplication().menuItems["Select All"]
      element.doubleTap()
      if selectAll.waitForExistence(timeout: 1) {
        selectAll.tap()
        element.typeText(XCUIKeyboardKey.delete.rawValue)
      }
    }
    element.typeText(text)
  }

  /// 1. All five native destinations open and render their headings.
  func testFiveTabsOpen() throws {
    let app = launchDemo()
    let tabs: [(name: String, heading: String)] = [
      ("Home", "Field notes"),
      ("Guide", "Navigation checks"),
      ("Notes", "Draft editor"),
      ("Tasks", "Verification checklist"),
      ("Settings", "Bridge & chrome diagnostics"),
    ]
    for tab in tabs {
      let button = app.tabBars.buttons[tab.name]
      XCTAssertTrue(button.waitForExistence(timeout: 10), "Missing tab \(tab.name)")
      button.tap()
      let heading = app.staticTexts[tab.heading]
      XCTAssertTrue(heading.waitForExistence(timeout: 10), "Missing heading \(tab.heading) on \(tab.name)")
    }
  }

  /// 2. Typed text in Notes survives switching across other tabs and returning.
  func testTextSurvivesTabChange() throws {
    let app = launchDemo()
    app.tabBars.buttons["Notes"].tap()
    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 10))

    let marker = "tab-change-\(Int(Date().timeIntervalSince1970))"
    clearAndType(marker, into: editor)

    app.tabBars.buttons["Guide"].tap()
    XCTAssertTrue(app.staticTexts["Navigation checks"].waitForExistence(timeout: 10))
    app.tabBars.buttons["Tasks"].tap()
    XCTAssertTrue(app.staticTexts["Verification checklist"].waitForExistence(timeout: 10))
    app.tabBars.buttons["Notes"].tap()

    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let value = (editor.value as? String) ?? ""
    XCTAssertTrue(value.contains(marker), "Expected Notes editor to keep '\(marker)', got '\(value)'")
  }

  /// 3. Typed text in Notes survives sending the app to Home and returning.
  func testTextSurvivesHomeAndReturn() throws {
    let app = launchDemo()
    app.tabBars.buttons["Notes"].tap()
    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 10))

    let marker = "home-return-\(Int(Date().timeIntervalSince1970))"
    clearAndType(marker, into: editor)

    let savedStatus = app.staticTexts["Saved on this iPhone"]
    _ = savedStatus.waitForExistence(timeout: 5)

    XCUIDevice.shared.press(.home)
    sleep(1)
    app.activate()

    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    let value = (editor.value as? String) ?? ""
    XCTAssertTrue(value.contains(marker), "Expected Notes editor to keep '\(marker)' after Home, got '\(value)'")
  }

  /// 4. Edge-swipe back pops one page; a cancelled left-edge swipe keeps the current page.
  func testEdgeSwipeBackAndCancelledSwipe() throws {
    let app = launchDemo()
    let link = app.links["Open Guide in this tab"]
    XCTAssertTrue(link.waitForExistence(timeout: 10))
    link.tap()
    XCTAssertTrue(app.staticTexts["Navigation checks"].waitForExistence(timeout: 10))

    // Short left-edge drag then release back near the edge (cancelled swipe).
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
    let partial = app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: partial)
    XCTAssertTrue(app.staticTexts["Navigation checks"].waitForExistence(timeout: 5))

    // Full left-edge swipe across the screen returns to Home.
    let across = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: across)
    XCTAssertTrue(app.staticTexts["Field notes"].waitForExistence(timeout: 10))
  }

  /// 5. Rotating portrait -> landscape -> portrait with the software keyboard open keeps typed text.
  func testRotationWithKeyboardOpen() throws {
    let app = launchDemo()
    defer { XCUIDevice.shared.orientation = .portrait }

    app.tabBars.buttons["Notes"].tap()
    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 10))

    let marker = "rotate-\(Int(Date().timeIntervalSince1970))"
    clearAndType(marker, into: editor)
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))

    XCUIDevice.shared.orientation = .landscapeLeft
    sleep(1)
    XCUIDevice.shared.orientation = .portrait
    sleep(1)

    XCTAssertTrue(editor.exists)
    let value = (editor.value as? String) ?? ""
    XCTAssertTrue(value.contains(marker), "Expected Notes editor to keep '\(marker)' across rotation, got '\(value)'")
  }

  /// 6. Automated accessibility audit on iOS 17+, and Retry button shown when the server is unreachable.
  func testAccessibilityAuditAndRetryWithServerOff() throws {
    let app = launchDemo()
    XCTAssertTrue(app.staticTexts["Field notes"].waitForExistence(timeout: 10))
    if #available(iOS 17.0, *) {
      try app.performAccessibilityAudit()
      app.tabBars.buttons["Notes"].tap()
      XCTAssertTrue(app.staticTexts["Draft editor"].waitForExistence(timeout: 10))
      try app.performAccessibilityAudit()
    }
    app.terminate()

    // Launch against a closed loopback port so the initial load fails and Retry appears.
    let offline = launchDemo(extraArguments: ["-DemoOrigin", "http://127.0.0.1:1"])
    let retry = offline.buttons["Retry"]
    let unavailable = offline.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Retry'")).firstMatch
    XCTAssertTrue(
      retry.waitForExistence(timeout: 15) || unavailable.waitForExistence(timeout: 5),
      "Expected Retry button when local server is off"
    )
  }
}
