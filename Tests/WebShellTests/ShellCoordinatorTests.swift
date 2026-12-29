import Foundation
@testable import WebShell
import XCTest

/// Small seeded generator, so a failing replay can be run again.
private struct SeededGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next(below bound: Int) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((state >> 33) % UInt64(bound))
  }
}

final class ShellCoordinatorTests: XCTestCase {
  private let ids = ["home", "guide", "notes", "search", "settings"]
  private let capabilities = [
    "navigation", "menu", "action", "haptics", "sheet", "viewport", "insets", "chrome", "lifecycle",
  ]
  private let modes: [ShellMode] = [.perTab, .sharedWebView]

  // MARK: Helpers

  private func configuration() throws -> ShellConfig {
    try ShellConfig(
      origin: "https://example.org",
      destinations: ids.map {
        Destination(id: $0, title: $0.capitalized, path: $0 == "home" ? "/" : "/\($0)")
      })
  }

  private func coordinator(_ mode: ShellMode) throws -> ShellCoordinator {
    ShellCoordinator(config: try configuration(), mode: mode, capabilities: capabilities)
  }

  private func url(_ path: String) -> URL { URL(string: "https://example.org\(path)")! }

  private var mainFrame: BridgeFrameInfo {
    BridgeFrameInfo(
      isMainFrame: true, requestURL: url("/"),
      securityOrigin: WebOrigin("https://example.org", debug: false))
  }

  private var subframe: BridgeFrameInfo {
    BridgeFrameInfo(
      isMainFrame: false, requestURL: url("/"),
      securityOrigin: WebOrigin("https://example.org", debug: false))
  }

  private func commit(_ transition: ShellTransition, in shell: inout ShellCoordinator) {
    XCTAssertEqual(shell.markReady(transitionID: transition.id, epoch: transition.epoch), .applied)
    XCTAssertEqual(shell.commit(transitionID: transition.id, epoch: transition.epoch), .applied)
  }

  private func connect(
    _ id: String, in shell: inout ShellCoordinator, versions: [Int] = [1, 2]
  ) {
    let body: [String: Any] = [
      "version": versions.max() ?? 1, "epoch": shell.session(for: id)?.epoch ?? "",
      "type": "handshake", "supportedVersions": versions,
    ]
    guard case .accepted(.message(.handshake), _) = shell.receive(body, frame: mainFrame, from: id)
    else { return XCTFail("Handshake rejected for \(id)") }
  }

  /// Begins, commits and connects one load.
  private func load(
    _ id: String, _ target: URL, _ kind: ShellTransitionKind, epoch: String,
    in shell: inout ShellCoordinator
  ) throws {
    let transition = try XCTUnwrap(
      shell.begin(destinationID: id, url: target, kind: kind, epoch: epoch))
    commit(transition, in: &shell)
    connect(id, in: &shell)
  }

  /// Does what the UIKit layer does with a selection, with a page that always answers.
  private func follow(
    _ selection: ShellSelection?, epoch: String, in shell: inout ShellCoordinator
  ) throws {
    let selection = try XCTUnwrap(selection)
    switch selection.action {
    case .stay, .show:
      break
    case .load(let target, let kind):
      try load(selection.destinationID, target, kind, epoch: epoch, in: &shell)
    case .postNavigate(let request):
      let payload = try XCTUnwrap(shell.navigatePayload(for: request))
      XCTAssertEqual(payload["tab"] as? String, selection.destinationID)
      let reply: [String: Any] = [
        "version": 2, "epoch": request.epoch, "type": "navigated", "tab": request.tab,
        "seq": request.seq ?? 0,
      ]
      XCTAssertEqual(
        shell.receive(reply, frame: mainFrame, from: request.tab),
        .accepted(.message(.navigated(tab: request.tab, seq: request.seq)), selection: nil))
    }
  }

  private func connectedShell(_ mode: ShellMode) throws -> ShellCoordinator {
    var shell = try coordinator(mode)
    try load("home", url("/"), .initial, epoch: "first", in: &shell)
    return shell
  }

  private func message(
    _ type: String, _ shell: ShellCoordinator, from id: String, seq: Int,
    _ extra: [String: Any] = [:]
  ) -> [String: Any] {
    var body: [String: Any] = [
      "version": 2, "epoch": shell.session(for: id)?.epoch ?? "", "type": type, "seq": seq,
    ]
    for (key, value) in extra { body[key] = value }
    return body
  }

  // MARK: User outcome

  func testHundredRoundsOfFiveTabsKeepDraftsAndPlace() throws {
    for mode in modes {
      var shell = try coordinator(mode)
      var epoch = 0
      func nextEpoch() -> String {
        epoch += 1
        return "e\(epoch)"
      }

      for round in 0..<100 {
        for id in ids {
          try follow(shell.selectDestination(id), epoch: nextEpoch(), in: &shell)
          XCTAssertEqual(shell.activeDestinationID, id)
          XCTAssertTrue(shell.isDocumentCurrent(for: id))
          if round == 0 {
            shell.setEditing(true, for: id)
            XCTAssertTrue(shell.saveDraft("draft for \(id)", for: id))
          }
        }
      }
      // Per-tab pages load once each. A shared page loads once, then gets one message per switch.
      XCTAssertEqual(shell.metrics.begunTransitions, mode == .perTab ? 5 : 1)
      XCTAssertEqual(shell.metrics.navigationsEmitted, mode == .perTab ? 5 : 500)

      // Rotate while editing, then start and cancel a back gesture.
      let safeArea = BridgeInsets(top: 0, right: 59, bottom: 21, left: 59)
      shell.setEditing(true, for: "settings")
      XCTAssertNotNil(
        shell.viewportPayload(
          for: "settings",
          viewport: ShellViewport(width: 852, height: 393, safeArea: safeArea, keyboard: 200)))
      let before = shell.session(for: "settings")
      let navigations = shell.metrics.navigationsEmitted
      let gesture = try XCTUnwrap(shell.beginBackGesture(canGoBack: true))
      XCTAssertTrue(shell.cancelBackGesture(id: gesture.id))
      XCTAssertEqual(shell.session(for: "settings"), before)
      XCTAssertTrue(shell.isEditing("settings"))
      XCTAssertEqual(shell.metrics.navigationsEmitted, navigations)

      // Background, lose the web process, return and retry.
      let place = shell.lastCommittedURL(for: "settings")
      XCTAssertEqual(shell.setLifecycle(.background), [])
      shell.handleWebContentProcessTerminated(for: "settings")
      XCTAssertEqual(shell.setLifecycle(.active), [])
      XCTAssertTrue(shell.needsRecovery("settings"))
      let recovery = try XCTUnwrap(shell.beginRecovery(for: "settings", epoch: nextEpoch()))
      XCTAssertEqual(recovery.url, place ?? url("/settings"))
      commit(recovery, in: &shell)
      XCTAssertEqual(shell.activeDestinationID, "settings")
      XCTAssertEqual(shell.metrics.restoredDrafts, 1)
      for id in ids { XCTAssertEqual(shell.drafts.draft(for: id), "draft for \(id)") }
    }
  }

  // MARK: Provisional and committed state

  func testCancelKeepsTheCommittedSessionAndFocus() throws {
    for mode in modes {
      var shell = try connectedShell(mode)
      shell.setEditing(true, for: "home")
      XCTAssertTrue(shell.saveDraft("unsent", for: "home"))
      let committed = shell.session(for: "home")

      let transition = try XCTUnwrap(
        shell.begin(destinationID: "home", url: url("/next"), kind: .link, epoch: "second"))
      XCTAssertEqual(shell.session(for: "home"), committed)
      XCTAssertEqual(shell.handshake(for: transition)?.epoch, "second")
      XCTAssertEqual(shell.handshake(for: transition)?.version, .v1)
      XCTAssertEqual(shell.handshake(for: transition)?.supportedVersions, [.v1, .v2])
      XCTAssertEqual(shell.session(for: "home"), committed)

      let navigations = shell.metrics.navigationsEmitted
      XCTAssertEqual(shell.cancel(transitionID: transition.id, epoch: "wrong"), .stale)
      XCTAssertEqual(shell.cancel(transitionID: transition.id, epoch: "second"), .applied)
      XCTAssertEqual(shell.session(for: "home"), committed)
      XCTAssertTrue(shell.isEditing("home"))
      XCTAssertEqual(shell.drafts.draft(for: "home"), "unsent")
      XCTAssertEqual(shell.lastCommittedURL(for: "home"), url("/"))
      XCTAssertEqual(shell.metrics.navigationsEmitted, navigations)

      XCTAssertEqual(shell.markReady(transitionID: transition.id, epoch: "second"), .stale)
      XCTAssertEqual(shell.commit(transitionID: transition.id, epoch: "second"), .stale)
      XCTAssertEqual(shell.session(for: "home"), committed)
      // The page is still connected.
      XCTAssertEqual(
        shell.receive(message("menu", shell, from: "home", seq: 1), frame: mainFrame, from: "home"),
        .accepted(.message(.menu(seq: 1)), selection: nil))
    }
  }

