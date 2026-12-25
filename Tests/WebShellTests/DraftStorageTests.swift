import Foundation
@testable import WebShell
import XCTest

/// A storage that does what the test says.
@MainActor final class ScriptedStorage: DraftPersistence {
  enum Problem: Error, CustomStringConvertible {
    case refused(String)
    var description: String { "\(self)" }
  }
  var archive = DraftArchive(records: [])
  private(set) var held: [DraftID: DraftRecord] = [:]
  private(set) var log: [String] = []
  /// Calls that wait until the test lets them go. The name is "save a 2", "remove a", "load" or "clear".
  private var waiting: [(name: String, go: CheckedContinuation<Void, Never>)] = []
  var holds: (String) -> Bool = { _ in false }
  var fails: (String) -> Bool = { _ in false }
  var secret = ""

  private func step(_ name: String, _ work: () -> Void = {}) async throws {
    log.append(name)
    if holds(name) { await withCheckedContinuation { waiting.append((name, $0)) } }
    if fails(name) {
      log.append("failed " + name)
      throw Problem.refused(secret)
    }
    work()
    log.append("done " + name)
  }
  func release(_ name: String? = nil) {
    let ready = waiting.filter { name == nil || $0.name == name }
    waiting.removeAll { name == nil || $0.name == name }
    for item in ready { item.go.resume() }
  }
  var waitingNames: [String] { waiting.map(\.name) }

  func load() async throws -> DraftArchive {
    try await step("load")
    return archive
  }
  func save(_ record: DraftRecord) async throws {
    try await step("save \(record.key) \(record.revision)") { held[record.id] = record }
  }
  func remove(destinationID: String, key: String) async throws {
    try await step("remove \(key)") { held[DraftID(destinationID: destinationID, key: key)] = nil }
  }
  func removeAll() async throws { try await step("clear") { held = [:] } }
}

@MainActor private final class Box<Value> {
  var values: [Value] = []
}

final class DraftWriterTests: XCTestCase {
  private func record(_ key: String, _ revision: Int) -> DraftRecord {
    DraftRecord(
      destinationID: "notes", key: key, text: "text \(revision)", revision: revision, savedAt: Date())
  }

  @MainActor private func writer(
    _ storage: ScriptedStorage, _ failures: Box<DraftStorageFailure>, timeout: Double = 5
  ) -> DraftWriter {
    DraftWriter(storage: storage, timeout: timeout) { failures.values.append($0) }
  }

  @MainActor
  func testANewerSaveReplacesAWaitingOneAndARemoveWaitsItsTurn() {
    runOnMain {
      let storage = ScriptedStorage()
      let failures = Box<DraftStorageFailure>()
      let writer = self.writer(storage, failures)
      let answers = Box<String>()
      storage.holds = { $0 == "save a 1" }
      writer.save(self.record("a", 1)) { answers.values.append("1 \($0)") }
      writer.save(self.record("a", 2)) { answers.values.append("2 \($0)") }
      writer.save(self.record("a", 3)) { answers.values.append("3 \($0)") }
      XCTAssertEqual(answers.values, ["2 replaced"])
      writer.remove(self.record("a", 3).id) { answers.values.append("remove \($0)") }
      XCTAssertEqual(answers.values, ["2 replaced", "3 replaced"])
      writer.save(self.record("a", 5)) { answers.values.append("5 \($0)") }
      // Another draft does not wait for this one.
      writer.save(self.record("b", 1)) { answers.values.append("b \($0)") }
      try await until("b") { answers.values.count == 3 }
      storage.release()
      await writer.drain(seconds: 5)
      XCTAssertEqual(
        answers.values, ["2 replaced", "3 replaced", "b disk", "1 disk", "remove disk", "5 disk"])
      XCTAssertEqual(
        storage.log.filter { $0.contains(" a") },
        ["save a 1", "done save a 1", "remove a", "done remove a", "save a 5", "done save a 5"])
      XCTAssertEqual(storage.held[self.record("a", 5).id]?.revision, 5)
      XCTAssertTrue(writer.isIdle && failures.values.isEmpty)
    }
  }

