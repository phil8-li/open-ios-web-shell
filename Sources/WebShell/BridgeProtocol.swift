import CoreFoundation
import Foundation

public enum BridgeProtocolVersion: Int, CaseIterable, Comparable, Codable, Sendable {
  case v1 = 1
  case v2 = 2

  public static func < (lhs: BridgeProtocolVersion, rhs: BridgeProtocolVersion) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

public struct BridgeHandshake: Equatable, Sendable {
  public let platform: String
  public let version: BridgeProtocolVersion
  public let supportedVersions: [BridgeProtocolVersion]
  public let epoch: String
  public let capabilities: [String]

  public init(
    platform: String = "ios",
    version: BridgeProtocolVersion = .v1,
    supportedVersions: [BridgeProtocolVersion] = BridgeProtocolVersion.allCases,
    epoch: String,
    capabilities: [String] = ["navigation"]
  ) {
    self.platform = platform
    self.version = version
    self.supportedVersions = supportedVersions
    self.epoch = epoch
    self.capabilities = capabilities
  }
}

public struct PendingNavigationRequest: Equatable, Sendable {
  public let epoch: String
  public let tab: String
  public let seq: Int?

  public init(epoch: String, tab: String, seq: Int?) {
    self.epoch = epoch
    self.tab = tab
    self.seq = seq
  }
}

public enum ValidatedBridgeMessage: Equatable, Sendable {
  case handshake(negotiatedVersion: BridgeProtocolVersion)
  case navigate(tab: String, seq: Int?)
  case navigated(tab: String, seq: Int?)
  case menu(seq: Int?)
  case action(revision: Int, id: String, seq: Int?)
}

public enum BridgeRejectionReason: Equatable, Sendable {
  case fallbackActive
  case untrustedFrame
  case invalidPayload
  case staleEpoch
  case unsupportedVersion
  case missingCapability
  case staleSequence
  case unknownDestination
  case unsolicitedAcknowledgement
  case staleAcknowledgement
}

public enum BridgeMessageOutcome: Equatable, Sendable {
  case accepted(ValidatedBridgeMessage)
  case rejected(BridgeRejectionReason)
}

public enum BridgeProtocol: Sendable {
  public static let supportedVersions: [BridgeProtocolVersion] = [.v1, .v2]

  public static func negotiate(
    nativeVersions: [BridgeProtocolVersion],
    webVersions: [BridgeProtocolVersion]
  ) -> BridgeProtocolVersion? {
    Set(nativeVersions).intersection(webVersions).max()
  }

  public static func negotiate(
    native: BridgeHandshake,
    webSupportedVersions: [BridgeProtocolVersion]
  ) -> BridgeProtocolVersion? {
    let offered = native.supportedVersions.isEmpty ? [native.version] : native.supportedVersions
    return negotiate(nativeVersions: offered, webVersions: webSupportedVersions)
  }

  /// Generates a safely JSON-escaped bootstrap script for a trusted main-frame document.
  public static func makeBootstrapScript(
    handshake: BridgeHandshake,
    handlerName: String
  ) -> String {
    let metadata: [String: Any] = [
      "platform": handshake.platform,
      "version": handshake.version.rawValue,
      "supportedVersions": handshake.supportedVersions.map(\.rawValue),
      "epoch": handshake.epoch,
      "capabilities": handshake.capabilities,
    ]
    let metadataJSON = jsonString(for: metadata) ?? "{}"
    let handlerJSON = jsonString(for: [handlerName]) ?? "[\"webShell\"]"
    return """
      (function() {
        var meta = \(metadataJSON);
        var handlerName = (\(handlerJSON))[0];
        var bridge = Object.freeze({
          platform: meta.platform,
          version: meta.version,
          supportedVersions: Object.freeze(meta.supportedVersions.slice()),
          epoch: meta.epoch,
          capabilities: Object.freeze(meta.capabilities.slice()),
          postMessage: function(message) {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[handlerName]) {
              window.webkit.messageHandlers[handlerName].postMessage(message);
            }
          }
        });
        Object.defineProperty(window, "__webShellBridge", {
          value: bridge,
          configurable: true,
          enumerable: false,
          writable: false
        });
      })();
      """
  }