  func testCommitNeedsReadyTheRightEpochAndATrustedFinalURL() throws {
    var shell = try connectedShell(.perTab)
    let transition = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/next"), kind: .link, epoch: "second"))
    XCTAssertEqual(shell.commit(transitionID: transition.id, epoch: "second"), .notReady)
    XCTAssertEqual(shell.markReady(transitionID: transition.id, epoch: "second"), .applied)
    XCTAssertEqual(shell.markReady(transitionID: transition.id, epoch: "second"), .duplicate)
    XCTAssertEqual(shell.commit(transitionID: transition.id, epoch: "first"), .stale)
    XCTAssertEqual(
      shell.commit(transitionID: transition.id, epoch: "second", url: url("/redirected")), .applied)
    XCTAssertEqual(shell.commit(transitionID: transition.id, epoch: "second"), .duplicate)
    XCTAssertEqual(shell.metrics.rejectedDuplicateCommits, 1)
    XCTAssertEqual(shell.lastCommittedURL(for: "home"), url("/redirected"))

    let redirected = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/out"), kind: .link, epoch: "third"))
    _ = shell.markReady(transitionID: redirected.id, epoch: "third")
    XCTAssertEqual(
      shell.commit(
        transitionID: redirected.id, epoch: "third", url: URL(string: "https://evil.example/")!),
      .untrusted)
    XCTAssertEqual(shell.session(for: "home")?.isActive, false)
    XCTAssertTrue(shell.needsRecovery("home"))
    XCTAssertEqual(shell.lastCommittedURL(for: "home"), url("/redirected"))
  }

  func testBeginRejectsUnsafeRequestsWithoutSideEffects() throws {
    var shell = try connectedShell(.sharedWebView)
    let before = shell
    let evil = URL(string: "https://evil.example/")!
    XCTAssertNil(shell.begin(destinationID: "home", url: evil, kind: .link, epoch: "x"))
    XCTAssertNil(shell.begin(destinationID: "nope", url: url("/"), kind: .link, epoch: "x"))
    XCTAssertNil(shell.begin(destinationID: "home", url: url("/"), kind: .link, epoch: ""))
    XCTAssertNil(shell.begin(destinationID: "home", url: url("/"), kind: .link, epoch: "first"))
    XCTAssertNil(shell.begin(destinationID: "guide", url: url("/guide"), kind: .link, epoch: "x"))
    XCTAssertNil(shell.begin(destinationID: "guide", url: url("/guide"), kind: .recovery, epoch: "x"))
    XCTAssertEqual(shell, before)
  }

  func testALateFailureCannotBreakTheReplacementPage() throws {
    var shell = try connectedShell(.perTab)
    let old = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/slow"), kind: .link, epoch: "old"))
    let new = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/fast"), kind: .link, epoch: "new"))
    XCTAssertGreaterThan(new.id, old.id)
    commit(new, in: &shell)
    XCTAssertEqual(shell.fail(transitionID: old.id, epoch: "old"), .stale)
    XCTAssertEqual(shell.session(for: "home")?.epoch, "new")
    XCTAssertFalse(shell.needsRecovery("home"))

    let failing = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/broken"), kind: .link, epoch: "broken"))
    XCTAssertEqual(shell.fail(transitionID: failing.id, epoch: "broken"), .applied)
    XCTAssertTrue(shell.needsRecovery("home"))
    XCTAssertEqual(shell.recoveryURL(for: "home"), url("/broken"))
    XCTAssertEqual(shell.selectDestination("home")?.action, .stay)
  }

  // MARK: Replay

  func testThousandReplaysNeverCommitTwiceOrAcceptAStaleEpoch() throws {
    var random = SeededGenerator(seed: 20_261_222)
    var duplicatesRejected = 0
    var staleRejected = 0

    for index in 0..<1_000 {
      let start = try coordinator(modes[index % 2])
      var events: [ShellReplayEvent] = []
      var expectedCommits = 0
      var hasLoaded = false
      for step in 1...8 {
        let id = UInt64(step)
        let epoch = "e\(step)"
        events.append(.begin(destinationID: "home", url: nil, kind: .link, epoch: epoch))
        if step > 1 {
          // Late callbacks and messages from an earlier page.
          let late = 1 + random.next(below: step - 1)
          events.append(.commit(transitionID: UInt64(late), epoch: "e\(late)"))
        }
        let ready = ShellReplayEvent.ready(transitionID: id, epoch: epoch)
        let commit = ShellReplayEvent.commit(transitionID: id, epoch: epoch)
        switch random.next(below: 6) {
        case 0:
          events += [ready, commit, commit]
          expectedCommits += 1
          hasLoaded = true
        case 1:
          events += [ready, .cancel(transitionID: id, epoch: epoch), commit]
        case 2:
          events += [commit, ready, commit]
          expectedCommits += 1
          hasLoaded = true
        case 3:
          events += [ready]
        case 4:
          events += [ready, .commit(transitionID: id, epoch: "e\(step - 1)"), commit]
          expectedCommits += 1
          hasLoaded = true
        default:
          events += [ready, .terminate(destinationID: "home"), commit]
          hasLoaded = true
        }
        let sender = 1 + random.next(below: step)
        for message in [ShellReplayMessage.handshake(versions: [1, 2]), .navigate(tab: "guide")] {
          events.append(
            .message(message, from: "home", epoch: "e\(sender)", seq: nil, frame: mainFrame))
        }
        // An accepted message may have opened the guide. Selecting an empty tab would begin a
        // load of its own and shift the IDs this script relies on.
        if hasLoaded { events.append(.select(destinationID: "home", epoch: "unused\(step)")) }
      }

      var first = start
      var second = start
      let report = first.replay(events)
      XCTAssertEqual(second.replay(events), report, "Replay \(index) is not deterministic")
      XCTAssertEqual(first, second)
      XCTAssertEqual(report.duplicateCommits, 0, "Replay \(index)")
      XCTAssertEqual(report.staleEpochAccepts, 0, "Replay \(index)")
      XCTAssertEqual(report.metrics.committedTransitions, expectedCommits, "Replay \(index)")
      XCTAssertEqual(report.eventsProcessed, events.count)
      duplicatesRejected += report.metrics.rejectedDuplicateCommits
      staleRejected += report.metrics.rejectedStaleCallbacks
    }
    // The scripts must really exercise both kinds of late callback.
    XCTAssertGreaterThan(duplicatesRejected, 100)
    XCTAssertGreaterThan(staleRejected, 1_000)
  }

  func testReplayReportsStateTimingAndCounts() throws {
    let start = try coordinator(.perTab)
    let events: [ShellReplayEvent] = [
      .observers(8),
      .begin(destinationID: "home", url: nil, kind: .initial, epoch: "a"),
      .advanceClock(nanoseconds: 300),
      .ready(transitionID: 1, epoch: "a"),
      .advanceClock(nanoseconds: 20),
      .commit(transitionID: 1, epoch: "a"),
      .message(.handshake(versions: [1, 2]), from: "home", epoch: "a", seq: nil, frame: mainFrame),
      .chrome(.confirmed, destinationID: "home"),
      .message(.menu, from: "home", epoch: "a", seq: 1, frame: subframe),
      .saveDraft("text", destinationID: "home"),
      .begin(destinationID: "home", url: url("/more"), kind: .link, epoch: "b"),
      .cancel(transitionID: 2, epoch: "b"),
      .commit(transitionID: 2, epoch: "b"),
    ]
    var shell = start
    let report = shell.replay(events)
    XCTAssertEqual(report.activeDestinationID, "home")
    XCTAssertEqual(report.activeEpoch, "a")
    XCTAssertTrue(report.chromeTakeoverConfirmed)
    XCTAssertEqual(report.rejectedUntrustedFrames, 1)
    XCTAssertEqual(report.activeObserverCount, 8)
    XCTAssertEqual(report.activeViewCount, 1)
    XCTAssertEqual(report.nativeTransitionNanoseconds, 20)
    XCTAssertEqual(report.metrics.pageContentNanoseconds, 300)
    XCTAssertEqual(report.metrics.rejectedStaleCallbacks, 1)
    XCTAssertEqual(report.duplicateCommits, 0)
    XCTAssertEqual(report.staleEpochAccepts, 0)

    let end = shell.replay([
      .terminate(destinationID: "home"),
      .recover(destinationID: "home", epoch: "c"),
      .ready(transitionID: 3, epoch: "c"),
      .commit(transitionID: 3, epoch: "c"),
    ])
    XCTAssertEqual(end.restoredDrafts, 1)
    XCTAssertEqual(end.activeEpoch, "c")
    XCTAssertFalse(end.chromeTakeoverConfirmed)
    let closed = shell.replay([.teardown, .commit(transitionID: 3, epoch: "c")])
    XCTAssertEqual(closed.activeObserverCount, 0)
    XCTAssertEqual(closed.activeViewCount, 0)
    XCTAssertEqual(closed.duplicateCommits + closed.staleEpochAccepts, 0)
  }

