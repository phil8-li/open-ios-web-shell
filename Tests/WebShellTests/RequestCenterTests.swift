import Foundation
@testable import WebShell
import XCTest

// MARK: - Helpers for the request and draft tests

/// Runs an async body on the main actor inside a plain test method.
extension XCTestCase {
  @MainActor func runOnMain(
    timeout: TimeInterval = 60, _ body: @escaping @MainActor () async throws -> Void
  ) {
    let done = expectation(description: "the test body ends")
    Task { @MainActor in
      do { try await body() } catch { XCTFail("\(error)") }
      done.fulfill()
    }
    waitForExpectations(timeout: timeout)
  }
}

struct NeverHappened: Error, CustomStringConvertible {
  let description: String
}

/// Waits for a condition, never for a fixed time.
@MainActor func until(
  _ what: String, seconds: Double = 10, _ condition: @MainActor () -> Bool
) async throws {
  let end = Date().addingTimeInterval(seconds)
  while !condition() {
    if Date() > end { throw NeverHappened(description: "never happened: \(what)") }
    try await Task.sleep(nanoseconds: 1_000_000)
  }
}

/// The page client runs the same files.
func fixture(_ name: String, from file: String = #filePath) -> URL {
  URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("fixtures/\(name)")
}

/// The same numbers on every run.
struct Seeded {
  private var state: UInt64
  init(_ seed: UInt64) { state = seed }
  mutating func below(_ bound: Int) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((state >> 33) % UInt64(bound))
  }
}

private struct PrivateProblem: Error, CustomStringConvertible {
  let description: String
}

/// Methods: "echo", "slow", "deaf", "throws", "refuses", "nothing", "huge", "nan", "notify".
private struct TestProvider: RequestProvider {
  let board: Board
  var methods = [
    "echo", "slow", "deaf", "throws", "refuses", "nothing", "huge", "nan", "notify", "echo",
    "shell.steal", "draft.steal", "",
  ]
  let backgroundMethods = ["notify"]

  @MainActor func respond(to request: ShellRequest) async throws -> any Encodable & Sendable {
    board.started.append(request)
    defer { board.ended += 1 }
    switch request.method {
    case "slow":
      try await Task.sleep(nanoseconds: 3_000_000_000)
      return "too late"
    case "deaf":
      // Ignores the cancellation and answers when the test says so.
      await withCheckedContinuation { board.deaf.append($0) }
      return "nobody waits"
    case "throws": throw PrivateProblem(description: board.secret)
    case "refuses": throw ShellRequestError(.busy, "The sheet is open. Close it first.")
    case "nothing": return String?.none
    case "huge": return String(repeating: "x", count: RequestCenter.maxMessageBytes)
    case "nan": return Double.nan
    default: return try request.decode([String: Int].self)
    }
  }
}

@MainActor private final class Board {
  var started: [ShellRequest] = []
  var ended = 0
  var deaf: [CheckedContinuation<Void, Never>] = []
  var secret = ""
  func releaseDeaf() {
    let waiting = deaf
    deaf = []
    for item in waiting { item.resume() }
  }
}

@MainActor private final class TestHost: RequestHost {
  struct Change: Equatable {
    let text: String?
    let destinationID: String
    let key: String
    let coversPage: Bool
    let epoch: String?
  }
  var connected: RequestDocument?
  var changes: [Change] = []
  /// What the host app does inside the next `draftChanged`. It runs once.
  var reaction: (@MainActor () -> Void)?
  /// What the host app does when it hears of the handshake.
  var onConnect: (@MainActor () -> Void)?
  func connect(epoch: String) -> RequestDocument? {
    if let onConnect {
      onConnect()
      return nil
    }
    return connected?.epoch == epoch ? connected : nil
  }
  func draftChanged(
    _ record: DraftRecord?, destinationID: String, key: String, coversPage: Bool, epoch: String?
  ) {
    changes.append(
      Change(
        text: record?.text, destinationID: destinationID, key: key, coversPage: coversPage,
        epoch: epoch))
    let react = reaction
    reaction = nil
    react?()
  }
}

/// One center with a page that keeps every reply.
@MainActor private final class Page {
  let host = TestHost()
  let board = Board()
  private(set) var center: RequestCenter!
  private(set) var replies: [String: [[String: Any]]] = [:]
  private(set) var replyCount = 0
  private(set) var failures: [DraftStorageFailure] = []
  private var serial = 0
  var document = Page.document()

  static func document(
    _ epoch: String = "e1", tab: String = "notes", shared: Bool = false, connected: Bool = true,
    visible: Bool = true, lifecycle: ShellLifecycleState = .active
  ) -> RequestDocument {
    RequestDocument(
      epoch: epoch, url: URL(string: "https://example.org/notes")!, destinationID: tab,
      isShared: shared, isConnected: connected, isVisible: visible, lifecycle: lifecycle)
  }

  init(
    limits: DraftLimits = DraftLimits(), storage: (any DraftPersistence)? = nil,
    drafts: Bool = true, provider: Bool = true, expiresAfter: TimeInterval? = nil,
    timing: RequestCenter.Timing = RequestCenter.Timing()
  ) throws {
    let config = try ShellConfig(
      origin: "https://example.org",
      destinations: [
        Destination(id: "home", title: "Home", path: "/"),
        Destination(id: "notes", title: "Notes", path: "/notes"),
      ])
    host.connected = document
    var options = ShellDraftOptions(storage: storage, limits: limits, expiresAfter: expiresAfter)
    options.storageFailed = { [weak self] in self?.failures.append($0) }
    center = RequestCenter(
      config: config, provider: provider ? TestProvider(board: board) : nil,
      drafts: drafts ? options : nil, host: host, timing: timing,
      now: { Date(timeIntervalSince1970: 1_798_243_200) })
  }

  func dropCenter() { center = nil }

  /// Returns the id of the request.
  @discardableResult
  func send(
    _ method: String, _ params: Any? = nil, id: String? = nil, epoch: String? = nil,
    from other: RequestDocument? = nil
  ) -> String {
    serial += 1
    let id = id ?? "c-\(serial)"
    let document = other ?? document
    var message: [String: Any] = [
      "version": 2, "epoch": epoch ?? document.epoch, "type": "request", "id": id, "method": method,
    ]
    message["params"] = params
    post(message, as: id, from: document)
    return id
  }

  func cancel(_ id: String, as name: String, from other: RequestDocument? = nil) {
    let document = other ?? document
    post(
      ["version": 2, "epoch": document.epoch, "type": "cancel", "id": id], as: name, from: document)
  }

