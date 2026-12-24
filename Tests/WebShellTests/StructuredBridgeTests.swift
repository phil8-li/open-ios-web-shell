import Foundation
@testable import WebShell
import XCTest

private struct Host: BridgeProvider, HapticProvider, SheetProvider {
  let capabilities = ["navigation", "haptics", "sheet", "viewport"]
  @MainActor func requestHaptic(_ style: HapticStyle, destinationID: String) {}
  @MainActor func requestSheet(id: String, detents: [SheetDetent], destinationID: String) {}
}

final class StructuredBridgeTests: XCTestCase {
  private func configuration() throws -> ShellConfig {
    try ShellConfig(
      origin: "https://example.org",
      destinations: [
        Destination(id: "home", title: "Home", path: "/"),
        Destination(id: "guide", title: "Guide", path: "/guide"),
      ])
  }

  private func connected(_ config: ShellConfig, version: Int = 2) -> BridgeSession {
    var session = BridgeSession(capabilities: Host().capabilities + ["insets", "action"], epoch: "e")
    _ = session.receive(version: version, epoch: "e", type: "handshake", config: config)
    return session
  }

  func testHostMustOptInToEachEffect() {
    let host = Host()
    var options = ShellOptions(bridgeProvider: host)
    XCTAssertEqual(options.enabledCapabilities, ["navigation", "viewport"])
    options.hapticProvider = host
    XCTAssertEqual(options.enabledCapabilities, ["navigation", "haptics", "viewport"])
    var other = ShellOptions(bridgeProvider: NamesDrafts())
    XCTAssertEqual(other.enabledCapabilities, ["navigation"], "Nobody answers these")
    other.drafts = ShellDraftOptions()
    XCTAssertEqual(other.enabledCapabilities, ["navigation", "drafts"])
    options.sheetProvider = host
    XCTAssertEqual(options.enabledCapabilities, host.capabilities)
    options.bridgeProvider = nil
    XCTAssertEqual(options.enabledCapabilities, [])
  }

  func testJSONDataRetainsStrictNumberValidationAndUnicode() throws {
    let config = try configuration()
    var session = connected(config)
    for seq in ["true", "false", "null", "1.2", "\"1\""] {
      let json = #"{"version":2,"epoch":"e","type":"action","revision":0,"id":"x","seq":\#(seq)}"#
      XCTAssertEqual(session.receiveJSONData(Data(json.utf8), config: config), .rejected(.invalidPayload))
    }
    XCTAssertEqual(session.receiveJSONData(Data([0xff]), config: config), .rejected(.invalidPayload))
    XCTAssertEqual(session.receiveJSONData(Data("[]".utf8), config: config), .rejected(.invalidPayload))
    let action = #"{"version":2,"epoch":"e","type":"action","revision":0,"id":"🧭","seq":1}"#
    XCTAssertEqual(session.receiveJSONData(Data(action.utf8), config: config),
      .message(.action(revision: 0, id: "🧭", seq: 1)))
    XCTAssertEqual(session.lastSequence, 1)
  }

  func testStructuredRequestsRequireV2HandshakeCapabilityAndFreshSequence() throws {
    let config = try configuration()
    let request: [String: Any] = [
      "version": 2, "epoch": "e", "type": "haptic", "seq": 1, "style": "light",
    ]
    var session = BridgeSession(epoch: "e")
    var malformed = request
    malformed["epoch"] = 123
    XCTAssertEqual(session.receiveDelivery(malformed, config: config), .rejected(.invalidPayload))
    malformed.removeValue(forKey: "epoch")
    XCTAssertEqual(session.receiveDelivery(malformed, config: config), .rejected(.invalidPayload))
    XCTAssertEqual(session.stats().droppedStaleEpoch, 0)
    XCTAssertEqual(session.receiveDelivery(request, config: config), .rejected(.unsupportedVersion))
    _ = session.receive(version: 2, epoch: "e", type: "handshake", config: config)
    XCTAssertEqual(session.receiveDelivery(request, config: config), .rejected(.missingCapability))
    XCTAssertEqual(session.stats().droppedMissingCap, 1)
    session = connected(config, version: 1)
    XCTAssertEqual(session.receiveDelivery(request, config: config), .rejected(.unsupportedVersion))
    session = connected(config)
    for (index, style) in HapticStyle.allCases.enumerated() {
      var body = request
      body["seq"] = index + 1
      body["style"] = style.rawValue
      XCTAssertEqual(session.receiveDelivery(body, config: config), .haptic(style: style, seq: index + 1))
      XCTAssertEqual(session.receiveDelivery(body, config: config), .rejected(.staleSequence))
    }
    var invalid = request
    invalid["seq"] = 50
    invalid["style"] = "arbitrary"
    XCTAssertEqual(session.receiveDelivery(invalid, config: config), .rejected(.invalidPayload))
    XCTAssertEqual(session.lastSequence, 7)
    XCTAssertEqual(session.stats().droppedStaleSeq, 7)
    session.invalidate()
    XCTAssertEqual(session.receiveDelivery(request, config: config), .rejected(.staleEpoch))
    XCTAssertEqual(session.stats().droppedStaleEpoch, 1)
  }

