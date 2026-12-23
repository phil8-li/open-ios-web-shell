import Foundation
import WebShell
import XCTest

/// The page client runs the same file, so both sides count the same way.
final class TextMetricsTests: XCTestCase {
  private struct Example: Decodable {
    let name: String
    let text: String
    let utf8Bytes: Int
    let utf16Units: Int
    let codePoints: Int
    let graphemes: Int
  }

  func testSharedExamples() throws {
    let examples = try JSONDecoder().decode(
      [Example].self, from: Data(contentsOf: fixture("text-metrics.json")))
    XCTAssertEqual(examples.count, 14)
    for example in examples {
      let metrics = TextMetrics(example.text)
      XCTAssertEqual(metrics.utf8Bytes, example.utf8Bytes, example.name)
      XCTAssertEqual(metrics.utf16Units, example.utf16Units, example.name)
      XCTAssertEqual(metrics.codePoints, example.codePoints, example.name)
      XCTAssertEqual(metrics.graphemes, example.graphemes, example.name)
    }
  }

  func testTextFromWebKitHasTheSameSizes() {
    let native = "Hi 草 👨‍👩‍👧 é\n"
    let bridged = NSString(string: native) as String
    XCTAssertEqual(TextMetrics(bridged), TextMetrics(native))
  }
}