  // MARK: Recovery

  func testFiftyRecoveriesSurviveInterruption() throws {
    for mode in modes {
      var shell = try connectedShell(mode)
      XCTAssertTrue(shell.saveDraft("long note", for: "home"))
      var counter = 0
      func nextEpoch() -> String {
        counter += 1
        return "r\(counter)"
      }

      for cycle in 0..<50 {
        shell.handleWebContentProcessTerminated(for: "home")
        XCTAssertEqual(shell.session(for: "home")?.isActive, false)
        let first = try XCTUnwrap(shell.beginRecovery(for: "home", epoch: nextEpoch()))
        _ = shell.markReady(transitionID: first.id, epoch: first.epoch)

        switch cycle % 5 {
        case 0:
          let selection = try XCTUnwrap(shell.selectDestination("guide"))
          XCTAssertEqual(selection.interrupted, ["home"])
          try follow(selection, epoch: nextEpoch(), in: &shell)
        case 1:
          let link = try XCTUnwrap(shell.openDeepLink(url("/guide/x"), epoch: nextEpoch()))
          XCTAssertEqual(link.interrupted, ["home"])
          commit(try XCTUnwrap(link.transition), in: &shell)
          connect("guide", in: &shell)
        case 2:
          XCTAssertEqual(shell.setLifecycle(.background), ["home"])
          XCTAssertNil(shell.beginRecovery(for: "home", epoch: nextEpoch()))
          XCTAssertEqual(shell.setLifecycle(.active), [])
        case 3:
          shell.handleWebContentProcessTerminated(for: "home")
        default:
          XCTAssertEqual(shell.commit(transitionID: first.id, epoch: first.epoch), .applied)
          connect("home", in: &shell)
        }

        if cycle % 5 != 4 {
          let before = shell
          XCTAssertEqual(shell.commit(transitionID: first.id, epoch: first.epoch), .stale)
          XCTAssertEqual(shell.fail(transitionID: first.id, epoch: first.epoch), .stale)
          XCTAssertEqual(shell.session(for: "home"), before.session(for: "home"))
          XCTAssertEqual(shell.activeDestinationID, before.activeDestinationID)
        }
        try follow(shell.selectDestination("home"), epoch: nextEpoch(), in: &shell)
        if shell.needsRecovery("home") {
          let again = try XCTUnwrap(shell.beginRecovery(for: "home", epoch: nextEpoch()))
          commit(again, in: &shell)
          connect("home", in: &shell)
        }
        XCTAssertTrue(shell.isDocumentCurrent(for: "home"))
        XCTAssertEqual(shell.lastCommittedURL(for: "home"), url("/"))
        XCTAssertEqual(shell.drafts.draft(for: "home"), "long note")
      }
      // A shared page that recovered on another tab returns home with a message, not a load.
      XCTAssertEqual(shell.metrics.restoredDrafts, mode == .perTab ? 50 : 30)
    }
  }

  // MARK: Native chrome

  func testChromeTakeoverFollowsTheCommittedDocument() throws {
    var shell = try connectedShell(.perTab)
    XCTAssertFalse(shell.chromeTakeoverConfirmed)
    XCTAssertNil(shell.chromePayload(for: "guide", status: .confirmed))
    XCTAssertNotNil(shell.chromePayload(for: "home", status: .confirmed))
    XCTAssertNil(shell.chromePayload(for: "home", status: .confirmed), "Sent once")
    XCTAssertTrue(shell.chromeTakeoverConfirmed)

    let cancelled = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/a"), kind: .link, epoch: "a"))
    XCTAssertTrue(shell.chromeTakeoverConfirmed)
    _ = shell.cancel(transitionID: cancelled.id, epoch: "a")
    XCTAssertTrue(shell.chromeTakeoverConfirmed)

    let next = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/b"), kind: .link, epoch: "b"))
    commit(next, in: &shell)
    XCTAssertFalse(shell.chromeTakeoverConfirmed)
    XCTAssertNil(shell.chromePayload(for: "home", status: .confirmed), "No handshake yet")
    connect("home", in: &shell)
    XCTAssertNotNil(shell.chromePayload(for: "home", status: .confirmed))
    XCTAssertNotNil(shell.chromePayload(for: "home", status: .released))
    XCTAssertFalse(shell.chromeTakeoverConfirmed)
    XCTAssertNotNil(shell.chromePayload(for: "home", status: .confirmed))
    shell.handleWebContentProcessTerminated(for: "home")
    XCTAssertFalse(shell.chromeTakeoverConfirmed)
  }

  func testOldPagesAndSilentPagesKeepTheirOwnControls() throws {
    var old = try coordinator(.sharedWebView)
    let first = try XCTUnwrap(
      old.begin(destinationID: "home", url: url("/"), kind: .initial, epoch: "v1"))
    commit(first, in: &old)
    connect("home", in: &old, versions: [1])
    XCTAssertEqual(old.session(for: "home")?.negotiatedVersion, .v1)
    XCTAssertNil(old.chromePayload(for: "home", status: .confirmed))
    XCTAssertFalse(old.chromeTakeoverConfirmed)

    var silent = try coordinator(.sharedWebView)
    let load = try XCTUnwrap(
      silent.begin(destinationID: "home", url: url("/"), kind: .initial, epoch: "silent"))
    commit(load, in: &silent)
    XCTAssertFalse(silent.handleHandshakeTimeout(for: "home", epoch: "other"))
    XCTAssertTrue(silent.handleHandshakeTimeout(for: "home", epoch: "silent"))
    XCTAssertFalse(silent.handleHandshakeTimeout(for: "home", epoch: "silent"))
    XCTAssertNil(silent.chromePayload(for: "home", status: .confirmed))
    // Without a bridge, switching tabs loads the page.
    XCTAssertEqual(
      silent.selectDestination("guide")?.action, .load(url("/guide"), .tabSwitch))
  }

  // MARK: Back

  func testOneGestureGoesBackAtMostOnePage() throws {
    for mode in modes {
      var shell = try connectedShell(mode)
      XCTAssertNil(shell.beginBackGesture())
      try load("home", url("/one"), .link, epoch: "one", in: &shell)
      try load("home", url("/two"), .link, epoch: "two", in: &shell)
      XCTAssertEqual(shell.historyDepth(for: "home"), 2)
      shell.setEditing(true, for: "home")

      let cancelled = try XCTUnwrap(shell.beginBackGesture())
      XCTAssertNil(shell.beginBackGesture(), "A second gesture cannot overlap")
      let committed = shell.session(for: "home")
      XCTAssertTrue(shell.cancelBackGesture(id: cancelled.id))
      XCTAssertFalse(shell.commitBackGesture(id: cancelled.id))
      XCTAssertEqual(shell.session(for: "home"), committed)
      XCTAssertTrue(shell.isEditing("home"))
      XCTAssertEqual(shell.historyDepth(for: "home"), 2)
      XCTAssertEqual(shell.metrics.backPops, 0)

      let gesture = try XCTUnwrap(shell.beginBackGesture())
      XCTAssertTrue(shell.commitBackGesture(id: gesture.id))
      XCTAssertFalse(shell.commitBackGesture(id: gesture.id))
      XCTAssertEqual(shell.metrics.backPops, 1)
      XCTAssertNil(shell.beginBackGesture(), "WebKit has not started going back yet")
      let back = try XCTUnwrap(
        shell.begin(destinationID: "home", url: url("/one"), kind: .back, epoch: "back"))
      XCTAssertNil(shell.beginBackGesture(), "The page is still going back")
      commit(back, in: &shell)
      XCTAssertEqual(shell.commit(transitionID: back.id, epoch: "back"), .duplicate)
      XCTAssertEqual(shell.historyDepth(for: "home"), 1)
      XCTAssertEqual(shell.metrics.backPops, 1)
    }
  }

