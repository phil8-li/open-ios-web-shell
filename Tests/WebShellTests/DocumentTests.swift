import Foundation
import XCTest

@testable import WebShell

/// Which document is on screen, what text it may hold and when it may go. No WebKit: the tests play
/// the part of the web view.
final class DocumentTests: XCTestCase {
  private let ids = ["home", "guide", "notes"]
  private let capabilities = [
    "navigation", "menu", "action", "haptics", "viewport", "chrome", "lifecycle",
  ]

  private func shell(_ mode: ShellMode = .perTab) throws -> ShellCoordinator {
    let config = try ShellConfig(
      origin: "https://example.org",
      destinations: ids.map { Destination(id: $0, title: $0, path: "/\($0)") })
    return ShellCoordinator(config: config, mode: mode, capabilities: capabilities)
  }

  private func url(_ path: String) -> URL { URL(string: "https://example.org\(path)")! }

  private var frame: BridgeFrameInfo {
    BridgeFrameInfo(
      isMainFrame: true, requestURL: url("/"),
      securityOrigin: WebOrigin("https://example.org", debug: false))
  }

  /// Loads and connects one document.
  private func load(
    _ epoch: String, _ path: String? = nil, _ kind: ShellTransitionKind = .link,
    in shell: inout ShellCoordinator, id: String = "home", connects: Bool = true
  ) throws {
    let target = url(path ?? "/\(epoch)")
    let transition = try XCTUnwrap(
      shell.begin(destinationID: id, url: target, kind: kind, epoch: epoch))
    XCTAssertEqual(shell.markReady(transitionID: transition.id, epoch: epoch), .applied)
    XCTAssertEqual(shell.commit(transitionID: transition.id, epoch: epoch), .applied)
    if connects { XCTAssertTrue(send("handshake", epoch, in: &shell, id: id)) }
  }

  /// `true` when the session took the message.
  private func send(
    _ type: String, _ epoch: String, in shell: inout ShellCoordinator, id: String = "home",
    fields: [String: Any] = [:]
  ) -> Bool {
    var body: [String: Any] = ["version": 2, "epoch": epoch, "type": type]
    if type == "handshake" { body["supportedVersions"] = [1, 2] }
    body.merge(fields) { $1 }
    if case .accepted = shell.receive(body, frame: frame, from: id) { return true }
    return false
  }

  // MARK: Identity

  func testBackGivesTheDocumentItsOwnSession() throws {
    for mode in [ShellMode.perTab, .sharedWebView] {
      var shell = try shell(mode)
      try load("a", "/home", .initial, in: &shell)
      XCTAssertTrue(send("menu", "a", in: &shell, fields: ["seq": 5]))
      XCTAssertNotNil(shell.chromePayload(for: "home", status: .confirmed))
      let before = try XCTUnwrap(shell.session(for: "home"))
      try load("b", in: &shell)
      XCTAssertFalse(send("menu", "a", in: &shell, fields: ["seq": 6]), "The user left it")

      try load("fresh", "/home", .back, in: &shell, connects: false)
      XCTAssertTrue(shell.documentReported(.back(epoch: "a"), for: "home"))
      let after = try XCTUnwrap(shell.session(for: "home"))
      XCTAssertEqual(after.epoch, "a")
      XCTAssertEqual(after.lastSequence, 5)
      XCTAssertEqual(after.outboundSequence, before.outboundSequence)
      XCTAssertEqual(after.negotiatedVersion, .v2)
      XCTAssertFalse(after.chromeTakeoverConfirmed, "Native confirms again")
      XCTAssertNotNil(shell.chromePayload(for: "home", status: .confirmed))
      XCTAssertFalse(send("menu", "a", in: &shell, fields: ["seq": 5]))
      XCTAssertTrue(send("menu", "a", in: &shell, fields: ["seq": 6]))
      XCTAssertFalse(send("menu", "b", in: &shell, fields: ["seq": 7]))
      XCTAssertFalse(send("menu", "fresh", in: &shell, fields: ["seq": 7]))
      XCTAssertEqual(shell.metrics.resumedDocuments, 1)
      // Each document comes back at most once for each time the user left it.
      XCTAssertFalse(shell.documentReported(.back(epoch: "a"), for: "home"))
      XCTAssertEqual(shell.metrics.resumedDocuments, 1)
    }
  }

