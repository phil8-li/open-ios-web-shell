import Foundation

#if canImport(WebKit)
  import WebKit
#endif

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

/// A main-frame load that the shell did not carry out. The page on screen stays as it is.
public struct NavigationRefusal: Equatable, Sendable {
  public enum Reason: Equatable, Sendable {
    /// Another web site, by a link, a script or a redirect.
    case untrustedOrigin
    /// `mailto:`, `tel:` and every other scheme that is not a web page.
    case externalScheme
    case httpStatus(Int)
    /// The web view cannot show this file type.
    case unsupportedType
    /// `NavigationProvider.shouldAllowNavigation` returned `false`.
    case deniedByHost
    /// A link with the `download` attribute. The app may fetch the file itself.
    case download
    /// A shared page did not answer a tab change. It may hold unsaved text, so the shell kept it
    /// and selected its tab again.
    case unansweredTabChange
    /// A page asked for a new window with an address of your own origins or without one, for example
    /// with `target="_blank"`. `ShellOptions.allowSameOriginPopupsInPlace` opens it in the tab.
    case newWindow
  }

  /// From the page. Check it before you open it. A `mailto:` or `tel:` address is private data.
  public let url: URL?
  public let destinationID: String
  public let reason: Reason
  /// The page followed a link and nothing else was loading. Other scripts, redirects and tab
  /// changes give `false`. A script that clicks a link looks like a tap.
  public let isUserTap: Bool

  public init(url: URL?, destinationID: String, reason: Reason, isUserTap: Bool) {
    self.url = url
    self.destinationID = destinationID
    self.reason = reason
    self.isUserTap = isUserTap
  }
}

extension NavigationRefusal.Reason {
  init(_ reason: NavigationPolicy.Reason, url: URL?) {
    switch reason {
    case .httpStatus(let code): self = .httpStatus(code)
    case .unsupportedMIME: self = .unsupportedType
    case .providerDenied: self = .deniedByHost
    case .missingURL, .missingTargetFrame, .untrustedOrigin:
      let scheme = url?.scheme?.lowercased()
      let isWeb = scheme == nil || scheme == "https" || scheme == "http"
      self = isWeb ? .untrustedOrigin : .externalScheme
    }
  }
}

/// Opt-in host navigation hook. `NavigationPolicy` always enforces trusted-origin rules first.
public protocol NavigationProvider: Sendable {
  func shouldAllowNavigation(_ context: NavigationContext) -> Bool
  func didCommitNavigation(_ context: NavigationContext)
  func didAcknowledgeNavigation(destinationID: String, epoch: String)
  /// A page asked to open an untrusted HTTPS URL in a new window. The shell never loads it.
  func didRequestExternalURL(_ url: URL, destinationID: String)
  /// A tap or a script asked for a page that the shell did not open. Called once for each refusal,
  /// so the app can offer Safari, Mail or a message instead of a link that does nothing.
  func didRefuseNavigation(_ refusal: NavigationRefusal)
  /// The system ended the web process of a tab. Called once for the tab on screen in that web view,
  /// and once for each other tab whose text was lost with it. It comes before Retry appears or the
  /// page loads again. If `reason` is `.unsavedWebContentLost`, tell the user that text is gone.
  func didLosePage(_ state: ShellRecoveryState)
}

public extension NavigationProvider {
  func shouldAllowNavigation(_ context: NavigationContext) -> Bool { true }
  func didCommitNavigation(_ context: NavigationContext) {}
  func didAcknowledgeNavigation(destinationID: String, epoch: String) {}
  func didRequestExternalURL(_ url: URL, destinationID: String) {}
  func didRefuseNavigation(_ refusal: NavigationRefusal) {}
  func didLosePage(_ state: ShellRecoveryState) {}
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

/// The words the shell itself shows. Set them for other languages.
public struct ShellTexts: Equatable, Sendable {
  public var back = "Back"
  public var retry = "Page unavailable. Retry"
  public var ok = "OK"
  public var cancel = "Cancel"

  public init() {}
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
  /// Soft limit on per-tab web views. Tabs that may hold unsaved text are never released for it.
  /// A released tab returns with its route, scroll position and history.
  /// `nil` keeps one web view for each destination the user has opened.
  public var maxActiveWebViews: Int?
  /// Load same-origin `target="_blank"` and `window.open` requests in the current tab. `false`
  /// refuses them, and `didRefuseNavigation` hears `newWindow`.
  public var allowSameOriginPopupsInPlace: Bool
  /// Lets pages save drafts in the app. `nil` offers no drafts to pages.
  public var drafts: ShellDraftOptions? = nil
  /// Answers requests from pages, each with one reply.
  public var requestProvider: (any RequestProvider)? = nil
  #if canImport(WebKit)
    /// The store for cookies, local storage and caches. `nil` keeps them in memory until the shell
    /// ends. Use one store for each account. The shell calls this once.
    public var websiteDataStore: (@MainActor @Sendable () -> WKWebsiteDataStore)? = nil
  #endif
  /// Loads the visible page again when the system ended its process, at most 3 times a minute.
  /// `false` shows Retry each time.
  public var recoversAutomatically: Bool = false
  public var texts = ShellTexts()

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
      case "requests": return requestProvider != nil
      case "drafts": return drafts != nil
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