  static func jsonString(for object: Any) -> String? {
    guard JSONSerialization.isValidJSONObject(object),
      let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
      let raw = String(data: data, encoding: .utf8)
    else { return nil }
    return raw
      .replacingOccurrences(of: "\u{0085}", with: "\\u0085")
      .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
      .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
  }
}

/// Keeps existing exhaustive switches on ValidatedBridgeMessage source compatible.
public enum BridgeDelivery: Equatable, Sendable {
  case message(ValidatedBridgeMessage)
  case haptic(style: HapticStyle, seq: Int)
  case sheet(id: String, detents: [SheetDetent], seq: Int)
  case rejected(BridgeRejectionReason)
}

public struct BridgeDiagnostics: Equatable, Sendable {
  public fileprivate(set) var accepted = 0
  public fileprivate(set) var droppedStaleEpoch = 0
  public fileprivate(set) var droppedStaleSeq = 0
  public fileprivate(set) var droppedMissingCap = 0
  public fileprivate(set) var droppedUnknownTab = 0
  public fileprivate(set) var coalescedInsets = 0

  fileprivate mutating func record(_ reason: BridgeRejectionReason) {
    switch reason {
    case .staleEpoch: droppedStaleEpoch += 1
    case .staleSequence: droppedStaleSeq += 1
    case .missingCapability: droppedMissingCap += 1
    case .unknownDestination: droppedUnknownTab += 1
    default: break
    }
  }
}

public struct BridgeInsets: Equatable, Sendable {
  public let top: Double
  public let right: Double
  public let bottom: Double
  public let left: Double

  public init(top: Double, right: Double, bottom: Double, left: Double) {
    self.top = top
    self.right = right
    self.bottom = bottom
    self.left = left
  }

  fileprivate var isValid: Bool {
    (0...1000).contains(top) && (0...1000).contains(right)
      && (0...1000).contains(bottom) && (0...1000).contains(left)
  }
}

/// A separate clock per task kind; repeated epochs and v1 requests may compare equal.
struct TimeoutGeneration: Sendable {
  private(set) var value: UInt64 = 0

  mutating func advance() {
    value += 1
  }
}

/// Platform-neutral state machine for a document's bridge session (epoch, version negotiation,
/// monotonic inbound/outbound sequence tracking, required navigation acknowledgement,
/// invalidation on failure/process death, and handshake/ack timeout fallback).
public struct BridgeSession: Equatable, Sendable {
  public let supportedVersions: [BridgeProtocolVersion]
  public let capabilities: [String]
  public private(set) var epoch: String
  private let capabilitySet: Set<String>
  private var diagnostics = BridgeDiagnostics()
  public func stats() -> BridgeDiagnostics { diagnostics }

  public private(set) var negotiatedVersion: BridgeProtocolVersion?
  public private(set) var lastSequence: Int?
  public private(set) var outboundSequence: Int
  public private(set) var pendingNavigation: PendingNavigationRequest?
  public private(set) var acknowledgedTab: String?
  public private(set) var didCompleteHandshake: Bool
  public private(set) var didFallbackToWeb: Bool

  public init(
    supportedVersions: [BridgeProtocolVersion] = BridgeProtocol.supportedVersions,
    capabilities: [String] = ["navigation"],
    epoch: String = ""
  ) {
    let uniqueVersions = Array(Set(supportedVersions)).sorted()
    self.supportedVersions = uniqueVersions.isEmpty ? [.v1] : uniqueVersions
    self.capabilities = capabilities
    self.capabilitySet = Set(capabilities)
    self.epoch = epoch
    self.negotiatedVersion = nil
    self.lastSequence = nil
    self.outboundSequence = 0
    self.pendingNavigation = nil
    self.acknowledgedTab = nil
    self.didCompleteHandshake = false
    self.didFallbackToWeb = false
  }

  /// Handshake advertised to web documents. Uses the minimum supported version in `version` so
  /// v1-only web clients remain compatible, while listing all `supportedVersions` for v2 upgrade.
  public var currentHandshake: BridgeHandshake {
    BridgeHandshake(
      platform: "ios",
      version: supportedVersions.first ?? .v1,
      supportedVersions: supportedVersions,
      epoch: epoch,
      capabilities: capabilities
    )
  }

  public var isActive: Bool {
    !epoch.isEmpty && !didFallbackToWeb
  }

  public mutating func beginDocumentLoad(epoch: String) {
    self.epoch = epoch
    self.negotiatedVersion = nil
    self.lastSequence = nil
    self.outboundSequence = 0
    self.pendingNavigation = nil
    self.acknowledgedTab = nil
    self.didCompleteHandshake = false
    self.didFallbackToWeb = false
  }

  /// Invalidates the active document session immediately (e.g. on navigation failure or WebContent
  /// process termination) so no late message or stale acknowledgement can be accepted.
  public mutating func invalidate() {
    self.epoch = ""
    self.negotiatedVersion = nil
    self.lastSequence = nil
    self.outboundSequence = 0
    self.pendingNavigation = nil
    self.acknowledgedTab = nil
    self.didCompleteHandshake = false
    self.didFallbackToWeb = false
  }

