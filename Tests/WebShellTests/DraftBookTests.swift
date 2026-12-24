import Foundation
@testable import WebShell
import XCTest

final class DraftBookTests: XCTestCase {
  private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

  private func saved(_ outcome: DraftBook.SaveOutcome) -> DraftRecord? {
    if case .saved(let record) = outcome { return record }
    return nil
  }

  private func record(
    _ key: String, _ text: String, revision: Int = 1, age: TimeInterval = 0
  ) -> DraftRecord {
    DraftRecord(
      destinationID: "notes", key: key, text: text, revision: revision,
      savedAt: start.addingTimeInterval(-age))
  }

  // Audit finding 08: a late save of older text replaced newer text, and two documents of one tab
  // shared one slot.
  func test08LateSaveIsAConflictAndEachDocumentHasItsOwnDraft() {
    var book = DraftBook(limits: DraftLimits())
    XCTAssertEqual(
      saved(book.save("new", destinationID: "notes", key: "a", base: 0, now: start))?.revision, 1)
    let before = book
    XCTAssertEqual(
      book.save("old", destinationID: "notes", key: "a", base: 0, now: start),
      .conflict(revision: 1, current: record("a", "new")))
    XCTAssertEqual(book, before)
    XCTAssertNotNil(saved(book.save("other", destinationID: "notes", key: "b", base: 0, now: start)))
    XCTAssertEqual(book.record(destinationID: "notes", key: "a")?.text, "new")
    // The host's own save has no base and wins.
    XCTAssertEqual(
      saved(book.save("host", destinationID: "notes", key: "a", base: nil, now: start))?.revision, 2)
  }

  func testEachLimitRefusesAndChangesNothing() {
    var book = DraftBook(limits: DraftLimits(entryBytes: 10, totalBytes: 25, entries: 5))
    XCTAssertEqual(
      book.save("草草草草", destinationID: "notes", key: "a", base: 0, now: start),
      .refused(revision: 0, limit: .entryBytes, size: 12, max: 10))
    for key in ["a", "b"] {
      _ = book.save("0123456789", destinationID: "notes", key: key, base: 0, now: start)
    }
    XCTAssertEqual(book.totalBytes, 20)
    var before = book
    XCTAssertEqual(
      book.save("012345", destinationID: "notes", key: "c", base: 0, now: start),
      .refused(revision: 0, limit: .totalBytes, size: 26, max: 25))
    // A replacement counts the difference only.
    XCTAssertNotNil(saved(book.save("9876543210", destinationID: "notes", key: "a", base: 1, now: start)))
    XCTAssertEqual(book.totalBytes, 20)
    for key in ["c", "d", "e"] {
      XCTAssertNotNil(saved(book.save("x", destinationID: "notes", key: key, base: 0, now: start)))
    }
    before = book
    XCTAssertEqual(
      book.save("x", destinationID: "notes", key: "f", base: 0, now: start),
      .refused(revision: 0, limit: .entries, size: 6, max: 5))
    XCTAssertEqual(book, before)
  }

  func testEmptyTextIsADraft() {
    var book = DraftBook(limits: DraftLimits())
    XCTAssertEqual(saved(book.save("", destinationID: "notes", key: "", base: 0, now: start))?.text, "")
    XCTAssertEqual(book.record(destinationID: "notes", key: "")?.revision, 1)
  }

  func testTextsAndKeysThatOnlyLookEqualAreDifferent() {
    let composed = "caf\u{E9}"
    let combining = "cafe\u{301}"
    XCTAssertEqual(composed, combining)  // This is why the book compares bytes.
    var book = DraftBook(limits: DraftLimits())
    _ = book.save(composed, destinationID: "notes", key: composed, base: 0, now: start)
    XCTAssertEqual(book.revision(destinationID: "notes", key: combining), 0)
    let other = saved(book.save(combining, destinationID: "notes", key: composed, base: 1, now: start))
    XCTAssertEqual(other?.revision, 2)
    XCTAssertEqual(other.map { Array($0.text.utf8) }, Array(combining.utf8))
    XCTAssertNotNil(saved(book.save("x", destinationID: "notes", key: combining, base: 0, now: start)))
    XCTAssertEqual(book.count, 2)
  }

