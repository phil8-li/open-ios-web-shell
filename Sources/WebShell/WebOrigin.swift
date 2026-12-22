import Foundation

/// Canonical origin comparison. The caller must supply a trusted configuration value.
public struct WebOrigin: Equatable, Sendable {
  public let url: URL
  public let scheme: String
  public let host: String
  public let port: Int
  private let defaultPort: Int

  public init?(_ raw: String, debug: Bool) {
    guard let components = URLComponents(string: raw),
      let scheme = components.scheme?.lowercased(),
      let host = components.url?.host()?.lowercased(), !host.isEmpty,
      host.range(of: "^[a-z0-9.\\[\\]:-]+$", options: .regularExpression) != nil,
      !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
      components.user == nil, components.password == nil,
      components.query == nil, components.fragment == nil,
      components.path.isEmpty,
      let url = components.url
    else { return nil }
    let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    guard (scheme == "https" && !loopback) || (debug && scheme == "http" && loopback) else {
      return nil
    }
    if !loopback {
      // Same rule as the TypeScript helper: a dotted DNS name whose last label starts
      // with a letter. Bare intranet names and IP literals are never trusted.
      let labels = host.split(separator: ".")
      guard host.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil,
        labels.count >= 2, let first = labels.last?.utf8.first, (0x61...0x7A).contains(first)
      else { return nil }
    }
    let defaultPort = scheme == "https" ? 443 : 80
    let effectivePort = components.port ?? defaultPort
    guard (1...65535).contains(effectivePort) else { return nil }
    let authorityHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let canonical =
      "\(scheme)://\(authorityHost)" + (effectivePort == defaultPort ? "" : ":\(effectivePort)")
    guard raw == canonical else { return nil }
    self.url = url
    self.scheme = scheme
    self.host = host
    self.port = effectivePort
    self.defaultPort = defaultPort
  }

  /// Builds an origin from already separated parts, such as those of `WKSecurityOrigin`.
  /// A `port` of `0` means the default port. Loopback HTTP parses here, but it is only
  /// trusted when the shell configuration lists the same origin.
  public init?(scheme: String, host: String, port: Int) {
    let scheme = scheme.lowercased()
    let host = host.lowercased()
    guard scheme == "https" || scheme == "http", (0...65535).contains(port) else { return nil }
    let authorityHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let isDefault = port == 0 || port == (scheme == "https" ? 443 : 80)
    self.init("\(scheme)://\(authorityHost)" + (isDefault ? "" : ":\(port)"), debug: true)
  }

  public func trusts(_ url: URL?) -> Bool {
    // Use URL's parsed fields directly; avoid rebuilding URLComponents and a second URL
    // on every navigation action, response and inbound script message.
    guard let target = url?.absoluteURL,
      target.user() == nil, target.password() == nil,
      target.scheme?.lowercased() == scheme,
      target.host()?.lowercased() == host
    else { return false }
    return Self.hasPlainAuthority(target.absoluteString) && (target.port ?? defaultPort) == port
  }

  /// URL accessors can collapse an empty user or port to nil, and parsers disagree about `\`.
  /// Check the literal authority, without rejecting @ in a path, query or fragment.
  private static func hasPlainAuthority(_ raw: String) -> Bool {
    let bytes = raw.utf8
    guard let colon = bytes.firstIndex(of: 0x3A) else { return false }
    let rest = bytes[bytes.index(after: colon)...]
    guard rest.starts(with: [0x2F, 0x2F]) else { return false }
    var last: UInt8 = 0
    for byte in rest.dropFirst(2) {
      if byte == 0x2F || byte == 0x3F || byte == 0x23 { break }
      // "@", "\\", "%", spaces and control characters never appear in a trusted authority.
      if byte == 0x40 || byte == 0x5C || byte == 0x25 || byte <= 0x20 || byte == 0x7F {
        return false
      }
      last = byte
    }
    return last != 0 && last != 0x3A
  }
}