  /// The answer to a save that was replaced can lead to a newer save before the call returns.
  @MainActor
  func testASaveInsideAnAnswerIsNotWrittenOver() {
    runOnMain {
      let changes: [(String, (DraftWriter) -> Void)] = [
        ("save", { $0.save(self.record("a", 3)) }), ("remove", { $0.remove(self.record("a", 3).id) }),
        ("clear", { $0.clear { _ in } }),
      ]
      for (name, change) in changes {
        let storage = ScriptedStorage()
        let writer = self.writer(storage, Box())
        storage.holds = { $0 == "save a 1" }
        writer.save(self.record("a", 1))
        writer.save(self.record("a", 2)) { outcome in
          XCTAssertEqual(outcome, .replaced, name)
          writer.save(self.record("a", 4))
        }
        change(writer)
        try await until("the save starts") { storage.waitingNames == ["save a 1"] }
        storage.release()
        await writer.drain(seconds: 5)
        XCTAssertEqual(storage.held.values.map(\.revision), [4], name)
      }
    }
  }

  @MainActor
  func testAFailedSaveIsReportedOnceAndTheNextSaveTriesAgain() {
    runOnMain {
      let storage = ScriptedStorage()
      storage.secret = "SECRET-TEXT"
      let failures = Box<DraftStorageFailure>()
      let writer = self.writer(storage, failures)
      let answers = Box<DraftWriter.Outcome>()
      storage.fails = { _ in true }
      writer.save(self.record("a", 1)) { answers.values.append($0) }
      await writer.drain(seconds: 5)
      XCTAssertEqual(answers.values, [.memory(.failed)])
      XCTAssertEqual(failures.values.map(\.operation), [.save])
      XCTAssertEqual(failures.values.first?.key, "a")
      XCTAssertFalse("\(failures.values)".contains("SECRET-TEXT"))
      storage.fails = { _ in false }
      writer.save(self.record("a", 1)) { answers.values.append($0) }
      await writer.drain(seconds: 5)
      writer.save(self.record("a", 1)) { answers.values.append($0) }
      XCTAssertEqual(answers.values, [.memory(.failed), .disk, .disk])
      XCTAssertEqual(storage.log.filter { $0 == "save a 1" }.count, 2)
      XCTAssertEqual(failures.values.count, 1)
    }
  }

  @MainActor
  func testAStuckWriteAnswersInTimeAndCountsWhenItEnds() {
    runOnMain {
      let storage = ScriptedStorage()
      let failures = Box<DraftStorageFailure>()
      let writer = self.writer(storage, failures, timeout: 0.05)
      let answers = Box<DraftWriter.Outcome>()
      storage.holds = { $0 == "save a 1" }
      writer.save(self.record("a", 1)) { answers.values.append($0) }
      let start = Date()
      await writer.drain(seconds: 0.2)
      XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.15)
      XCTAssertEqual(answers.values, [.memory(.timeout)])
      XCTAssertEqual(failures.values.count, 1)
      storage.release()
      await writer.drain(seconds: 5)
      writer.save(self.record("a", 1)) { answers.values.append($0) }
      XCTAssertEqual(answers.values, [.memory(.timeout), .disk])
      XCTAssertEqual(failures.values.count, 1)

      // A write that is late and then fails is one problem, not two.
      storage.holds = { $0 == "save b 1" }
      storage.fails = { $0 == "save b 1" }
      writer.save(self.record("b", 1)) { answers.values.append($0) }
      try await until("the time limit") { failures.values.count == 2 }
      storage.release()
      await writer.drain(seconds: 5)
      XCTAssertEqual(storage.log.last, "failed save b 1")
      XCTAssertEqual(answers.values.last, .memory(.timeout))
      XCTAssertEqual(failures.values.count, 2)
    }
  }

  @MainActor
  func testClearWaitsForRunningWritesAndHoldsLaterOnes() {
    runOnMain {
      let storage = ScriptedStorage()
      let writer = self.writer(storage, Box())
      let answers = Box<String>()
      storage.holds = { $0 == "save a 1" }
      writer.save(self.record("a", 1)) { answers.values.append("a1 \($0)") }
      writer.save(self.record("a", 2)) { answers.values.append("a2 \($0)") }
      writer.clear { if case .success = $0 { answers.values.append("clear") } }
      writer.save(self.record("b", 9)) { answers.values.append("b9 \($0)") }
      XCTAssertEqual(answers.values, ["a2 replaced"])
      try await until("the save starts") { storage.waitingNames == ["save a 1"] }
      storage.release()
      await writer.drain(seconds: 5)
      XCTAssertEqual(answers.values, ["a2 replaced", "a1 disk", "clear", "b9 disk"])
      XCTAssertEqual(storage.held.values.map(\.key), ["b"])

      storage.fails = { $0 == "clear" }
      writer.clear { if case .failure = $0 { answers.values.append("clear failed") } }
      await writer.drain(seconds: 5)
      XCTAssertEqual(answers.values.last, "clear failed")
      XCTAssertTrue(writer.isIdle)
    }
  }

  @MainActor
  func testAStorageThatHangsDoesNotCollectAnEndlessList() {
    runOnMain {
      let storage = ScriptedStorage()
      let failures = Box<DraftStorageFailure>()
      let writer = self.writer(storage, failures)
      storage.holds = { _ in true }
      for i in 0..<(DraftWriter.maxLanes + 10) { writer.save(self.record("k\(i)", 1)) }
      XCTAssertEqual(failures.values.count, 10)
      try await until("started") { storage.waitingNames.count == DraftWriter.maxLanes }
      storage.release()
      await writer.drain(seconds: 20)
      XCTAssertEqual(storage.held.count, DraftWriter.maxLanes)
    }
  }
}