  func testALateSaveCannotBringARemovedDraftBack() {
    var book = DraftBook(limits: DraftLimits())
    _ = book.save("text", destinationID: "notes", key: "a", base: 0, now: start)
    XCTAssertEqual(book.remove(destinationID: "notes", key: "a"), 2)
    XCTAssertEqual(
      book.save("text!", destinationID: "notes", key: "a", base: 1, now: start),
      .conflict(revision: 2, current: nil))
    XCTAssertEqual(book.remove(destinationID: "notes", key: "a"), 3)
    XCTAssertEqual(book.remove(destinationID: "notes", key: "never"), 0)
    XCTAssertEqual(book.totalBytes, 0)

    // The same after thousands of other removed drafts, when the number itself is forgotten.
    for i in 0..<3_000 {
      let key = "k\(i)"
      _ = book.save("x", destinationID: "notes", key: key, base: nil, now: start)
      let old = book.revision(destinationID: "notes", key: key)
      XCTAssertGreaterThan(book.remove(destinationID: "notes", key: key), old)
    }
    for i in 0..<3_000 {
      // The first save of each draft had base 0 and gave revision 1. Both are old now.
      for base in [0, 1] {
        guard case .conflict(2..., nil) = book.save(
          "late", destinationID: "notes", key: "k\(i)", base: base, now: start)
        else { return XCTFail("k\(i) came back with base \(base)") }
      }
    }
    XCTAssertEqual(book.count, 0)
  }

  /// A draft that did not change for a long time has a low number. By then the numbers of other
  /// removed drafts are higher and forgotten.
  func testTheNumberOfARemoveIsTheBaseOfTheNextSave() {
    var book = DraftBook(limits: DraftLimits())
    _ = book.save("old", destinationID: "notes", key: "a", base: 0, now: start)
    for i in 0..<(DraftBook.maxRemoved + 5) {
      for text in ["1", "2", "3", "4", "5"] {
        _ = book.save(text, destinationID: "notes", key: "k\(i)", base: nil, now: start)
      }
      book.remove(destinationID: "notes", key: "k\(i)")
    }
    let number = book.remove(destinationID: "notes", key: "a")
    XCTAssertEqual(number, book.revision(destinationID: "notes", key: "a"))
    XCTAssertEqual(
      saved(book.save("next", destinationID: "notes", key: "a", base: number, now: start))?.revision,
      number + 1)
  }

  /// More names than remembered numbers, so numbers are forgotten all the time.
  func testRandomOperationsWithForgottenNumbers() {
    var random = Seeded(20_261_223)
    var book = DraftBook(limits: DraftLimits(entryBytes: 64, totalBytes: 4_096, entries: 50))
    var newest: [String: Int] = [:]
    var here: [String] = []
    var forgotten = 0
    for step in 0..<25_000 {
      let roll = random.below(100)
      let isRemove = here.count > 40 || (roll < 40 && !here.isEmpty)
      let key = isRemove ? here[random.below(here.count)] : "k\(random.below(1_500))"
      let old = newest[key] ?? 0
      let revision = book.revision(destinationID: "notes", key: key)
      XCTAssertGreaterThanOrEqual(revision, old)
      if old > 0, !book.isKnown(destinationID: "notes", key: key) { forgotten += 1 }
      if isRemove {
        let number = book.remove(destinationID: "notes", key: key)
        XCTAssertEqual(number, book.revision(destinationID: "notes", key: key))
        XCTAssertGreaterThan(number, old)
        newest[key] = number
        here.removeAll { $0 == key }
      } else {
        let record = saved(
          book.save(
            "\(step)", destinationID: "notes", key: key, base: roll < 80 ? revision : nil, now: start))
        XCTAssertGreaterThan(record?.revision ?? 0, old)
        newest[key] = record?.revision
        if !here.contains(key) { here.append(key) }
      }
      if step == 9_000 {
        book.removeAll()
        here = []
      }
      // One draft that changes rarely, so its number falls behind the forgotten ones.
      if step % 6_000 == 0 {
        let number = book.remove(destinationID: "notes", key: "rare")
        XCTAssertEqual(number, book.revision(destinationID: "notes", key: "rare"), "step \(step)")
        XCTAssertNotNil(
          saved(book.save("\(step)", destinationID: "notes", key: "rare", base: number, now: start)))
      }
    }
    XCTAssertGreaterThan(forgotten, 1_000)
  }