  func testSheetDetentsAndIdentifiersAreBounded() throws {
    let config = try configuration()
    var session = connected(config)
    var body: [String: Any] = ["version": 2, "epoch": "e", "type": "sheet", "seq": 3, "id": "settings"]
    for detents in [[], ["small"], ["medium", "medium"], ["medium", "large", "medium"]] {
      body["detents"] = detents
      XCTAssertEqual(session.receiveDelivery(body, config: config), .rejected(.invalidPayload))
    }
    body["detents"] = ["medium", "large"]
    for id in ["", String(repeating: "🧭", count: 129)] {
      body["id"] = id
      XCTAssertEqual(session.receiveDelivery(body, config: config), .rejected(.invalidPayload))
    }
    body["id"] = "settings"
    let data = try JSONSerialization.data(withJSONObject: body)
    XCTAssertEqual(session.receiveJSONData(data, config: config),
      .sheet(id: "settings", detents: [.medium, .large], seq: 3))
    XCTAssertEqual(session.stats().accepted, 2)
  }

  func testViewportAndCoalescingShareTheOutboundSequence() throws {
    let config = try configuration()
    var session = connected(config)
    let inset = BridgeInsets(top: 1, right: 0, bottom: 34, left: 0)
    let invalid = BridgeInsets(top: .nan, right: 0, bottom: 0, left: 0)
    let batch = session.makeInsetsBatch([invalid, inset, inset, invalid], coalesce: true)
    XCTAssertEqual(batch.count, 1)
    XCTAssertEqual(batch.first?["bottom"] as? Double, 34)
    XCTAssertEqual(session.stats().coalescedInsets, 1)
    XCTAssertNil(session.makeViewportPayload(width: 1, height: 2, safeArea: invalid, keyboard: 0))
    XCTAssertNil(session.makeViewportPayload(width: 1, height: 2, safeArea: inset, keyboard: .infinity))
    let viewport = try XCTUnwrap(session.makeViewportPayload(
      width: 320, height: 640, safeArea: inset, keyboard: 200))
    XCTAssertEqual(viewport["keyboard"] as? Double, 200)
    XCTAssertEqual(viewport["seq"] as? Int, 2)
    XCTAssertEqual(session.makeInsetsBatch([inset, inset, invalid]).count, 2)
    XCTAssertEqual(session.beginNavigationRequest(to: "home", config: config)?.seq, 5)
    session = connected(config, version: 1)
    XCTAssertNil(session.makeViewportPayload(width: 1, height: 2, safeArea: inset, keyboard: 0))
  }

  func testScriptsEscapeAllUnicodeNewlinesWithoutChangingMetadata() throws {
    let raw = "a\u{0085}b\u{2028}c\u{2029}d"
    let script = BridgeProtocol.makeBootstrapScript(
      handshake: BridgeHandshake(epoch: raw, capabilities: [raw]), handlerName: raw)
    let json = try XCTUnwrap(BridgeProtocol.jsonString(for: ["id": raw]))
    for value in [script, json] {
      for lineBreak in ["\u{0085}", "\u{2028}", "\u{2029}"] {
        XCTAssertFalse(value.contains(lineBreak))
      }
    }
    let decoded = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
    XCTAssertEqual(decoded["id"], raw)
  }

  func testRapidSwitchesWithReusedEpochAndTimeoutGenerations() throws {
    let config = try configuration()
    var session = connected(config)
    var timer = TimeoutGeneration()
    for i in 0..<10_000 {
      let tab = i.isMultiple(of: 2) ? "home" : "guide"
      let stale = try XCTUnwrap(session.beginNavigationRequest(to: tab, config: config))
      let oldToken = timer.value
      timer.advance()
      let active = try XCTUnwrap(session.beginNavigationRequest(to: tab, config: config))
      XCTAssertNotEqual(oldToken, timer.value)
      XCTAssertFalse(session.handleNavigationAckTimeout(for: stale))
      if i.isMultiple(of: 3) {
        XCTAssertTrue(session.handleNavigationAckTimeout(for: active))
      } else {
        XCTAssertEqual(session.receive(
          version: 2, epoch: "e", type: "navigated", tab: tab, seq: active.seq, config: config),
          .accepted(.navigated(tab: tab, seq: active.seq)))
      }
      XCTAssertNil(session.pendingNavigation)
    }
    // v1 has no sequence: a replaced request can compare equal, the tokens must not.
    session = connected(config, version: 1)
    let first = session.beginNavigationRequest(to: "home", config: config)
    let token = timer.value
    timer.advance()
    session.beginDocumentLoad(epoch: "e")
    _ = session.receive(version: 1, epoch: "e", type: "handshake", config: config)
    XCTAssertEqual(first, session.beginNavigationRequest(to: "home", config: config))
    XCTAssertNotEqual(token, timer.value)
  }

