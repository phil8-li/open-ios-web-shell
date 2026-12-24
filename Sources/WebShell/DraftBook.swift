import Foundation

/// Names one draft. Swift treats "é" and "e" plus an accent as equal, but the page and a file name do
/// not. So names and texts are compared by their bytes.
struct DraftID: Hashable, Sendable {
  let destinationID: String
  let key: String

  static func == (lhs: DraftID, rhs: DraftID) -> Bool {
    lhs.key.hasSameBytes(as: rhs.key) && lhs.destinationID.hasSameBytes(as: rhs.destinationID)
  }

  func hash(into hasher: inout Hasher) {
    for var part in [destinationID, key] {
      part.withUTF8 {
        hasher.combine($0.count)
        hasher.combine(bytes: UnsafeRawBufferPointer($0))
      }
    }
  }
}

extension DraftRecord {
  var id: DraftID { DraftID(destinationID: destinationID, key: key) }

  func with(revision: Int) -> DraftRecord {
    DraftRecord(
      destinationID: destinationID, key: key, text: text, revision: revision, savedAt: savedAt)
  }
}

extension String {
  func hasSameBytes(as other: String) -> Bool {
    var lhs = self
    var rhs = other
    return lhs.withUTF8 { a in
      rhs.withUTF8 { b in
        a.count == b.count && (a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0)
      }
    }
  }
}

extension Date {
  /// Draft files keep milliseconds. A record in memory has the same precision, so it is equal to
  /// the record that a later start reads.
  var wholeMilliseconds: Date {
    Date(timeIntervalSinceReferenceDate: (timeIntervalSinceReferenceDate * 1_000).rounded() / 1_000)
  }
}

/// The drafts in memory, with a revision for each. It decides; it does not store or report.
struct DraftBook: Equatable, Sendable {
  enum Limit: String, Sendable {
    case entryBytes = "entry-bytes"
    case totalBytes = "total-bytes"
    case entries
  }

  enum SaveOutcome: Equatable, Sendable {
    case saved(DraftRecord), unchanged(DraftRecord)
    case conflict(revision: Int, current: DraftRecord?)
    case refused(revision: Int, limit: Limit, size: Int, max: Int)
  }

  /// How many revision numbers of removed drafts are remembered one by one.
  static let maxRemoved = 1_000
  /// What `restore` accepts. A page reads a revision as a JavaScript number, which is exact up to 2^53.
  private static let revisions = 1..<(1 << 52)
  /// `restore` moves a higher number down to this one. The rest is room for the saves until the next
  /// start: one each microsecond would need 71 years to use it. So `save` never makes a number that
  /// the page or the next start refuses.
  private static let highestAtStart = 1 << 51

  let limits: DraftLimits
  private var entries: [DraftID: DraftRecord] = [:]
  private var removed: [DraftID: Int] = [:]
  /// Drafts that a storage holds and that did not fit, with their numbers at that time.
  private var unread: [DraftID: Int] = [:]
  /// The revision of a draft that has no number here. It never goes down.
  private var floor = 0
  private(set) var totalBytes = 0

  init(limits: DraftLimits) { self.limits = limits }

  var count: Int { entries.count }

  /// Newest first.
  var records: [DraftRecord] { entries.values.sorted(by: Self.isNewer) }

  func record(destinationID: String, key: String) -> DraftRecord? {
    entries[DraftID(destinationID: destinationID, key: key)]
  }

  /// The number that the next page save must name as its base.
  func revision(destinationID: String, key: String) -> Int {
    revision(DraftID(destinationID: destinationID, key: key))
  }

  private func revision(_ id: DraftID) -> Int { entries[id]?.revision ?? removed[id] ?? floor }

  /// This draft is here, or it was removed and its own number is still remembered.
  func isKnown(destinationID: String, key: String) -> Bool {
    let id = DraftID(destinationID: destinationID, key: key)
    return entries[id] != nil || removed[id] != nil
  }

  /// The storage has a text for this draft that `restore` refused.
  func isUnread(_ id: DraftID) -> Bool { unread[id] != nil }

  /// A page cannot know the number of such a draft, because it could not load it. So it saves its first
  /// text with 0, also after a remove. Later it knows a number, and that one must be right.
  func acceptsUnknownBase(_ base: Int, for id: DraftID) -> Bool {
    entries[id] == nil && isUnread(id) && (base == 0 || unread[id] == revision(id))
  }

  /// The host app replaced or removed it, so its text in the storage may go.
  mutating func forgetUnread(_ id: DraftID) { unread[id] = nil }