  func testGoingBackWithinAPageAllowsTheNextGestureOnceSettled() throws {
    var shell = try connectedShell(.perTab)
    let first = try XCTUnwrap(shell.beginBackGesture(canGoBack: true))
    let committed = shell.session(for: "home")
    XCTAssertTrue(shell.commitBackGesture(id: first.id))
    shell.settleBack(id: first.id + 1)
    XCTAssertNil(shell.beginBackGesture(canGoBack: true))
    shell.settleBack(id: first.id)
    XCTAssertEqual(shell.session(for: "home"), committed)
    let second = try XCTUnwrap(shell.beginBackGesture(canGoBack: true))
    XCTAssertTrue(shell.commitBackGesture(id: second.id))
    XCTAssertEqual(shell.metrics.backPops, 2)
    // A load in a hidden tab does not affect it. Leaving the tab ends the wait.
    XCTAssertNotNil(
      shell.begin(destinationID: "notes", url: url("/notes"), kind: .link, epoch: "hidden"))
    XCTAssertEqual(shell.pendingBackID, second.id)
    _ = shell.selectDestination("guide")
    XCTAssertNil(shell.pendingBackID)
  }

  func testAGestureEndsWhenItsPageIsReplaced() throws {
    var shell = try connectedShell(.perTab)
    let beforeLoad = try XCTUnwrap(shell.beginBackGesture(canGoBack: true))
    try load("home", url("/new"), .link, epoch: "new", in: &shell)
    XCTAssertFalse(shell.commitBackGesture(id: beforeLoad.id))
    let beforeSwitch = try XCTUnwrap(shell.beginBackGesture(canGoBack: true))
    _ = shell.selectDestination("guide")
    XCTAssertFalse(shell.commitBackGesture(id: beforeSwitch.id))
    XCTAssertEqual(shell.metrics.backPops, 0)
  }

  func testSharedHistoryBringsItsTabBack() throws {
    var shell = try coordinator(.sharedWebView)
    let first = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/"), kind: .initial, epoch: "a"))
    commit(first, in: &shell)
    let second = try XCTUnwrap(
      shell.begin(destinationID: "guide", url: url("/guide"), kind: .tabSwitch, epoch: "b"))
    XCTAssertEqual(shell.activeDestinationID, "home", "Not until it commits")
    commit(second, in: &shell)
    XCTAssertEqual(shell.activeDestinationID, "guide")
    let back = try XCTUnwrap(
      shell.begin(destinationID: "guide", url: url("/"), kind: .back, epoch: "c"))
    commit(back, in: &shell)
    XCTAssertEqual(shell.activeDestinationID, "home")
    XCTAssertTrue(shell.isDocumentCurrent(for: "home"))
  }

  // MARK: Shared web view

  func testWebNavigationUpdatesTheTabWithoutAnEcho() throws {
    var shell = try connectedShell(.sharedWebView)
    let navigations = shell.metrics.navigationsEmitted
    let outbound = shell.session(for: "home")?.outboundSequence
    let result = shell.receive(
      message("navigate", shell, from: "home", seq: 1, ["tab": "guide"]),
      frame: mainFrame, from: "home")
    XCTAssertEqual(
      result,
      .accepted(
        .message(.navigate(tab: "guide", seq: 1)),
        selection: ShellSelection(destinationID: "guide", action: .show, interrupted: [])))
    XCTAssertEqual(shell.activeDestinationID, "guide")
    // UIKit now reports that the guide tab appeared.
    XCTAssertEqual(shell.selectDestination("guide")?.action, .show)
    XCTAssertEqual(shell.metrics.navigationsEmitted, navigations)
    XCTAssertEqual(shell.session(for: "guide")?.outboundSequence, outbound)
    XCTAssertNil(shell.session(for: "guide")?.pendingNavigation)
  }

  func testNativeTapPostsOnceAndBeatsAnOlderPageRequest() throws {
    var shell = try connectedShell(.sharedWebView)
    guard case .postNavigate(let request)? = shell.selectDestination("guide")?.action
    else { return XCTFail("Expected one message") }
    let navigations = shell.metrics.navigationsEmitted
    XCTAssertEqual(shell.selectDestination("guide")?.action, .show)
    XCTAssertEqual(shell.metrics.navigationsEmitted, navigations)

    // The page sent this before it saw the tap.
    XCTAssertEqual(
      shell.receive(
        message("navigate", shell, from: "guide", seq: 1, ["tab": "notes"]),
        frame: mainFrame, from: "guide"),
      .ignored)
    XCTAssertEqual(shell.activeDestinationID, "guide")
    XCTAssertEqual(shell.session(for: "guide")?.pendingNavigation, request)

    // No reply: the timeout allows exactly one fallback load.
    let session = shell.session(for: "guide")
    XCTAssertTrue(shell.handleNavigationAckTimeout(for: request))
    XCTAssertFalse(shell.handleNavigationAckTimeout(for: request))
    XCTAssertEqual(shell.session(for: "guide")?.epoch, session?.epoch)
    XCTAssertEqual(shell.session(for: "guide")?.didCompleteHandshake, true)
  }

  func testReturningBeforeASharedLoadCommitsNeedsNoLoad() throws {
    var shell = try coordinator(.sharedWebView)
    let first = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/"), kind: .initial, epoch: "a"))
    commit(first, in: &shell)
    XCTAssertEqual(shell.selectDestination("guide")?.action, .load(url("/guide"), .tabSwitch))
    let guide = try XCTUnwrap(
      shell.begin(destinationID: "guide", url: url("/guide"), kind: .tabSwitch, epoch: "b"))
    let selection = try XCTUnwrap(shell.selectDestination("home"))
    XCTAssertEqual(selection.interrupted, ["guide"])
    XCTAssertEqual(selection.action, .show)
    XCTAssertEqual(shell.commit(transitionID: guide.id, epoch: "b"), .stale)
    XCTAssertEqual(shell.activeDestinationID, "home")
  }

  // MARK: Visibility and trust

  func testHiddenTabsCannotCauseVisibleEffects() throws {
    var shell = try connectedShell(.perTab)
    try follow(shell.selectDestination("guide"), epoch: "guide", in: &shell)
    let hidden = shell.session(for: "home")
    let requests: [(String, [String: Any])] = [
      ("navigate", ["tab": "notes"]), ("menu", [:]), ("action", ["revision": 1, "id": "save"]),
      ("haptic", ["style": "light"]), ("sheet", ["id": "settings", "detents": ["medium"]]),
    ]
    for (type, extra) in requests {
      XCTAssertEqual(
        shell.receive(
          message(type, shell, from: "home", seq: 1, extra), frame: mainFrame, from: "home"),
        .ignored, type)
    }
    XCTAssertEqual(shell.session(for: "home"), hidden, "Sequence and counters are untouched")
    XCTAssertEqual(shell.activeDestinationID, "guide")
    XCTAssertEqual(shell.metrics.ignoredInactiveMessages, 5)
    XCTAssertNil(shell.insetsPayload(for: "home", bottom: 100))

    _ = shell.selectDestination("home")
    _ = shell.setLifecycle(.background)
    let menu = message("menu", shell, from: "home", seq: 1)
    XCTAssertEqual(shell.receive(menu, frame: mainFrame, from: "home"), .ignored)
    XCTAssertEqual(shell.lifecyclePayload(for: "home")?["state"] as? String, "background")
    _ = shell.setLifecycle(.active)
    XCTAssertEqual(
      shell.receive(menu, frame: mainFrame, from: "home"),
      .accepted(.message(.menu(seq: 1)), selection: nil))
  }

  func testAnInactiveAppIgnoresVisibleEffectsWithoutUsingTheirSequence() throws {
    for mode in modes {
      var shell = try connectedShell(mode)
      let committed = shell.session(for: "home")
      XCTAssertEqual(shell.setLifecycle(.inactive), [])
      XCTAssertFalse(shell.canCauseVisibleEffects("home"))
      let requests: [(String, [String: Any])] = [
        ("navigate", ["tab": "guide"]), ("menu", [:]), ("action", ["revision": 1, "id": "save"]),
        ("haptic", ["style": "light"]), ("sheet", ["id": "settings", "detents": ["medium"]]),
      ]
      for (type, extra) in requests {
        XCTAssertEqual(
          shell.receive(
            message(type, shell, from: "home", seq: 1, extra), frame: mainFrame, from: "home"),
          .ignored, type)
      }
      XCTAssertNil(shell.chromePayload(for: "home", status: .confirmed))
      XCTAssertEqual(shell.session(for: "home"), committed)
      XCTAssertEqual(shell.activeDestinationID, "home")

      _ = shell.setLifecycle(.active)
      XCTAssertNotNil(shell.chromePayload(for: "home", status: .confirmed))
      XCTAssertEqual(
        shell.receive(message("menu", shell, from: "home", seq: 1), frame: mainFrame, from: "home"),
        .accepted(.message(.menu(seq: 1)), selection: nil))
    }
  }

