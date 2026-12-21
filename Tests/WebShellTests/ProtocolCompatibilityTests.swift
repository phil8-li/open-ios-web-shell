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
    XCTAssertEqual(
      newNativeForNewWeb.receive(
        version: 2, epoch: "e4", type: "navigated", tab: "guide", seq: 1, config: config),
      .accepted(.navigated(tab: "guide", seq: 1))
    )
    XCTAssertEqual(newNativeForNewWeb.acknowledgedTab, "guide")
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

    // Monotonic sequence enforcement
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigated", tab: "guide", seq: 2, config: config),
      .accepted(.navigated(tab: "guide", seq: 2))
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigated", tab: "home", seq: 2, config: config),
      .rejected(.staleSequence)
    )
    XCTAssertEqual(
      session.receive(
        version: 2, epoch: "doc-1", type: "navigated", tab: "home", seq: 1, config: config),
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

  func testOptionsProvidersAndBootstrapScript() {
    let theme = ShellTheme(colorScheme: .dark, accentHex: "#0B57D0", tokens: ["radius": "8px"])
    let themeProvider = StaticThemeProvider(theme: theme)
    let bridgeProvider = TestBridgeProvider(capabilities: ["navigation", "insets"], supportedVersions: [.v1, .v2])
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
