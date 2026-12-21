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

  public func trusts(_ url: URL?) -> Bool {
    // Use URL's parsed fields directly; avoid rebuilding URLComponents and a second URL
    // on every navigation action, response and inbound script message.
    guard let target = url?.absoluteURL,
      target.user() == nil, target.password() == nil,
      target.scheme?.lowercased() == scheme,
      target.host()?.lowercased() == host
    else { return false }
    // A URL accessor can collapse an empty user to nil. Check the literal authority
    // too, without rejecting @ in a path, query or fragment.
    let raw = target.absoluteString
    if raw.utf8.contains(0x40) {
      guard let separator = raw.range(of: "://") else { return false }
      for byte in raw[separator.upperBound...].utf8 {
        if byte == 0x2F || byte == 0x3F || byte == 0x23 || byte == 0x5C { break }
        if byte == 0x40 { return false }
      }
    }
    return (target.port ?? defaultPort) == port
  }
}
