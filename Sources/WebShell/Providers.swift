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
}

public extension NavigationProvider {
  func shouldAllowNavigation(_ context: NavigationContext) -> Bool { true }
  func didCommitNavigation(_ context: NavigationContext) {}
  func didAcknowledgeNavigation(destinationID: String, epoch: String) {}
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

/// Opt-in configuration for `makeWebShell(_:options:)`.
public struct ShellOptions: Sendable {
  public var sharedWebView: Bool
  public var handshakeTimeout: TimeInterval
  public var bridgeProvider: (any BridgeProvider)?
  public var themeProvider: (any ThemeProvider)?
  public var navigationProvider: (any NavigationProvider)?

  public init(
    sharedWebView: Bool = false,
    handshakeTimeout: TimeInterval = 3.0,
    bridgeProvider: (any BridgeProvider)? = nil,
    themeProvider: (any ThemeProvider)? = nil,
    navigationProvider: (any NavigationProvider)? = nil
  ) {
    self.sharedWebView = sharedWebView
    self.handshakeTimeout =
      handshakeTimeout.isFinite && handshakeTimeout >= 0 ? handshakeTimeout : 0
    self.bridgeProvider = bridgeProvider
    self.themeProvider = themeProvider
    self.navigationProvider = navigationProvider
  }
}
