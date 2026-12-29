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

  /// Evaluates a load inside an embedded frame. It accepts what the main frame accepts, plus the
  /// documents that a trusted page writes itself: `srcdoc`, `about:blank` and its own `blob:`
  /// URLs. Such a frame can never use the bridge.
  public static func subframe(url: URL?, config: ShellConfig) -> Decision {
    let base = action(url: url, targetFrameIsNil: false, config: config)
    guard !base.isAllowed, let url else { return base }
    let raw = url.absoluteString
    guard let colon = raw.firstIndex(of: ":") else { return base }
    let rest = raw[raw.index(after: colon)...]
    switch raw[..<colon].lowercased() {
    case "about":
      // On macOS 15, `URL(string:)` writes the `#` and `?` of such an address as `%23` and `%3F`.
      let name = rest.lowercased().replacingOccurrences(of: "%23", with: "#")
        .replacingOccurrences(of: "%3f", with: "?").prefix { $0 != "?" && $0 != "#" }
      return name == "srcdoc" || name == "blank" ? .allow : base
    case "blob":
      return URL(string: String(rest)).map(config.permits) == true ? .allow : base
    default:
      return base
    }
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
    if statusCode == 204 { return .cancel(.httpStatus(204)) }
    guard canShowMIME else { return .cancel(.unsupportedMIME) }
    if let statusCode {
      guard (200..<400).contains(statusCode) else { return .cancel(.httpStatus(statusCode)) }
    }
    return .allow
  }

  /// Only main-frame cancellations should replace the tab content with the retry screen.
  /// HTTP 204 No Content ends the navigation while keeping the current page, so it is not a failure.
  public static func shouldPresentFailure(for decision: Decision, isMainFrame: Bool) -> Bool {
    if case .cancel(.httpStatus(204)) = decision { return false }
    return !decision.isAllowed && isMainFrame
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
  /// A link to a URL without a fragment loads a new document, but going back from
  /// `/guide#s2` to `/guide` does not; pass `isBackForward` for history navigation.
  public static func isSameDocumentNavigation(
    from current: URL?,
    to target: URL,
    isReload: Bool = false,
    hasActiveSession: Bool = true,
    isBackForward: Bool = false
  ) -> Bool {
    guard !isReload, hasActiveSession, let current,
      let currentKey = DocumentKey(current), let targetKey = DocumentKey(target),
      currentKey == targetKey
    else { return false }
    guard target.fragment != nil || isBackForward else { return false }
    return current.fragment != target.fragment
  }

  /// The same address, including the fragment.
  static func isSameURL(_ current: URL?, _ target: URL) -> Bool {
    guard let current, let currentKey = DocumentKey(current), let targetKey = DocumentKey(target)
    else { return false }
    return currentKey == targetKey && current.fragment == target.fragment
  }

  /// A URL without its fragment, with scheme, host and default port normalized.
  private struct DocumentKey: Equatable {
    let scheme: String
    let host: String
    let port: Int?
    let user: String?
    let password: String?
    let path: String
    let query: String?

    init?(_ url: URL) {
      guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
        let scheme = parts.scheme?.lowercased()
      else { return nil }
      self.scheme = scheme
      host = parts.host?.lowercased() ?? ""
      port = parts.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
      user = parts.percentEncodedUser
      password = parts.percentEncodedPassword
      path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
      query = parts.percentEncodedQuery
    }
  }

  public enum PopupDecision: Equatable, Sendable {
    case loadInPlace(URL)
    case externalToHost(URL)
    case cancel(Reason)
  }

  /// Decides what to do with a request for a new window. The shell never creates one.
  /// Only untrusted HTTPS URLs without credentials are offered to the host.
  public static func popup(
    url: URL?,
    config: ShellConfig,
    allowSameOriginInPlace: Bool
  ) -> PopupDecision {
    guard let url, !url.absoluteString.isEmpty else { return .cancel(.missingURL) }
    if config.permits(url) {
      return allowSameOriginInPlace ? .loadInPlace(url) : .cancel(.missingTargetFrame)
    }
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
      parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
      let host = parts.host, let origin = WebOrigin(scheme: "https", host: host, port: parts.port ?? 0),
      origin.trusts(url)
    else { return .cancel(.untrustedOrigin) }
    return .externalToHost(url)
  }

  /// Picks the destination whose path is the longest whole-segment prefix of a trusted URL.
  /// A `/` destination matches every path. Returns `nil` for an untrusted or unmatched URL,
  /// and for a path that servers and browsers may read differently, such as `/a/../b`.
  public static func deepLinkDestination(for url: URL, config: ShellConfig) -> Destination? {
    guard config.permits(url), hasUnambiguousPath(url) else { return nil }
    let path = documentPath(url)
    var best: (destination: Destination, length: Int)?
    for destination in config.destinations {
      var prefix = documentPath(config.startURL(for: destination))
      while prefix.hasSuffix("/") { prefix.removeLast() }
      guard path == prefix || path.hasPrefix(prefix + "/") else { continue }
      let length = prefix.utf8.count
      if length > (best?.length ?? -1) { best = (destination, length) }
    }
    return best?.destination
  }

  private static func hasUnambiguousPath(_ url: URL) -> Bool {
    guard let path = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath,
      let decoded = path.removingPercentEncoding
    else { return false }
    let lowercased = path.lowercased()
    if path.contains("//") || lowercased.contains("%2f") || lowercased.contains("%5c") {
      return false
    }
    return decoded.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
      && !decoded.split(separator: "/").contains { $0 == "." || $0 == ".." }
  }

  static func documentPath(_ url: URL) -> String {
    let path = URLComponents(url: url.standardized, resolvingAgainstBaseURL: true)?
      .percentEncodedPath ?? ""
    return path.hasPrefix("/") ? path : "/" + path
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