  func post(_ message: Any, as id: String, from document: RequestDocument?) {
    center.receive(message, from: document) { reply in
      self.replies[id, default: []].append(reply)
      self.replyCount += 1
    }
  }

  func value(_ id: String) -> [String: Any]? { replies[id]?.first?["value"] as? [String: Any] }
  func code(_ id: String) -> String? {
    (replies[id]?.first?["error"] as? [String: Any])?["code"] as? String
  }
  func hasReply(_ id: String) -> Bool { replies[id] != nil }
  /// "saved 3 disk", "conflict 4 text", "refused 2 entries", "error busy".
  func summary(_ id: String) -> String {
    if let code = code(id) { return "error \(code)" }
    guard let value = value(id) else { return "no reply" }
    var parts = [value["status"] as? String ?? "ok", "\(value["revision"] ?? "-")"]
    if let stored = value["stored"] as? String { parts.append(stored) }
    if let error = value["storageError"] as? String { parts.append(error) }
    if let limit = value["limit"] as? String { parts.append(limit) }
    if let current = value["current"] {
      parts.append((current as? [String: Any])?["text"] as? String ?? "null")
    }
    return parts.joined(separator: " ")
  }
  func save(_ text: String, base: Int, key: String = "a", clean: Bool? = nil) -> String {
    var params: [String: Any] = ["key": key, "text": text, "base": base]
    params["clean"] = clean
    return send("draft.save", params)
  }
}

final class RequestCenterTests: XCTestCase {
  // MARK: - The wire

