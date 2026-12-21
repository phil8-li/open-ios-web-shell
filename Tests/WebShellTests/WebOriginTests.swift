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
}
