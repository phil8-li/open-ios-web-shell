import Foundation

public struct Destination: Equatable, Hashable, Sendable, Decodable {
  public let id: String
  public let title: String
  public let path: String

  public init(id: String, title: String, path: String) {
    self.id = id
    self.title = title
    self.path = path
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

  public init(origin: String, destinations: [Destination], allowLoopback: Bool = false) throws {
    guard let parsedOrigin = WebOrigin(origin, debug: allowLoopback) else {
      throw Invalid.origin
    }
    let isLoopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(parsedOrigin.host)
    if !isLoopback {
      guard parsedOrigin.host.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil,
        parsedOrigin.host.contains("."),
        parsedOrigin.host.split(separator: ".").last?.first?.isLetter == true
      else { throw Invalid.origin }
    }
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
    webOrigin.trusts(url)
  }

  public func acceptsDestination(_ id: String) -> Bool {
    destinations.contains { $0.id == id }
  }

  public func destination(id: String) -> Destination? {
    destinations.first { $0.id == id }
  }
}