  public mutating func handleHandshakeTimeout() {
    if !didCompleteHandshake {
      pendingNavigation = nil
      didFallbackToWeb = true
    }
  }

  /// Starts a pending native-to-web navigation request that requires a matching `"navigated"`
  /// acknowledgement. Cancels any previously pending request.
  public mutating func beginNavigationRequest(
    to tab: String,
    config: ShellConfig
  ) -> PendingNavigationRequest? {
    guard didCompleteHandshake, !didFallbackToWeb, !epoch.isEmpty else { return nil }
    guard capabilitySet.contains("navigation") else { return nil }
    guard config.acceptsDestination(tab) else { return nil }
    let version = negotiatedVersion ?? .v1
    let seq: Int?
    if version >= .v2 {
      outboundSequence += 1
      seq = outboundSequence
    } else {
      seq = nil
    }
    let request = PendingNavigationRequest(epoch: epoch, tab: tab, seq: seq)
    pendingNavigation = request
    return request
  }

  /// Builds the outbound `"navigate"` dictionary payload for an active pending request.
  public func makeNavigatePayload(for request: PendingNavigationRequest) -> [String: Any]? {
    guard didCompleteHandshake, !didFallbackToWeb, pendingNavigation == request else { return nil }
    let version = (negotiatedVersion ?? .v1).rawValue
    var payload: [String: Any] = [
      "version": version,
      "epoch": request.epoch,
      "type": "navigate",
      "tab": request.tab,
    ]
    if let seq = request.seq {
      payload["seq"] = seq
    }
    return payload
  }

  /// Cancels a timed-out navigation request if it is still the active pending request.
  /// Returns `true` when the caller should fall back to loading the tab's web URL directly.
  public mutating func handleNavigationAckTimeout(for request: PendingNavigationRequest) -> Bool {
    guard pendingNavigation == request else { return false }
    pendingNavigation = nil
    return true
  }

  /// Cancels any currently pending navigation request without triggering fallback.
  public mutating func cancelPendingNavigation() {
    pendingNavigation = nil
  }

  /// Builds an outbound `"insets"` payload with a monotonic `seq` when protocol v2 is active.
  public mutating func makeInsetsPayload(
    top: Double,
    right: Double,
    bottom: Double,
    left: Double
  ) -> [String: Any]? {
    guard didCompleteHandshake, !didFallbackToWeb, !epoch.isEmpty else { return nil }
    guard capabilitySet.contains("insets") else { return nil }
    guard BridgeInsets(top: top, right: right, bottom: bottom, left: left).isValid else { return nil }
    let version = negotiatedVersion ?? .v1
    var payload: [String: Any] = [
      "version": version.rawValue,
      "epoch": epoch,
      "type": "insets",
      "top": top,
      "right": right,
      "bottom": bottom,
      "left": left,
    ]
    if version >= .v2 {
      outboundSequence += 1
      payload["seq"] = outboundSequence
    }
    return payload
  }

  /// Coalescing consumes just one sequence number and retains only the last valid sample.
  public mutating func makeInsetsBatch<S: Sequence>(
    _ samples: S, coalesce: Bool = false
  ) -> [[String: Any]] where S.Element == BridgeInsets {
    guard didCompleteHandshake, isActive, capabilitySet.contains("insets") else { return [] }
    var result: [[String: Any]] = []
    var last: BridgeInsets?
    for sample in samples where sample.isValid {
      if coalesce {
        if last != nil { diagnostics.coalescedInsets += 1 }
        last = sample
      } else if let payload = makeInsetsPayload(
        top: sample.top, right: sample.right, bottom: sample.bottom, left: sample.left
      ) {
        result.append(payload)
      }
    }
    if let last, let payload = makeInsetsPayload(
      top: last.top, right: last.right, bottom: last.bottom, left: last.left
    ) {
      result.append(payload)
    }
    return result
  }

  public mutating func makeViewportPayload(
    width: Double, height: Double, safeArea: BridgeInsets, keyboard: Double
  ) -> [String: Any]? {
    guard isActive, didCompleteHandshake, negotiatedVersion == .v2,
      capabilitySet.contains("viewport"), safeArea.isValid,
      (0...16384).contains(width), (0...16384).contains(height), (0...16384).contains(keyboard)
    else { return nil }
    outboundSequence += 1
    return [
      "type": "viewport", "epoch": epoch, "version": 2, "seq": outboundSequence,
      "width": width, "height": height, "keyboard": keyboard,
      "top": safeArea.top, "right": safeArea.right, "bottom": safeArea.bottom, "left": safeArea.left,
    ]
  }