  func testTheOldSharedPageCannotActForTheNewTab() throws {
    let requests: [(String, [String: Any])] = [
      ("navigate", ["tab": "notes"]), ("menu", [:]), ("action", ["revision": 1, "id": "save"]),
      ("haptic", ["style": "light"]), ("sheet", ["id": "settings", "detents": ["medium"]]),
    ]

    // A deep link is loading, so the committed page still belongs to Home.
    var loading = try connectedShell(.sharedWebView)
    let link = try XCTUnwrap(loading.openDeepLink(url("/guide/5"), epoch: "deep"))
    let old = loading.session(for: "guide")
    for (type, extra) in requests {
      XCTAssertEqual(
        loading.receive(
          message(type, loading, from: "guide", seq: 1, extra), frame: mainFrame, from: "guide"),
        .ignored, type)
    }
    XCTAssertNil(loading.chromePayload(for: "guide", status: .confirmed))
    XCTAssertEqual(loading.session(for: "guide"), old)
    XCTAssertEqual(loading.activeDestinationID, "guide")
    commit(try XCTUnwrap(link.transition), in: &loading)
    connect("guide", in: &loading)
    XCTAssertTrue(loading.canCauseVisibleEffects("guide"))

    // A message is on its way to the page. Its reply still works and restores ownership.
    var pending = try connectedShell(.sharedWebView)
    let selection = pending.selectDestination("guide")
    for (type, extra) in requests {
      XCTAssertEqual(
        pending.receive(
          message(type, pending, from: "guide", seq: 1, extra), frame: mainFrame, from: "guide"),
        .ignored, type)
    }
    XCTAssertNil(pending.session(for: "guide")?.lastSequence)
    try follow(selection, epoch: "unused", in: &pending)
    XCTAssertTrue(pending.canCauseVisibleEffects("guide"))
    XCTAssertEqual(
      pending.receive(
        message("menu", pending, from: "guide", seq: 1), frame: mainFrame, from: "guide"),
      .accepted(.message(.menu(seq: 1)), selection: nil))
  }

  func testAHiddenLoadCannotTakeOverTheSelection() throws {
    var shell = try connectedShell(.perTab)
    let guide = try XCTUnwrap(
      shell.begin(destinationID: "guide", url: url("/guide"), kind: .tabSwitch, epoch: "g"))
    _ = shell.selectDestination("notes")
    commit(guide, in: &shell)
    XCTAssertEqual(shell.activeDestinationID, "notes")
    XCTAssertTrue(shell.isDocumentCurrent(for: "guide"))
  }

  func testUntrustedFramesAreCountedAndIgnored() throws {
    for mode in modes {
      var shell = try connectedShell(mode)
      let body = message("navigate", shell, from: "home", seq: 1, ["tab": "guide"])
      let foreign = BridgeFrameInfo(
        isMainFrame: true, requestURL: url("/"),
        securityOrigin: WebOrigin("https://evil.example", debug: false))
      for frame in [subframe, foreign] {
        XCTAssertEqual(
          shell.receive(body, frame: frame, from: "home"), .rejected(.untrustedFrame))
      }
      XCTAssertEqual(shell.metrics.rejectedUntrustedFrames, 2)
      XCTAssertEqual(shell.session(for: "home")?.stats().droppedUntrustedFrame, 2)
      XCTAssertNil(shell.session(for: "home")?.lastSequence)
      XCTAssertEqual(shell.activeDestinationID, "home")
    }
  }

  // MARK: Deep links, keyboard and drafts

  func testDeepLinksBeginAtMostOneLoad() throws {
    for mode in modes {
      var shell = try connectedShell(mode)
      let before = shell
      XCTAssertNil(shell.openDeepLink(URL(string: "https://evil.example/guide")!, epoch: "x"))
      XCTAssertEqual(shell, before)

      let link = try XCTUnwrap(shell.openDeepLink(url("/guide/5"), epoch: "deep"))
      XCTAssertEqual(link.destinationID, "guide")
      XCTAssertEqual(link.transition?.url, url("/guide/5"))
      // The tab appearing must not begin a second load.
      XCTAssertEqual(shell.selectDestination("guide")?.action, .show)
      XCTAssertEqual(shell.metrics.begunTransitions, before.metrics.begunTransitions + 1)
      commit(try XCTUnwrap(link.transition), in: &shell)
      connect("guide", in: &shell)

      let session = shell.session(for: "guide")
      let section = try XCTUnwrap(shell.openDeepLink(url("/guide/5#part"), epoch: "same"))
      XCTAssertNil(section.transition)
      XCTAssertEqual(shell.session(for: "guide"), session)
    }
  }

  func testRecoveryReturnsToAnInPageURL() throws {
    var shell = try connectedShell(.perTab)
    shell.noteCurrentURL(url("/compose/7"), for: "home")
    shell.noteCurrentURL(URL(string: "https://evil.example/"), for: "home")
    XCTAssertEqual(shell.lastCommittedURL(for: "home"), url("/compose/7"))
    let load = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/later"), kind: .link, epoch: "later"))
    shell.noteCurrentURL(url("/later"), for: "home")
    XCTAssertEqual(shell.lastCommittedURL(for: "home"), url("/compose/7"), "Not committed")
    _ = shell.cancel(transitionID: load.id, epoch: "later")
    shell.handleWebContentProcessTerminated(for: "home")
    XCTAssertEqual(shell.beginRecovery(for: "home", epoch: "r")?.url, url("/compose/7"))
  }

  func testKeyboardOverlapCountsOnlyTheCoveredPartOfTheWebView() {
    // The web view ends 83 points above the screen edge, where the tab bar is.
    let web = ShellRect(x: 0, y: 100, width: 393, height: 669)
    XCTAssertEqual(web.keyboardOverlap(ShellRect(x: 0, y: 516, width: 393, height: 336)), 253)
    XCTAssertEqual(web.keyboardOverlap(ShellRect(x: 0, y: 852, width: 393, height: 336)), 0)
    XCTAssertEqual(web.keyboardOverlap(ShellRect(x: 0, y: 780, width: 393, height: 72)), 0)
    XCTAssertEqual(web.keyboardOverlap(ShellRect(x: 0, y: 0, width: 393, height: 852)), 669)
    XCTAssertEqual(
      web.keyboardOverlap(ShellRect(x: 40, y: 300, width: 300, height: 200)), 0, "Floating")
    XCTAssertEqual(
      web.keyboardOverlap(ShellRect(x: 500, y: 516, width: 393, height: 336)), 0, "Beside it")
    XCTAssertEqual(web.keyboardOverlap(ShellRect(x: 0, y: .nan, width: 393, height: 336)), 0)
    let viewport = ShellViewport(
      width: 393, height: 852, safeArea: BridgeInsets(top: 59, right: 0, bottom: 34, left: 0),
      keyboard: 253)
    XCTAssertEqual(viewport.effectiveBottomInset, 253)
  }

  /// A page adds these values as padding. A bar that lies outside of the web view must not count.
  func testOnlyTheSafeAreaThatCoversTheWebViewIsReported() {
    let page = ShellRect(x: 0, y: 0, width: 402, height: 760)
    let portrait = BridgeInsets(top: 44, right: 0, bottom: 83, left: 0)
    func insets(_ web: ShellRect, _ safeArea: BridgeInsets, _ page: ShellRect) -> [Double] {
      let covered = web.coveredInsets(in: page, safeArea: safeArea)
      return [covered.top, covered.right, covered.bottom, covered.left]
    }
    // This is where the controller puts it: between the title bar and the tab bar.
    let inside = ShellRect(x: 0, y: 44, width: 402, height: 633)
    XCTAssertEqual(insets(inside, portrait, page), [0, 0, 0, 0])
    XCTAssertEqual(insets(page, portrait, page), [44, 0, 83, 0], "It fills the page")
    let lower = ShellRect(x: 0, y: 20, width: 402, height: 740)
    XCTAssertEqual(insets(lower, portrait, page), [24, 0, 83, 0], "Partly under the title bar")

    let wide = ShellRect(x: 0, y: 0, width: 874, height: 402)
    let landscape = BridgeInsets(top: 32, right: 62, bottom: 53, left: 62)
    XCTAssertEqual(
      insets(ShellRect(x: 62, y: 32, width: 750, height: 317), landscape, wide), [0, 0, 0, 0])
    XCTAssertEqual(insets(wide, landscape, wide), [32, 62, 53, 62])
    XCTAssertEqual(
      insets(ShellRect(x: 0, y: 0, width: 402, height: 30), portrait, page), [30, 0, 0, 0],
      "Never more than the web view")
  }