  func testRemoveAllLeavesNoNumberThatAnOldPageCouldUse() {
    var book = DraftBook(limits: DraftLimits())
    for text in ["1", "2", "3"] {
      _ = book.save(text, destinationID: "notes", key: "a", base: nil, now: start)
    }
    book.removeAll()
    for base in 0...3 {
      guard case .conflict(4, nil) = book.save(
        "late", destinationID: "notes", key: "a", base: base, now: start)
      else { return XCTFail("base \(base) was accepted") }
    }
    XCTAssertEqual(
      saved(book.save("next", destinationID: "notes", key: "a", base: 4, now: start))?.revision, 5)
    var empty = DraftBook(limits: DraftLimits())
    empty.removeAll()
    XCTAssertEqual(empty.revision(destinationID: "notes", key: "a"), 0)
  }

  func testRestoreKeepsTheNewestInsideTheLimits() {
    var book = DraftBook(limits: DraftLimits(entryBytes: 10, totalBytes: 20, entries: 5))
    let records = [
      record("old", "0123456789", revision: 7, age: 30), record("new", "0123456789", age: 10),
      record("mid", "01234567", age: 20), record("tiny", "1", age: 40),
      record("huge", "0123456789+", age: 0), record("bad", "x", revision: 0),
      record("far", "x", revision: .max), record("new", "twice", age: 50),
    ]
    let result = book.restore(records, now: start, expiresAfter: nil)
    XCTAssertEqual(result.kept, 3)
    XCTAssertEqual(result.refused, 5)
    XCTAssertTrue(result.expired.isEmpty)
    XCTAssertEqual(book.records.map(\.key), ["new", "mid", "tiny"])
    XCTAssertEqual(book.totalBytes, 19)
    // The file of "old" is unread. A page that did not load it cannot write over it by accident.
    guard case .conflict(7, nil) = book.save(
      "x", destinationID: "notes", key: "old", base: 0, now: start)
    else { return XCTFail("written over an unread draft") }
  }

  /// The next start must accept every number that a save makes.
  func testNoSaveMakesARevisionThatRestoreRefuses() {
    for highest in [1, (1 << 51) - 1, 1 << 51, (1 << 51) + 1, (1 << 52) - 1] {
      var stored = record("a", "0", revision: highest)
      // Many starts of the app, with a save in each.
      for round in 1...5 {
        var book = DraftBook(limits: DraftLimits())
        let result = book.restore([stored], now: start, expiresAfter: nil)
        XCTAssertEqual(result.kept, 1, "\(highest), start \(round)")
        XCTAssertEqual(result.refused, 0)
        let base = book.revision(destinationID: "notes", key: "a")
        guard case .saved(let saved) = book.save(
          "\(round)", destinationID: "notes", key: "a", base: base, now: start)
        else { return XCTFail("not saved") }
        XCTAssertEqual(saved.revision, base + 1)
        XCTAssertLessThan(saved.revision, 1 << 52, "JavaScript counts exactly up to 2^53")
        stored = saved
      }
    }
    // Numbers that no save makes stay in their files.
    var book = DraftBook(limits: DraftLimits())
    let strange = [record("b", "x", revision: 1 << 52), record("c", "x", revision: 0)]
    XCTAssertEqual(book.restore(strange, now: start, expiresAfter: nil).refused, 2)
    for draft in strange { XCTAssertTrue(book.isUnread(draft.id)) }
  }

