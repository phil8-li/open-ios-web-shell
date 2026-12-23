/// The four sizes of one text. They differ for most languages, so say which one you mean.
/// Draft limits count `utf8Bytes`.
public struct TextMetrics: Equatable, Sendable {
  /// What the draft limits count.
  public let utf8Bytes: Int
  /// `string.length` in JavaScript, and `NSString.length`.
  public let utf16Units: Int
  /// Unicode scalar values.
  public let codePoints: Int
  /// What a reader calls a character.
  public let graphemes: Int

  public init(_ text: String) {
    utf8Bytes = text.utf8.count
    utf16Units = text.utf16.count
    codePoints = text.unicodeScalars.count
    graphemes = text.count
  }
}