  public mutating func receive(
    version: Int,
    epoch incomingEpoch: String,
    type: String,
    tab: String? = nil,
    seq: Int? = nil,
    supportedVersions webVersions: [Int]? = nil,
    revision: Int? = nil,
    actionID: String? = nil,
    config: ShellConfig
  ) -> BridgeMessageOutcome {
    let outcome = validateMessage(
      version: version, epoch: incomingEpoch, type: type, tab: tab, seq: seq,
      supportedVersions: webVersions, revision: revision, actionID: actionID, config: config
    )
    switch outcome {
    case .accepted: diagnostics.accepted += 1
    case .rejected(let reason): diagnostics.record(reason)
    }
    return outcome
  }

  private mutating func validateMessage(
    version: Int,
    epoch incomingEpoch: String,
    type: String,
    tab: String? = nil,
    seq: Int? = nil,
    supportedVersions webVersions: [Int]? = nil,
    revision: Int? = nil,
    actionID: String? = nil,
    config: ShellConfig
  ) -> BridgeMessageOutcome {
    guard !didFallbackToWeb else { return .rejected(.fallbackActive) }
    guard !epoch.isEmpty, incomingEpoch == epoch else { return .rejected(.staleEpoch) }

    if type == "handshake" {
      let rawOffered = webVersions ?? [version]
      guard !rawOffered.isEmpty else { return .rejected(.unsupportedVersion) }
      let parsedOffered = rawOffered.compactMap(BridgeProtocolVersion.init(rawValue:))
      guard let negotiated = BridgeProtocol.negotiate(
        nativeVersions: supportedVersions,
        webVersions: parsedOffered
      ) else {
        didFallbackToWeb = true
        pendingNavigation = nil
        return .rejected(.unsupportedVersion)
      }
      negotiatedVersion = negotiated
      didCompleteHandshake = true
      return .accepted(.handshake(negotiatedVersion: negotiated))
    }

    guard let parsedVersion = BridgeProtocolVersion(rawValue: version) else {
      return .rejected(.unsupportedVersion)
    }
    if let negotiated = negotiatedVersion {
      guard parsedVersion == negotiated else { return .rejected(.unsupportedVersion) }
    } else {
      guard supportedVersions.contains(parsedVersion) else {
        return .rejected(.unsupportedVersion)
      }
    }

    if let seq, seq < 0 {
      return .rejected(.invalidPayload)
    }

    if type == "navigated" {
      guard capabilitySet.contains("navigation") else { return .rejected(.missingCapability) }
      guard let tab, config.acceptsDestination(tab) else { return .rejected(.unknownDestination) }
      guard let pending = pendingNavigation else {
        return .rejected(.unsolicitedAcknowledgement)
      }
      guard pending.epoch == epoch, pending.tab == tab else {
        return .rejected(.staleAcknowledgement)
      }
      if let expectedSeq = pending.seq {
        guard seq == expectedSeq else { return .rejected(.staleAcknowledgement) }
      } else if let seq {
        if let lastSequence, seq <= lastSequence {
          return .rejected(.staleSequence)
        }
        lastSequence = seq
      }
      pendingNavigation = nil
      acknowledgedTab = tab
      return .accepted(.navigated(tab: tab, seq: seq))
    }

    if let seq, let lastSequence, seq <= lastSequence {
      return .rejected(.staleSequence)
    }

    let message: ValidatedBridgeMessage
    switch type {
    case "navigate":
      guard capabilitySet.contains("navigation") else { return .rejected(.missingCapability) }
      guard let tab, config.acceptsDestination(tab) else { return .rejected(.unknownDestination) }
      message = .navigate(tab: tab, seq: seq)
    case "menu":
      guard capabilitySet.contains("menu") else { return .rejected(.missingCapability) }
      message = .menu(seq: seq)
    case "action":
      guard capabilitySet.contains("action") else { return .rejected(.missingCapability) }
      guard let revision, revision >= 0, let actionID, !actionID.isEmpty, actionID.count <= 256
      else { return .rejected(.invalidPayload) }
      message = .action(revision: revision, id: actionID, seq: seq)
    default:
      return .rejected(.invalidPayload)
    }

    if let seq {
      lastSequence = seq
    }
    return .accepted(message)
  }

