// These tests need Xcode and an iOS Simulator. The job `simulator` in .github/workflows/test.yml runs
// them. A simulator is not an iPhone: docs/COMPATIBILITY.md says what ran where.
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

  /// Opens Notes and removes the draft that an earlier test left, so the editor is empty.
  private func openEmptyNotes(_ app: XCUIApplication) -> XCUIElement {
    app.tabBars.buttons["Notes"].tap()
    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 30))
    // The page has loaded its draft when it says one of these.
    let ready = NSPredicate(
      format: "label == %@ OR label == %@", "Drafts save automatically on this iPhone",
      "Restored saved draft from this iPhone (not sent)")
    XCTAssertTrue(app.staticTexts.matching(ready).firstMatch.waitForExistence(timeout: 30))
    app.buttons["Clear draft"].tap()
    XCTAssertTrue(app.staticTexts["Cleared saved draft"].waitForExistence(timeout: 30))
    return editor
  }

  private func type(_ text: String, into editor: XCUIElement) {
    editor.tap()
    editor.typeText(text)
    waitFor("value == '\(text)'", editor)
  }

  private func waitFor(_ condition: String, _ element: XCUIElement) {
    wait(
      for: [expectation(for: NSPredicate(format: condition), evaluatedWith: element)], timeout: 30)
  }

  /// The keyboard covers the tab bar, so a user closes it before the next tab.
  private func closeKeyboard(_ app: XCUIApplication) {
    app.buttons["Done"].firstMatch.tap()
    waitFor("exists == false", app.keyboards.firstMatch)
  }

  private func openGuideFromHome(_ app: XCUIApplication, link name: String = "Open Guide in this tab") {
    let link = app.links[name]
    XCTAssertTrue(link.waitForExistence(timeout: 30))
    link.tap()
    XCTAssertTrue(app.staticTexts["Navigation checks"].waitForExistence(timeout: 30))
  }

  /// Presses at the left edge, drags to `end` (a part of the width) and lets go after a rest, so that
  /// only the distance decides and not the speed.
  private func swipeFromLeftEdge(
    _ app: XCUIApplication, start: Double = 0, to end: Double,
    velocity: XCUIGestureVelocity = .default, hold: TimeInterval = 0.3
  ) {
    app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.6)).press(
      forDuration: 0.1,
      thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.6)),
      withVelocity: velocity, thenHoldForDuration: hold)
  }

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
      XCTAssertTrue(button.waitForExistence(timeout: 30), "Missing tab \(tab.name)")
      button.tap()
      let heading = app.staticTexts[tab.heading]
      XCTAssertTrue(
        heading.waitForExistence(timeout: 30), "Missing heading \(tab.heading) on \(tab.name)")
    }
  }

  /// The title bar and the tab bar lie outside of the web view, so the page must not make room for
  /// them again.
  func testThePageStartsRightBelowTheTitleBar() throws {
    let app = launchDemo()
    XCTAssertTrue(app.staticTexts["Chrome: native confirmed"].waitForExistence(timeout: 30))
    let top = app.webViews.firstMatch.frame.minY
    XCTAssertEqual(app.navigationBars.firstMatch.frame.maxY, top, accuracy: 1)
    let brand = app.staticTexts["Field Workspace · Home"].frame.minY
    XCTAssertLessThan(brand - top, 30, "An empty band above the page")
    let heard = NSPredicate(format: "label CONTAINS 'ACCEPT viewport'")
    XCTAssertTrue(app.staticTexts.matching(heard).firstMatch.exists, "The page knows its safe area")
    XCTAssertTrue(app.staticTexts["0/0/0/0px"].exists, "Nothing covers the web view")
  }

  func testTextSurvivesTabChange() throws {
    let app = launchDemo()
    let editor = openEmptyNotes(app)
    let marker = "tab-change-\(Int(Date().timeIntervalSince1970))"
    type(marker, into: editor)
    closeKeyboard(app)

    app.tabBars.buttons["Guide"].tap()
    XCTAssertTrue(app.staticTexts["Navigation checks"].waitForExistence(timeout: 30))
    app.tabBars.buttons["Tasks"].tap()
    XCTAssertTrue(app.staticTexts["Verification checklist"].waitForExistence(timeout: 30))
    app.tabBars.buttons["Notes"].tap()

    XCTAssertTrue(editor.waitForExistence(timeout: 30))
    XCTAssertEqual(editor.value as? String, marker)
  }

  func testTextSurvivesHomeAndReturn() throws {
    let app = launchDemo()
    let editor = openEmptyNotes(app)
    let marker = "home-return-\(Int(Date().timeIntervalSince1970))"
    type(marker, into: editor)
    XCTAssertTrue(app.staticTexts["Saved on this iPhone"].waitForExistence(timeout: 30))

    XCUIDevice.shared.press(.home)
    sleep(1)
    app.activate()

    XCTAssertTrue(editor.waitForExistence(timeout: 30))
    XCTAssertEqual(editor.value as? String, marker)
  }

  func testASavedDraftReturnsAfterTheAppEnds() throws {
    let app = launchDemo()
    let marker = "restart-\(Int(Date().timeIntervalSince1970))"
    type(marker, into: openEmptyNotes(app))
    XCTAssertTrue(app.staticTexts["Saved on this iPhone"].waitForExistence(timeout: 30))
    app.terminate()

    let again = launchDemo()
    again.tabBars.buttons["Notes"].tap()
    XCTAssertTrue(
      again.staticTexts["Restored saved draft from this iPhone (not sent)"]
        .waitForExistence(timeout: 30))
    XCTAssertEqual(again.textViews.firstMatch.value as? String, marker)
  }

  func testBackButtonReturnsToThePageWithItsBridge() throws {
    let app = launchDemo()
    openGuideFromHome(app)
    let back = app.navigationBars.buttons["Back"]
    XCTAssertTrue(back.isEnabled)
    back.tap()
    XCTAssertTrue(app.staticTexts["Field notes"].waitForExistence(timeout: 30))
    XCTAssertTrue(
      app.staticTexts["Chrome: native confirmed"].waitForExistence(timeout: 30),
      "The app still answers the page that Back brought back")
    XCTAssertFalse(back.isEnabled)
  }

  /// The page has text that no draft keeps, so a page that was loaded again would show it.
  func testACancelledSwipeKeepsThePageAndItsText() throws {
    let app = launchDemo()
    openGuideFromHome(app)
    let editor = app.textViews.firstMatch
    let marker = "swipe-\(Int(Date().timeIntervalSince1970))"
    type(marker, into: editor)
    closeKeyboard(app)

    swipeFromLeftEdge(app, to: 0.2, velocity: .slow)
    XCTAssertTrue(app.staticTexts["Navigation checks"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Field notes"].exists, "A short swipe ends on the same page")
    XCTAssertEqual(editor.value as? String, marker)

    // The app still answers, and the gesture that was cancelled does not block the next way back.
    let back = app.navigationBars.buttons["Back"]
    waitFor("isEnabled == true", back)
    back.tap()
    XCTAssertTrue(app.staticTexts["Field notes"].waitForExistence(timeout: 30))
    XCTAssertTrue(app.staticTexts["Chrome: native confirmed"].waitForExistence(timeout: 30))
  }

  func testAFullSwipeGoesBack() throws {
    let app = launchDemo()
    openGuideFromHome(app)
    swipeFromLeftEdge(app, to: 0.9)
    guard !app.staticTexts["Field notes"].waitForExistence(timeout: 30) else { return }
    // A simulator in which the script cannot swipe back in a web view without the shell says nothing
    // about the shell. Only a phone can show it then.
    guard swipesBackWithoutShell() else {
      throw XCTSkip("This simulator cancels the same swipe in a WKWebView without the shell")
    }
    XCTFail("The swipe goes back without the shell, but not with it. \(whatSwipesWork())")
  }

  /// Three tries in WebKit's own view, one of them without a rest at the end.
  private func swipesBackWithoutShell() -> Bool {
    let swipes: [(velocity: XCUIGestureVelocity, hold: TimeInterval)] = [
      (.default, 0.3), (.default, 0.3), (.fast, 0),
    ]
    for swipe in swipes {
      let app = launchDemo(extraArguments: ["-PlainWebView", "full"])
      openGuideFromHome(app, link: "Guide")
      swipeFromLeftEdge(app, to: 0.9, velocity: swipe.velocity, hold: swipe.hold)
      let isBack = app.staticTexts["Field notes"].waitForExistence(timeout: 5)
      print("SWIPE without the shell: \(isBack ? "back" : "cancelled")")
      if isBack { return true }
    }
    return false
  }

  /// Runs only after a failure. It changes one thing at a time to find who cancels the gesture: the
  /// script, UIKit's bars, UIKit's own pop gestures, or the messages of the shell.
  private func whatSwipesWork() -> String {
    let places: [(name: String, arguments: [String])] = [
      ("WebKit alone", ["-PlainWebView", "full"]), ("WebKit between bars", ["-PlainWebView", "bars"]),
      ("shell", []), ("shell without pop gestures", ["-NoPopGestures"]),
      ("shell without bridge", ["-NoBridge"]),
    ]
    let swipes: [(name: String, velocity: XCUIGestureVelocity, hold: TimeInterval)] = [
      ("rest at the end", .default, 0.3), ("fast, no rest", .fast, 0),
    ]
    var lines: [String] = []
    for place in places {
      for swipe in swipes {
        let app = launchDemo(extraArguments: place.arguments)
        // Without the bridge, the page has its own tab bar, and it covers the lower links.
        let hasBridge = !place.arguments.contains { ["-PlainWebView", "-NoBridge"].contains($0) }
        openGuideFromHome(app, link: hasBridge ? "Open Guide in this tab" : "Guide")
        swipeFromLeftEdge(app, to: 0.9, velocity: swipe.velocity, hold: swipe.hold)
        let isBack = app.staticTexts["Field notes"].waitForExistence(timeout: 5)
        lines.append("\(place.name), \(swipe.name): \(isBack ? "back" : "cancelled")")
        print("SWIPE \(lines[lines.count - 1])")
      }
    }
    return lines.joined(separator: "; ")
  }

  func testRotationWithKeyboardOpen() throws {
    let app = launchDemo()
    defer { XCUIDevice.shared.orientation = .portrait }
    let editor = openEmptyNotes(app)
    let marker = "rotate-\(Int(Date().timeIntervalSince1970))"
    type(marker, into: editor)
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))

    XCUIDevice.shared.orientation = .landscapeLeft
    sleep(1)
    XCUIDevice.shared.orientation = .portrait
    sleep(1)

    XCTAssertTrue(editor.exists)
    XCTAssertEqual(editor.value as? String, marker)
    XCTAssertTrue(app.staticTexts["Saved on this iPhone"].waitForExistence(timeout: 30))
  }

  /// Home shows how much of the page the keyboard covers, as the app reported it.
  func testThePageHearsOfTheKeyboard() throws {
    let app = launchDemo()
    XCTAssertTrue(app.staticTexts["Chrome: native confirmed"].waitForExistence(timeout: 30))
    let covered = app.staticTexts.matching(
      NSPredicate(format: "label CONTAINS 'ACCEPT viewport kb=' AND NOT (label CONTAINS 'kb=0px')")
    ).firstMatch
    XCTAssertTrue(app.staticTexts["0px"].exists)
    XCTAssertFalse(covered.exists, "The keyboard is not open yet")

    app.textViews.firstMatch.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 30))
    XCTAssertTrue(covered.waitForExistence(timeout: 30), "The page does not know of the keyboard")
    XCTAssertFalse(app.staticTexts["0px"].exists)

    closeKeyboard(app)
    XCTAssertTrue(app.staticTexts["0px"].waitForExistence(timeout: 30), "The page still makes room for a keyboard")
  }

  /// Looks at each page and lists every problem, so one run shows them all.
  func testAccessibilityAudit() throws {
    guard #available(iOS 17.0, *) else { throw XCTSkip("The audit needs iOS 17") }
    let app = launchDemo()
    XCTAssertTrue(app.staticTexts["Chrome: native confirmed"].waitForExistence(timeout: 30))
    var problems: [String] = []
    for name in ["Home", "Guide", "Notes", "Tasks", "Settings"] {
      app.tabBars.buttons[name].tap()
      XCTAssertTrue(
        app.staticTexts["Field Workspace · \(name)"].waitForExistence(timeout: 30), name)
      problems += smallControls(app).map { "\(name): \($0)" }
      // On a slow machine Apple's audit can stop because it had no time. That says nothing about the page, so it
      // gets one more try, and the log says so. A problem that it found is never tried again.
      for isLastTry in [false, true] {
        var found: [String] = []
        do {
          try app.performAccessibilityAudit { issue in
            // The audit can name an element that the test does not find again.
            let element = issue.element.flatMap { $0.exists ? $0 : nil }
            let line = "\(name): \(issue.compactDescription) '\(element?.label ?? "not found")' "
              + "\(element?.frame ?? .null) \(issue.detailedDescription)"
            print("AUDIT \(line)")
            found.append(line)
            return true
          }
        } catch let error where !isLastTry && found.isEmpty {
          print("AUDIT \(name): it did not end, so once more. \(error)")
          continue
        }
        problems += found
        break
      }
    }
    XCTAssertEqual(problems, [], "\(problems.count) problems")
  }

  /// The audit accepts less than the 44 points of Apple's guidelines. Links are missing here: WebKit
  /// gives only the line of text as the frame of a link, without the padding that also takes the tap.
  private func smallControls(_ app: XCUIApplication) -> [String] {
    let page = app.webViews.firstMatch
    return [page.buttons, page.switches].flatMap(\.allElementsBoundByIndex)
      .filter { !$0.frame.isEmpty && ($0.frame.height < 44 || $0.frame.width < 44) }
      .map { "smaller than 44 points: '\($0.label)' \($0.frame)" }
  }

  /// A closed port in place of the server.
  func testRetryAppearsWithServerOff() throws {
    let app = launchDemo(extraArguments: ["-DemoOrigin", "http://127.0.0.1:1"])
    let retry = app.buttons["Page unavailable. Retry"]
    XCTAssertTrue(retry.waitForExistence(timeout: 20))
    XCTAssertGreaterThanOrEqual(retry.frame.height, 44)
  }
}