  func testOnlyTheTrustedMainFrameIsHeard() throws {
    let config = try configuration()
    let page = URL(string: "https://example.org/guide")
    let origin = WebOrigin("https://example.org", debug: false)
    let evil = WebOrigin("https://evil.example", debug: false)
    var session = BridgeSession(epoch: "e")
    let handshake: [String: Any] = [
      "version": 2, "epoch": "e", "type": "handshake", "supportedVersions": [1, 2],
    ]
    let untrusted = [
      BridgeFrameInfo(isMainFrame: false, requestURL: page, securityOrigin: origin),
      BridgeFrameInfo(isMainFrame: true, requestURL: nil, securityOrigin: origin),
      BridgeFrameInfo(isMainFrame: true, requestURL: page, securityOrigin: nil),
      BridgeFrameInfo(isMainFrame: true, requestURL: page, securityOrigin: evil),
      BridgeFrameInfo(
        isMainFrame: true, requestURL: URL(string: "https://evil.example/"), securityOrigin: origin),
      BridgeFrameInfo(
        isMainFrame: true, requestURL: URL(string: "https://evil.example/"), securityOrigin: evil),
    ]
    let data = try JSONSerialization.data(withJSONObject: handshake)
    for frame in untrusted {
      XCTAssertEqual(
        session.receiveDelivery(handshake, frame: frame, config: config), .rejected(.untrustedFrame))
      XCTAssertEqual(
        session.receiveJSONData(data, frame: frame, config: config), .rejected(.untrustedFrame))
    }
    XCTAssertEqual(session.stats().droppedUntrustedFrame, untrusted.count * 2)
    XCTAssertFalse(session.didCompleteHandshake)

    let main = BridgeFrameInfo(isMainFrame: true, requestURL: page, securityOrigin: origin)
    XCTAssertEqual(
      session.receiveJSONData(data, frame: main, config: config),
      .message(.handshake(negotiatedVersion: .v2)))
    XCTAssertEqual(session.stats().accepted, 1)
  }

  func testChromeTakeoverNeedsV2CapabilityAndHandshake() throws {
    let config = try configuration()
    var session = BridgeSession(capabilities: ["navigation", "chrome"], epoch: "e")
    XCTAssertNil(session.makeChromeConfirmationPayload(status: .confirmed))
    XCTAssertFalse(session.chromeTakeoverConfirmed)
    _ = session.receive(version: 2, epoch: "e", type: "handshake", config: config)

    let payload = try XCTUnwrap(session.makeChromeConfirmationPayload(status: .confirmed))
    XCTAssertEqual(payload["type"] as? String, "chrome")
    XCTAssertEqual(payload["status"] as? String, "confirmed")
    XCTAssertEqual(payload["epoch"] as? String, "e")
    XCTAssertEqual(payload["version"] as? Int, 2)
    XCTAssertEqual(payload["seq"] as? Int, 1)
    XCTAssertTrue(session.chromeTakeoverConfirmed)
    let released = try XCTUnwrap(session.makeChromeConfirmationPayload(status: .released))
    XCTAssertEqual(released["status"] as? String, "released")
    XCTAssertFalse(session.chromeTakeoverConfirmed)

    let resets: [(inout BridgeSession) -> Void] = [
      { $0.invalidate() }, { $0.beginDocumentLoad(epoch: "next") }, { $0.handleHandshakeTimeout() },
    ]
    for reset in resets {
      var copy = session
      XCTAssertNotNil(copy.makeChromeConfirmationPayload(status: .confirmed))
      reset(&copy)
      XCTAssertFalse(copy.chromeTakeoverConfirmed)
    }

    var old = BridgeSession(capabilities: ["navigation", "chrome"], epoch: "e")
    _ = old.receive(version: 1, epoch: "e", type: "handshake", config: config)
    XCTAssertNil(old.makeChromeConfirmationPayload(status: .confirmed))
    var notOffered = connected(config)
    XCTAssertNil(notOffered.makeChromeConfirmationPayload(status: .confirmed))
    XCTAssertFalse(old.chromeTakeoverConfirmed || notOffered.chromeTakeoverConfirmed)
  }