final class FileDraftStorageTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      "webshell-drafts-\(UUID().uuidString)")
  }

  override func tearDown() {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try? FileManager.default.removeItem(at: folder)
  }

  private func record(_ key: String, _ text: String, revision: Int = 1) -> DraftRecord {
    DraftRecord(
      destinationID: "notes", key: key, text: text, revision: revision,
      savedAt: Date(timeIntervalSince1970: 1_800_000_000.123).wholeMilliseconds)
  }

  private var names: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
  }

  private func file(_ record: DraftRecord) -> URL {
    folder.appendingPathComponent(DraftFile.name(record.id) + ".draft")
  }

  @MainActor
  func testRoundTripWithDifficultText() {
    let folder = folder!
    runOnMain {
      let texts = [
        "", "plain", "👨‍👩‍👧 草稿", "\u{0}\u{1}\u{1F}\"\\/", "\u{2028}\u{2029}\u{85}\u{FEFF}", "\r\n\n", "e\u{301}", "\u{E9}",
        String(repeating: "\u{0}", count: 65_536), "\u{FFFD}\u{FFFF}",
      ]
      let storage = FileDraftStorage(directory: folder)
      var records = texts.enumerated().map { self.record("key \($0.offset) \($0.element.prefix(8))", $0.element) }
      records.append(self.record("\u{E9}", "composed"))
      records.append(self.record("e\u{301}", "combining"))
      for record in records { try await storage.save(record) }
      XCTAssertEqual(self.names.count, records.count)
      // A new storage, as after a new start of the app.
      let archive = try await FileDraftStorage(directory: folder).load()
      XCTAssertEqual(archive.damaged + archive.newerFormat, 0)
      XCTAssertEqual(archive.records.count, records.count)
      let loaded = Dictionary(uniqueKeysWithValues: archive.records.map { ($0.id, $0) })
      for record in records {
        XCTAssertEqual(loaded[record.id], record)
        XCTAssertEqual(loaded[record.id].map { Array($0.text.utf8) }, Array(record.text.utf8))
      }
    }
  }

  @MainActor
  func testTheDocumentedFormat() throws {
    let data = try DraftFile.encode(record("chat-42", "a/b"))
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
    XCTAssertEqual(lines.count, 2)
    let body =
      #"{"destinationID":"notes","key":"chat-42","revision":1,"savedAt":"2027-01-15T08:00:00.123Z","text":"a/b"}"#
    XCTAssertEqual(String(lines[1]), body)
    XCTAssertTrue(lines[0].hasPrefix(#"{"bytes":\#(body.utf8.count),"format":"webshell-draft","sha256":""#))
    XCTAssertTrue(lines[0].hasSuffix(#"","version":1}"#))
    // sha256("notes" + NUL + "chat-42")
    XCTAssertEqual(
      DraftFile.name(record("chat-42", "").id),
      "6e63bf8dc84de2fd11ad6e7b6a3386ec6ab0b2f52a44c6f7db9af0e54318eba3")
  }

  func testTwoDraftsNeverShareAFileName() {
    let pairs = [
      ("a", "b\0c"), ("a\0b", "c"), ("a\0b\0c", ""), ("a", "\0b\0c"), ("a\0", "b\0c"),
      ("", "3\0a\0b\0c"), ("", "\u{1}3\0a\0b\0c"), ("", "\0\u{1}3\0a\0b\0c"), ("", ""), ("\0", ""),
    ]
    let names = pairs.map { DraftFile.name(DraftID(destinationID: $0.0, key: $0.1)) }
    XCTAssertEqual(Set(names).count, pairs.count)
    // The names that every app has did not change.
    XCTAssertEqual(
      DraftFile.name(DraftID(destinationID: "a", key: "b")),
      "59b271ae1bbcb1d31d41929817f4b16fb439eb4f31520b5ad1d5ce98920a7138")
  }

  func testEveryPrefixAndEveryChangedByteIsDamaged() throws {
    let record = record("a", "some text")
    let data = try DraftFile.encode(record)
    let name = DraftFile.name(record.id)
    XCTAssertEqual(DraftFile.decode(data, name: name), .record(record))
    for length in 0..<data.count {
      XCTAssertEqual(DraftFile.decode(data.prefix(length), name: name), .damaged, "\(length) bytes")
    }
    XCTAssertEqual(DraftFile.decode(data + [0x20], name: name), .damaged)
    for index in data.indices {
      for flip in [1, 0x20, 0x80] as [UInt8] {
        var changed = data
        changed[index] ^= flip
        // Two changes are not damage: a space for a space in the header, and a higher version.
        let content = DraftFile.decode(changed, name: name)
        XCTAssertTrue(content == .damaged || content == .newer, "byte \(index)")
        if content == .newer { XCTAssertTrue(DraftFile.isNewer(changed)) }
      }
    }
    // The right content under a wrong name belongs to another draft.
    XCTAssertEqual(DraftFile.decode(data, name: DraftFile.name(self.record("b", "").id)), .damaged)
  }

  /// The longest header has 1,024 bytes. The byte after it must be the line feed.
  func testTheHeaderEndsWithALineFeed() throws {
    let record = record("a", "some text")
    let data = try DraftFile.encode(record)
    let name = DraftFile.name(record.id)
    let end = try XCTUnwrap(data.firstIndex(of: 0x0A))
    func file(_ header: Data, _ separator: UInt8, spaces: Int = 0) -> Data {
      header + Data(repeating: 0x20, count: spaces) + [separator] + data[(end + 1)...]
    }
    let header = data[..<end]
    let room = DraftFile.maxHeaderBytes - header.count
    XCTAssertEqual(DraftFile.decode(file(header, 0x0A, spaces: room), name: name), .record(record))
    for separator in [0x58, 0x20, 0x0D] as [UInt8] {
      XCTAssertEqual(DraftFile.decode(file(header, separator, spaces: room), name: name), .damaged)
    }
    XCTAssertEqual(DraftFile.decode(file(header, 0x0A, spaces: room + 1), name: name), .damaged)
    // A newer version may use other fields, and it stays a newer version with every length.
    let newer = Data(#"{"format":"webshell-draft","version":2}"#.utf8)
    XCTAssertEqual(
      DraftFile.decode(newer + Data(repeating: 0x20, count: 1_024 - newer.count) + [1], name: name), .newer)
  }

  @MainActor
  func testDamagedFilesAreSetAsideAndTheNewestSixteenStay() {
    let folder = folder!
    runOnMain {
      let storage = FileDraftStorage(directory: folder)
      for i in 0..<20 {
        let record = self.record("k\(i)", "text \(i)")
        try await storage.save(record)
        let url = self.file(record)
        try Data(try Data(contentsOf: url).dropLast()).write(to: url)
        try FileManager.default.setAttributes(
          [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(i))],
          ofItemAtPath: url.path)
      }
      try await storage.save(self.record("good", "kept"))
      let archive = try await storage.load()
      XCTAssertEqual(archive.damaged, 20)
      XCTAssertEqual(archive.records.map(\.text), ["kept"])
      let damaged = self.names.filter { $0.hasSuffix(".damaged") }
      XCTAssertEqual(damaged.count, 16)
      let oldest = DraftFile.name(self.record("k3", "").id)
      let next = DraftFile.name(self.record("k4", "").id)
      XCTAssertFalse(damaged.contains { $0.hasPrefix(oldest) })
      XCTAssertTrue(damaged.contains { $0.hasPrefix(next) })
      let again = try await storage.load()
      XCTAssertEqual(again.damaged, 0)
      XCTAssertEqual(again.records.count, 1)
    }
  }

  @MainActor
  func testNewerVersionsAndForeignFilesAreNeverTouched() {
    let folder = folder!
    runOnMain {
      let storage = FileDraftStorage(directory: folder)
      let record = self.record("a", "mine")
      try await storage.save(record)
      let newer = Data(#"{"format":"webshell-draft","version":2,"zip":true}"#.utf8) + [0x0A, 1, 2, 3]
      try newer.write(to: self.file(record))
      let foreign = ["notes.txt", "a.tmp", "x.draft", String(repeating: "a", count: 64) + ".txt"]
      for name in foreign { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
      let left = DraftFile.name(record.id) + ".OTHER-PROCESS.1.tmp"
      try Data("half".utf8).write(to: folder.appendingPathComponent(left))

      let archive = try await storage.load()
      XCTAssertEqual(archive, DraftArchive(records: [], damaged: 0, newerFormat: 1))
      XCTAssertFalse(self.names.contains(left))
      await self.expectError { try await storage.save(record) }
      await self.expectError { try await storage.remove(destinationID: "notes", key: "a") }
      try await storage.save(self.record("b", "x"))
      try await storage.removeAll()
      XCTAssertEqual(try Data(contentsOf: self.file(record)), newer)
      XCTAssertEqual(Set(self.names), Set(foreign + [self.file(record).lastPathComponent]))
    }
  }

  @MainActor
  func testNoFolderAndAReadOnlyFolder() {
    let folder = folder!
    runOnMain {
      let storage = FileDraftStorage(directory: folder.appendingPathComponent("deep/er"))
      let empty = try await storage.load()
      XCTAssertEqual(empty, DraftArchive(records: []))
      try await storage.remove(destinationID: "notes", key: "never")
      try await storage.removeAll()
      XCTAssertEqual(self.names, [])
      try await storage.save(self.record("a", "1"))
      // The host removed the folder, for example at sign-out.
      try FileManager.default.removeItem(at: folder)
      try await storage.save(self.record("a", "2", revision: 2))
      let again = try await storage.load()
      XCTAssertEqual(again.records.map(\.text), ["2"])

      let locked = folder.appendingPathComponent("deep/er")
      try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
      await self.expectError { try await storage.save(self.record("a", "3", revision: 3)) }
      await self.expectError { try await storage.remove(destinationID: "notes", key: "a") }
      let old = try await storage.load()
      XCTAssertEqual(old.records.map(\.text), ["2"])
      // A file that cannot be read is not damaged. It must not be set aside or written over.
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
      let file = locked.appendingPathComponent(DraftFile.name(self.record("a", "").id) + ".draft")
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
      await self.expectError { _ = try await storage.load() }
      XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }
  }

  @MainActor
  func testTwoStoragesOnOneFolderNeverMixAFile() {
    let folder = folder!
    runOnMain {
      let one = FileDraftStorage(directory: folder)
      let two = FileDraftStorage(directory: folder)
      try await withThrowingTaskGroup(of: Void.self) { group in
        for (letter, storage) in [("a", one), ("b", two)] {
          group.addTask {
            for i in 1...60 {
              try await storage.save(
                DraftRecord(
                  destinationID: "notes", key: "same",
                  text: String(repeating: letter, count: 1_000 + i), revision: i, savedAt: Date()))
              // `load` must not take the temporary file of the other storage away.
              let archive = try await storage.load()
              XCTAssertEqual(archive.damaged, 0)
              XCTAssertEqual(archive.records.count, 1)
            }
          }
        }
        try await group.waitForAll()
      }
      XCTAssertEqual(self.names.count, 1)
      let text = try await one.load().records.first?.text ?? ""
      XCTAssertEqual(text.count, 1_060)
      XCTAssertEqual(Set(text).count, 1)
    }
  }

  @MainActor
  func testFileModeAndBackupMark() {
    let folder = folder!
    runOnMain {
      let made = folder.appendingPathComponent("made")
      try await FileDraftStorage(directory: made).save(self.record("a", "x"))
      XCTAssertEqual(try self.isExcluded(made), true)
      let name = DraftFile.name(self.record("a", "").id) + ".draft"
      let attributes = try FileManager.default.attributesOfItem(
        atPath: made.appendingPathComponent(name).path)
      XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
      XCTAssertEqual(
        attributes[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication)

      // A folder that was there before keeps its own backup rule; the files carry the mark.
      let given = folder.appendingPathComponent("given")
      try FileManager.default.createDirectory(at: given, withIntermediateDirectories: true)
      try await FileDraftStorage(directory: given).save(self.record("a", "x"))
      XCTAssertEqual(try self.isExcluded(given), false)
      XCTAssertEqual(try self.isExcluded(given.appendingPathComponent(name)), true)
      try await FileDraftStorage(directory: given, excludedFromBackup: false).save(self.record("b", "x"))
      let other = DraftFile.name(self.record("b", "").id) + ".draft"
      XCTAssertEqual(try self.isExcluded(given.appendingPathComponent(other)), false)
    }
  }

  private func isExcluded(_ url: URL) throws -> Bool? {
    var url = url
    url.removeAllCachedResourceValues()
    return try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
  }

  @MainActor private func expectError(
    _ body: () async throws -> Void, line: UInt = #line
  ) async {
    do {
      try await body()
      XCTFail("did not throw", line: line)
    } catch {}
  }
}