  /// A page that opens later cannot know the number either. But a late save cannot bring back a text
  /// that was sent.
  func testAnUnreadDraftTakesAFirstSaveAlsoAfterARemove() {
    var book = DraftBook(limits: DraftLimits(entryBytes: 5, totalBytes: 20, entries: 5))
    let draft = record("large", "123456", revision: 5)
    _ = book.restore([draft], now: start, expiresAfter: nil)
    XCTAssertTrue(book.acceptsUnknownBase(0, for: draft.id))
    guard case .saved(let saved) = book.save(
      "sent", destinationID: "notes", key: "large", base: nil, now: start)
    else { return XCTFail("not saved") }
    XCTAssertFalse(book.acceptsUnknownBase(0, for: draft.id), "A text is there")
    book.remove(destinationID: "notes", key: "large")
    XCTAssertTrue(book.acceptsUnknownBase(0, for: draft.id))
    XCTAssertFalse(book.acceptsUnknownBase(saved.revision, for: draft.id), "A late save")
    XCTAssertFalse(book.acceptsUnknownBase(0, for: record("other", "").id))
  }

  func testRestoreRemembersWhichDraftsItCouldNotTake() {
    var book = DraftBook(limits: DraftLimits(entryBytes: 5, totalBytes: 20, entries: 5))
    let large = record("large", "123456", revision: 5).id
    _ = book.restore(
      [record("large", "123456", revision: 5), record("small", "1")], now: start, expiresAfter: nil)
    XCTAssertTrue(book.acceptsUnknownBase(3, for: large))
    XCTAssertFalse(book.isUnread(record("small", "").id))
    _ = book.save("new", destinationID: "notes", key: "large", base: nil, now: start)
    XCTAssertTrue(book.isUnread(large))
    XCTAssertFalse(book.acceptsUnknownBase(3, for: large), "The page knows the number now")
    book.remove(destinationID: "notes", key: "large")
    XCTAssertFalse(book.acceptsUnknownBase(3, for: large))
    book.forgetUnread(large)
    XCTAssertFalse(book.isUnread(large))
  }

  func testRestoreReportsExpiredDrafts() {
    var book = DraftBook(limits: DraftLimits())
    let result = book.restore(
      [record("a", "x", age: 100), record("b", "y", age: 101)], now: start, expiresAfter: 100)
    XCTAssertEqual(result.kept, 1)
    XCTAssertEqual(result.expired.map(\.key), ["b"])
    XCTAssertNil(book.record(destinationID: "notes", key: "b"))
  }

  func testWhatTheHostDidBeforeTheRestoreWins() {
    var book = DraftBook(limits: DraftLimits())
    _ = book.save("host", destinationID: "notes", key: "a", base: nil, now: start)
    _ = book.save("gone", destinationID: "notes", key: "b", base: nil, now: start)
    book.remove(destinationID: "notes", key: "b")
    _ = book.restore(
      [record("a", "file", revision: 9), record("b", "file", revision: 9)], now: start,
      expiresAfter: nil)
    XCTAssertEqual(book.record(destinationID: "notes", key: "a")?.text, "host")
    XCTAssertEqual(book.revision(destinationID: "notes", key: "a"), 10)
    XCTAssertNil(book.record(destinationID: "notes", key: "b"))
    XCTAssertEqual(book.revision(destinationID: "notes", key: "b"), 10)
  }

  func testRestoreKeepsTheNumbersOfDraftsThatTheHostRemoved() {
    var book = DraftBook(limits: DraftLimits())
    let result = book.restore(
      [record("a", "file", revision: 9, age: 200), record("b", "file", revision: 9)], now: start,
      expiresAfter: 100, removed: [record("a", "").id])
    XCTAssertEqual(result.kept, 1)
    XCTAssertEqual(result.refused, 0)
    // The caller removes "a" anyway, because the host said so.
    XCTAssertTrue(result.expired.isEmpty)
    XCTAssertNil(book.record(destinationID: "notes", key: "a"))
    XCTAssertEqual(book.totalBytes, 4)
    for base in [0, 9] {
      XCTAssertEqual(
        book.save("late", destinationID: "notes", key: "a", base: base, now: start),
        .conflict(revision: 10, current: nil))
    }
  }

