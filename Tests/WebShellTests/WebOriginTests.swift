import XCTest
import WebShell

final class WebOriginTests: XCTestCase {
    func testExactOrigin() throws {
        let origin = try XCTUnwrap(WebOrigin("https://example.org:8443", debug: false))
        XCTAssertTrue(origin.trusts(URL(string: "https://example.org:8443/path?q=1")))
        for other in ["https://example.org", "https://u@example.org:8443", "https://sub.example.org:8443", "http://example.org:8443"] {
            XCTAssertFalse(origin.trusts(URL(string: other)))
        }
        XCTAssertNil(WebOrigin("https://example.org/path", debug: false))
        XCTAssertNil(WebOrigin("http://localhost:3000", debug: false))
        XCTAssertNotNil(WebOrigin("http://localhost:3000", debug: true))
        XCTAssertNil(WebOrigin("http://example.org", debug: true))
    }
}