  func testAReportBeforeTheCommitWaitsForIt() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    try load("b", in: &shell)
    let back = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/home"), kind: .back, epoch: "fresh"))
    XCTAssertFalse(shell.documentReported(.back(epoch: "a"), for: "home"))
    XCTAssertEqual(shell.session(for: "home")?.epoch, "b")
    _ = shell.markReady(transitionID: back.id, epoch: "fresh")
    XCTAssertEqual(shell.commit(transitionID: back.id, epoch: "fresh"), .applied)
    XCTAssertEqual(shell.session(for: "home")?.epoch, "a")
  }

  /// A page can hold the scripts of the next one and report under its name. The history knows better.
  func testAReportUnderTheNameOfAnotherPageIsAboutThePageOnScreen() throws {
    for mode in [ShellMode.perTab, .sharedWebView] {
      for hasText in [false, true] {
        for isEarly in [false, true] {
          let name = "\(mode), text \(hasText), early \(isEarly)"
          var shell = try shell(mode)
          try load("b", "/home", .initial, in: &shell)
          _ = shell.documentReported(.edited(epoch: "b"), for: "home")
          let before = shell.textState(for: "home")
          let report = DocumentReport.back(epoch: "b", hasText: hasText)
          let naming = { (epoch: String, shown: String) in epoch == "b" ? shown : epoch }
          let back = try XCTUnwrap(
            shell.begin(destinationID: "home", url: url("/home/a"), kind: .back, epoch: "fresh"))
          if isEarly {
            XCTAssertFalse(shell.documentReported(report, for: "home", naming: naming), name)
            XCTAssertEqual(shell.session(for: "home")?.epoch, "b", name)
          }
          _ = shell.markReady(transitionID: back.id, epoch: "fresh")
          shell.nameReturningDocument(for: "home", naming)
          XCTAssertEqual(shell.commit(transitionID: back.id, epoch: "fresh"), .applied, name)
          if !isEarly {
            XCTAssertFalse(shell.documentReported(report, for: "home", naming: naming), name)
          }
          XCTAssertEqual(shell.session(for: "home")?.epoch, "fresh", name)
          XCTAssertEqual(shell.textState(for: "home"), hasText ? .edited : nil, name)
          XCTAssertEqual(shell.metrics.resumedDocuments, 0, name)
          _ = shell.documentReported(.edited(epoch: "b"), for: "home", naming: naming)
          XCTAssertEqual(shell.textState(for: "home"), .edited, name)

          // Forward: the page that owns the name returns with its session and its text.
          try load("forward", "/home", .back, in: &shell, connects: false)
          XCTAssertTrue(shell.documentReported(.back(epoch: "b", hasText: true), for: "home"), name)
          XCTAssertEqual(shell.session(for: "home")?.epoch, "b", name)
          XCTAssertEqual(shell.textState(for: "home"), before, name)
        }
      }
    }
  }

  /// The page on screen is leaving, so an early report under its name can only be about another one.
  func testAnEarlyReportNeverBringsBackThePageThatTheUserLeft() throws {
    var shell = try shell()
    try load("b", "/home", .initial, in: &shell)
    let back = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/home/a"), kind: .back, epoch: "fresh"))
    XCTAssertFalse(shell.documentReported(.back(epoch: "b"), for: "home"))
    _ = shell.markReady(transitionID: back.id, epoch: "fresh")
    XCTAssertEqual(shell.commit(transitionID: back.id, epoch: "fresh"), .applied)
    XCTAssertEqual(shell.session(for: "home")?.epoch, "fresh")
    XCTAssertTrue(shell.isEpochInUse("b", for: "home"))
  }

  func testOnlyADocumentThatThisWebViewSuspendedCanResume() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    try load("g", "/guide", .tabSwitch, in: &shell, id: "guide")
    try load("b", in: &shell)
    var copy = shell
    for epoch in ["", "unknown", "g"] {
      XCTAssertFalse(copy.documentReported(.back(epoch: epoch), for: "home"))
      XCTAssertEqual(copy, shell)
    }
    // A late report must not give the page of a later link an old session.
    try load("fresh", "/home", .back, in: &shell, connects: false)
    try load("c", in: &shell)
    copy = shell
    XCTAssertFalse(copy.documentReported(.back(epoch: "a"), for: "home"))
    XCTAssertEqual(copy, shell)
    _ = shell.selectDestination("home")
    XCTAssertTrue(send("menu", "c", in: &shell, fields: ["seq": 1]))
  }

  func testLoadsThatEndDocumentsForgetThem() throws {
    let endings: [(String, (inout ShellCoordinator) -> Void)] = [
      ("kill", { $0.handleWebContentProcessTerminated(for: "home") }),
      ("release", {
        try? self.load("g", "/guide", .tabSwitch, in: &$0, id: "guide")
        XCTAssertEqual($0.evictCleanInactive(keeping: 1), ["home"])
      }),
      ("teardown", { $0.teardown() }),
    ]
    for (name, end) in endings {
      var shell = try shell()
      try load("a", "/home", .initial, in: &shell)
      try load("b", in: &shell)
      XCTAssertTrue(shell.isEpochInUse("a", for: "home"), name)
      end(&shell)
      XCTAssertFalse(shell.isEpochInUse("a", for: "home"), name)
      XCTAssertFalse(shell.isEpochInUse("b", for: "home"), name)
    }
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    try load("reloaded", "/home", .reload, in: &shell)
    XCTAssertFalse(shell.isEpochInUse("a", for: "home"), "A reload ends the document")
  }

  func testTheSeventeenthSuspendedDocumentEndsTheOldest() throws {
    var shell = try shell()
    for index in 0...17 { try load("d\(index)", index == 0 ? "/home" : nil, in: &shell) }
    XCTAssertFalse(shell.isEpochInUse("d0", for: "home"))
    for index in 1...17 { XCTAssertTrue(shell.isEpochInUse("d\(index)", for: "home")) }
    XCTAssertNil(
      shell.begin(destinationID: "home", url: url("/x"), kind: .link, epoch: "d3"),
      "An epoch names one document")
    XCTAssertNotNil(shell.begin(destinationID: "home", url: url("/x"), kind: .link, epoch: "d0"))
    // The oldest page still opens with Back. It keeps its epoch and connects again.
    try load("fresh", "/home", .back, in: &shell, connects: false)
    XCTAssertTrue(shell.documentReported(.back(epoch: "d0"), for: "home"))
    XCTAssertEqual(shell.session(for: "home")?.epoch, "d0")
    XCTAssertTrue(send("handshake", "d0", in: &shell))
    XCTAssertTrue(send("menu", "d0", in: &shell, fields: ["seq": 40]))
    XCTAssertFalse(send("menu", "fresh", in: &shell, fields: ["seq": 41]))
  }

  /// The page drops a message whose number is not higher than the last one that it saw.
  func testAForgottenDocumentGetsHigherNumbersAndItsTextCounts() throws {
    for hasText in [false, true] {
      for isEarly in [false, true] {
        var shell = try shell()
        try load("a", "/home", .initial, in: &shell)
        for _ in 1...7 { XCTAssertNotNil(shell.lifecyclePayload(for: "home")) }
        let seen = try XCTUnwrap(shell.session(for: "home")?.outboundSequence)
        try load("b", in: &shell)
        shell.noteHistory([], for: "home")
        XCTAssertFalse(shell.isEpochInUse("a", for: "home"))
        let report = DocumentReport.back(epoch: "a", hasText: hasText)
        let back = try XCTUnwrap(
          shell.begin(destinationID: "home", url: url("/home"), kind: .back, epoch: "fresh"))
        if isEarly { XCTAssertFalse(shell.documentReported(report, for: "home")) }
        _ = shell.markReady(transitionID: back.id, epoch: "fresh")
        XCTAssertEqual(shell.commit(transitionID: back.id, epoch: "fresh"), .applied)
        if !isEarly { XCTAssertTrue(shell.documentReported(report, for: "home")) }
        XCTAssertEqual(shell.session(for: "home")?.epoch, "a")
        XCTAssertTrue(send("handshake", "a", in: &shell))
        let next = try XCTUnwrap(shell.lifecyclePayload(for: "home")?["seq"] as? Int)
        XCTAssertGreaterThan(next, seen)
        XCTAssertEqual(shell.textState(for: "home"), hasText ? .edited : nil)
        try load("g", "/guide", .tabSwitch, in: &shell, id: "guide")
        XCTAssertEqual(shell.evictCleanInactive(keeping: 1), hasText ? [] : ["home"])
      }
    }
  }

  func testOnlyTheDocumentsInTheHistoryAreRemembered() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    for index in 1...40 {
      // Each one replaces the last one, so only the first page can come back.
      try load("r\(index)", in: &shell)
      shell.noteHistory(["a", "r\(index)"], for: "home")
    }
    XCTAssertTrue(shell.isEpochInUse("a", for: "home"))
    XCTAssertFalse(shell.isEpochInUse("r39", for: "home"))
    // The page behind Retry stays, whatever the history says.
    let dead = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/dead"), kind: .link, epoch: "dead"))
    XCTAssertEqual(shell.fail(transitionID: dead.id, epoch: "dead"), .applied)
    shell.noteHistory([], for: "home")
    XCTAssertFalse(shell.isEpochInUse("a", for: "home"))
    XCTAssertEqual(shell.presentDocument(for: "home")?.session.epoch, "r40")
  }

  /// The user typed, and then a link failed. The page still has the text, so its drafts count.
  func testThePageBehindRetryCanStillSaveAndNothingElse() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    let dead = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/dead"), kind: .link, epoch: "dead"))
    XCTAssertEqual(shell.fail(transitionID: dead.id, epoch: "dead"), .applied)
    XCTAssertEqual(shell.presentDocument(for: "home")?.session.epoch, "a")
    XCTAssertFalse(send("menu", "a", in: &shell, fields: ["seq": 1]))
    XCTAssertFalse(shell.canCauseVisibleEffects("home"))
    try load("g", "/guide", .tabSwitch, in: &shell, id: "guide")
    XCTAssertEqual(shell.evictCleanInactive(keeping: 1), [])
    shell.pageDraftChanged(isRemoved: false, for: "home", coversPage: true, epoch: "other")
    XCTAssertEqual(shell.evictCleanInactive(keeping: 1), [])
    shell.pageDraftChanged(isRemoved: false, for: "home", coversPage: true, epoch: "a")
    XCTAssertEqual(shell.evictCleanInactive(keeping: 1), ["home"], "The draft has all its text")

    // After a commit or a kill nobody speaks for that page any more.
    for end in ["commit", "kill"] {
      var shell = try self.shell()
      try load("a", "/home", .initial, in: &shell)
      _ = shell.documentReported(.edited(epoch: "a"), for: "home")
      let dead = try XCTUnwrap(
        shell.begin(destinationID: "home", url: url("/dead"), kind: .link, epoch: "dead"))
      _ = shell.fail(transitionID: dead.id, epoch: "dead")
      if end == "commit" {
        try load("next", "/dead", .recovery, in: &shell)
        XCTAssertEqual(shell.presentDocument(for: "home")?.session.epoch, "next")
      } else {
        shell.handleWebContentProcessTerminated(for: "home")
        XCTAssertNil(shell.presentDocument(for: "home"))
        XCTAssertEqual(shell.recoveryState(for: "home").reason, .unsavedWebContentLost)
      }
      let before = shell
      shell.pageDraftChanged(isRemoved: false, for: "home", coversPage: true, epoch: "a")
      XCTAssertEqual(shell, before, end)
    }
  }

  func testAPageThatBreaksInTheMiddleKeepsItsTextBehindRetry() throws {
    for hasText in [false, true] {
      var shell = try shell()
      try load("a", "/home", .initial, in: &shell)
      if hasText { _ = shell.documentReported(.edited(epoch: "a"), for: "home") }
      shell.documentBroke(for: "home")
      XCTAssertTrue(shell.needsRecovery("home"))
      XCTAssertEqual(shell.presentDocument(for: "home")?.session.epoch, hasText ? "a" : nil)
    }
  }

  func testASharedPageReturnsToTheTabItShowed() throws {
    var shell = try shell(.sharedWebView)
    try load("a", "/home", .initial, in: &shell)
    guard case .postNavigate(let request)? = shell.selectDestination("guide")?.action
    else { return XCTFail("Expected a message") }
    XCTAssertTrue(send("navigated", "a", in: &shell, fields: ["tab": "guide", "seq": request.seq!]))
    try load("b", "/other", in: &shell, id: "guide")
    // The address says home, but the document last showed guide.
    try load("fresh", "/home", .back, in: &shell, id: "guide", connects: false)
    XCTAssertEqual(shell.activeDestinationID, "home")
    XCTAssertTrue(shell.documentReported(.back(epoch: "a"), for: "home"))
    XCTAssertEqual(shell.activeDestinationID, "guide")
    XCTAssertTrue(shell.canCauseVisibleEffects("guide"))
  }

  // MARK: Text

  func testTextStatesFollowEditsAndDrafts() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    XCTAssertNil(shell.textState(for: "home"))
    func edit() { _ = shell.documentReported(.edited(epoch: "a"), for: "home") }
    func page(removed: Bool = false, covers: Bool, epoch: String = "a") {
      shell.pageDraftChanged(isRemoved: removed, for: "home", coversPage: covers, epoch: epoch)
    }
    edit()
    XCTAssertEqual(shell.textState(for: "home"), .edited)
    page(covers: false)
    XCTAssertEqual(shell.textState(for: "home"), .saved)
    page(covers: true)
    XCTAssertEqual(shell.textState(for: "home"), .covered)
    edit()
    XCTAssertEqual(shell.textState(for: "home"), .edited, "One edit ends the cover")
    page(covers: true, epoch: "other")
    XCTAssertEqual(shell.textState(for: "home"), .edited, "Another document cannot say that")
    XCTAssertTrue(shell.saveDraft("by the app", for: "home"))
    XCTAssertEqual(shell.textState(for: "home"), .saved)
    shell.clearDraft(for: "home")
    XCTAssertEqual(shell.textState(for: "home"), .edited, "The page still shows it")
    page(covers: true)
    page(removed: true, covers: false)
    XCTAssertEqual(shell.textState(for: "home"), .edited)
    page(removed: true, covers: true)
    XCTAssertNil(shell.textState(for: "home"))
    XCTAssertTrue(shell.saveDraft("by the app", for: "home"))
    XCTAssertNil(shell.textState(for: "home"), "The page holds no text for it")
    shell.setEditing(true, for: "home")
    XCTAssertEqual(shell.textState(for: "home"), .edited)
  }

  func testTextReturnsWithItsDocument() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    try load("b", in: &shell)
    XCTAssertNil(shell.textState(for: "home"))
    try load("fresh", "/home", .back, in: &shell, connects: false)
    try load("g", "/guide", .tabSwitch, in: &shell, id: "guide")
    XCTAssertEqual(shell.evictCleanInactive(keeping: 1), [], "Nobody said yet which page this is")
    XCTAssertTrue(shell.documentReported(.back(epoch: "a"), for: "home"))
    XCTAssertEqual(shell.textState(for: "home"), .edited)
    XCTAssertEqual(shell.evictCleanInactive(keeping: 1), [])
  }

  func testAnUnidentifiedPageIsReleasedOnceItIsKnownToBeNew() throws {
    let reports: [(inout ShellCoordinator) -> Void] = [
      { _ = $0.documentReported(.new(epoch: "fresh"), for: "home") },
      { $0.documentFinished(for: "home") },
    ]
    for report in reports {
      var shell = try shell()
      try load("a", "/home", .initial, in: &shell)
      try load("b", in: &shell)
      try load("fresh", "/home", .back, in: &shell, connects: false)
      try load("g", "/guide", .tabSwitch, in: &shell, id: "guide")
      XCTAssertEqual(shell.evictCleanInactive(keeping: 1), [])
      report(&shell)
      XCTAssertEqual(shell.evictCleanInactive(keeping: 1), ["home"])
      XCTAssertEqual(shell.metrics.releasedTabs, 1)
    }
  }

  func testWhichHiddenTabsMayBeReleased() throws {
    let cases: [(String, Bool, (inout ShellCoordinator) -> Void)] = [
      ("no text", true, { _ in }),
      ("typed", false, { _ = $0.documentReported(.edited(epoch: "a"), for: "home") }),
      ("saved, more text possible", false, {
        $0.pageDraftChanged(isRemoved: false, for: "home", coversPage: false, epoch: "a")
      }),
      ("covered", true, {
        $0.adoptDraft("text", for: "home")
        $0.pageDraftChanged(isRemoved: false, for: "home", coversPage: true, epoch: "a")
      }),
      ("typed after the cover", false, {
        $0.pageDraftChanged(isRemoved: false, for: "home", coversPage: true, epoch: "a")
        _ = $0.documentReported(.edited(epoch: "a"), for: "home")
      }),
      ("a draft that only the app has", false, { _ = $0.saveDraft("text", for: "home") }),
      ("a draft that the page can load", true, { $0.adoptDraft("text", for: "home") }),
      ("loading", false, {
        _ = $0.begin(
          destinationID: "home", url: URL(string: "https://example.org/x")!, kind: .link,
          epoch: "loading")
      }),
    ]
    for (name, isReleased, prepare) in cases {
      var shell = try shell()
      try load("a", "/home", .initial, in: &shell)
      try load("g", "/guide", .tabSwitch, in: &shell, id: "guide")
      prepare(&shell)
      XCTAssertEqual(shell.evictCleanInactive(keeping: 1), isReleased ? ["home"] : [], name)
    }
  }

  /// Only the web view keeps a page behind Back, so a release would delete the text in it.
  func testTextBehindBackKeepsTheTab() throws {
    let cases: [(String, Bool, Bool, (inout ShellCoordinator) -> Void)] = [
      ("typed", false, false, { _ = $0.documentReported(.edited(epoch: "a"), for: "home") }),
      ("typed, then the link", false, false, { $0.setEditing(true, for: "home") }),
      ("saved, more text possible", false, false, {
        $0.pageDraftChanged(isRemoved: false, for: "home", coversPage: false, epoch: "a")
      }),
      ("covered", false, true, {
        $0.pageDraftChanged(isRemoved: false, for: "home", coversPage: true, epoch: "a")
      }),
      ("sent with a form", true, true, {
        _ = $0.documentReported(.edited(epoch: "a"), for: "home")
      }),
      ("nothing", false, true, { _ in }),
    ]
    for (name, sendsForm, isReleased, prepare) in cases {
      var shell = try shell()
      try load("a", "/home", .initial, in: &shell)
      prepare(&shell)
      let next = try XCTUnwrap(
        shell.begin(destinationID: "home", url: url("/next"), kind: .link, epoch: "b"))
      if sendsForm { shell.noteFormSent(transitionID: next.id, epoch: "b") }
      _ = shell.markReady(transitionID: next.id, epoch: "b")
      XCTAssertEqual(shell.commit(transitionID: next.id, epoch: "b"), .applied)
      try load("g", "/guide", .tabSwitch, in: &shell, id: "guide")
      XCTAssertEqual(shell.evictCleanInactive(keeping: 1), isReleased ? ["home"] : [], name)
      guard !isReleased else { continue }
      // The user goes back and saves the text. Then nothing holds the tab any more.
      _ = shell.selectDestination("home")
      try load("fresh", "/home", .back, in: &shell, connects: false)
      XCTAssertTrue(shell.documentReported(.back(epoch: "a"), for: "home"))
      shell.pageDraftChanged(isRemoved: false, for: "home", coversPage: true, epoch: "a")
      _ = shell.selectDestination("guide")
      XCTAssertEqual(shell.evictCleanInactive(keeping: 1), ["home"], name)
    }
  }

  func testAKillReportsTextBehindBack() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    try load("b", in: &shell)
    shell.handleWebContentProcessTerminated(for: "home")
    XCTAssertEqual(shell.recoveryState(for: "home").reason, .unsavedWebContentLost)
  }

  /// A refused draft is still in the page only. The app must hear so before and after a kill.
  func testARefusedDraftLeavesTheTextUnsaved() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    let drafts = shell.drafts
    shell.noteDraftRefused(for: "home")
    XCTAssertEqual(shell.recoveryState(for: "home").reason, .draftCapacityRejected)
    XCTAssertEqual(shell.textState(for: "home"), .edited)
    XCTAssertEqual(shell.drafts, drafts)
    shell.handleWebContentProcessTerminated(for: "home")
    XCTAssertEqual(shell.recoveryState(for: "home").reason, .unsavedWebContentLost)
  }

  /// The commit of Back comes before the page says which tab it shows.
  func testBackInASharedWebViewKeepsTheAddressOfEachTab() throws {
    enum Order { case reportAfter, reportBefore, duringANewLoad }
    for order in [Order.reportAfter, .reportBefore, .duringANewLoad] {
      var shell = try shell(.sharedWebView)
      try load("a", "/home/page1", .initial, in: &shell)
      try load("b", "/notes/doc1", .tabSwitch, in: &shell, id: "notes")
      let back = try XCTUnwrap(
        shell.begin(destinationID: "notes", url: url("/home/page1"), kind: .back, epoch: "fresh"))
      if order == .reportBefore {
        XCTAssertFalse(shell.documentReported(.back(epoch: "a"), for: "notes"))
      }
      _ = shell.markReady(transitionID: back.id, epoch: "fresh")
      XCTAssertEqual(shell.commit(transitionID: back.id, epoch: "fresh"), .applied)
      if order == .duringANewLoad {
        XCTAssertNotNil(
          shell.begin(destinationID: "notes", url: url("/notes/doc2"), kind: .link, epoch: "c"))
      }
      if order != .reportBefore {
        XCTAssertTrue(shell.documentReported(.back(epoch: "a"), for: "notes"))
      }
      XCTAssertEqual(shell.activeDestinationID, order == .duringANewLoad ? "notes" : "home")
      XCTAssertEqual(shell.lastCommittedURL(for: "home"), url("/home/page1"), "\(order)")
      XCTAssertEqual(shell.lastCommittedURL(for: "notes"), url("/notes/doc1"), "\(order)")
    }

    // The tab never had an address of its own, and a page that is really new keeps the new one.
    var shell = try shell(.sharedWebView)
    try load("a", "/home/page1", .initial, in: &shell)
    try load("b", "/home/page2", in: &shell)
    try load("fresh", "/home/page1", .back, in: &shell, connects: false)
    XCTAssertFalse(shell.documentReported(.new(epoch: "fresh"), for: "home"))
    XCTAssertEqual(shell.lastCommittedURL(for: "home"), url("/home/page1"))
    XCTAssertNil(shell.lastCommittedURL(for: "notes"))
  }

  func testAnEditInAFrameBelongsToThePageOnScreen() throws {
    var shell = try shell()
    shell.frameEdited(for: "home")
    XCTAssertNil(shell.textState(for: "home"), "No page yet")
    try load("a", "/home", .initial, in: &shell)
    // The next page is on its way, and the frame is still in this one.
    _ = shell.begin(destinationID: "home", url: url("/next"), kind: .link, epoch: "b")
    shell.frameEdited(for: "home")
    XCTAssertEqual(shell.textState(for: "home"), .edited)
    XCTAssertTrue(DocumentScripts.isEditInFrame(["kind": "frame-edited", "epoch": "b"]))
    XCTAssertFalse(DocumentScripts.isEditInFrame(["kind": "edited", "epoch": "a"]))
    XCTAssertNil(DocumentScripts.report(from: ["kind": "frame-edited", "epoch": "a"]))
  }

  func testAKillNamesTheTabsWhoseTextIsLost() throws {
    var shell = try shell(.sharedWebView)
    try load("a", "/home", .initial, in: &shell)
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    guard case .postNavigate(let request)? = shell.selectDestination("guide")?.action
    else { return XCTFail("Expected a message") }
    // The page still shows home until it answers.
    _ = shell.documentReported(.edited(epoch: "a"), for: "guide")
    XCTAssertNil(shell.textState(for: "guide"))
    XCTAssertTrue(send("navigated", "a", in: &shell, fields: ["tab": "guide", "seq": request.seq!]))
    XCTAssertTrue(shell.saveDraft("older", for: "home"))
    _ = shell.documentReported(.edited(epoch: "a"), for: "guide")
    shell.setEditing(true, for: "guide")
    shell.pageDraftChanged(isRemoved: false, for: "guide", coversPage: false, epoch: "a")
    shell.handleWebContentProcessTerminated(for: "guide")
    XCTAssertEqual(shell.recoveryState(for: "home").reason, .processTerminated, "Saved")
    XCTAssertEqual(shell.recoveryState(for: "guide").reason, .processTerminated, "Saved")

    var other = try self.shell(.sharedWebView)
    try load("a", "/home", .initial, in: &other)
    XCTAssertTrue(other.saveDraft("older", for: "home"))
    _ = other.documentReported(.edited(epoch: "a"), for: "home")
    other.handleWebContentProcessTerminated(for: "home")
    XCTAssertEqual(other.recoveryState(for: "home").reason, .unsavedWebContentLost)
    XCTAssertEqual(other.recoveryState(for: "guide").reason, .processTerminated)
    let recovery = try XCTUnwrap(other.beginRecovery(for: "home", epoch: "r"))
    _ = other.markReady(transitionID: recovery.id, epoch: "r")
    XCTAssertEqual(other.commit(transitionID: recovery.id, epoch: "r"), .applied)
    XCTAssertEqual(other.recoveryState(for: "home").reason, .active)
  }

  func testADeepLinkToTheOpenPageKeepsText() throws {
    var shell = try shell()
    try load("a", "/home?q=1#part", .initial, in: &shell)
    let same = url("/home?q=1#part")
    var clean = shell
    XCTAssertNotNil(clean.openDeepLink(same, epoch: "x")?.transition)
    for covers in [nil, false, true] as [Bool?] {
      var copy = shell
      _ = copy.documentReported(.edited(epoch: "a"), for: "home")
      if let covers {
        copy.pageDraftChanged(isRemoved: false, for: "home", coversPage: covers, epoch: "a")
      }
      let link = try XCTUnwrap(copy.openDeepLink(same, epoch: "x"))
      XCTAssertTrue(link.keepsPage)
      XCTAssertNil(link.transition)
      XCTAssertEqual(copy.session(for: "home"), shell.session(for: "home"))
      XCTAssertEqual(copy.openDeepLink(url("/home?q=2"), epoch: "y")?.keepsPage, false)
    }
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    let fragment = try XCTUnwrap(shell.openDeepLink(url("/home?q=1#other"), epoch: "z"))
    XCTAssertNil(fragment.transition)
    XCTAssertFalse(fragment.keepsPage, "The page still jumps to the fragment")
  }

  func testADeepLinkKeepsTextThatIsNotAloneOnScreen() throws {
    for mode in [ShellMode.perTab, .sharedWebView] {
      var shell = try shell(mode)
      try load("a", "/home", .initial, in: &shell)
      _ = shell.documentReported(.edited(epoch: "a"), for: "home")
      let session = shell.session(for: "home")

      var loading = shell
      _ = loading.begin(destinationID: "home", url: url("/home/next"), kind: .link, epoch: "b")
      let clean = loading
      var next = loading
      // During the load WebKit names the next page, so that address decides nothing.
      let kept = try XCTUnwrap(
        loading.openDeepLink(url("/home"), epoch: "x", currentURL: url("/home/next")))
      XCTAssertTrue(kept.keepsPage)
      XCTAssertEqual(kept.interrupted, ["home"], "Its web view must stop the other load")
      XCTAssertNil(loading.provisionalTransition(for: "home"))
      XCTAssertEqual(loading.session(for: "home"), session)
      XCTAssertEqual(loading.textState(for: "home"), .edited)
      let other = try XCTUnwrap(
        next.openDeepLink(url("/home/next"), epoch: "x", currentURL: url("/home/next")))
      XCTAssertEqual(other.transition?.url, url("/home/next"))
      var part = clean
      let jump = try XCTUnwrap(part.openDeepLink(url("/home#part"), epoch: "x"))
      XCTAssertNil(jump.transition)
      XCTAssertFalse(jump.keepsPage)
      XCTAssertEqual(jump.interrupted, ["home"])

      // A jump starts no load that could end, so even a page without text must not wait for one.
      var empty = try self.shell(mode)
      try load("a", "/home", .initial, in: &empty)
      _ = empty.begin(destinationID: "home", url: url("/home/next"), kind: .link, epoch: "b")
      XCTAssertEqual(empty.openDeepLink(url("/home#part"), epoch: "x")?.interrupted, ["home"])
      XCTAssertNil(empty.provisionalTransition(for: "home"))
      XCTAssertNotNil(empty.openDeepLink(url("/home"), epoch: "y")?.transition)

      // Behind Retry, also while Retry loads.
      let dead = try XCTUnwrap(
        shell.begin(destinationID: "home", url: url("/home/dead"), kind: .link, epoch: "c"))
      XCTAssertEqual(shell.fail(transitionID: dead.id, epoch: "c"), .applied)
      for isRetrying in [false, true] {
        for (path, keeps) in [("/home", true), ("/home#part", false)] {
          var hidden = shell
          if isRetrying { XCTAssertNotNil(hidden.beginRecovery(for: "home", epoch: "d")) }
          let link = try XCTUnwrap(hidden.openDeepLink(url(path), epoch: "x"))
          XCTAssertNil(link.transition)
          XCTAssertEqual(link.keepsPage, keeps)
          XCTAssertEqual(link.interrupted, isRetrying ? ["home"] : [])
          XCTAssertEqual(hidden.textState(for: "home"), .edited)
          XCTAssertTrue(hidden.canCauseVisibleEffects("home"))
          XCTAssertEqual(hidden.recoveryURL(for: "home"), url("/home"))
          XCTAssertTrue(send("menu", "a", in: &hidden, fields: ["seq": 1]))
        }
      }
      // The page of another tab, or a clean one, loads as before.
      XCTAssertNotNil(shell.openDeepLink(url("/guide"), epoch: "x")?.transition)
    }
  }

  func testADeepLinkToTheTabThatASharedPageStillShowsKeepsText() throws {
    var shell = try shell(.sharedWebView)
    try load("a", "/home", .initial, in: &shell)
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    guard case .postNavigate(let request)? = shell.selectDestination("guide")?.action
    else { return XCTFail("Expected a message") }
    let link = try XCTUnwrap(shell.openDeepLink(url("/home"), epoch: "x"))
    XCTAssertTrue(link.keepsPage)
    XCTAssertEqual(shell.activeDestinationID, "home")
    XCTAssertTrue(shell.canCauseVisibleEffects("home"))
    let back = try XCTUnwrap(shell.session(for: "home")?.pendingNavigation)
    XCTAssertEqual(back.tab, "home")
    XCTAssertNotNil(shell.navigatePayload(for: back))
    // The late answer to the first change no longer counts.
    XCTAssertFalse(send("navigated", "a", in: &shell, fields: ["tab": "guide", "seq": request.seq!]))
    XCTAssertTrue(send("navigated", "a", in: &shell, fields: ["tab": "home", "seq": back.seq!]))
  }

  func testAPageThatFinishedCannotBecomeAnother() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    try load("b", in: &shell)
    try load("fresh", "/home", .back, in: &shell, connects: false)
    shell.documentFinished(for: "home")
    XCTAssertFalse(shell.documentReported(.back(epoch: "a"), for: "home"))
    XCTAssertEqual(shell.session(for: "home")?.epoch, "fresh")
  }

  func testAFinalRemoveLeavesNoTextExceptWhatADraftHas() throws {
    let cases: [(String, TextState?, (inout ShellCoordinator) -> Void)] = [
      ("typed", nil, { _ in }),
      ("saved", .covered, {
        $0.pageDraftChanged(isRemoved: false, for: "home", coversPage: false, epoch: "a")
      }),
    ]
    for (name, expected, prepare) in cases {
      var shell = try shell(.sharedWebView)
      try load("a", "/home", .initial, in: &shell)
      _ = shell.documentReported(.edited(epoch: "a"), for: "home")
      prepare(&shell)
      guard case .postNavigate(let request)? = shell.selectDestination("guide")?.action
      else { return XCTFail("Expected a message") }
      XCTAssertTrue(send("navigated", "a", in: &shell, fields: ["tab": "guide", "seq": request.seq!]))
      _ = shell.documentReported(.edited(epoch: "a"), for: "guide")
      shell.pageDraftChanged(isRemoved: true, for: "guide", coversPage: true, epoch: "a")
      XCTAssertNil(shell.textState(for: "guide"), name)
      XCTAssertEqual(shell.textState(for: "home"), expected, name)
    }
  }

  func testAnUnansweredTabChangeReturnsToThePageWithText() throws {
    for version in [1, 2] {
      var shell = try shell(.sharedWebView)
      try load("a", "/home", .initial, in: &shell, connects: false)
      XCTAssertTrue(send("handshake", "a", in: &shell, fields: ["supportedVersions": [version]]))
      guard case .postNavigate(let clean)? = shell.selectDestination("guide")?.action
      else { return XCTFail("Expected a message") }
      XCTAssertFalse(shell.shouldKeepPage(for: clean), "Without text the tab loads")
      _ = shell.documentReported(.edited(epoch: "a"), for: "guide")
      XCTAssertTrue(shell.shouldKeepPage(for: clean))
      // Another tap while the page is busy. The page still shows the first tab.
      guard case .postNavigate(let request)? = shell.selectDestination("notes")?.action
      else { return XCTFail("Expected a message") }
      XCTAssertNil(shell.giveUpNavigation(clean))
      let back = try XCTUnwrap(shell.giveUpNavigation(request))
      XCTAssertEqual(back.tab, "home")
      XCTAssertEqual(shell.activeDestinationID, "home")
      XCTAssertTrue(shell.canCauseVisibleEffects("home"))
      XCTAssertEqual(shell.navigatePayload(for: back)?["tab"] as? String, "home")
      XCTAssertNil(shell.giveUpNavigation(request), "Only once")
      XCTAssertEqual(shell.selectDestination("home")?.action, .show)
      let seq = back.seq.map { ["seq": $0] } ?? [:]
      XCTAssertTrue(
        send("navigated", "a", in: &shell, fields: ["version": version, "tab": "home"].merging(seq) { $1 }))
      XCTAssertEqual(shell.textState(for: "home"), .edited)
    }
  }

  func testAFailedLoadKeepsWhatIsKnownAboutThePageBehindRetry() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    _ = shell.documentReported(.edited(epoch: "a"), for: "home")
    for epoch in ["x", "y"] {
      let kind: ShellTransitionKind = epoch == "x" ? .link : .recovery
      let load = try XCTUnwrap(
        shell.begin(destinationID: "home", url: url("/dead"), kind: kind, epoch: epoch))
      XCTAssertEqual(shell.fail(transitionID: load.id, epoch: epoch), .applied)
    }
    XCTAssertFalse(send("menu", "a", in: &shell), "Its page is not on screen")
    var hidden = shell
    try load("g", "/guide", .tabSwitch, in: &hidden, id: "guide")
    XCTAssertEqual(hidden.evictCleanInactive(keeping: 1), [])
    hidden.handleWebContentProcessTerminated(for: "home")
    XCTAssertEqual(hidden.recoveryState(for: "home").reason, .unsavedWebContentLost)

    let retry = try XCTUnwrap(shell.beginRecovery(for: "home", epoch: "z"))
    _ = shell.markReady(transitionID: retry.id, epoch: "z")
    XCTAssertEqual(shell.commit(transitionID: retry.id, epoch: "z"), .applied)
    try load("fresh", "/home", .back, in: &shell, connects: false)
    XCTAssertTrue(shell.documentReported(.back(epoch: "a"), for: "home"))
    XCTAssertEqual(shell.textState(for: "home"), .edited)
  }

  func testSharedTabsReturnToTheirLastPage() throws {
    var shell = try shell(.sharedWebView)
    try load("a", "/home", .initial, in: &shell, connects: false)
    try load("b", "/home/42", in: &shell, connects: false)
    XCTAssertEqual(shell.selectDestination("guide")?.action, .load(url("/guide"), .tabSwitch))
    try load("g", "/guide", .tabSwitch, in: &shell, id: "guide", connects: false)
    XCTAssertEqual(shell.selectDestination("home")?.action, .load(url("/home/42"), .tabSwitch))
  }

  // MARK: Bridge

  func testAHandshakeAfterTheTimeoutConnectsButARefusedVersionStaysRefused() throws {
    var late = try shell()
    try load("a", "/home", .initial, in: &late, connects: false)
    XCTAssertTrue(late.handleHandshakeTimeout(for: "home", epoch: "a"))
    XCTAssertFalse(send("menu", "a", in: &late))
    XCTAssertFalse(send("handshake", "b", in: &late))
    XCTAssertTrue(send("handshake", "a", in: &late))
    XCTAssertEqual(late.session(for: "home")?.didFallbackToWeb, false)
    XCTAssertTrue(send("menu", "a", in: &late))
    XCTAssertFalse(late.handleHandshakeTimeout(for: "home", epoch: "a"))

    var old = try shell()
    try load("a", "/home", .initial, in: &old, connects: false)
    XCTAssertFalse(send("handshake", "a", in: &old, fields: ["supportedVersions": [9]]))
    XCTAssertFalse(send("handshake", "a", in: &old))
    XCTAssertEqual(old.session(for: "home")?.didFallbackToWeb, true)
  }

  func testARepeatedActionWithoutASequenceIsStaleInVersionTwoOnly() throws {
    for version in [1, 2] {
      var shell = try shell()
      try load("a", "/home", .initial, in: &shell, connects: false)
      XCTAssertTrue(send("handshake", "a", in: &shell, fields: ["supportedVersions": [version]]))
      func act(_ id: String, _ seq: Int? = nil) -> Bool {
        var fields: [String: Any] = ["version": version, "revision": 1, "id": id]
        if let seq { fields["seq"] = seq }
        return send("action", "a", in: &shell, fields: fields)
      }
      XCTAssertTrue(act("send"))
      XCTAssertEqual(act("send"), version == 1)
      XCTAssertTrue(act("send", 1), "A number makes it a new action")
      XCTAssertTrue(act("stop"))
      XCTAssertTrue(act("send"))
    }
  }

  func testNoticesNameTheReasonAndStaySilentForOtherDocuments() throws {
    var shell = try shell()
    try load("a", "/home", .initial, in: &shell)
    let body: [String: Any] = [
      "version": 2, "epoch": "a", "type": String(repeating: "x", count: 100), "seq": 3,
    ]
    let notice = try XCTUnwrap(shell.rejectedPayload(for: body, reason: .invalid, from: "home"))
    XCTAssertEqual((notice["of"] as? String)?.count, 64)
    let half: [String: Any] = ["type": String(repeating: "x", count: 63) + "\u{1F600}"]
    XCTAssertEqual(
      shell.rejectedPayload(for: half, reason: .invalid, from: "home")?["of"] as? String,
      String(repeating: "x", count: 63), "No half character")
    XCTAssertEqual(notice["ref"] as? Int, 3)
    XCTAssertNil(notice["seq"])
    XCTAssertNil(
      shell.rejectedPayload(for: ["type": "menu", "epoch": "b"], reason: .hidden, from: "home"))
    let results: [(ShellMessageResult, MessageRefusal?)] = [
      (.ignored, .hidden), (.rejected(.staleSequence), .duplicate), (.rejected(.staleEpoch), nil),
      (.rejected(.untrustedFrame), nil), (.rejected(.fallbackActive), nil),
      (.rejected(.unsolicitedAcknowledgement), nil), (.rejected(.missingCapability), .missingCapability),
    ]
    for (result, reason) in results { XCTAssertEqual(shell.refusal(of: [:], result: result), reason) }
    XCTAssertEqual(
      shell.refusal(of: ["seq": 1], result: .rejected(.staleSequence)), .staleSequence)
    _ = shell.setLifecycle(.background)
    XCTAssertEqual(shell.refusal(of: [:], result: .ignored), .inactive)

    var old = try self.shell()
    try load("a", "/home", .initial, in: &old, connects: false)
    XCTAssertTrue(send("handshake", "a", in: &old, fields: ["supportedVersions": [1]]))
    XCTAssertNil(old.rejectedPayload(for: ["type": "menu"], reason: .invalid, from: "home"))
    XCTAssertEqual(old.metrics.rejectionNotices, 0)
  }

  func testRefusalReasonsAndSameAddress() throws {
    let cases: [(NavigationPolicy.Reason, String, NavigationRefusal.Reason)] = [
      (.untrustedOrigin, "https://foreign.example/", .untrustedOrigin),
      (.untrustedOrigin, "TEL:+15550100", .externalScheme),
      (.httpStatus(503), "https://example.org/", .httpStatus(503)),
      (.unsupportedMIME, "https://example.org/", .unsupportedType),
      (.providerDenied, "https://example.org/", .deniedByHost),
    ]
    for (reason, url, expected) in cases {
      XCTAssertEqual(NavigationRefusal.Reason(reason, url: URL(string: url)), expected)
    }
    XCTAssertEqual(NavigationRefusal.Reason(.missingURL, url: nil), .untrustedOrigin)

    let page = URL(string: "https://example.org/a?b=1#c")!
    for (other, isSame) in [
      ("https://EXAMPLE.org:443/a?b=1#c", true), ("https://example.org/a?b=1", false),
      ("https://example.org/a?b=2#c", false), ("https://example.org/A?b=1#c", false),
    ] {
      XCTAssertEqual(NavigationPolicy.isSameURL(URL(string: other), page), isSame, other)
    }
    XCTAssertFalse(NavigationPolicy.isSameURL(nil, page))
  }

  func testMessagesAreMeasuredInUTF8AndOnlyToTheLimit() {
    func isTooLarge(_ message: Any) -> Bool { BridgeProtocol.isTooLarge(message, limit: 100) }
    XCTAssertFalse(isTooLarge(["k": String(repeating: "x", count: 91)]))
    XCTAssertTrue(isTooLarge(["k": String(repeating: "x", count: 92)]))
    XCTAssertTrue(isTooLarge(["k": String(repeating: "\u{8349}", count: 31)]))
    XCTAssertTrue(isTooLarge([String(repeating: "k", count: 101): 1]))
    XCTAssertFalse(isTooLarge(["list": Array(repeating: 1, count: 9)]))
    XCTAssertTrue(isTooLarge(["list": Array(repeating: 1, count: 13)]))
    // Short strings are small, so only the length of the JSON limits their number.
    XCTAssertFalse(isTooLarge(["list": Array(repeating: "x", count: 40)]))
    XCTAssertTrue(isTooLarge(["list": Array(repeating: "", count: 60)]))
    XCTAssertFalse(BridgeProtocol.isTooLarge(["a": Array(repeating: "x", count: 140_000)]))
    var deep: Any = 1
    for _ in 0..<2_000 { deep = [deep] }
    XCTAssertTrue(isTooLarge(deep), "Depth counts and needs no recursion")
  }

  func testDocumentScriptCarriesTheEpochAsData() {
    let epoch = "a\"]);alert(1)//\u{2028}</script>"
    let script = DocumentScripts.makeScript(epoch: epoch)
    XCTAssertFalse(script.contains("\u{2028}"))
    XCTAssertTrue(script.contains(#"["a\"]);alert(1)\/\/\u2028<\/script>"]"#), script)
    XCTAssertEqual(DocumentScripts.report(from: ["kind": "new", "epoch": "a"]), .new(epoch: "a"))
    XCTAssertEqual(DocumentScripts.report(from: ["kind": "back", "epoch": "a"]), .back(epoch: "a"))
    XCTAssertEqual(
      DocumentScripts.report(from: ["kind": "edited", "epoch": "a"]), .edited(epoch: "a"))
    for body in [["kind": "new"], ["kind": "new", "epoch": ""], ["kind": "x", "epoch": "a"], "new"]
      as [Any]
    {
      XCTAssertNil(DocumentScripts.report(from: body))
    }
  }

  // MARK: Restored tabs

  func testTheNextStartWithTheAddressIsTheRestoredLoad() throws {
    var shell = try shell()
    let transition = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/home"), kind: .recovery, epoch: "r"))
    var tracker = ProvisionalNavigationTracker()
    tracker.recordRestoring(transition)
    XCTAssertEqual(tracker.shellLoad(of: url("/home")), transition)
    XCTAssertNil(tracker.shellLoad(of: url("/guide")))
    // WebKit reports the restore as a back or forward navigation.
    tracker.recordAllowedMainFrameAction(url: url("/home"), kind: .back, isSameDocument: false)
    var plain = tracker
    XCTAssertEqual(
      plain.resolveProvisionalStart(token: 1, webViewURL: nil), .promoteRequested(transition))
    XCTAssertNil(plain.restoring)
    plain.markStarted(token: 1, transition: transition)
    XCTAssertEqual(plain.commit(1).transition, transition)

    // Another page won.
    var other = tracker
    other.recordAllowedMainFrameAction(url: url("/guide"), kind: .link, isSameDocument: false)
    XCTAssertEqual(
      other.resolveProvisionalStart(token: 1, webViewURL: nil),
      .beginPageLoad(url: url("/guide"), kind: .link))
    XCTAssertNil(other.restoring)

    // Nothing started, so the shell loads the address. A late start of the restore changes nothing.
    var late = tracker
    XCTAssertEqual(late.takeRestoring(), transition)
    late.recordRequested(token: 1, transition: transition)
    XCTAssertEqual(late.resolveProvisionalStart(token: 2, webViewURL: url("/home")), .ignore)
    XCTAssertEqual(
      late.resolveProvisionalStart(token: 1, webViewURL: url("/home")),
      .promoteRequested(transition))

    // The host refused it, or the user left.
    var refused = tracker
    XCTAssertEqual(refused.cancelMainFrameAction(url: url("/home")), transition)
    XCTAssertNil(refused.restoring)
    var stopped = tracker
    stopped.stopLoading()
    XCTAssertNil(stopped.restoring)
    var lost = tracker
    lost.resetForLostDocument()
    XCTAssertNil(lost.restoring)

    // It started and failed.
    var failed = tracker
    _ = failed.resolveProvisionalStart(token: 1, webViewURL: nil)
    failed.markStarted(token: 1, transition: transition)
    XCTAssertEqual(failed.fail(1).transition, transition)
  }

  // MARK: Random sequences

  /// What a web view really holds, kept apart from the coordinator.
  private struct Page {
    let epoch: String
    let path: String
    /// Text that no draft has.
    var isEdited = false
    var isCovered = false
  }
  private struct View {
    var history: [Page] = []
    var index = -1
    var isAlive = true
    /// A page with text left the history: a link after Back, or a page that WebKit loaded again.
    var hasDroppedText = false
    var page: Page? { isAlive && history.indices.contains(index) ? history[index] : nil }
  }

  /// Invariants: a message works only for the document on screen; Back never revives another
  /// document; a tab goes only without unsaved text; a deep link never reloads a page with text.
  func testRandomSequencesKeepDocumentsAndTextApart() throws {
    var seed: UInt64 = 20_261_223
    func random(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 33) % UInt64(bound))
    }
    for _ in 0..<60 {
      var shell = try shell()
      var views = Dictionary(uniqueKeysWithValues: ids.map { ($0, View()) })
      var epochs: [String] = []
      var seq = 0
      func commit(_ id: String, _ path: String, _ kind: ShellTransitionKind) -> String? {
        let epoch = "e\(epochs.count)"
        guard
          let load = shell.begin(destinationID: id, url: url(path), kind: kind, epoch: epoch)
        else { return nil }
        epochs.append(epoch)
        if random(8) == 0 {
          XCTAssertEqual(shell.cancel(transitionID: load.id, epoch: epoch), .applied)
          return nil
        }
        _ = shell.markReady(transitionID: load.id, epoch: epoch)
        XCTAssertEqual(shell.commit(transitionID: load.id, epoch: epoch), .applied)
        return epoch
      }
      func open(_ id: String, _ path: String, _ kind: ShellTransitionKind) {
        guard let epoch = commit(id, path, kind) else { return }
        var view = views[id]!
        if kind == .link || kind == .deepLink || !view.isAlive || view.history.isEmpty {
          let kept = Array(view.history.prefix(view.index + 1).suffix(15))
          if view.history.filter(\.isEdited).count > kept.filter(\.isEdited).count {
            view.hasDroppedText = true
          }
          view.history = kept
          if !view.isAlive {
            view.history = []
            view.hasDroppedText = false
          }
          view.history.append(Page(epoch: epoch, path: path))
          view.index = view.history.count - 1
        } else {
          if view.history[view.index].isEdited { view.hasDroppedText = true }
          view.history[view.index] = Page(epoch: epoch, path: path)
        }
        view.isAlive = true
        views[id] = view
        XCTAssertTrue(send("handshake", epoch, in: &shell, id: id))
      }
      for _ in 0..<200 {
        let id = shell.activeDestinationID
        switch random(12) {
        case 0, 1:
          let next = ids[random(ids.count)]
          if case .load(let target, let kind)? = shell.selectDestination(next)?.action {
            open(next, target.path, kind)
          }
        case 2: if views[id]?.page != nil { open(id, "/p\(random(5))", .link) }
        case 3:
          guard var view = views[id], view.isAlive, view.index > 0 else { continue }
          let target = view.history[view.index - 1]
          guard let fresh = commit(id, target.path, .back) else { continue }
          view.index -= 1
          if random(4) == 0 {
            // WebKit no longer had the page in memory, so it loaded a new one.
            if target.isEdited { view.hasDroppedText = true }
            view.history[view.index] = Page(epoch: fresh, path: target.path)
            _ = shell.documentReported(.new(epoch: fresh), for: id)
            XCTAssertTrue(send("handshake", fresh, in: &shell, id: id))
          } else {
            XCTAssertTrue(shell.documentReported(.back(epoch: target.epoch), for: id))
          }
          views[id] = view
        case 4, 5:
          guard let page = views[id]?.page else { continue }
          views[id]!.history[views[id]!.index].isEdited = true
          views[id]!.history[views[id]!.index].isCovered = false
          _ = shell.documentReported(.edited(epoch: page.epoch), for: id)
        case 6:
          guard let page = views[id]?.page else { continue }
          let covers = random(2) == 0
          views[id]!.history[views[id]!.index].isEdited = false
          views[id]!.history[views[id]!.index].isCovered = covers
          shell.pageDraftChanged(isRemoved: false, for: id, coversPage: covers, epoch: page.epoch)
        case 7:
          guard let view = views[id], view.page != nil else { continue }
          shell.handleWebContentProcessTerminated(for: id)
          views[id]!.isAlive = false
          let isReported = shell.recoveryState(for: id).reason == .unsavedWebContentLost
          if view.history.contains(where: \.isEdited) { XCTAssertTrue(isReported) }
          // WebKit does not say that it dropped a page behind Back, so its text counts until now.
          if isReported {
            XCTAssertTrue(view.history.contains(where: \.isEdited) || view.hasDroppedText)
          }
          let target = try XCTUnwrap(shell.recoveryURL(for: id))
          open(id, target.path, .recovery)
        case 8:
          for released in shell.evictCleanInactive(keeping: 1 + random(2)) {
            let view = views[released]!
            XCTAssertNotEqual(released, id)
            // After a kill the text is gone already.
            XCTAssertFalse(view.isAlive && view.history.contains(where: \.isEdited), "Unsaved text")
            views[released] = View()
          }
        case 9:
          guard let page = views[id]?.page else { continue }
          let hasText = shell.textState(for: id) != nil
          guard
            let link = shell.openDeepLink(
              url("/\(id)"), epoch: "d\(epochs.count)", currentURL: url(page.path))
          else { continue }
          if page.isEdited, page.path == "/\(id)" { XCTAssertTrue(link.keepsPage) }
          XCTAssertEqual(link.keepsPage, hasText && page.path == "/\(id)")
          if let load = link.transition {
            XCTAssertEqual(shell.cancel(transitionID: load.id, epoch: load.epoch), .applied)
          }
        default:
          guard !epochs.isEmpty else { continue }
          let sender = ids[random(ids.count)]
          let epoch = random(2) == 0 ? epochs[random(epochs.count)] : views[sender]?.page?.epoch ?? ""
          seq += 1
          let isCurrent = sender == id && views[sender]?.page?.epoch == epoch
          XCTAssertEqual(
            send("menu", epoch, in: &shell, id: sender, fields: ["seq": seq]), isCurrent,
            "\(sender) \(epoch)")
        }
        for (id, view) in views {
          guard let page = view.page else { continue }
          XCTAssertEqual(shell.session(for: id)?.epoch, page.epoch)
          XCTAssertEqual(shell.textState(for: id) == .edited, page.isEdited)
          XCTAssertEqual(shell.textState(for: id) == .covered, page.isCovered)
        }
      }
    }
  }
}
