import Foundation

#if canImport(Darwin)
  import CoreFoundation
#endif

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

  private static func jsonString(for object: Any) -> String? {
    guard JSONSerialization.isValidJSONObject(object),
      let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
      let raw = String(data: data, encoding: .utf8)
    else { return nil }
    return raw
      .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
      .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
  }
}

/// Platform-neutral state machine for a document's bridge session (epoch, version negotiation,
/// monotonic sequence tracking, navigation acknowledgement, and handshake timeout fallback).
public struct BridgeSession: Equatable, Sendable {
  public let supportedVersions: [BridgeProtocolVersion]
  public let capabilities: [String]
  public private(set) var epoch: String
  public private(set) var negotiatedVersion: BridgeProtocolVersion?
  public private(set) var lastSequence: Int?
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
    self.epoch = epoch
    self.negotiatedVersion = nil
    self.lastSequence = nil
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

  public mutating func beginDocumentLoad(epoch: String) {
    self.epoch = epoch
    self.negotiatedVersion = nil
    self.lastSequence = nil
    self.acknowledgedTab = nil
    self.didCompleteHandshake = false
    self.didFallbackToWeb = false
  }

  public mutating func handleHandshakeTimeout() {
    if !didCompleteHandshake {
      didFallbackToWeb = true
    }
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

    if let seq {
      guard seq >= 0 else { return .rejected(.invalidPayload) }
      if let lastSequence, seq <= lastSequence {
        return .rejected(.staleSequence)
      }
    }

    let message: ValidatedBridgeMessage
    switch type {
    case "navigate":
      guard capabilities.contains("navigation") else { return .rejected(.missingCapability) }
      guard let tab, config.acceptsDestination(tab) else { return .rejected(.unknownDestination) }
      message = .navigate(tab: tab, seq: seq)
    case "navigated":
      guard capabilities.contains("navigation") else { return .rejected(.missingCapability) }
      guard let tab, config.acceptsDestination(tab) else { return .rejected(.unknownDestination) }
      message = .navigated(tab: tab, seq: seq)
    case "menu":
      guard capabilities.contains("menu") else { return .rejected(.missingCapability) }
      message = .menu(seq: seq)
    case "action":
      guard capabilities.contains("action") else { return .rejected(.missingCapability) }
      guard let revision, revision >= 0, let actionID, !actionID.isEmpty, actionID.count <= 256
      else { return .rejected(.invalidPayload) }
      message = .action(revision: revision, id: actionID, seq: seq)
    default:
      return .rejected(.invalidPayload)
    }

    if let seq {
      lastSequence = seq
    }
    if case .navigated(let ackTab, _) = message {
      acknowledgedTab = ackTab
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

  private static func strictInt(_ value: Any?) -> Int? {
    guard let value else { return nil }
    #if canImport(Darwin)
      if let number = value as? NSNumber {
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite, doubleValue.rounded(.towardZero) == doubleValue else {
          return nil
        }
        return Int(exactly: doubleValue)
      }
    #endif
    if value is Bool { return nil }
    if let intValue = value as? Int { return intValue }
    if let doubleValue = value as? Double {
      guard doubleValue.isFinite, doubleValue.rounded(.towardZero) == doubleValue else {
        return nil
      }
      return Int(exactly: doubleValue)
    }
    return nil
  }
}
