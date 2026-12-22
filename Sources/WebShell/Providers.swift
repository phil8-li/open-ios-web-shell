import Foundation

/// Optional theme configuration supplied by a native host.
/// Theme tokens are strictly opt-in and never required for a web host.
public struct ShellTheme: Equatable, Sendable {
  public enum ColorScheme: String, Equatable, Sendable {
    case system
    case light
    case dark
  }

  public let colorScheme: ColorScheme
  public let accentHex: String?
  public let backgroundHex: String?
  public let tokens: [String: String]

  public init(
    colorScheme: ColorScheme = .system,
    accentHex: String? = nil,
    backgroundHex: String? = nil,
    tokens: [String: String] = [:]
  ) {
    self.colorScheme = colorScheme
    self.accentHex = accentHex
    self.backgroundHex = backgroundHex
    self.tokens = tokens
  }
}

public protocol ThemeProvider: Sendable {
  func currentTheme() -> ShellTheme
}

public struct NavigationContext: Equatable, Sendable {
  public let destinationID: String
  public let url: URL
  public let isMainFrame: Bool

  public init(destinationID: String, url: URL, isMainFrame: Bool) {
    self.destinationID = destinationID
    self.url = url
    self.isMainFrame = isMainFrame
  }
}

/// Opt-in host navigation hook. `NavigationPolicy` always enforces trusted-origin rules first.
public protocol NavigationProvider: Sendable {
  func shouldAllowNavigation(_ context: NavigationContext) -> Bool
  func didCommitNavigation(_ context: NavigationContext)
  func didAcknowledgeNavigation(destinationID: String, epoch: String)
  /// A page asked to open an untrusted HTTPS URL in a new window. The shell never loads it.
  func didRequestExternalURL(_ url: URL, destinationID: String)
}

public extension NavigationProvider {
  func shouldAllowNavigation(_ context: NavigationContext) -> Bool { true }
  func didCommitNavigation(_ context: NavigationContext) {}
  func didAcknowledgeNavigation(destinationID: String, epoch: String) {}
  func didRequestExternalURL(_ url: URL, destinationID: String) {}
}

/// Opt-in app-owned bridge provider for script injection, document epochs, and message handling.
public protocol BridgeProvider: Sendable {
  var handlerName: String { get }
  var supportedVersions: [BridgeProtocolVersion] { get }
  var capabilities: [String] { get }
  func makeEpoch() -> String
  func didReceiveValidatedMessage(_ message: ValidatedBridgeMessage)
  func didFallbackToWeb(destinationID: String, epoch: String)
}

public extension BridgeProvider {
  var handlerName: String { "webShell" }
  var supportedVersions: [BridgeProtocolVersion] { BridgeProtocol.supportedVersions }
  var capabilities: [String] { ["navigation"] }
  func makeEpoch() -> String { UUID().uuidString }
  func didReceiveValidatedMessage(_ message: ValidatedBridgeMessage) {}
  func didFallbackToWeb(destinationID: String, epoch: String) {}
}

public enum HapticStyle: String, CaseIterable, Sendable {
  case light, medium, heavy, selection, success, warning, error
}

public enum SheetDetent: String, Sendable {
  case medium, large
}

/// Hosts decide whether to honor requests, including rate limiting and accessibility rules.
public protocol HapticProvider: Sendable {
  @MainActor func requestHaptic(_ style: HapticStyle, destinationID: String)
}

/// Interpret the opaque ID against a host-owned allowlist, never as a URL or script.
public protocol SheetProvider: Sendable {
  @MainActor func requestSheet(id: String, detents: [SheetDetent], destinationID: String)
}

/// Opt-in configuration for `makeWebShell(_:options:)`.
public struct ShellOptions: Sendable {
  public var sharedWebView: Bool
  public var handshakeTimeout: TimeInterval
  public var bridgeProvider: (any BridgeProvider)?
  public var themeProvider: (any ThemeProvider)?
  public var navigationProvider: (any NavigationProvider)?
  public var hapticProvider: (any HapticProvider)?
  public var sheetProvider: (any SheetProvider)?
  /// Seconds to wait for a `"navigated"` reply. `nil` uses `handshakeTimeout`.
  public var navigationAckTimeout: TimeInterval?
  /// Soft limit on per-tab web views. Tabs that may hold a draft are never evicted for it.
  /// `nil` keeps one web view for each destination the user has opened.
  public var maxActiveWebViews: Int?
  /// Load same-origin `target="_blank"` and `window.open` requests in the current tab.
  public var allowSameOriginPopupsInPlace: Bool

  var ackTimeoutNanoseconds: UInt64 {
    Self.nanoseconds(navigationAckTimeout ?? handshakeTimeout)
  }

  var handshakeTimeoutNanoseconds: UInt64 { Self.nanoseconds(handshakeTimeout) }

  /// These properties are mutable, so repeat the range check where the value is used.
  static func nanoseconds(_ seconds: TimeInterval) -> UInt64 {
    guard seconds.isFinite, seconds > 0 else { return 0 }
    return UInt64(min(seconds, 3600) * 1_000_000_000)
  }

  var enabledCapabilities: [String] {
    guard let bridgeProvider else { return [] }
    return bridgeProvider.capabilities.filter { capability in
      switch capability {
      case "haptics": return hapticProvider != nil
      case "sheet": return sheetProvider != nil
      default: return true
      }
    }
  }

  public init(
    sharedWebView: Bool = false,
    handshakeTimeout: TimeInterval = 3.0,
    bridgeProvider: (any BridgeProvider)? = nil,
    themeProvider: (any ThemeProvider)? = nil,
    navigationProvider: (any NavigationProvider)? = nil,
    hapticProvider: (any HapticProvider)? = nil,
    sheetProvider: (any SheetProvider)? = nil,
    navigationAckTimeout: TimeInterval? = nil,
    maxActiveWebViews: Int? = nil,
    allowSameOriginPopupsInPlace: Bool = false
  ) {
    self.sharedWebView = sharedWebView
    self.handshakeTimeout =
      handshakeTimeout.isFinite && handshakeTimeout >= 0 ? handshakeTimeout : 0
    self.bridgeProvider = bridgeProvider
    self.themeProvider = themeProvider
    self.navigationProvider = navigationProvider
    self.hapticProvider = hapticProvider
    self.sheetProvider = sheetProvider
    self.navigationAckTimeout = navigationAckTimeout
    self.maxActiveWebViews = maxActiveWebViews
    self.allowSameOriginPopupsInPlace = allowSameOriginPopupsInPlace
  }
}