  @MainActor
  func testSharedWireCases() throws {
    let file = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture("requests.json")))
    let steps = try XCTUnwrap((file as? [String: Any])?["steps"] as? [[String: Any]])
    XCTAssertEqual(steps.count, 22)
    let page = try Page(limits: DraftLimits(entryBytes: 32))
    // The file says 2026-12-23T00:00:00Z and one method, "echo".
    let center = RequestCenter(
      config: try ShellConfig(
        origin: "https://example.org",
        destinations: [
          Destination(id: "home", title: "Home", path: "/"),
          Destination(id: "notes", title: "Notes", path: "/notes"),
        ]),
      provider: TestProvider(board: page.board, methods: ["echo"]),
      drafts: ShellDraftOptions(limits: DraftLimits(entryBytes: 32)), host: page.host,
      now: { Date(timeIntervalSince1970: 1_797_984_000) })
    runOnMain {
      for step in steps {
        let name = step["name"] as? String ?? ""
        var replies: [[String: Any]] = []
        center.receive(step["request"]!, from: page.document) { replies.append($0) }
        try await until(name) { !replies.isEmpty }
        XCTAssertEqual(replies.count, 1, name)
        XCTAssertTrue(
          Self.contains(replies[0], step["reply"]!), "\(name): \(replies[0]) is not \(step["reply"]!)")
        if replies[0]["ok"] as? Bool == false {
          let message = (replies[0]["error"] as? [String: Any])?["message"] as? String
          XCTAssertFalse((message ?? "").isEmpty, name)
        }
        // WebKit takes plain objects only.
        XCTAssertTrue(JSONSerialization.isValidJSONObject(replies[0]), name)
      }
    }
  }

  /// `actual` has every field of `expected`.
  private static func contains(_ actual: Any, _ expected: Any) -> Bool {
    if let expected = expected as? [String: Any] {
      guard let actual = actual as? [String: Any] else { return false }
      return expected.allSatisfy { key, value in actual[key].map { contains($0, value) } ?? false }
    }
    return (actual as? NSObject) == (expected as? NSObject)
  }

  @MainActor
  func testChecksRunInTheDocumentedOrder() throws {
    let page = try Page()
    let away = Page.document(connected: false, visible: false)
    let hidden = Page.document(visible: false)
    let big = String(repeating: "x", count: RequestCenter.maxMessageBytes)
    func code(_ message: Any, _ document: RequestDocument?) -> String? {
      let id = UUID().uuidString
      page.post(message, as: id, from: document)
      return page.code(id)
    }
    var message: [String: Any] = [
      "version": 1, "epoch": "old", "type": "request", "id": "", "method": "none",
      "params": ["text": big],
    ]
    for (field, bad) in [
      ("version", [1, 3, true, "2", 2.5, NSNull()] as [Any]), ("type", ["handshake", 1]),
      ("id", ["", String(repeating: "x", count: 65), 7]), ("epoch", [1]),
      ("method", ["", String(repeating: "x", count: 129), 1]),
    ] {
      for value in bad {
        var broken: [String: Any] = message
        broken.merge(["version": 2, "id": "x"]) { $1 }
        broken[field] = value
        XCTAssertEqual(code(broken, page.document), "invalid", "\(field) \(value)")
      }
    }
    XCTAssertEqual(code("text", page.document), "invalid")
    XCTAssertEqual(code([1, 2], page.document), "invalid")
    message["version"] = 2
    message["id"] = "x"
    XCTAssertEqual(code(message, away), "too-large")
    message["params"] = 5
    XCTAssertEqual(code(message, away), "stale-document")
    XCTAssertEqual(code(message, nil), "stale-document")
    message["epoch"] = "e1"
    XCTAssertEqual(code(message, away), "not-connected")
    XCTAssertEqual(code(message, hidden), "unsupported")
    message["method"] = "echo"
    XCTAssertEqual(code(message, hidden), "invalid")
    for _ in 0..<16 { page.send("deaf") }
    message["params"] = ["n": 1]
    XCTAssertEqual(code(message, hidden), "busy")
    page.center.endDocument(epoch: "e1")
    XCTAssertEqual(code(message, hidden), "inactive")
    page.center.teardown()
    XCTAssertEqual(code(message, page.document), "closed")
    page.board.releaseDeaf()
  }

  @MainActor
  func testSizeAndDepthLimits() throws {
    let page = try Page(limits: DraftLimits(entryBytes: 1_048_576, totalBytes: 16_777_216))
    // Every name and text of this message, and 8 for each number.
    let names = ["version", "epoch", "e1", "type", "request", "id", "x", "method", "draft.save",
      "params", "key", "a", "text", "base"]
    let fixed = names.reduce(16) { $0 + $1.utf8.count }
    func send(_ text: String) -> String {
      page.send("draft.save", ["key": "a", "text": text, "base": 0], id: "x")
      return "x"
    }
    let room = RequestCenter.maxMessageBytes - fixed
    // It fits the message limit, so the draft limit answers.
    XCTAssertEqual(page.summary(send(String(repeating: "x", count: room))), "refused 0 entry-bytes")
    let over = try Page()
    over.send("draft.save", ["key": "a", "text": String(repeating: "x", count: room + 1), "base": 0], id: "x")
    XCTAssertEqual(over.summary("x"), "error too-large")
    let wide = try Page()
    wide.send(
      "draft.save",
      ["key": "a", "text": NSString(string: String(repeating: "草", count: room / 3 + 1)), "base": 0], id: "x")
    XCTAssertEqual(wide.summary("x"), "error too-large")
    let empties = page.send("echo", ["list": [String](repeating: "", count: 1_200_000)])
    XCTAssertEqual(page.summary(empties), "error too-large")

    func nested(_ levels: Int) -> Any { levels == 0 ? 1 : [nested(levels - 1)] }
    // The message is level 1 and `params` is level 2.
    XCTAssertEqual(page.code(page.send("deaf", ["n": nested(31)])), "invalid")
    XCTAssertFalse(page.hasReply(page.send("deaf", ["n": nested(30)])))
    page.center.teardown()
    page.board.releaseDeaf()
  }

  @MainActor
  func testHello() throws {
    let page = try Page(limits: DraftLimits(entryBytes: 100))
    let early = Page.document(connected: false, lifecycle: .inactive)
    page.host.connected = Page.document(lifecycle: .inactive)
    let id = page.send("shell.hello", from: early)
    XCTAssertEqual(page.value(id)?["lifecycle"] as? String, "inactive")
    XCTAssertEqual(page.value(id)?["methods"] as? [String],
      ["echo", "slow", "deaf", "throws", "refuses", "nothing", "huge", "nan", "notify"])
    XCTAssertEqual((page.value(id)?["limits"] as? [String: Any])?["draftBytes"] as? Int, 100)
    page.host.connected = nil
    XCTAssertEqual(page.code(page.send("shell.hello")), "unsupported")
    XCTAssertEqual(page.code(page.send("shell.steal")), "unsupported")

    let plain = try Page(drafts: false, provider: false)
    let hello = plain.send("shell.hello")
    XCTAssertEqual(plain.value(hello)?["methods"] as? [String], [])
    XCTAssertEqual((plain.value(hello)?["limits"] as? [String: Any])?["draftBytes"] as? Int, 0)
    XCTAssertEqual(plain.code(plain.send("draft.load", ["key": ""])), "unsupported")
    XCTAssertEqual(RequestCenter.capabilities(provider: nil, drafts: nil), [])
    XCTAssertEqual(
      RequestCenter.capabilities(
        provider: TestProvider(board: Board()), drafts: ShellDraftOptions()), ["requests", "drafts"])
  }

  // MARK: - Methods of the host app

  @MainActor
  func testAnswersAndErrorsOfTheHostApp() throws {
    let page = try Page()
    page.board.secret = "SECRET-TEXT"
    runOnMain {
      let lone = NSString(characters: [0x61, 0xD800], length: 2)
      let ids = [
        "echo": page.send("echo", ["n": 1]), "text": page.send("echo", ["n": "one"]),
        "throws": page.send("throws"), "refuses": page.send("refuses", NSNull()),
        "nothing": page.send("nothing"), "huge": page.send("huge"), "nan": page.send("nan"),
        "date": page.send("echo", ["n": Date()]), "infinite": page.send("echo", ["n": Double.infinity]),
        "lone": page.send("nothing", ["text": lone]),
      ]
      try await until("all answers") { ids.values.allSatisfy(page.hasReply) }
      XCTAssertEqual(page.value(ids["echo"]!)?["n"] as? Int, 1)
      XCTAssertEqual(page.code(ids["text"]!), "invalid")
      XCTAssertEqual(page.code(ids["throws"]!), "failed")
      XCTAssertEqual(page.code(ids["refuses"]!), "busy")
      XCTAssertTrue(page.replies[ids["nothing"]!]?.first?["value"] is NSNull)
      XCTAssertEqual(page.code(ids["huge"]!), "too-large")
      XCTAssertEqual(page.code(ids["nan"]!), "failed")
      XCTAssertEqual(page.code(ids["date"]!), "invalid")
      XCTAssertEqual(page.code(ids["infinite"]!), "invalid")
      XCTAssertFalse("\(page.replies)".contains("SECRET-TEXT"))
      let asked = page.board.started.first { $0.id == ids["lone"] }
      XCTAssertEqual(asked.map { String(decoding: $0.params, as: UTF8.self) }, "{\"text\":\"a\u{FFFD}\"}")
      XCTAssertEqual(page.board.started.first { $0.id == ids["throws"] }?.params, Data("{}".utf8))
      XCTAssertEqual(page.board.started.first?.destinationID, "notes")
    }
  }

  @MainActor
  func testHiddenPagesAndInactiveAppsOnlyCallBackgroundMethods() throws {
    let page = try Page()
    runOnMain {
      for document in [
        Page.document(visible: false), Page.document(lifecycle: .inactive),
        Page.document(visible: false, lifecycle: .background),
      ] {
        page.document = document
        XCTAssertEqual(page.code(page.send("echo", ["n": 1])), "inactive")
        let allowed = page.send("notify", ["n": 2])
        // A draft can always be saved.
        let draft = page.save("text", base: 0, key: UUID().uuidString)
        try await until("the background method") { page.hasReply(allowed) }
        XCTAssertEqual(page.value(allowed)?["n"] as? Int, 2)
        XCTAssertEqual(page.summary(draft), "saved 1 memory")
      }
    }
  }

  @MainActor
  func testCancelAnswersAtOnceAndTheLateResultIsDropped() throws {
    let page = try Page()
    runOnMain {
      let deaf = page.send("deaf", id: "same")
      try await until("the call starts") { page.board.deaf.count == 1 }
      page.cancel("same", as: "cancel")
      XCTAssertEqual(page.code(deaf), "cancelled")
      XCTAssertEqual(page.value("cancel")?["cancelled"] as? Bool, true)
      page.cancel("same", as: "again")
      XCTAssertEqual(page.value("again")?["cancelled"] as? Bool, false)

      // The id is free. The late result of the first call must not answer the second one.
      page.send("deaf", id: "same")
      page.board.releaseDeaf()
      try await until("the first call ends") { page.board.ended == 1 }
      XCTAssertEqual(page.replies["same"]?.count, 1)
      try await until("the second call starts") { page.board.deaf.count == 1 }
      page.board.releaseDeaf()
      try await until("the second answer") { page.replies["same"]?.count == 2 }
      XCTAssertEqual(page.replies["same"]?.last?["value"] as? String, "nobody waits")

      // A request that is cancelled before its task runs never reaches the host app.
      let started = page.board.started.count
      page.send("echo", ["n": 1], id: "quick")
      page.cancel("quick", as: "cancel quick")
      XCTAssertEqual(page.code("quick"), "cancelled")
      let next = page.send("echo", ["n": 1])
      try await until("the next answer") { page.hasReply(next) }
      XCTAssertEqual(page.board.started.count, started + 1)
    }
  }

  @MainActor
  func testOpenRequestsAreLimitedForEachDocument() throws {
    let page = try Page()
    let other = Page.document("e2")
    runOnMain {
      for _ in 0..<16 { page.send("deaf") }
      XCTAssertEqual(page.code(page.send("echo", ["n": 1])), "busy")
      XCTAssertEqual(page.code(page.save("text", base: 0)), "busy")
      let free = page.send("echo", ["n": 1], from: other)
      try await until("the other document") { page.hasReply(free) }
      XCTAssertEqual(page.value(free)?["n"] as? Int, 1)
      page.send("deaf", id: "twice", from: other)
      page.post(
        ["version": 2, "epoch": "e2", "type": "request", "id": "twice", "method": "echo"], as: "second",
        from: other)
      XCTAssertEqual(page.code("second"), "invalid")
      XCTAssertFalse(page.hasReply("twice"))

      // Calls that ignore the cancellation are limited too.
      page.center.endDocument(epoch: "e1")
      page.center.endDocument(epoch: "e2")
      for round in 2...4 {
        for _ in 0..<16 { page.send("deaf") }
        try await until("the calls start") { page.board.deaf.count == 16 * round }
        page.center.endDocument(epoch: "e1")
      }
      XCTAssertEqual(page.code(page.send("echo", ["n": 1])), "busy")
      page.board.releaseDeaf()
      try await until("the calls end") { page.board.ended == page.board.started.count }
      let again = page.send("echo", ["n": 1])
      try await until("room again") { page.hasReply(again) }
      XCTAssertEqual(page.value(again)?["n"] as? Int, 1)
    }
  }

  @MainActor
  func testTheEndOfADocumentAndOfTheShell() throws {
    let storage = ScriptedStorage()
    storage.holds = { $0.hasPrefix("save") }
    let page = try Page(storage: storage)
    runOnMain {
      let slow = page.send("slow")
      let draft = page.save("last words", base: 0)
      let other = page.send("slow", from: Page.document("e2"))
      try await until("the save starts") { storage.waitingNames == ["save a 1"] }
      page.center.endDocument(epoch: "e1")
      XCTAssertEqual(page.code(slow), "cancelled")
      XCTAssertFalse(page.hasReply(draft))
      XCTAssertFalse(page.hasReply(other))
      page.cancel(draft, as: "cancel a draft")
      XCTAssertEqual(page.value("cancel a draft")?["cancelled"] as? Bool, false)
      storage.release()
      try await until("the true answer") { page.hasReply(draft) }
      XCTAssertEqual(page.summary(draft), "saved 1 disk")

      let late = page.save("more", base: 1)
      try await until("the next save starts") { storage.waitingNames == ["save a 2"] }
      page.center.teardown()
      XCTAssertEqual(page.code(other), "closed")
      XCTAssertEqual(page.code(late), "closed")
      XCTAssertEqual(page.center.records, [])
      XCTAssertNil(page.center.draft(destinationID: "notes", key: "a"))
      XCTAssertEqual(
        page.center.saveFromHost("x", destinationID: "notes", key: "").failure, .tornDown)
      // The write that started goes on.
      storage.release()
      await page.center.drain(seconds: 5)
      XCTAssertEqual(storage.held.values.map(\.text), ["more"])
      XCTAssertEqual(page.replyCount, 5)
    }
  }

  @MainActor
  func testARequestOfACenterThatIsGoneHearsFailed() throws {
    let page = try Page()
    runOnMain {
      let id = page.send("deaf")
      try await until("the call starts") { page.board.deaf.count == 1 }
      page.dropCenter()
      try await until("an answer") { page.hasReply(id) }
      XCTAssertEqual(page.code(id), "failed")
      page.board.releaseDeaf()
      try await until("the call ends") { page.board.ended == 1 }
      XCTAssertEqual(page.replies[id]?.count, 1)
    }
  }

  // MARK: - Drafts

  // Audit finding 07: a page had no way to save a draft or to get it back.
  @MainActor
  func test07APageSavesLoadsAndRemovesItsDraft() throws {
    let page = try Page()
    XCTAssertEqual(page.summary(page.save("typed", base: 0, clean: true)), "saved 1 memory")
    // The page came back with a new document.
    page.document = Page.document("e2")
    let loaded = page.value(page.send("draft.load", ["key": "a"]))
    XCTAssertEqual(loaded?["text"] as? String, "typed")
    XCTAssertEqual(loaded?["savedAt"] as? String, "2026-12-26T00:00:00Z")
    XCTAssertEqual(page.summary(page.send("draft.remove", ["key": "a", "clean": true])), "ok 2")
    XCTAssertEqual(
      page.host.changes,
      [
        .init(text: "typed", destinationID: "notes", key: "a", coversPage: true, epoch: "e1"),
        .init(text: nil, destinationID: "notes", key: "a", coversPage: true, epoch: "e2"),
      ])
  }

  // Audit finding 08: a late save of older text replaced newer text and said "saved".
  @MainActor
  func test08ALateSaveIsAConflict() throws {
    let page = try Page()
    XCTAssertEqual(page.summary(page.save("new", base: 0)), "saved 1 memory")
    XCTAssertEqual(page.summary(page.save("old", base: 0)), "conflict 1 new")
    XCTAssertEqual(page.host.changes.count, 1)
    XCTAssertEqual(page.center.draft(destinationID: "notes", key: "a")?.text, "new")
  }

  @MainActor
  func testTheSameTextAgainStillTellsTheHostThatItCoversThePage() throws {
    let page = try Page()
    _ = page.save("text", base: 0)
    XCTAssertEqual(page.summary(page.save("text", base: 1, clean: true)), "saved 1 memory")
    XCTAssertEqual(page.host.changes.map(\.coversPage), [false, true])
  }

  @MainActor
  func testDraftParameters() throws {
    let page = try Page()
    let bad: [(String, [String: Any])] = [
      ("draft.load", [:]), ("draft.load", ["key": 1]),
      ("draft.load", ["key": String(repeating: "k", count: 257)]),
      ("draft.load", ["key": "a", "tab": "home"]), ("draft.load", ["key": "a", "tab": 1]),
      ("draft.save", ["key": "a", "base": 0]), ("draft.save", ["key": "a", "text": 1, "base": 0]),
      ("draft.save", ["key": "a", "text": "x", "base": -1]),
      ("draft.save", ["key": "a", "text": "x", "base": 0.5]),
      ("draft.save", ["key": "a", "text": "x", "base": true]),
      ("draft.save", ["key": "a", "text": "x", "base": "0"]),
      ("draft.save", ["key": "a", "text": "x", "base": 0, "clean": 1]),
      ("draft.remove", ["key": "a", "clean": "yes"]),
    ]
    for (method, params) in bad {
      XCTAssertEqual(page.code(page.send(method, params)), "invalid", "\(method) \(params)")
    }
    let good = page.send(
      "draft.save", ["key": String(repeating: "k", count: 256), "tab": NSNull(), "text": "x", "base": 0.0])
    XCTAssertEqual(page.summary(good), "saved 1 memory")

    let shared = Page.document(tab: "home", shared: true)
    let other = page.send("draft.save", ["key": "", "tab": "notes", "text": "x", "base": 0], from: shared)
    XCTAssertEqual(page.summary(other), "saved 1 memory")
    XCTAssertEqual(page.center.draft(destinationID: "notes", key: "")?.text, "x")
    let unknown = page.send("draft.load", ["key": "", "tab": "nowhere"], from: shared)
    XCTAssertEqual(page.code(unknown), "invalid")
    // Half of a surrogate pair, as WebKit sends it.
    let lone = NSString(characters: [0x61, 0xD800], length: 2)
    page.send("draft.save", ["key": "lone", "text": lone, "base": 0])
    XCTAssertEqual(page.center.draft(destinationID: "notes", key: "lone")?.text, "a\u{FFFD}")
  }

  @MainActor
  func testTheDraftApiOfTheHostApp() throws {
    let page = try Page(limits: DraftLimits(entryBytes: 10))
    XCTAssertEqual(
      page.center.saveFromHost("text", destinationID: "home", key: ""),
      ShellDraftSaveResult(saved: true, byteCount: 4, maxEntryBytes: 10))
    XCTAssertEqual(
      page.center.saveFromHost("0123456789+", destinationID: "home", key: ""),
      ShellDraftSaveResult(
        saved: false, failure: .oversize, byteCount: 11, maxEntryBytes: 10, preservedPreviousDraft: true))
    XCTAssertEqual(
      page.center.saveFromHost("x", destinationID: "", key: "").failure, .emptyDestination)
    XCTAssertEqual(
      page.center.saveFromHost("x", destinationID: "nowhere", key: "").failure, .unknownDestination)
    XCTAssertEqual(page.center.draft(destinationID: "home", key: "")?.text, "text")
    XCTAssertEqual(page.center.records.count, 1)
    page.center.removeFromHost(destinationID: "home", key: "")
    XCTAssertEqual(page.center.records, [])
    XCTAssertEqual(page.host.changes.map(\.text), ["text", nil])
    XCTAssertTrue(page.host.changes.allSatisfy { $0.epoch == nil && !$0.coversPage })
  }

  @MainActor
  func testSavedOnDiskAndTheProblemsOfAStorage() throws {
    let storage = ScriptedStorage()
    let page = try Page(storage: storage, timing: .init(load: 2, write: 0.05))
    runOnMain {
      let first = page.save("one", base: 0)
      try await until("disk") { page.hasReply(first) }
      XCTAssertEqual(page.summary(first), "saved 1 disk")

      storage.fails = { _ in true }
      let second = page.save("two", base: 1)
      try await until("failed") { page.hasReply(second) }
      XCTAssertEqual(page.summary(second), "saved 2 memory failed")
      XCTAssertEqual(page.failures.map(\.operation), [.save])
      storage.fails = { _ in false }
      storage.holds = { $0 == "save a 2" }
      let third = page.save("two", base: 2)
      try await until("timeout") { page.hasReply(third) }
      XCTAssertEqual(page.summary(third), "saved 2 memory timeout")
      try await until("the save starts") { storage.waitingNames == ["save a 2"] }
      storage.release()
      await page.center.drain(seconds: 5)
      let fourth = page.save("two", base: 2)
      XCTAssertEqual(page.summary(fourth), "saved 2 disk")

      storage.fails = { $0.hasPrefix("remove") }
      let gone = page.send("draft.remove", ["key": "a"])
      try await until("removed") { page.hasReply(gone) }
      XCTAssertEqual(page.summary(gone), "ok 3")
      XCTAssertEqual(page.failures.last?.operation, .remove)
    }
  }

  @MainActor
  func testASaveThatTheHostReplacedBeforeTheDiskIsNotCalledSaved() throws {
    let storage = ScriptedStorage()
    let page = try Page(storage: storage)
    runOnMain {
      await page.center.drain(seconds: 5)
      try await until("load") { storage.log.contains("done load") }
      storage.holds = { $0 == "save a 1" }
      let first = page.save("one", base: 0)
      let second = page.save("two", base: 1)
      _ = page.center.saveFromHost("host", destinationID: "notes", key: "a")
      XCTAssertEqual(page.summary(second), "conflict 3 host")
      try await until("the first save starts") { storage.waitingNames == ["save a 1"] }
      storage.release()
      await page.center.drain(seconds: 5)
      XCTAssertEqual(page.summary(first), "saved 1 disk")
      XCTAssertEqual(storage.held.values.map(\.text), ["host"])
      // A failed write of a text that is not in memory any more is a conflict too.
      storage.holds = { $0 == "save a 4" }
      storage.fails = { $0 == "save a 4" }
      let fourth = page.save("four", base: 3)
      page.center.removeFromHost(destinationID: "notes", key: "a")
      try await until("the save starts") { storage.waitingNames == ["save a 4"] }
      storage.release()
      try await until("the answer") { page.hasReply(fourth) }
      XCTAssertEqual(page.summary(fourth), "conflict 5 null")
    }
  }

  /// The host app may change the draft while it hears about a change of the page.
  @MainActor
  func testAChangeOfTheHostInsideDraftChangedIsTheOneThatStays() throws {
    let storage = ScriptedStorage()
    let page = try Page(storage: storage)
    let center = page.center!
    runOnMain {
      @MainActor func react(_ change: @escaping @MainActor () -> Void) { page.host.reaction = change }
      @MainActor func saveHost(_ text: String) {
        _ = center.saveFromHost(text, destinationID: "notes", key: "a")
      }
      @MainActor func inStorage() async -> [String] {
        await center.drain(seconds: 5)
        return storage.held.values.map(\.text)
      }
      let ready = page.send("draft.load", ["key": "a"])
      try await until("the load") { page.hasReply(ready) }

      react { saveHost("host") }
      XCTAssertEqual(page.summary(page.save("page", base: 0)), "conflict 2 host")
      var held = await inStorage()
      XCTAssertEqual(held, ["host"])

      react { center.removeFromHost(destinationID: "notes", key: "a") }
      XCTAssertEqual(page.summary(page.save("page", base: 2)), "conflict 4 null")
      held = await inStorage()
      XCTAssertEqual(held, [])

      let next = page.save("page", base: 4)
      try await until("disk") { page.hasReply(next) }
      react { saveHost("replacement") }
      XCTAssertEqual(page.summary(page.send("draft.remove", ["key": "a"])), "ok 6")
      XCTAssertEqual(center.draft(destinationID: "notes", key: "a")?.revision, 7)
      held = await inStorage()
      XCTAssertEqual(held, ["replacement"])
      // The number of the remove is old now, so the page hears about the new text.
      XCTAssertEqual(page.summary(page.save("late", base: 6)), "conflict 7 replacement")

      // The same text again, saved by both.
      react { saveHost("same") }
      let same = page.save("same", base: 7)
      try await until("disk") { page.hasReply(same) }
      XCTAssertEqual(page.summary(same), "saved 8 disk")

      // The host ends the shell. The page hears that once, and the accepted text is written.
      react { center.teardown() }
      let last = page.save("last", base: 8)
      XCTAssertEqual(page.summary(last), "error closed")
      held = await inStorage()
      XCTAssertEqual(held, ["last"])
      XCTAssertTrue(page.replies.values.allSatisfy { $0.count == 1 })
    }

    // Without a storage, "memory" is only true for the text that is there.
    let plain = try Page()
    plain.host.reaction = {
      _ = plain.center.saveFromHost("host", destinationID: "notes", key: "a")
    }
    XCTAssertEqual(plain.summary(plain.save("page", base: 0)), "conflict 2 host")
  }

  @MainActor
  func testADraftThatTheHostRemovedDuringTheLoadKeepsItsNumber() throws {
    let storage = ScriptedStorage()
    storage.archive = DraftArchive(
      records: ["a", "b"].map {
        DraftRecord(destinationID: "notes", key: $0, text: "from disk", revision: 7, savedAt: Date())
      })
    storage.holds = { $0 == "load" }
    let page = try Page(storage: storage)
    runOnMain {
      page.center.removeFromHost(destinationID: "notes", key: "a")
      // The host saved this one first, so its own number was 2 after the remove.
      _ = page.center.saveFromHost("host", destinationID: "notes", key: "b")
      page.center.removeFromHost(destinationID: "notes", key: "b")
      let late = page.save("late", base: 0)
      let load = page.send("draft.load", ["key": "b"])
      try await until("the load starts") { storage.waitingNames == ["load"] }
      storage.release()
      try await until("the answers") { page.hasReply(late) && page.hasReply(load) }
      XCTAssertEqual(page.summary(late), "conflict 8 null")
      XCTAssertEqual(page.summary(load), "ok 8")
      XCTAssertEqual(page.value(load)?["found"] as? Bool, false)
      let next = page.save("next", base: 8)
      try await until("disk") { page.hasReply(next) }
      XCTAssertEqual(page.summary(next), "saved 9 disk")
      XCTAssertEqual(page.failures, [])
    }
  }

  @MainActor
  func testDraftsWaitForTheStorageAndTheHostWins() throws {
    let storage = ScriptedStorage()
    let day: TimeInterval = 86_400
    let start = Date(timeIntervalSince1970: 1_798_243_200)
    func stored(_ key: String, _ text: String, revision: Int, age: TimeInterval = 0) -> DraftRecord {
      DraftRecord(
        destinationID: "notes", key: key, text: text, revision: revision,
        savedAt: start.addingTimeInterval(-age))
    }
    storage.archive = DraftArchive(
      records: [
        stored("a", "from disk", revision: 7), stored("b", "from disk", revision: 7),
        stored("c", "from disk", revision: 7), stored("old", "x", revision: 1, age: 2 * day),
      ], damaged: 1, newerFormat: 2)
    storage.holds = { $0 == "load" }
    let page = try Page(storage: storage, expiresAfter: day)
    runOnMain {
      let load = page.send("draft.load", ["key": "a"])
      let save = page.save("typed", base: 7)
      XCTAssertFalse(page.hasReply(load) || page.hasReply(save))
      XCTAssertTrue(page.center.saveFromHost("host", destinationID: "notes", key: "b").saved)
      page.center.removeFromHost(destinationID: "notes", key: "c")
      page.host.changes = []
      // `drain` waits for what the host saved during the load.
      try await until("the load starts") { storage.waitingNames == ["load"] }
      storage.release()
      await page.center.drain(seconds: 5)
      try await until("the save") { page.hasReply(save) }
      XCTAssertEqual(page.value(load)?["text"] as? String, "from disk")
      XCTAssertEqual(page.summary(save), "saved 8 disk")
      XCTAssertEqual(page.center.draft(destinationID: "notes", key: "b")?.revision, 8)
      XCTAssertNil(page.center.draft(destinationID: "notes", key: "c"))
      XCTAssertEqual(
        storage.log.filter { $0.hasPrefix("done") }.sorted(),
        ["done load", "done remove c", "done remove old", "done save a 8", "done save b 8"])
      // Only the save of the page is a change. A draft that came from the disk is not.
      XCTAssertEqual(page.host.changes.map(\.text), ["typed"])
      XCTAssertEqual(page.failures.map(\.operation), [.load])
      XCTAssertTrue(page.failures[0].message.contains("1 damaged"))
      XCTAssertTrue(page.failures[0].message.contains("2 drafts of a newer version"))
    }
  }

  @MainActor
  func testAStorageThatCannotLoadIsNeverWritten() throws {
    for isLate in [false, true] {
      let storage = ScriptedStorage()
      storage.archive = DraftArchive(records: [
        DraftRecord(destinationID: "notes", key: "a", text: "unread", revision: 3, savedAt: Date())
      ])
      if isLate { storage.holds = { $0 == "load" } } else { storage.fails = { $0 == "load" } }
      let page = try Page(storage: storage, timing: .init(load: 0.05, write: 1))
      let code = isLate ? "timeout" : "failed"
      runOnMain {
        let load = page.send("draft.load", ["key": "a"])
        try await until("an answer") { page.hasReply(load) }
        // "Nothing stored" would be wrong.
        XCTAssertEqual(page.code(load), code)
        XCTAssertEqual(page.failures.map(\.operation), [.load])
        storage.release()
        XCTAssertEqual(page.summary(page.save("typed", base: 0)), "saved 1 memory \(code)")
        XCTAssertEqual(page.value(page.send("draft.load", ["key": "a"]))?["text"] as? String, "typed")
        XCTAssertEqual(page.summary(page.send("draft.remove", ["key": "a"])), "ok 2")
        XCTAssertEqual(page.value(page.send("draft.load", ["key": "a"]))?["found"] as? Bool, false)
        _ = page.center.saveFromHost("host", destinationID: "notes", key: "")
        await page.center.drain(seconds: 1)
        // A result that comes too late is not used.
        try await until("the load ends") { storage.log.count == 2 }
        XCTAssertEqual(storage.log.filter { !$0.contains("load") }, [])
        XCTAssertEqual(page.center.records.map(\.text), ["host"])
      }
    }
  }

  /// The storage has the only copy of a draft over the limits. A page cannot see it, so nothing that a
  /// page does may change it. The app can.
  @MainActor
  func testADraftOverTheLimitsStaysInTheStorage() throws {
    let long = String(repeating: "x", count: 30)
    let storage = ScriptedStorage()
    storage.archive = DraftArchive(records: [
      DraftRecord(destinationID: "notes", key: "a", text: long, revision: 5, savedAt: Date()),
      DraftRecord(destinationID: "notes", key: "b", text: long, revision: 5, savedAt: Date()),
      DraftRecord(destinationID: "notes", key: "ok", text: "short", revision: 2, savedAt: Date()),
    ])
    let page = try Page(limits: DraftLimits(entryBytes: 10, totalBytes: 100, entries: 5), storage: storage)
    runOnMain {
      let load = page.send("draft.load", ["key": "a"])
      try await until("an answer") { page.hasReply(load) }
      XCTAssertEqual(page.code(load), "too-large", "\"Nothing is stored\" would be wrong")
      XCTAssertTrue(page.failures[0].message.contains("2 drafts did not fit"))
      // A page starts with base 0, because the load told it no number.
      XCTAssertEqual(page.summary(page.save("typed", base: 0)), "saved 6 memory too-large")
      XCTAssertEqual(page.summary(page.save("typed more", base: 0)), "conflict 6 typed")
      XCTAssertEqual(page.summary(page.save("typed more", base: 6)), "saved 7 memory too-large")
      XCTAssertEqual(page.value(page.send("draft.load", ["key": "a"]))?["text"] as? String, "typed more")
      XCTAssertEqual(page.summary(page.send("draft.remove", ["key": "a"])), "ok 8")
      XCTAssertEqual(page.code(page.send("draft.load", ["key": "a"])), "too-large")
      // A page that opens now heard no number. The base of an older save is still wrong.
      XCTAssertEqual(page.summary(page.save("typed", base: 6)), "conflict 8 null")
      XCTAssertEqual(page.summary(page.save("new page", base: 0)), "saved 9 memory too-large")
      XCTAssertEqual(page.summary(page.send("draft.remove", ["key": "a"])), "ok 10")
      await page.center.drain(seconds: 5)
      XCTAssertEqual(storage.log, ["load", "done load"])

      // The app decides: it replaces one and removes the other. Then the page can save them again.
      XCTAssertTrue(page.center.saveFromHost("host", destinationID: "notes", key: "a").saved)
      page.center.removeFromHost(destinationID: "notes", key: "b")
      await page.center.drain(seconds: 5)
      XCTAssertEqual(
        storage.log.filter { $0.hasPrefix("done") }.sorted(),
        ["done load", "done remove b", "done save a 11"])
      let none = page.send("draft.load", ["key": "b"])
      XCTAssertEqual(page.value(none)?["found"] as? Bool, false)
    }
  }

  @MainActor
  func testAHelloWhoseHandshakeEndsTheShellIsClosed() throws {
    let page = try Page()
    page.host.onConnect = { page.center.teardown() }
    XCTAssertEqual(page.code(page.send("shell.hello")), "closed")
  }

  /// The number that thousands of other removed drafts leave behind says nothing about an unread one.
  @MainActor
  func testAnUnreadDraftStaysUnreadAfterManyOtherRemoves() throws {
    let storage = ScriptedStorage()
    storage.fails = { $0 == "load" }
    let page = try Page(storage: storage)
    runOnMain {
      let first = page.send("draft.load", ["key": "unread"])
      try await until("an answer") { page.hasReply(first) }
      XCTAssertEqual(page.code(first), "failed")
      for i in 0..<(DraftBook.maxRemoved + 5) {
        _ = page.center.saveFromHost("x", destinationID: "notes", key: "k\(i)")
        page.center.removeFromHost(destinationID: "notes", key: "k\(i)")
      }
      XCTAssertEqual(page.code(page.send("draft.load", ["key": "unread"])), "failed")
      // This one was removed a moment ago. Nothing is there, and the app knows it.
      let known = page.send("draft.load", ["key": "k\(DraftBook.maxRemoved + 4)"])
      XCTAssertEqual(page.value(known)?["found"] as? Bool, false)
    }
  }

  @MainActor
  func testRemoveAllKeepsATextThatTheHostSavesInsideDraftChanged() throws {
    for isLoading in [false, true] {
      let storage = ScriptedStorage()
      storage.holds = { $0 == "load" }
      let page = try Page(storage: storage)
      runOnMain {
        try await until("the load starts") { storage.waitingNames == ["load"] }
        if !isLoading {
          storage.release()
          let ready = page.send("draft.load", ["key": "a"])
          try await until("the load") { page.hasReply(ready) }
        }
        for key in ["a", "b"] {
          _ = page.center.saveFromHost("account 1", destinationID: "notes", key: key)
        }
        await page.center.drain(seconds: isLoading ? 0 : 5)
        page.host.changes = []
        page.host.reaction = {
          for key in ["a", "b"] {
            _ = page.center.saveFromHost("account 2", destinationID: "notes", key: key)
          }
        }
        // This runs when `removeAll` waits.
        Task { storage.release() }
        try await page.center.removeAll()
        await page.center.drain(seconds: 5)
        XCTAssertEqual(page.center.records.map(\.text), ["account 2", "account 2"])
        XCTAssertEqual(storage.held.values.map(\.text), ["account 2", "account 2"])
        // The second draft is there again, so nobody says that it is gone.
        XCTAssertEqual(page.host.changes.map(\.text), [nil, "account 2", "account 2"])
      }
    }
  }

  @MainActor
  func testRemoveAllForSignOut() throws {
    let storage = ScriptedStorage()
    let page = try Page(storage: storage)
    runOnMain {
      let first = page.save("one", base: 0)
      try await until("disk") { page.hasReply(first) }
      try await page.center.removeAll()
      XCTAssertEqual(page.center.records, [])
      XCTAssertTrue(storage.held.isEmpty)
      XCTAssertEqual(page.host.changes.last?.text, nil)
      XCTAssertEqual(page.summary(page.save("one more", base: 1)), "conflict 2 null")
      let next = page.save("next", base: 2)
      try await until("disk") { page.hasReply(next) }
      XCTAssertEqual(storage.held.values.map(\.text), ["next"])

      storage.fails = { $0 == "clear" }
      do {
        try await page.center.removeAll()
        XCTFail("did not throw")
      } catch {}
      XCTAssertEqual(page.center.records, [])
      // It works after the shell ended.
      storage.fails = { _ in false }
      page.center.teardown()
      try await page.center.removeAll()
      XCTAssertTrue(storage.held.isEmpty)
    }
  }

  @MainActor
  func testRemoveAllDuringTheLoad() throws {
    let storage = ScriptedStorage()
    storage.archive = DraftArchive(records: [
      DraftRecord(destinationID: "notes", key: "a", text: "account 1", revision: 3, savedAt: Date())
    ])
    storage.holds = { $0 == "load" }
    let page = try Page(storage: storage)
    runOnMain {
      let before = page.save("account 1 typed", base: 3)
      var isDone = false
      Task {
        do { try await page.center.removeAll() } catch { XCTFail("\(error)") }
        isDone = true
      }
      try await until("the load starts") { storage.waitingNames == ["load"] }
      await Task.yield()
      XCTAssertTrue(page.center.saveFromHost("account 2", destinationID: "notes", key: "b").saved)
      storage.release()
      try await until("removed") { isDone }
      await page.center.drain(seconds: 5)
      XCTAssertEqual(page.summary(before), "conflict 0 null")
      XCTAssertEqual(page.center.records.map(\.text), ["account 2"])
      XCTAssertEqual(storage.held.values.map(\.text), ["account 2"])
      XCTAssertEqual(storage.log.filter { $0.hasPrefix("done") }, ["done load", "done clear", "done save b 1"])
    }
  }

  /// The host saved before the storage was ready, and the shell ended at once.
  @MainActor
  func testAHostSaveBeforeTheLoadSurvivesTheEndOfTheShell() throws {
    let storage = ScriptedStorage()
    storage.holds = { $0 == "load" }
    let page = try Page(storage: storage)
    runOnMain {
      XCTAssertTrue(page.center.saveFromHost("text", destinationID: "notes", key: "").saved)
      let typed = page.save("typed", base: 0)
      try await until("the load starts") { storage.waitingNames == ["load"] }
      page.center.teardown()
      page.dropCenter()
      XCTAssertEqual(page.code(typed), "closed")
      storage.release()
      try await until("written") { storage.log.contains("done save  1") }
      XCTAssertEqual(storage.held.values.map(\.text), ["text"])
      XCTAssertEqual(page.replies[typed]?.count, 1)
    }
  }

  // MARK: - Every request gets one reply

  @MainActor
  func testTenThousandRandomRequestsGetOneReplyEach() throws {
    var random = Seeded(20_261_223)
    let storage = ScriptedStorage()
    storage.secret = "MARKER"
    var round = 0
    var total = 0
    var codes: [String: Int] = [:]
    runOnMain(timeout: 300) {
      while total < 10_000 {
        round += 1
        storage.fails = { [round] _ in round % 5 == 0 }
        storage.holds = { [round] in round % 7 == 0 && $0.hasPrefix("save") }
        let page = try Page(
          limits: DraftLimits(entryBytes: 40, totalBytes: 200, entries: 5), storage: storage,
          timing: .init(load: 0.02, write: 0.02))
        page.board.secret = "MARKER"
        var sent = 0
        var ids: [String] = []
        for step in 0..<500 {
          let epoch = "e\(random.below(3))"
          let document = Page.document(epoch, shared: random.below(2) == 0, visible: random.below(8) > 0)
          let roll = random.below(100)
          let id = "\(round)-\(step)"
          sent += 1
          switch roll {
          case 0..<35:
            let methods = ["echo", "slow", "deaf", "throws", "refuses", "nothing", "nan", "notify"]
            ids.append(id)
            page.send(
              methods[random.below(methods.count)], ["n": random.below(9), "note": "MARKER"], id: id,
              from: document)
          case 35..<65:
            let methods = ["draft.save", "draft.save", "draft.load", "draft.remove"]
            ids.append(id)
            page.send(
              methods[random.below(4)],
              ["key": "k\(random.below(8))", "text": String(repeating: "MARKER", count: random.below(8)),
                "base": random.below(4), "clean": random.below(2) == 0], id: id, from: document)
          case 65..<85: page.cancel(ids.randomElement(using: &random) ?? "none", as: id, from: document)
          case 85..<88: page.send("shell.hello", id: id, from: document)
          case 88..<91: page.send("echo", id: id, epoch: "gone", from: document)
          case 91..<95:
            sent -= 1
            page.center.endDocument(epoch: epoch)
          case 95..<97:
            sent -= 1
            _ = page.center.saveFromHost("MARKER", destinationID: "notes", key: "k\(random.below(8))")
          case 97:
            sent -= 1
            page.board.releaseDeaf()
          default:
            sent -= 1
            try await Task.sleep(nanoseconds: UInt64(random.below(3)) * 1_000_000)
          }
        }
        if round % 2 == 0 { page.center.teardown() } else {
          for epoch in ["e0", "e1", "e2"] { page.center.endDocument(epoch: epoch) }
          try await until("every reply", seconds: 20) { page.replyCount == sent }
          page.center.teardown()
        }
        XCTAssertEqual(page.replyCount, sent, "round \(round)")
        // The late results come after the end.
        storage.release()
        try await until("the calls end") {
          page.board.releaseDeaf()
          return page.board.ended == page.board.started.count
        }
        await page.center.drain(seconds: 5)
        XCTAssertEqual(page.replyCount, sent, "round \(round)")
        XCTAssertTrue(page.replies.values.allSatisfy { $0.count == 1 }, "round \(round)")
        XCTAssertFalse("\(page.failures)".contains("MARKER"))
        for reply in page.replies.values.joined() {
          guard let error = reply["error"] else { continue }
          XCTAssertFalse("\(error)".contains("MARKER"), "\(error)")
          codes[(error as? [String: Any])?["code"] as? String ?? "", default: 0] += 1
        }
        total += sent
      }
      XCTAssertGreaterThanOrEqual(total, 10_000)
      for code in ["cancelled", "failed", "busy", "inactive", "stale-document", "unsupported"] {
        XCTAssertGreaterThan(codes[code] ?? 0, 10, "\(codes)")
      }
    }
  }
}

extension Array {
  fileprivate func randomElement(using random: inout Seeded) -> Element? {
    isEmpty ? nil : self[random.below(count)]
  }
}
