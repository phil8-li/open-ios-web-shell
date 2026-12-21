import WebShell
import XCTest

private struct StaticThemeProvider: ThemeProvider {
  let theme: ShellTheme
  func currentTheme() -> ShellTheme { theme }
}

private struct TestBridgeProvider: BridgeProvider {
  let capabilities: [String]
  let supportedVersions: [BridgeProtocolVersion]
}

final class ProtocolCompatibilityTests: XCTestCase {
  func makeConfig() throws -> ShellConfig {
    try ShellConfig(
      origin: "https://example.org",
      destinations: [
        Destination(id: "home", title: "Home", path: "/"),
        Destination(id: "guide", title: "Guide", path: "/guide"),
      ]
    )
  }

  func testFourWayProtocolMatrix() throws {
    let config = try makeConfig()

    // 1. Old web (v1) x Old native (v1) -> v1
    var oldNativeForOldWeb = BridgeSession(supportedVersions: [.v1], epoch: "e1")
    XCTAssertEqual(
      BridgeProtocol.negotiate(native: oldNativeForOldWeb.currentHandshake, webSupportedVersions: [.v1]),
      .v1
    )
    XCTAssertEqual(
      oldNativeForOldWeb.receive(
        version: 1, epoch: "e1", type: "handshake", supportedVersions: [1], config: config),
      .accepted(.handshake(negotiatedVersion: .v1))
    )
    XCTAssertEqual(
      oldNativeForOldWeb.receive(
        version: 1, epoch: "e1", type: "navigate", tab: "guide", config: config),
      .accepted(.navigate(tab: "guide", seq: nil))
    )
    XCTAssertEqual(
      oldNativeForOldWeb.receive(
        version: 2, epoch: "e1", type: "navigate", tab: "home", seq: 1, config: config),
      .rejected(.unsupportedVersion)
    )

    // 2. Old web (v1) x New native (v1, v2) -> v1
    var newNativeForOldWeb = BridgeSession(supportedVersions: [.v1, .v2], epoch: "e2")
    XCTAssertEqual(newNativeForOldWeb.currentHandshake.version, .v1)
    XCTAssertEqual(
      BridgeProtocol.negotiate(native: newNativeForOldWeb.currentHandshake, webSupportedVersions: [.v1]),
      .v1
    )
    XCTAssertEqual(
      newNativeForOldWeb.receive(
        version: 1, epoch: "e2", type: "handshake", supportedVersions: [1], config: config),
      .accepted(.handshake(negotiatedVersion: .v1))
    )
    XCTAssertEqual(
      newNativeForOldWeb.receive(
        version: 1, epoch: "e2", type: "navigate", tab: "guide", config: config),
      .accepted(.navigate(tab: "guide", seq: nil))
    )

    // 3. New web (v1, v2) x Old native (v1) -> v1
    var oldNativeForNewWeb = BridgeSession(supportedVersions: [.v1], epoch: "e3")
    XCTAssertEqual(
      BridgeProtocol.negotiate(
        native: oldNativeForNewWeb.currentHandshake, webSupportedVersions: [.v1, .v2]),
      .v1
    )
    XCTAssertEqual(
      oldNativeForNewWeb.receive(
        version: 1, epoch: "e3", type: "handshake", supportedVersions: [1, 2], config: config),
      .accepted(.handshake(negotiatedVersion: .v1))
    )
    XCTAssertEqual(oldNativeForNewWeb.negotiatedVersion, .v1)

    // 4. New web (v1, v2) x New native (v1, v2) -> v2
    var newNativeForNewWeb = BridgeSession(supportedVersions: [.v1, .v2], epoch: "e4")
    XCTAssertEqual(
      BridgeProtocol.negotiate(
        native: newNativeForNewWeb.currentHandshake, webSupportedVersions: [.v1, .v2]),
      .v2
    )
    XCTAssertEqual(
      newNativeForNewWeb.receive(
        version: 2, epoch: "e4", type: "handshake", supportedVersions: [1, 2], config: config),
      .accepted(.handshake(negotiatedVersion: .v2))
    )
    let pending = try XCTUnwrap(newNativeForNewWeb.beginNavigationRequest(to: "guide", config: config))
    XCTAssertEqual(pending, PendingNavigationRequest(epoch: "e4", tab: "guide", seq: 1))
    XCTAssertEqual(
      newNativeForNewWeb.receive(
        version: 2, epoch: "e4", type: "navigated", tab: "guide", seq: 1, config: config),
      .accepted(.navigated(tab: "guide", seq: 1))
    )
    XCTAssertEqual(newNativeForNewWeb.acknowledgedTab, "guide")
    XCTAssertNil(newNativeForNewWeb.pendingNavigation)
  }

