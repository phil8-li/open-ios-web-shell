import Foundation

/// One saved text. `key` names the document inside the tab, for example `"chat-42"`. The empty
/// key is the tab's own draft, the one `saveDraft(_:for:)` writes.
public struct DraftRecord: Codable, Equatable, Sendable {
  public let destinationID: String
  public let key: String
  public let text: String
  /// 1 for the first save. Each accepted change adds one, and a number is never used twice.
  public let revision: Int
  public let savedAt: Date

  public init(destinationID: String, key: String, text: String, revision: Int, savedAt: Date) {
    self.destinationID = destinationID
    self.key = key
    self.text = text
    self.revision = revision
    self.savedAt = savedAt
  }
}

/// What a storage found when the shell started.
public struct DraftArchive: Equatable, Sendable {
  public let records: [DraftRecord]
  /// Entries that failed their checksum. The storage keeps them under another name.
  public let damaged: Int
  /// Entries that a newer version of the package wrote. The storage does not touch them.
  public let newerFormat: Int

  public init(records: [DraftRecord], damaged: Int = 0, newerFormat: Int = 0) {
    self.records = records
    self.damaged = damaged
    self.newerFormat = newerFormat
  }
}

/// Keeps drafts outside the app's memory. The host chooses the place, the account and the
/// lifetime. The shell calls `load` once, before it answers the first page.
public protocol DraftPersistence: Sendable {
  func load() async throws -> DraftArchive
  /// Returns only when the record survives the end of the app process. If it throws, the previous
  /// record of the same draft is still there.
  func save(_ record: DraftRecord) async throws
  func remove(destinationID: String, key: String) async throws
  func removeAll() async throws
}