  /// 100,000 random operations against a plain dictionary that keeps every number it ever saw.
  func testRandomOperationsAgainstANaiveModel() {
    struct Naive {
      var texts: [String: [UInt8]] = [:]
      var newest: [String: Int] = [:]
    }
    let limits = DraftLimits(entryBytes: 24, totalBytes: 120, entries: 8)
    let texts = ["", "a", "caf\u{E9}", "cafe\u{301}", "草稿", "0123456789", "👨‍👩‍👧", String(repeating: "x", count: 24),
      String(repeating: "x", count: 25)]
    let keys = (0..<12).map { "k\($0)" } + ["\u{E9}", "e\u{301}"]
    var random = Seeded(20_261_223)
    var book = DraftBook(limits: limits)
    var naive = Naive()
    var outcomes: [String: Int] = [:]
    for step in 0..<100_000 {
      let key = keys[random.below(keys.count)]
      let name = Array(key.utf8).map { String($0) }.joined(separator: " ")
      let text = texts[random.below(texts.count)]
      let bytes = Array(text.utf8)
      let before = book
      let revision = book.revision(destinationID: "notes", key: key)
      let roll = random.below(100)
      if roll < 80 {
        // A right base, no base, or an old one.
        let base = roll < 50 ? revision : roll < 60 ? nil : random.below(max(1, revision))
        let total = naive.texts.reduce(0) { $0 + ($1.key == name ? 0 : $1.value.count) } + bytes.count
        switch book.save(text, destinationID: "notes", key: key, base: base, now: start) {
        case .saved(let record):
          outcomes["saved", default: 0] += 1
          XCTAssertGreaterThan(record.revision, naive.newest[name] ?? 0)
          XCTAssertTrue(base == nil || base == revision)
          XCTAssertTrue(bytes.count <= 24 && total <= 120)
          naive.texts[name] = bytes
          naive.newest[name] = record.revision
          XCTAssertLessThanOrEqual(naive.texts.count, 8)
        case .unchanged(let record):
          outcomes["unchanged", default: 0] += 1
          XCTAssertEqual(naive.texts[name], bytes)
          XCTAssertEqual(record.revision, revision)
          XCTAssertEqual(book, before)
        case .conflict(let number, let current):
          outcomes["conflict", default: 0] += 1
          XCTAssertNotEqual(base, revision)
          XCTAssertEqual(number, revision)
          XCTAssertEqual(current.map { Array($0.text.utf8) }, naive.texts[name])
          XCTAssertEqual(book, before)
        case .refused(_, let limit, _, _):
          outcomes["refused " + limit.rawValue, default: 0] += 1
          switch limit {
          case .entryBytes: XCTAssertGreaterThan(bytes.count, 24)
          case .totalBytes: XCTAssertGreaterThan(total, 120)
          case .entries: XCTAssertTrue(naive.texts[name] == nil && naive.texts.count == 8)
          }
          XCTAssertEqual(book, before)
        }
      } else if roll < 99 || step % 7 != 0 {
        outcomes["remove", default: 0] += 1
        let number = book.remove(destinationID: "notes", key: key)
        XCTAssertEqual(number, book.revision(destinationID: "notes", key: key))
        if let old = naive.newest[name] {
          // Only a second remove in a row may repeat a number, and only after a remove of all drafts.
          XCTAssertGreaterThanOrEqual(number, naive.texts[name] == nil ? old : old + 1)
          naive.newest[name] = number
        }
        naive.texts[name] = nil
      } else {
        outcomes["remove all", default: 0] += 1
        book.removeAll()
        naive.texts = [:]
      }
      XCTAssertEqual(book.count, naive.texts.count)
      XCTAssertEqual(book.totalBytes, naive.texts.values.reduce(0) { $0 + $1.count })
      if step % 500 == 0 {
        for record in book.records {
          let name = Array(record.key.utf8).map { String($0) }.joined(separator: " ")
          XCTAssertEqual(Array(record.text.utf8), naive.texts[name])
        }
      }
    }
    // Every branch was reached often.
    for name in ["saved", "unchanged", "conflict", "refused entry-bytes", "refused total-bytes",
      "refused entries", "remove", "remove all"]
    { XCTAssertGreaterThan(outcomes[name] ?? 0, 20, "\(name): \(outcomes)") }
  }
}