  func testRepeatedViewportAndInsetValuesAreSentOnce() throws {
    var shell = try connectedShell(.perTab)
    let safeArea = BridgeInsets(top: 59, right: 0, bottom: 34, left: 0)
    func viewport(_ width: Double, _ keyboard: Double) -> ShellViewport {
      ShellViewport(width: width, height: 852, safeArea: safeArea, keyboard: keyboard)
    }
    XCTAssertNotNil(shell.viewportPayload(for: "home", viewport: viewport(393, 0)))
    XCTAssertNil(shell.viewportPayload(for: "home", viewport: viewport(393, 0)))
    XCTAssertEqual(
      shell.viewportPayload(for: "home", viewport: viewport(393, 253))?["keyboard"] as? Double, 253)
    XCTAssertNotNil(shell.viewportPayload(for: "home", viewport: viewport(852, 253)), "Rotated")
    XCTAssertNil(shell.insetsPayload(for: "home", bottom: 253), "Viewport already carries it")
    // A new document has not heard any of this.
    try load("home", url("/next"), .link, epoch: "next", in: &shell)
    XCTAssertNotNil(shell.viewportPayload(for: "home", viewport: viewport(852, 253)))
  }

  func testPagesWithoutViewportGetInsetsInstead() throws {
    let limited = ShellCoordinator(
      config: try configuration(), capabilities: ["navigation", "insets"])
    let cases: [(ShellCoordinator, [Int])] = [
      (limited, [1, 2]), (try coordinator(.perTab), [1]),
    ]
    for (start, versions) in cases {
      var shell = start
      let first = try XCTUnwrap(
        shell.begin(destinationID: "home", url: url("/"), kind: .initial, epoch: "a"))
      commit(first, in: &shell)
      connect("home", in: &shell, versions: versions)
      XCTAssertNil(shell.insetsPayload(for: "home", bottom: 0))
      XCTAssertEqual(shell.insetsPayload(for: "home", bottom: 5_000)?["bottom"] as? Double, 1_000)
      XCTAssertNil(shell.insetsPayload(for: "home", bottom: 1_000))
      XCTAssertNil(shell.insetsPayload(for: "home", bottom: .nan))
      XCTAssertEqual(shell.insetsPayload(for: "home", bottom: 0)?["bottom"] as? Double, 0)
      let safeArea = BridgeInsets(top: 0, right: 0, bottom: 34, left: 0)
      XCTAssertNil(
        shell.viewportPayload(
          for: "home",
          viewport: ShellViewport(width: 393, height: 852, safeArea: safeArea, keyboard: 0)))
    }
  }

  func testDraftStoreIsBounded() throws {
    var store = ShellDraftStore()
    let largest = String(repeating: "a", count: 65_536)
    XCTAssertTrue(store.save(largest, for: "home"))
    XCTAssertFalse(store.save(largest + "a", for: "home"))
    XCTAssertEqual(store.draft(for: "home"), largest)
    XCTAssertFalse(store.save(String(repeating: "\u{1F9ED}", count: 16_385), for: "guide"))
    for index in 0..<5 { XCTAssertTrue(store.save("\(index)", for: "tab\(index)")) }
    XCTAssertEqual(store.count, 5)
    XCTAssertNil(store.draft(for: "home"), "The oldest entry goes first")
    XCTAssertEqual(store.draft(for: "tab0"), "0")

    var shell = try coordinator(.perTab)
    XCTAssertFalse(shell.saveDraft("text", for: "unknown"))
    XCTAssertTrue(shell.saveDraft("text", for: "home"))
    shell.clearDraft(for: "home")
    XCTAssertNil(shell.drafts.draft(for: "home"))
  }

  // MARK: Resources

  func testEvictionKeepsTheVisibleTabAndPossibleDrafts() throws {
    var shell = try coordinator(.perTab)
    for id in ids {
      try follow(shell.selectDestination(id), epoch: "e-\(id)", in: &shell)
      if id == "guide" { shell.setEditing(true, for: id) }
      if id == "notes" { XCTAssertTrue(shell.saveDraft("note", for: id)) }
      if id == "search" { shell.noteCurrentURL(url("/search?q=tea"), for: id) }
    }
    XCTAssertEqual(shell.activeViewCount, 5)
    XCTAssertEqual(shell.evictCleanInactive(keeping: 5), [])
    XCTAssertEqual(shell.evictCleanInactive(keeping: 4), ["home"], "Least recently used")
    XCTAssertEqual(shell.evictCleanInactive(keeping: 1), ["search"])
    XCTAssertEqual(shell.activeViewCount, 3)
    XCTAssertEqual(shell.session(for: "search")?.isActive, false)
    XCTAssertEqual(
      shell.selectDestination("search")?.action, .load(url("/search?q=tea"), .recovery))

    var shared = try connectedShell(.sharedWebView)
    XCTAssertEqual(shared.evictCleanInactive(keeping: 1), [])
  }

  func testFiveBatchesReleaseEveryViewAndObserver() throws {
    for mode in modes {
      for batch in 0..<5 {
        var shell = try coordinator(mode)
        shell.setActiveObserverCount(8)
        for step in 0..<100 {
          let id = ids[step % ids.count]
          try follow(shell.selectDestination(id), epoch: "b\(batch)-\(step)", in: &shell)
          XCTAssertLessThanOrEqual(shell.activeViewCount, mode == .perTab ? 5 : 1)
        }
        let unfinished = try XCTUnwrap(
          shell.begin(
            destinationID: "settings", url: url("/settings/a"), kind: .link, epoch: "last"))
        shell.teardown()
        let after = shell
        shell.teardown()

        XCTAssertTrue(shell.isTornDown)
        XCTAssertEqual(shell.activeObserverCount, 0)
        XCTAssertEqual(shell.activeViewCount, 0)
        XCTAssertEqual(shell.drafts.count, 0)
        shell.setActiveObserverCount(3)
        shell.noteViewCreated(for: "home")
        XCTAssertNil(shell.selectDestination("home"))
        XCTAssertNil(shell.openDeepLink(url("/guide"), epoch: "late"))
        XCTAssertNil(shell.beginBackGesture(canGoBack: true))
        XCTAssertNil(
          shell.begin(destinationID: "home", url: url("/"), kind: .link, epoch: "late"))
        XCTAssertEqual(
          shell.receive(message("menu", shell, from: "home", seq: 1), frame: mainFrame, from: "home"),
          .ignored)
        XCTAssertEqual(shell, after)
        XCTAssertEqual(shell.commit(transitionID: unfinished.id, epoch: "last"), .stale)
        XCTAssertEqual(shell.activeViewCount, 0)
      }
    }
  }

  func testHiddenAndBackgroundActionMessagesAreIgnoredWithoutConsumingSequence() throws {
    var shell = try connectedShell(.perTab)
    try follow(shell.selectDestination("guide"), epoch: "guide", in: &shell)
    let hiddenBefore = shell.session(for: "home")
    let actionBody = message("action", shell, from: "home", seq: 1, ["revision": 7, "id": "submit"])
    XCTAssertEqual(shell.receive(actionBody, frame: mainFrame, from: "home"), .ignored)
    XCTAssertEqual(shell.session(for: "home"), hiddenBefore)
    XCTAssertEqual(shell.metrics.ignoredInactiveMessages, 1)

    _ = shell.selectDestination("home")
    _ = shell.setLifecycle(.inactive)
    XCTAssertEqual(shell.receive(actionBody, frame: mainFrame, from: "home"), .ignored)
    _ = shell.setLifecycle(.background)
    XCTAssertEqual(shell.receive(actionBody, frame: mainFrame, from: "home"), .ignored)
    XCTAssertEqual(shell.session(for: "home"), hiddenBefore)
    XCTAssertEqual(shell.metrics.ignoredInactiveMessages, 3)

    _ = shell.setLifecycle(.active)
    XCTAssertEqual(
      shell.receive(actionBody, frame: mainFrame, from: "home"),
      .accepted(.message(.action(revision: 7, id: "submit", seq: 1)), selection: nil))
    XCTAssertEqual(shell.session(for: "home")?.lastSequence, 1)
  }