  func testLifecyclePayloadInBothVersions() throws {
    let config = try configuration()
    for version in [1, 2] {
      var session = BridgeSession(capabilities: ["lifecycle"], epoch: "e")
      XCTAssertNil(session.makeLifecyclePayload(state: .background))
      _ = session.receive(version: version, epoch: "e", type: "handshake", config: config)
      let payload = try XCTUnwrap(session.makeLifecyclePayload(state: .background))
      XCTAssertEqual(payload["type"] as? String, "lifecycle")
      XCTAssertEqual(payload["state"] as? String, "background")
      XCTAssertEqual(payload["version"] as? Int, version)
      XCTAssertEqual(payload["seq"] as? Int, version == 2 ? 1 : nil)
    }
    var notOffered = connected(config)
    XCTAssertNil(notOffered.makeLifecyclePayload(state: .active))
  }

  func testASecondHandshakeCannotChangeTheVersion() throws {
    let config = try configuration()
    var session = connected(config)
    for versions in [[1], [1, 2], [99]] {
      XCTAssertEqual(
        session.receive(
          version: 1, epoch: "e", type: "handshake", supportedVersions: versions, config: config),
        .rejected(.invalidPayload))
    }
    XCTAssertEqual(session.negotiatedVersion, .v2)
    XCTAssertFalse(session.didFallbackToWeb)
    XCTAssertEqual(session.stats().droppedInvalidPayload, 3)
    session.beginDocumentLoad(epoch: "next")
    XCTAssertEqual(
      session.receive(version: 1, epoch: "next", type: "handshake", config: config),
      .accepted(.handshake(negotiatedVersion: .v1)))
  }

  func testIntegersAndIdentifiersUseJavaScriptLimits() throws {
    let config = try configuration()
    var session = connected(config)
    let largest = 9_007_199_254_740_991
    func action(_ seq: String, id: String = "x") -> Data {
      Data(
        "{\"version\":2,\"epoch\":\"e\",\"type\":\"action\",\"revision\":0,\"id\":\"\(id)\",\"seq\":\(seq)}"
          .utf8)
    }
    // Reading these through Double would round the first one down to an accepted value.
    for seq in ["9007199254740992", "9007199254740993", "18446744073709551615", "1e300", "-1"] {
      XCTAssertEqual(
        session.receiveJSONData(action(seq), config: config), .rejected(.invalidPayload), seq)
    }
    let long = String(repeating: "\u{1F9ED}", count: 129)
    XCTAssertEqual(
      session.receiveJSONData(action("1", id: long), config: config), .rejected(.invalidPayload))
    XCTAssertNil(session.lastSequence)
    XCTAssertEqual(session.stats().droppedInvalidPayload, 6)
    let allowed = String(repeating: "\u{1F9ED}", count: 128)
    XCTAssertEqual(
      session.receiveJSONData(action("1", id: allowed), config: config),
      .message(.action(revision: 0, id: allowed, seq: 1)))
    XCTAssertEqual(
      session.receiveJSONData(action("\(largest)"), config: config),
      .message(.action(revision: 0, id: "x", seq: largest)))
  }

  func testNewOptionsHaveSafeDefaults() {
    var options = ShellOptions(handshakeTimeout: 2)
    XCTAssertNil(options.navigationAckTimeout)
    XCTAssertNil(options.maxActiveWebViews)
    XCTAssertFalse(options.allowSameOriginPopupsInPlace)
    XCTAssertEqual(options.ackTimeoutNanoseconds, 2_000_000_000)
    for (seconds, expected) in [
      (0.5, 500_000_000), (0, 0), (-1, 0), (.nan, 0), (.infinity, 0), (1e9, 3_600_000_000_000),
    ] as [(Double, UInt64)] {
      options.navigationAckTimeout = seconds
      XCTAssertEqual(options.ackTimeoutNanoseconds, expected)
    }
    let host = Host()
    let configured = ShellOptions(
      bridgeProvider: host, hapticProvider: host, sheetProvider: host, maxActiveWebViews: 2,
      allowSameOriginPopupsInPlace: true)
    XCTAssertEqual(configured.enabledCapabilities, host.capabilities)
    XCTAssertEqual(configured.maxActiveWebViews, 2)
  }
}

private struct NamesDrafts: BridgeProvider {
  let capabilities = ["navigation", "requests", "drafts"]
}
