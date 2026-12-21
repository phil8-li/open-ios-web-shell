import WebShell
import XCTest

final class PolicyTests: XCTestCase {
  let tab = Destination(id: "home", title: "Home", path: "/")
  func testNavigation() throws {
    let config = try ShellConfig(origin: "https://example.org", destinations: [tab])
    XCTAssertTrue(config.permits(URL(string: "https://example.org/read?q=2")!))
    for target in [
      "https://example.org.evil.org", "https://example.org:8443", "https://user@example.org",
      "http://example.org",
    ] {
      XCTAssertFalse(config.permits(URL(string: target)!))
    }
  }
  func testRejectUnsafeConfig() {
    for origin in [
      "http://localhost:8000", "https://127.0.0.1", "https://example.org/",
      "https://user@example.org", "https://example.org:443",
    ] {
      XCTAssertThrowsError(try ShellConfig(origin: origin, destinations: [tab]))
    }
    XCTAssertThrowsError(try ShellConfig(origin: "https://example.org", destinations: [tab, tab]))
    for path in ["//other.org", "a", "/\\other.org"] {
      XCTAssertThrowsError(
        try ShellConfig(
          origin: "https://example.org", destinations: [.init(id: "x", title: "X", path: path)]))
    }
  }
  func testDemo() throws {
    _ = try ShellConfig(origin: "http://127.0.0.1:8080", destinations: [tab], allowLoopback: true)
  }
}