  func testBridgeSessionEpochsSequencesCapabilitiesAndFallback() throws {
    let config = try makeConfig()
    var session = BridgeSession(
      supportedVersions: [.v1, .v2],
      capabilities: ["navigation"],
      epoch: "doc-1"
    )

    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "handshake", supportedVersions: [1, 2], config: config),
      .accepted(.handshake(negotiatedVersion: .v2))
    )

    // Unknown destination and missing capability must not advance sequence
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigate", tab: "unknown", seq: 5, config: config),
      .rejected(.unknownDestination)
    )
    XCTAssertNil(session.lastSequence)

    XCTAssertEqual(
      session.receive(version: 2, epoch: "doc-1", type: "menu", seq: 6, config: config),
      .rejected(.missingCapability)
    )
    XCTAssertNil(session.lastSequence)

    // Monotonic sequence enforcement on inbound navigate events
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigate", tab: "guide", seq: 2, config: config),
      .accepted(.navigate(tab: "guide", seq: 2))
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigate", tab: "home", seq: 2, config: config),
      .rejected(.staleSequence)
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigate", tab: "home", seq: 1, config: config),
      .rejected(.staleSequence)
    )

    // Epoch rotation drops previous epoch messages
    session.beginDocumentLoad(epoch: "doc-2")
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigate", tab: "guide", seq: 3, config: config),
      .rejected(.staleEpoch)
    )

    // Handshake timeout triggers fallback and ignores late messages
    session.handleHandshakeTimeout()
    XCTAssertTrue(session.didFallbackToWeb)
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-2", type: "navigate", tab: "guide", seq: 1, config: config),
      .rejected(.fallbackActive)
    )
  }

  func testRequiredNavigationAcknowledgementAndTimeoutFallback() throws {
    let config = try makeConfig()

    // Missing navigation capability prevents starting native tab navigation requests
    var noNavSession = BridgeSession(
      supportedVersions: [.v1, .v2],
      capabilities: ["insets"],
      epoch: "doc-no-nav"
    )
    XCTAssertEqual(
      noNavSession.receive(
        version: 2, epoch: "doc-no-nav", type: "handshake", supportedVersions: [1, 2], config: config),
      .accepted(.handshake(negotiatedVersion: .v2))
    )
    XCTAssertNil(noNavSession.beginNavigationRequest(to: "guide", config: config))
    XCTAssertEqual(
      noNavSession.receive(
        version: 2, epoch: "doc-no-nav", type: "navigated", tab: "guide", seq: 1, config: config),
      .rejected(.missingCapability)
    )

    var session = BridgeSession(
      supportedVersions: [.v1, .v2],
      capabilities: ["navigation"],
      epoch: "doc-ack"
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "handshake", supportedVersions: [1, 2], config: config),
      .accepted(.handshake(negotiatedVersion: .v2))
    )

    // Unsolicited acknowledgement when no request is pending must be rejected
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "navigated", tab: "guide", seq: 1, config: config),
      .rejected(.unsolicitedAcknowledgement)
    )

    // Start pending request req1 -> guide (seq 1)
    let req1 = try XCTUnwrap(session.beginNavigationRequest(to: "guide", config: config))
    XCTAssertEqual(req1, PendingNavigationRequest(epoch: "doc-ack", tab: "guide", seq: 1))
    let payload1 = try XCTUnwrap(session.makeNavigatePayload(for: req1))
    XCTAssertEqual(payload1["seq"] as? Int, 1)
    XCTAssertEqual(payload1["tab"] as? String, "guide")

    // Wrong tab, wrong seq, or omitted seq are rejected without clearing pending request
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "navigated", tab: "home", seq: 1, config: config),
      .rejected(.staleAcknowledgement)
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "navigated", tab: "guide", seq: 99, config: config),
      .rejected(.staleAcknowledgement)
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "navigated", tab: "guide", seq: nil, config: config),
      .rejected(.staleAcknowledgement)
    )
    XCTAssertEqual(session.pendingNavigation, req1)

    // Exact matching ack succeeds and clears pending request; duplicate is then rejected
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "navigated", tab: "guide", seq: 1, config: config),
      .accepted(.navigated(tab: "guide", seq: 1))
    )
    XCTAssertNil(session.pendingNavigation)
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "navigated", tab: "guide", seq: 1, config: config),
      .rejected(.unsolicitedAcknowledgement)
    )

    // Rapid tab switch cancels older request; old timeout does not disrupt newer request
    let req2 = try XCTUnwrap(session.beginNavigationRequest(to: "home", config: config))
    let req3 = try XCTUnwrap(session.beginNavigationRequest(to: "guide", config: config))
    XCTAssertEqual(req2.seq, 2)
    XCTAssertEqual(req3.seq, 3)
    XCTAssertFalse(session.handleNavigationAckTimeout(for: req2))
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "navigated", tab: "home", seq: 2, config: config),
      .rejected(.staleAcknowledgement)
    )

    // Missing ack triggers timeout fallback for active req3; late ack afterwards is rejected
    XCTAssertTrue(session.handleNavigationAckTimeout(for: req3))
    XCTAssertNil(session.pendingNavigation)
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-ack", type: "navigated", tab: "guide", seq: 3, config: config),
      .rejected(.unsolicitedAcknowledgement)
    )
  }

  func testSessionInvalidationOnFailureRejectsLateMessagesUntilRetry() throws {
    let config = try makeConfig()
    var session = BridgeSession(
      supportedVersions: [.v1, .v2],
      capabilities: ["navigation", "insets"],
      epoch: "doc-1"
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "handshake", supportedVersions: [1, 2], config: config),
      .accepted(.handshake(negotiatedVersion: .v2))
    )
    _ = try XCTUnwrap(session.beginNavigationRequest(to: "guide", config: config))
    XCTAssertTrue(session.isActive)

    // Failure or WebContent process termination invalidates session immediately
    session.invalidate()
    XCTAssertFalse(session.isActive)
    XCTAssertEqual(session.epoch, "")
    XCTAssertFalse(session.didCompleteHandshake)
    XCTAssertNil(session.pendingNavigation)

    // Late messages from old epoch must all be rejected
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigate", tab: "guide", seq: 1, config: config),
      .rejected(.staleEpoch)
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigated", tab: "guide", seq: 1, config: config),
      .rejected(.staleEpoch)
    )
    XCTAssertNil(session.makeInsetsPayload(top: 0, right: 0, bottom: 300, left: 0))

    // Retry on a fragment URL must NOT be treated as same-document when session is invalidated
    let fragmentURL = URL(string: "https://example.org/guide#draft")!
    XCTAssertFalse(
      NavigationPolicy.isSameDocumentNavigation(
        from: fragmentURL,
        to: fragmentURL,
        isReload: false,
        hasActiveSession: session.isActive
      )
    )

    // Retry starts fresh epoch doc-2; old epoch still rejected while doc-2 succeeds
    session.beginDocumentLoad(epoch: "doc-2")
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-2", type: "handshake", supportedVersions: [1, 2], config: config),
      .accepted(.handshake(negotiatedVersion: .v2))
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigate", tab: "guide", seq: 2, config: config),
      .rejected(.staleEpoch)
    )
    let retryReq = try XCTUnwrap(session.beginNavigationRequest(to: "guide", config: config))
    XCTAssertEqual(retryReq, PendingNavigationRequest(epoch: "doc-2", tab: "guide", seq: 1))
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-2", type: "navigated", tab: "guide", seq: 1, config: config),
      .accepted(.navigated(tab: "guide", seq: 1))
    )
  }

  func testOutboundInsetsIncludesMonotonicSequenceInV2AndOmittedInV1() throws {
    let config = try makeConfig()

    // v1 omits seq
    var v1Session = BridgeSession(
      supportedVersions: [.v1],
      capabilities: ["navigation", "insets"],
      epoch: "e-v1"
    )
    XCTAssertEqual(
      v1Session.receive(
        version: 1, epoch: "e-v1", type: "handshake", supportedVersions: [1], config: config),
      .accepted(.handshake(negotiatedVersion: .v1))
    )
    let v1Insets = try XCTUnwrap(v1Session.makeInsetsPayload(top: 0, right: 0, bottom: 280, left: 0))
    XCTAssertEqual(v1Insets["version"] as? Int, 1)
    XCTAssertEqual(v1Insets["bottom"] as? Double, 280)
    XCTAssertNil(v1Insets["seq"])

    // v2 includes strictly monotonic seq shared across insets and navigate events
    var v2Session = BridgeSession(
      supportedVersions: [.v1, .v2],
      capabilities: ["navigation", "insets"],
      epoch: "e-v2"
    )
    XCTAssertEqual(
      v2Session.receive(
        version: 2, epoch: "e-v2", type: "handshake", supportedVersions: [1, 2], config: config),
      .accepted(.handshake(negotiatedVersion: .v2))
    )
    let insets1 = try XCTUnwrap(v2Session.makeInsetsPayload(top: 0, right: 0, bottom: 320, left: 0))
    XCTAssertEqual(insets1["version"] as? Int, 2)
    XCTAssertEqual(insets1["seq"] as? Int, 1)
    let navReq = try XCTUnwrap(v2Session.beginNavigationRequest(to: "guide", config: config))
    XCTAssertEqual(navReq.seq, 2)
    let insets2 = try XCTUnwrap(v2Session.makeInsetsPayload(top: 0, right: 0, bottom: 0, left: 0))
    XCTAssertEqual(insets2["seq"] as? Int, 3)

    // Non-finite or out-of-range insets rejected
    XCTAssertNil(v2Session.makeInsetsPayload(top: .infinity, right: 0, bottom: 0, left: 0))
    XCTAssertNil(v2Session.makeInsetsPayload(top: 0, right: 0, bottom: 1001, left: 0))
  }

  func testOptionsProvidersAndBootstrapScript() {
    let theme = ShellTheme(colorScheme: .dark, accentHex: "#0B57D0", tokens: ["radius": "8px"])
    let themeProvider = StaticThemeProvider(theme: theme)
    let bridgeProvider = TestBridgeProvider(
      capabilities: ["navigation", "insets"],
      supportedVersions: [.v1, .v2]
    )
    let options = ShellOptions(
      sharedWebView: true,
      handshakeTimeout: 2.5,
      bridgeProvider: bridgeProvider,
      themeProvider: themeProvider
    )
    XCTAssertTrue(options.sharedWebView)
    XCTAssertEqual(options.handshakeTimeout, 2.5)
    XCTAssertEqual(options.themeProvider?.currentTheme(), theme)

    let handshake = BridgeHandshake(
      version: .v1,
      supportedVersions: [.v1, .v2],
      epoch: "epoch-\"quoted\"",
      capabilities: ["navigation"]
    )
    let script = BridgeProtocol.makeBootstrapScript(handshake: handshake, handlerName: "webShell")
    XCTAssertTrue(script.contains("__webShellBridge"))
    XCTAssertTrue(script.contains("epoch-\\\"quoted\\\""))
    XCTAssertTrue(script.contains("webShell"))
  }

  func testReceiveDictionaryRejectsMalformedTypes() throws {
    let config = try makeConfig()
    var session = BridgeSession(
      supportedVersions: [.v1, .v2],
      capabilities: ["navigation", "action"],
      epoch: "e1"
    )
    XCTAssertEqual(
      session.receiveDictionary(
        ["version": 2, "epoch": "e1", "type": "handshake", "supportedVersions": [1, 2]],
        config: config
      ),
      .accepted(.handshake(negotiatedVersion: .v2))
    )
    XCTAssertEqual(
      session.receiveDictionary(
        ["version": 2, "epoch": "e1", "type": "navigate", "tab": "guide", "seq": true],
        config: config
      ),
      .rejected(.invalidPayload)
    )
    XCTAssertEqual(
      session.receiveDictionary(
        ["version": 2, "epoch": "e1", "type": "navigate", "tab": "guide", "seq": 1.5],
        config: config
      ),
      .rejected(.invalidPayload)
    )
    XCTAssertEqual(
      session.receiveDictionary(
        ["version": 2, "epoch": "e1", "type": "navigate", "tab": "guide", "seq": 1],
        config: config
      ),
      .accepted(.navigate(tab: "guide", seq: 1))
    )
  }
}