  func testDraftStoreCJKBoundarySaveResultAndEmptyDestinationRejection() throws {
    var store = ShellDraftStore()
    // 3-byte CJK UTF-8 boundary: 21,845 * 3 + 1 = 65,536 bytes passes; +1 byte & 21,846 CJK fail.
    let cjkExact = String(repeating: "\u{6C49}", count: 21_845) + "a"
    let cjkOver1 = String(repeating: "\u{6C49}", count: 21_845) + "ab"
    let cjkOver2 = String(repeating: "\u{6C49}", count: 21_846)
    XCTAssertEqual(cjkExact.utf8.count, 65_536)
    XCTAssertEqual(cjkOver1.utf8.count, 65_537)
    XCTAssertEqual(cjkOver2.utf8.count, 65_538)

    XCTAssertEqual(
      store.saveWithResult("", for: ""),
      ShellDraftSaveResult(
        saved: false, failure: .emptyDestination, byteCount: 0, maxEntryBytes: 65_536,
        evictedDestinationID: nil, preservedPreviousDraft: false))
    XCTAssertFalse(store.save("abc", for: ""))

    XCTAssertEqual(
      store.saveWithResult(cjkExact, for: "home"),
      ShellDraftSaveResult(
        saved: true, failure: nil, byteCount: 65_536, maxEntryBytes: 65_536,
        evictedDestinationID: nil, preservedPreviousDraft: false))
    XCTAssertEqual(
      store.saveWithResult(cjkOver1, for: "home"),
      ShellDraftSaveResult(
        saved: false, failure: .oversize, byteCount: 65_537, maxEntryBytes: 65_536,
        evictedDestinationID: nil, preservedPreviousDraft: true))
    XCTAssertEqual(store.draft(for: "home"), cjkExact)
    XCTAssertEqual(
      store.saveWithResult(cjkOver2, for: "home"),
      ShellDraftSaveResult(
        saved: false, failure: .oversize, byteCount: 65_538, maxEntryBytes: 65_536,
        evictedDestinationID: nil, preservedPreviousDraft: true))
    XCTAssertEqual(store.draft(for: "home"), cjkExact)

    // 6th-entry eviction identifies the evicted destination ID.
    for index in 0..<4 {
      XCTAssertNil(store.saveWithResult("v\(index)", for: "tab\(index)").evictedDestinationID)
    }
    let sixth = store.saveWithResult("v4", for: "tab4")
    XCTAssertTrue(sixth.saved)
    XCTAssertEqual(sixth.evictedDestinationID, "home")
    XCTAssertEqual(store.count, 5)
    XCTAssertNil(store.draft(for: "home"))

    // Coordinator structured saveDraftResult distinguishes unknown, oversize, and tornDown.
    var shell = try coordinator(.perTab)
    XCTAssertEqual(shell.saveDraftResult("x", for: "unknown").failure, .unknownDestination)
    XCTAssertEqual(shell.saveDraftResult("x", for: "").failure, .emptyDestination)
    XCTAssertTrue(shell.saveDraftResult(cjkExact, for: "home").saved)
    let oversize = shell.saveDraftResult(cjkOver2, for: "home")
    XCTAssertFalse(oversize.saved)
    XCTAssertEqual(oversize.failure, .oversize)
    XCTAssertTrue(oversize.preservedPreviousDraft)
    XCTAssertEqual(shell.drafts.draft(for: "home"), cjkExact)
    shell.teardown()
    let afterTeardown = shell.saveDraftResult("x", for: "home")
    XCTAssertFalse(afterTeardown.saved)
    XCTAssertEqual(afterTeardown.failure, .tornDown)
  }

  func testRecoveryStateDistinguishesRecoverableProcessFromUnrecoverableMemory() throws {
    var shell = try connectedShell(.perTab)
    XCTAssertEqual(shell.recoveryState(for: "home").memoryState, .healthy)
    XCTAssertEqual(shell.recoveryState(for: "home").reason, .active)

    // WebContent termination with a host-saved draft is a recoverable process state.
    XCTAssertTrue(shell.saveDraft("keep me", for: "home"))
    shell.handleWebContentProcessTerminated(for: "home")
    let recoverable = shell.recoveryState(for: "home")
    XCTAssertEqual(recoverable.memoryState, .recoverableProcess)
    XCTAssertEqual(recoverable.reason, .processTerminated)
    XCTAssertTrue(recoverable.canRecoverURL)
    XCTAssertEqual(recoverable.recoveryURL, url("/"))
    XCTAssertTrue(recoverable.hasInMemoryDraft)
    let rec = try XCTUnwrap(shell.beginRecovery(for: "home", epoch: "rec-1"))
    commit(rec, in: &shell)
    XCTAssertEqual(shell.recoveryState(for: "home").memoryState, .healthy)

    // WebContent termination with unsaved editing state and no saved draft is unrecoverable memory.
    try follow(shell.selectDestination("guide"), epoch: "g1", in: &shell)
    shell.setEditing(true, for: "guide")
    shell.handleWebContentProcessTerminated(for: "guide")
    let unsavedLost = shell.recoveryState(for: "guide")
    XCTAssertEqual(unsavedLost.memoryState, .unrecoverableMemory)
    XCTAssertEqual(unsavedLost.reason, .unsavedWebContentLost)
    XCTAssertTrue(unsavedLost.canRecoverURL)
    XCTAssertFalse(unsavedLost.hasInMemoryDraft)
    let guideRec = try XCTUnwrap(shell.beginRecovery(for: "guide", epoch: "g2"))
    commit(guideRec, in: &shell)

    // Oversize draft save rejection surfaces unrecoverable memory state until resolved.
    XCTAssertEqual(
      shell.saveDraftResult(String(repeating: "\u{6C49}", count: 21_846), for: "guide").failure,
      .oversize)
    XCTAssertEqual(shell.recoveryState(for: "guide").memoryState, .unrecoverableMemory)
    XCTAssertEqual(shell.recoveryState(for: "guide").reason, .draftCapacityRejected)
    XCTAssertTrue(shell.saveDraft("fits", for: "guide"))
    XCTAssertEqual(shell.recoveryState(for: "guide").memoryState, .healthy)

    // Clean inactive per-tab eviction is recoverable.
    try follow(shell.selectDestination("notes"), epoch: "n1", in: &shell)
    try follow(shell.selectDestination("search"), epoch: "s1", in: &shell)
    XCTAssertEqual(shell.evictCleanInactive(keeping: 1), ["notes"])
    let evicted = shell.recoveryState(for: "notes")
    XCTAssertEqual(evicted.memoryState, .recoverableProcess)
    XCTAssertEqual(evicted.reason, .cleanViewEvicted)
    XCTAssertTrue(evicted.canRecoverURL)

    // Teardown (app eviction) is unrecoverable memory state.
    shell.teardown()
    let tornDown = shell.recoveryState(for: "home")
    XCTAssertEqual(tornDown.memoryState, .unrecoverableMemory)
    XCTAssertEqual(tornDown.reason, .shellTornDown)
    XCTAssertFalse(tornDown.canRecoverURL)
    XCTAssertNil(tornDown.recoveryURL)
    XCTAssertFalse(tornDown.hasInMemoryDraft)

    // Shared web view resolves per-destination recovery URLs and scopes unsaved loss to the active tab.
    var shared = try connectedShell(.sharedWebView)
    shared.noteCurrentURL(url("/home/42"), for: "home")
    try follow(shared.selectDestination("notes"), epoch: "sh-notes", in: &shared)
    XCTAssertEqual(shared.recoveryState(for: "home").recoveryURL, url("/home/42"))
    XCTAssertEqual(shared.recoveryState(for: "guide").recoveryURL, url("/guide"))
    XCTAssertEqual(shared.recoveryState(for: "notes").recoveryURL, url("/notes"))
    shared.setEditing(true, for: "notes")
    shared.handleWebContentProcessTerminated(for: "notes")
    XCTAssertEqual(shared.recoveryState(for: "notes").memoryState, .unrecoverableMemory)
    XCTAssertEqual(shared.recoveryState(for: "notes").reason, .unsavedWebContentLost)
    XCTAssertEqual(shared.recoveryState(for: "home").memoryState, .recoverableProcess)
    XCTAssertEqual(shared.recoveryState(for: "home").reason, .processTerminated)
    XCTAssertEqual(shared.recoveryState(for: "home").recoveryURL, url("/home/42"))
  }

  func testProvisionalNavigationTrackerHandlesNilWebViewURLAndSingleResponseCancel() throws {
    var shell = try connectedShell(.perTab)
    var tracker = ProvisionalNavigationTracker()

    // 1. Page-initiated navigation where webView.url is nil at didStartProvisionalNavigation.
    let target = url("/guide")
    tracker.recordAllowedMainFrameAction(url: target, kind: .link, isSameDocument: false)
    let start = tracker.resolveProvisionalStart(token: 10, webViewURL: nil)
    XCTAssertEqual(start, .beginPageLoad(url: target, kind: .link))
    let transition = try XCTUnwrap(
      shell.begin(destinationID: "home", url: target, kind: .link, epoch: "page-1"))
    tracker.markStarted(token: 10, transition: transition)

    // Same-document fragment action must not clobber pending action URL or kind.
    tracker.recordAllowedMainFrameAction(
      url: url("/guide#part"), kind: .link, isSameDocument: true)
    XCTAssertNil(tracker.nextActionURL)

    // 2. Main-frame error response cancels once; subsequent WebKit error 102 does not double-cancel.
    let cancelled = try XCTUnwrap(tracker.cancelStartedForDisallowedResponse())
    XCTAssertEqual(cancelled, transition)
    XCTAssertEqual(shell.cancel(transitionID: cancelled.id, epoch: cancelled.epoch), .applied)
    XCTAssertEqual(shell.metrics.rejectedStaleCallbacks, 0)

    // Simulated WebKit didFailProvisionalNavigation (code 102) for token 10 after response cancel.
    let lateFail = tracker.fail(10)
    XCTAssertNil(lateFail.transition)
    XCTAssertFalse(lateFail.isCommitted)
    XCTAssertEqual(shell.metrics.rejectedStaleCallbacks, 0)
    // A late didStartProvisionalNavigation for the retired token is also ignored.
    XCTAssertEqual(tracker.resolveProvisionalStart(token: 10, webViewURL: target), .ignore)

    // 3. Subsequent valid commit clears nextActionURL and tracks committedToken.
    tracker.recordAllowedMainFrameAction(url: url("/ok"), kind: .link, isSameDocument: false)
    XCTAssertEqual(
      tracker.resolveProvisionalStart(token: 11, webViewURL: nil),
      .beginPageLoad(url: url("/ok"), kind: .link))
    let okTransition = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/ok"), kind: .link, epoch: "page-2"))
    tracker.markStarted(token: 11, transition: okTransition)
    XCTAssertEqual(shell.markReady(transitionID: okTransition.id, epoch: okTransition.epoch), .applied)
    let commitOutcome = tracker.commit(11)
    XCTAssertFalse(commitOutcome.isDuplicate)
    XCTAssertEqual(commitOutcome.transition, okTransition)
    XCTAssertEqual(
      shell.commit(transitionID: okTransition.id, epoch: okTransition.epoch, url: url("/ok")),
      .applied)
    XCTAssertTrue(tracker.commit(11).isDuplicate)
    XCTAssertEqual(shell.metrics.rejectedStaleCallbacks, 0)
  }