  /// `base` is the revision that the writer saw last. `nil` is the host app's own save, which always
  /// replaces what is stored. Nothing changes unless the outcome is `saved`.
  mutating func save(
    _ text: String, destinationID: String, key: String, base: Int?, now: Date
  ) -> SaveOutcome {
    let id = DraftID(destinationID: destinationID, key: key)
    let current = entries[id]
    let revision = revision(id)
    if let current, current.text.hasSameBytes(as: text) { return .unchanged(current) }
    if let base, base != revision { return .conflict(revision: revision, current: current) }

    let size = text.utf8.count
    let total = totalBytes - (current?.text.utf8.count ?? 0) + size
    if size > limits.entryBytes {
      return .refused(revision: revision, limit: .entryBytes, size: size, max: limits.entryBytes)
    }
    if total > limits.totalBytes {
      return .refused(revision: revision, limit: .totalBytes, size: total, max: limits.totalBytes)
    }
    if current == nil, entries.count >= limits.entries {
      return .refused(
        revision: revision, limit: .entries, size: entries.count + 1, max: limits.entries)
    }
    let record = DraftRecord(
      destinationID: destinationID, key: key, text: text, revision: revision + 1,
      savedAt: now.wholeMilliseconds)
    entries[id] = record
    removed[id] = nil
    totalBytes = total
    return .saved(record)
  }

  /// Returns the revision after the remove, the right base for the next save. A draft that never
  /// existed keeps its number.
  @discardableResult
  mutating func remove(destinationID: String, key: String) -> Int {
    let id = DraftID(destinationID: destinationID, key: key)
    guard let number = entries[id]?.revision ?? removed[id] else { return floor }
    totalBytes -= entries[id]?.text.utf8.count ?? 0
    entries[id] = nil
    // `floor` can be higher than the number of a draft that did not change for a long time.
    retire(id, at: max(number + 1, floor))
    return revision(id)
  }

  /// Every number that any draft had is now in the past.
  mutating func removeAll() {
    let newest = max(entries.values.map(\.revision).max() ?? 0, removed.values.max() ?? 0)
    if newest > 0 { floor = max(floor, newest + 1) }
    entries = [:]
    removed = [:]
    unread = [:]
    totalBytes = 0
  }

  /// Takes over what a storage held, newest first, inside the limits. What the host saved or removed
  /// before this call wins. `gone` names what it removed: this book did not know those drafts yet, and
  /// their numbers stay used. The caller deletes the `expired` records from the storage; the refused
  /// ones stay there.
  mutating func restore(
    _ records: [DraftRecord], now: Date, expiresAfter: TimeInterval?, removed gone: Set<DraftID> = []
  ) -> (kept: Int, expired: [DraftRecord], refused: Int) {
    let own = Set(entries.keys).union(removed.keys)
    var seen = Set<DraftID>()
    var kept = 0
    var refused = 0
    var expired: [DraftRecord] = []
    for stored in records.sorted(by: Self.isNewer) {
      let record = stored.with(revision: min(stored.revision, Self.highestAtStart))
      let id = record.id
      guard Self.revisions.contains(stored.revision) else {
        refused += 1
        if entries[id] == nil, !gone.contains(id) { unread[id] = revision(id) }
        continue
      }
      guard seen.insert(id).inserted else {
        refused += 1
        continue
      }
      let size = record.text.utf8.count
      if gone.contains(id) {
        retire(id, at: max(revision(id), record.revision + 1))
      } else if own.contains(id) {
        raise(id, above: record.revision)
      } else if let expiresAfter, now.timeIntervalSince(record.savedAt) > expiresAfter {
        expired.append(record)
        retire(id, at: record.revision + 1)
      } else if size > limits.entryBytes || totalBytes + size > limits.totalBytes
        || entries.count >= limits.entries
      {
        refused += 1
        retire(id, at: record.revision)
        unread[id] = revision(id)
      } else {
        entries[id] = record
        unread[id] = nil
        totalBytes += size
        kept += 1
      }
    }
    return (kept, expired, refused)
  }

  private mutating func raise(_ id: DraftID, above revision: Int) {
    if let entry = entries[id] {
      guard entry.revision <= revision else { return }
      entries[id] = entry.with(revision: revision + 1)
    } else if let number = removed[id] {
      removed[id] = max(number, revision + 1)
    }
  }

  /// Remembers the number of a draft that is not here any more. When the list is full, the smallest
  /// number goes into `floor`, so a late save with an old base is still a conflict.
  private mutating func retire(_ id: DraftID, at revision: Int) {
    removed[id] = revision
    guard removed.count > Self.maxRemoved,
      let smallest = removed.min(by: { $0.value < $1.value })
    else { return }
    removed[smallest.key] = nil
    floor = max(floor, smallest.value)
  }

  private static func isNewer(_ lhs: DraftRecord, _ rhs: DraftRecord) -> Bool {
    if lhs.savedAt != rhs.savedAt { return lhs.savedAt > rhs.savedAt }
    if lhs.revision != rhs.revision { return lhs.revision > rhs.revision }
    return (lhs.destinationID, lhs.key) < (rhs.destinationID, rhs.key)
  }
}
