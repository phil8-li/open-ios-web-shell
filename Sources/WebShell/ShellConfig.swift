import Foundation

public struct Destination: Sendable, Decodable {
  public let id: String
  public let title: String
  public let path: String
  public init(id: String, title: String, path: String) {
    self.id = id
    self.title = title
    self.path = path
  }
}

public struct ShellConfig: Sendable {
  public enum Invalid: Error { case origin, destinations }
  public let origin: URL
  public let destinations: [Destination]

  public init(origin: String, destinations: [Destination], allowLoopback: Bool = false) throws {
    guard let url = URL(string: origin), let host = url.host, !host.isEmpty,
      let scheme = url.scheme,
      host.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil,
      !host.hasSuffix("."), !host.hasPrefix("."), !host.contains(".."),
      origin == scheme + "://" + host + (url.port.map { ":\($0)" } ?? ""),
      (1...65535).contains(url.port ?? 443)
    else { throw Invalid.origin }
    let local = host == "localhost" || host == "127.0.0.1"
    guard
      (scheme == "https" && !local && host.contains(".")
        && host.split(separator: ".").last?.first?.isLetter == true && url.port != 443)
        || (allowLoopback && local && scheme == "http" && url.port != 80)
    else { throw Invalid.origin }
    self.origin = url
    self.destinations = destinations
    guard (1...5).contains(destinations.count),
      Set(destinations.map(\.id)).count == destinations.count,
      destinations.allSatisfy({ tab in
        !tab.id.isEmpty && !tab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && tab.path.hasPrefix("/") && !tab.path.hasPrefix("//") && !tab.path.contains("\\")
          && URL(string: tab.path, relativeTo: url).map { permits($0.absoluteURL) } == true
      })
    else { throw Invalid.destinations }
  }

  public func permits(_ url: URL) -> Bool {
    url.user == nil && url.password == nil && url.scheme == origin.scheme && url.host == origin.host
      && url.port == origin.port
  }
}
