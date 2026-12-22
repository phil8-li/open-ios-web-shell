import WebShell
import XCTest

final class WebOriginTests: XCTestCase {
  func testExactOrigin() throws {
    let origin = try XCTUnwrap(WebOrigin("https://example.org:8443", debug: false))
    XCTAssertTrue(origin.trusts(URL(string: "https://example.org:8443/path?q=1")))
    for other in [
      "https://example.org", "https://u@example.org:8443", "https://sub.example.org:8443",
      "http://example.org:8443",
    ] {
      XCTAssertFalse(origin.trusts(URL(string: other)))
    }
    XCTAssertNil(WebOrigin("https://example.org/path", debug: false))
    XCTAssertNil(WebOrigin("https://example.org/", debug: false))
    XCTAssertNil(WebOrigin("https://example.org:443", debug: false))
    XCTAssertNil(WebOrigin("https://a..b.org", debug: false))
    XCTAssertNil(WebOrigin("http://localhost:3000", debug: false))
    XCTAssertNotNil(WebOrigin("http://localhost:3000", debug: true))
    XCTAssertNotNil(WebOrigin("http://[::1]:8080", debug: true))
    XCTAssertNil(WebOrigin("http://example.org", debug: true))
  }

  func testDefaultPortAndCaseInsensitiveTrust() throws {
    let origin = try XCTUnwrap(WebOrigin("https://example.org", debug: false))
    XCTAssertTrue(origin.trusts(URL(string: "https://example.org:443/docs")))
    XCTAssertTrue(origin.trusts(URL(string: "HTTPS://EXAMPLE.ORG/docs")))
    XCTAssertTrue(origin.trusts(URL(string: "HTTPS://EXAMPLE.ORG:443/docs")))
    XCTAssertFalse(origin.trusts(URL(string: "https://example.org:8443/docs")))
    XCTAssertFalse(origin.trusts(URL(string: "https://@example.org/docs")))
    XCTAssertFalse(origin.trusts(URL(string: "https://:@example.org/")))
    XCTAssertTrue(origin.trusts(URL(string: "https://example.org/@profile")))
    XCTAssertTrue(origin.trusts(URL(string: "https://example.org?q=@example.net")))
    XCTAssertTrue(origin.trusts(URL(string: "https://example.org#@example.net")))

    let local = try XCTUnwrap(WebOrigin("http://localhost", debug: true))
    XCTAssertTrue(local.trusts(URL(string: "http://localhost:80/test")))
    XCTAssertFalse(local.trusts(URL(string: "http://localhost:8080/test")))
  }

  func testOriginRequiresADomainNameAndAPlainAuthority() throws {
    for raw in [
      "https://intranet", "https://192.168.1.1", "https://example.1org", "https://[2001:db8::1]",
      "https://localhost",
    ] {
      XCTAssertNil(WebOrigin(raw, debug: true), raw)
    }

    let origin = try XCTUnwrap(WebOrigin("https://example.org", debug: false))
    for raw in [
      "https://example.org\\@evil.example/", "https://example.org\\.evil.example/",
      "https://evil.example\\@example.org/", "https://example.org:/", "https://example.org:",
      "https://example.org:0/", "//example.org/", "example.org",
    ] {
      // A parser may refuse some of these. Refusing and distrusting are both safe.
      XCTAssertFalse(origin.trusts(URL(string: raw)), raw)
    }
    XCTAssertFalse(origin.trusts(nil))
    XCTAssertTrue(origin.trusts(URL(string: "https://example.org/a:b@c")))
  }

  func testOriginFromSeparateParts() throws {
    XCTAssertEqual(
      WebOrigin(scheme: "HTTPS", host: "Example.org", port: 0),
      WebOrigin("https://example.org", debug: false))
    XCTAssertEqual(
      WebOrigin(scheme: "https", host: "example.org", port: 443),
      WebOrigin("https://example.org", debug: false))
    XCTAssertEqual(
      WebOrigin(scheme: "http", host: "::1", port: 8080),
      WebOrigin("http://[::1]:8080", debug: true))
    for (scheme, host, port) in [
      ("", "", 0), ("about", "blank", 0), ("http", "example.org", 80),
      ("https", "example.org", -1), ("https", "example.org", 70_000),
      ("https", "example.org/path", 0), ("https", "user@example.org", 0),
    ] {
      XCTAssertNil(WebOrigin(scheme: scheme, host: host, port: port), "\(scheme) \(host) \(port)")
    }
  }
}