  func testAReplacedLoadCanStillCommitWhileTheReplacementIsOnItsWay() {
    var tracker = ProvisionalNavigationTracker()
    let link = ShellTransition(
      id: 3, epoch: "next", destinationID: "home", url: url("/"), kind: .deepLink)
    tracker.recordRequested(token: 3, transition: link)
    tracker.recordRequested(token: 4, transition: link)
    XCTAssertTrue(tracker.isRetired(3))
    let replaced = tracker.commit(3)
    XCTAssertFalse(replaced.isDuplicate)
    XCTAssertNil(replaced.transition)
    XCTAssertEqual(tracker.committedToken, 3)
    XCTAssertEqual(tracker.commit(4).transition, link)
    XCTAssertEqual(tracker.committedToken, 4)
  }

  func testProvisionalNavigationTrackerRetainsRetirementAcrossResetAndLargeLoadCounts() throws {
    var shell = try connectedShell(.perTab)
    var tracker = ProvisionalNavigationTracker()

    // Commit token 1 so committedToken remains pinned across many subsequent failed loads.
    let initial = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/start"), kind: .link, epoch: "p0"))
    tracker.recordRequested(token: 1, transition: initial)
    XCTAssertEqual(tracker.resolveProvisionalStart(token: 1, webViewURL: url("/start")), .promoteRequested(initial))
    tracker.markStarted(token: 1, transition: initial)
    XCTAssertEqual(shell.markReady(transitionID: initial.id, epoch: initial.epoch), .applied)
    XCTAssertEqual(tracker.commit(1).transition, initial)
    XCTAssertEqual(shell.commit(transitionID: initial.id, epoch: initial.epoch), .applied)

    // Retire 80 loads (>64) via disallowed responses; early tombstones must never be dropped.
    for index in 2...81 {
      let token = UInt64(index)
      let target = url("/err/\(index)")
      tracker.recordAllowedMainFrameAction(url: target, kind: .link, isSameDocument: false)
      XCTAssertEqual(
        tracker.resolveProvisionalStart(token: token, webViewURL: nil),
        .beginPageLoad(url: target, kind: .link))
      let tr = try XCTUnwrap(
        shell.begin(destinationID: "home", url: target, kind: .link, epoch: "err-\(index)"))
      tracker.markStarted(token: token, transition: tr)
      let cancelled = try XCTUnwrap(tracker.cancelStartedForDisallowedResponse())
      XCTAssertEqual(shell.cancel(transitionID: cancelled.id, epoch: cancelled.epoch), .applied)
    }
    XCTAssertFalse(tracker.isRetired(1))
    XCTAssertTrue(tracker.commit(1).isDuplicate)
    XCTAssertTrue(tracker.isRetired(2))
    XCTAssertEqual(tracker.resolveProvisionalStart(token: 2, webViewURL: url("/err/2")), .ignore)
    XCTAssertNil(tracker.fail(2).transition)

    // A new monotonic token after >64 retirements still starts cleanly.
    tracker.recordAllowedMainFrameAction(url: url("/after80"), kind: .link, isSameDocument: false)
    XCTAssertEqual(
      tracker.resolveProvisionalStart(token: 82, webViewURL: nil),
      .beginPageLoad(url: url("/after80"), kind: .link))
    let active = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/after80"), kind: .link, epoch: "after80"))
    tracker.markStarted(token: 82, transition: active)

    // resetForLostDocument() must retain retirement of previously seen tokens (including 82 & 1).
    tracker.resetForLostDocument()
    XCTAssertTrue(tracker.isRetired(1))
    XCTAssertTrue(tracker.isRetired(2))
    XCTAssertTrue(tracker.isRetired(82))
    XCTAssertEqual(tracker.resolveProvisionalStart(token: 82, webViewURL: url("/after80")), .ignore)
    XCTAssertNil(tracker.fail(82).transition)
    XCTAssertFalse(tracker.fail(82).isCommitted)

    // A brand-new monotonic token after reset starts cleanly.
    tracker.recordAllowedMainFrameAction(url: url("/recovered"), kind: .recovery, isSameDocument: false)
    XCTAssertEqual(
      tracker.resolveProvisionalStart(token: 83, webViewURL: nil),
      .beginPageLoad(url: url("/recovered"), kind: .recovery))
    XCTAssertEqual(shell.metrics.rejectedStaleCallbacks, 0)
  }

  func testNoContentResponseCancelsProvisionalWithoutReadyOrRefusal() throws {
    var shell = try connectedShell(.perTab)
    var tracker = ProvisionalNavigationTracker()

    shell.setClock(nanoseconds: 1_000)
    let initial = try XCTUnwrap(
      shell.begin(destinationID: "home", url: url("/start"), kind: .link, epoch: "e1"))
    tracker.recordRequested(token: 1, transition: initial)
    XCTAssertEqual(
      tracker.resolveProvisionalStart(token: 1, webViewURL: url("/start")),
      .promoteRequested(initial))
    tracker.markStarted(token: 1, transition: initial)
    shell.setClock(nanoseconds: 2_000)
    XCTAssertEqual(shell.markReady(transitionID: initial.id, epoch: initial.epoch), .applied)
    XCTAssertEqual(tracker.commit(1).transition, initial)
    XCTAssertEqual(shell.commit(transitionID: initial.id, epoch: initial.epoch), .applied)

    let pageContentBefore = shell.metrics.pageContentNanoseconds
    let target = url("/no-content")
    tracker.recordAllowedMainFrameAction(url: target, kind: .link, isSameDocument: false)
    XCTAssertEqual(
      tracker.resolveProvisionalStart(token: 2, webViewURL: target),
      .beginPageLoad(url: target, kind: .link))
    let provisional = try XCTUnwrap(
      shell.begin(destinationID: "home", url: target, kind: .link, epoch: "e2"))
    tracker.markStarted(token: 2, transition: provisional)

    // Simulate a delayed 204 response arriving 500 ms later.
    shell.setClock(nanoseconds: 500_002_000)
    let decision = NavigationPolicy.response(
      url: target,
      statusCode: 204,
      canShowMIME: false,
      isMainFrame: true,
      config: shell.config
    )
    XCTAssertEqual(decision, .cancel(.httpStatus(204)))
    XCTAssertFalse(NavigationPolicy.shouldPresentFailure(for: decision, isMainFrame: true))

    let cancelled = try XCTUnwrap(tracker.cancelStartedForDisallowedResponse())
    XCTAssertEqual(shell.cancel(transitionID: cancelled.id, epoch: cancelled.epoch), .applied)

    // Trailing WebKit error-102 callback after policy cancellation must be a no-op.
    let trailing = tracker.fail(2)
    XCTAssertNil(trailing.transition)
    XCTAssertFalse(trailing.isCommitted)

    XCTAssertNil(shell.provisionalTransition(for: "home"))
    XCTAssertEqual(shell.session(for: "home")?.epoch, "e1")
    XCTAssertTrue(shell.isDocumentCurrent(for: "home"))
    XCTAssertEqual(shell.metrics.pageContentNanoseconds, pageContentBefore)
    XCTAssertEqual(shell.metrics.cancelledTransitions, 1)
    XCTAssertEqual(shell.metrics.rejectedStaleCallbacks, 0)
    XCTAssertEqual(shell.metrics.refusedNavigations, 0)
    XCTAssertEqual(shell.recoveryURL(for: "home"), url("/start"))
  }
}
