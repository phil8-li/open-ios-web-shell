import Foundation

public struct Destination: Equatable, Hashable, Sendable, Decodable {
  public let id: String
  public let title: String
  public let path: String
  /// SF Symbol for the tab. `nil`, or a name the system does not know, shows a globe.
  public let symbolName: String?

  public init(id: String, title: String, path: String) {
    self.init(id: id, title: title, path: path, symbolName: nil)
  }

  public init(id: String, title: String, path: String, symbolName: String?) {
    self.id = id
    self.title = title
    self.path = path
    self.symbolName = symbolName
  }
}

public struct ShellConfig: Equatable, Sendable {
  public enum Invalid: Error, Equatable, Sendable, LocalizedError {
    case origin
    case destinations

    public var errorDescription: String? {
      switch self {
      case .origin:
        return
          "Origin must be a canonical HTTPS origin (or loopback HTTP when allowLoopback is enabled) without credentials, path, query, fragment, or default port."
      case .destinations:
        return
          "Destinations must contain 1 to 5 items with unique non-empty IDs, non-empty titles, and single-slash same-origin paths."
      }
    }
  }

  public let origin: URL
  public let webOrigin: WebOrigin
  public let destinations: [Destination]
  /// Extra origins the web view may visit, for example a separate sign-in host.
  /// Destinations always live on `webOrigin`. Pages on these origins can also use the bridge,
  /// so list only origins you control.
  public let allowedOrigins: [WebOrigin]

  public init(
    origin: String,
    destinations: [Destination],
    allowLoopback: Bool = false,
    allowedOrigins: [String] = []
  ) throws {
    guard let parsedOrigin = WebOrigin(origin, debug: allowLoopback) else {
      throw Invalid.origin
    }
    var extras: [WebOrigin] = []
    for raw in allowedOrigins {
      guard let extra = WebOrigin(raw, debug: allowLoopback) else { throw Invalid.origin }
      if extra != parsedOrigin, !extras.contains(extra) { extras.append(extra) }
    }
    self.allowedOrigins = extras
    self.webOrigin = parsedOrigin
    self.origin = parsedOrigin.url
    self.destinations = destinations
    guard (1...5).contains(destinations.count),
      Set(destinations.map(\.id)).count == destinations.count,
      destinations.allSatisfy({ tab in
        !tab.id.isEmpty && !tab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && tab.path.hasPrefix("/") && !tab.path.hasPrefix("//") && !tab.path.contains("\\")
          && URL(string: tab.path, relativeTo: parsedOrigin.url).map {
            parsedOrigin.trusts($0.absoluteURL)
          } == true
      })
    else { throw Invalid.destinations }
  }

  public func permits(_ url: URL) -> Bool {
    webOrigin.trusts(url) || allowedOrigins.contains { $0.trusts(url) }
  }

  public func permits(_ origin: WebOrigin) -> Bool {
    origin == webOrigin || allowedOrigins.contains(origin)
  }

  /// The absolute URL a destination opens at.
  public func startURL(for destination: Destination) -> URL {
    URL(string: destination.path, relativeTo: origin)?.absoluteURL ?? origin
  }

  public func acceptsDestination(_ id: String) -> Bool {
    destinations.contains { $0.id == id }
  }

  public func destination(id: String) -> Destination? {
    destinations.first { $0.id == id }
  }
}