  public mutating func receiveDictionary(
    _ body: [String: Any],
    config: ShellConfig
  ) -> BridgeMessageOutcome {
    guard let version = Self.strictInt(body["version"]),
      let incomingEpoch = body["epoch"] as? String,
      let type = body["type"] as? String
    else { return .rejected(.invalidPayload) }

    let seq: Int?
    if let rawSeq = body["seq"] {
      guard let parsedSeq = Self.strictInt(rawSeq) else { return .rejected(.invalidPayload) }
      seq = parsedSeq
    } else {
      seq = nil
    }

    let webVersions: [Int]?
    if let rawVersions = body["supportedVersions"] {
      guard let array = rawVersions as? [Any] else { return .rejected(.invalidPayload) }
      var parsed: [Int] = []
      parsed.reserveCapacity(array.count)
      for item in array {
        guard let num = Self.strictInt(item) else { return .rejected(.invalidPayload) }
        parsed.append(num)
      }
      webVersions = parsed
    } else {
      webVersions = nil
    }

    let revision: Int?
    if let rawRevision = body["revision"] {
      guard let parsedRevision = Self.strictInt(rawRevision) else {
        return .rejected(.invalidPayload)
      }
      revision = parsedRevision
    } else {
      revision = nil
    }

    return receive(
      version: version,
      epoch: incomingEpoch,
      type: type,
      tab: body["tab"] as? String,
      seq: seq,
      supportedVersions: webVersions,
      revision: revision,
      actionID: body["id"] as? String,
      config: config
    )
  }

  /// Parse directly from wire data without first creating a String. WebKit dictionaries
  /// should use receiveDelivery instead of serializing back to Data.
  public mutating func receiveJSONData(_ data: Data, config: ShellConfig) -> BridgeDelivery {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let body = object as? [String: Any]
    else { return .rejected(.invalidPayload) }
    return receiveDelivery(body, config: config)
  }

  /// Structured requests require a completed v2 handshake, capability and fresh sequence.
  public mutating func receiveDelivery(_ body: [String: Any], config: ShellConfig) -> BridgeDelivery {
    guard let type = body["type"] as? String, type == "haptic" || type == "sheet" else {
      switch receiveDictionary(body, config: config) {
      case .accepted(let message): return .message(message)
      case .rejected(let reason): return .rejected(reason)
      }
    }
    let delivery = validateRequest(body, type: type)
    if case .rejected(let reason) = delivery {
      diagnostics.record(reason)
    } else {
      diagnostics.accepted += 1
    }
    return delivery
  }

  private mutating func validateRequest(_ body: [String: Any], type: String) -> BridgeDelivery {
    guard !didFallbackToWeb else { return .rejected(.fallbackActive) }
    guard let incomingEpoch = body["epoch"] as? String else { return .rejected(.invalidPayload) }
    guard !epoch.isEmpty, incomingEpoch == epoch else { return .rejected(.staleEpoch) }
    guard didCompleteHandshake, negotiatedVersion == .v2, Self.strictInt(body["version"]) == 2
    else { return .rejected(.unsupportedVersion) }
    guard capabilitySet.contains(type == "haptic" ? "haptics" : "sheet")
    else { return .rejected(.missingCapability) }
    guard let seq = Self.strictInt(body["seq"]), (0...9_007_199_254_740_991).contains(seq)
    else { return .rejected(.invalidPayload) }
    if let lastSequence, seq <= lastSequence { return .rejected(.staleSequence) }
    let delivery: BridgeDelivery
    if type == "haptic" {
      guard let raw = body["style"] as? String, let style = HapticStyle(rawValue: raw)
      else { return .rejected(.invalidPayload) }
      delivery = .haptic(style: style, seq: seq)
    } else {
      guard let id = body["id"] as? String, !id.isEmpty, id.utf16.count <= 256,
        let raw = body["detents"] as? [Any], (1...2).contains(raw.count)
      else { return .rejected(.invalidPayload) }
      var detents: [SheetDetent] = []
      for item in raw {
        guard let name = item as? String, let detent = SheetDetent(rawValue: name),
          !detents.contains(detent) else { return .rejected(.invalidPayload) }
        detents.append(detent)
      }
      delivery = .sheet(id: id, detents: detents, seq: seq)
    }
    lastSequence = seq
    return delivery
  }

  private static func strictInt(_ value: Any?) -> Int? {
    guard let value else { return nil }
    // Avoid boxing native Swift values. NSNumber(1) also casts to Bool, so check
    // exact dynamic types first, and keep the CFBoolean distinction for JSON/WebKit.
    if type(of: value) == Int.self { return value as? Int }
    if type(of: value) == Bool.self { return nil }
    if type(of: value) == Double.self, let double = value as? Double { return Int(exactly: double) }
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
    else { return nil }
    return Int(exactly: number.doubleValue)
  }
}
