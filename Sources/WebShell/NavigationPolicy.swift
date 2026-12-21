import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Platform-neutral navigation policy shared by WKNavigationDelegate and unit tests.
public enum NavigationPolicy: Sendable {
  public enum Reason: Equatable, Sendable {
    case missingURL
    case missingTargetFrame
    case untrustedOrigin
    case unsupportedMIME
    case httpStatus(Int)
    case providerDenied
  }

  public enum Decision: Equatable, Sendable {
    case allow
    case cancel(Reason)

    public var isAllowed: Bool {
      if case .allow = self { return true }
      return false
    }
  }

  public static let webKitErrorDomain = "WebKitErrorDomain"
  public static let frameLoadInterruptedByPolicyChangeCode = 102

  /// Evaluates a navigation action (initial request, link click, or redirect hop).
  public static func action(
    url: URL?,
    targetFrameIsNil: Bool,
    config: ShellConfig
  ) -> Decision {
    guard !targetFrameIsNil else { return .cancel(.missingTargetFrame) }
    guard let url else { return .cancel(.missingURL) }
    guard config.permits(url) else { return .cancel(.untrustedOrigin) }
    return .allow
  }

  /// Evaluates a navigation action with an optional host `NavigationProvider`.
  /// Origin trust is always checked first and cannot be overridden by a provider.
  public static func action(
    url: URL?,
    targetFrameIsNil: Bool,
    isMainFrame: Bool,
    destinationID: String,
    config: ShellConfig,
    provider: (any NavigationProvider)?
  ) -> Decision {
    let base = action(url: url, targetFrameIsNil: targetFrameIsNil, config: config)
    guard base.isAllowed, let url else { return base }
    if let provider {
      let context = NavigationContext(destinationID: destinationID, url: url, isMainFrame: isMainFrame)
      if !provider.shouldAllowNavigation(context) {
        return .cancel(.providerDenied)
      }
    }
    return .allow
  }

  /// Evaluates every hop in a redirect chain in order and rejects the first disallowed hop.
  public static func redirectChain(_ hops: [URL?], config: ShellConfig) -> Decision {
    guard !hops.isEmpty else { return .cancel(.missingURL) }
    for hop in hops {
      let decision = action(url: hop, targetFrameIsNil: false, config: config)
      if !decision.isAllowed { return decision }
    }
    return .allow
  }

  /// Evaluates a navigation response for a main frame or subframe.
  public static func response(
    url: URL?,
    statusCode: Int?,
    canShowMIME: Bool,
    isMainFrame: Bool,
    config: ShellConfig
  ) -> Decision {
    _ = isMainFrame
    guard let url else { return .cancel(.missingURL) }
    guard config.permits(url) else { return .cancel(.untrustedOrigin) }
    guard canShowMIME else { return .cancel(.unsupportedMIME) }
    if let statusCode {
      guard (200..<400).contains(statusCode) else { return .cancel(.httpStatus(statusCode)) }
    }
    return .allow
  }

  /// Only main-frame cancellations should replace the tab content with the retry screen.
  public static func shouldPresentFailure(for decision: Decision, isMainFrame: Bool) -> Bool {
    !decision.isAllowed && isMainFrame
  }

  /// Distinguishes expected cancellations (NSURL cancelled and WebKit policy-interrupt 102)
  /// from real load failures that require the retry screen.
  public static func isIgnorableNavigationError(domain: String, code: Int) -> Bool {
    (domain == NSURLErrorDomain && code == NSURLErrorCancelled)
      || (domain == webKitErrorDomain && code == frameLoadInterruptedByPolicyChangeCode)
  }

  public static func isIgnorableNavigationError(_ error: Error) -> Bool {
    let nsError = error as NSError
    return isIgnorableNavigationError(domain: nsError.domain, code: nsError.code)
  }

  /// Returns `true` only for a genuine same-document fragment change on an active session.
  /// Reloads, retries, invalidated sessions, or navigations to the exact same URL+fragment
  /// return `false` so a fresh document epoch and bootstrap script are installed.
  public static func isSameDocumentNavigation(
    from current: URL?,
    to target: URL,
    isReload: Bool = false,
    hasActiveSession: Bool = true
  ) -> Bool {
    guard !isReload, hasActiveSession, let current,
      var currentParts = URLComponents(url: current, resolvingAgainstBaseURL: true),
      var targetParts = URLComponents(url: target, resolvingAgainstBaseURL: true)
    else { return false }
    guard let targetFragment = targetParts.fragment else { return false }
    let currentFragment = currentParts.fragment
    currentParts.fragment = nil
    targetParts.fragment = nil
    guard currentParts.url == targetParts.url else { return false }
    return currentFragment != targetFragment
  }

  /// Selects the URL Retry should reload: current permitted URL, then last committed permitted URL,
  /// and only then the tab's start URL.
  public static func retryURL(
    currentURL: URL?,
    lastCommittedURL: URL? = nil,
    startURL: URL,
    config: ShellConfig
  ) -> URL {
    if let currentURL, config.permits(currentURL) {
      return currentURL
    }
    if let lastCommittedURL, config.permits(lastCommittedURL) {
      return lastCommittedURL
    }
    return startURL
  }
}
