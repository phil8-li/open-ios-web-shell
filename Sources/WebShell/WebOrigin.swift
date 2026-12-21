import Foundation

/// Canonical origin comparison. The caller must supply a trusted configuration value.
public struct WebOrigin: Equatable, Sendable {
    public let url: URL
    public let scheme: String
    public let host: String
    public let port: Int

    public init?(_ raw: String, debug: Bool) {
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              let host = components.url?.host()?.lowercased(), !host.isEmpty,
              host.range(of: "^[a-z0-9.\\[\\]:-]+$", options: .regularExpression) != nil,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let url = components.url else { return nil }
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        guard (scheme == "https" && !loopback) || (debug && scheme == "http" && loopback) else { return nil }
        self.url = url
        self.scheme = scheme
        self.host = host
        self.port = components.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        let defaultPort = scheme == "https" ? 443 : 80
        let authorityHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let canonical = "\(scheme)://\(authorityHost)" + (port == defaultPort ? "" : ":\(port)")
        guard raw == canonical else { return nil }
    }

    public func trusts(_ url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil else { return false }
        return parts.scheme?.lowercased() == scheme && url.host()?.lowercased() == host
            && (parts.port ?? (parts.scheme == "https" ? 443 : 80)) == port
    }
}
