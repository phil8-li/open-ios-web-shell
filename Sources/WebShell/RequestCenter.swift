import CoreFoundation
import Foundation

/// Answers `request` and `cancel` messages: `shell.hello`, `draft.*` and the methods of the host app's
/// `RequestProvider`. Each message gets exactly one reply.
///
/// It knows nothing about WebKit. The runtime checks the sender, says which document is on screen and
/// gives the reply back to the page.
@MainActor final class RequestCenter {
  struct Timing: Sendable {
    var load = 2.0
    var write = 10.0
  }

  static let maxMessageBytes = 1_114_112
  static let maxOpenRequests = 16
  /// Provider calls that go on after their request was cancelled. More than this is a leak.
  static let maxAbandonedCalls = 64

  private struct RequestID: Hashable {
    let epoch: String
    let id: String
  }

  private struct OpenRequest {
    let gate: ReplyGate
    /// `nil` for a draft request. It always gets its true result, so nothing cancels it.
    var call: Task<Void, Never>?
  }

  private let config: ShellConfig
  private let provider: (any RequestProvider)?
  private let methods: [String]
  private let options: ShellDraftOptions?
  private weak var host: (any RequestHost)?
  private let timing: Timing
  private let now: @MainActor () -> Date
  private let writer: DraftWriter?

  private var book: DraftBook
  private var open: [RequestID: OpenRequest] = [:]
  private var abandonedCalls = 0
  private var isClosed = false

  private var isLoading = false
  /// Draft work that waits for `load`, in the order in which it arrived.
  private var afterLoad: [@MainActor () -> Void] = []
  /// What the host changed before `load` ended. The storage gets it afterwards.
  private var changedByHost = Set<DraftID>()
  /// Goes up with each `removeAll`. A page save that arrived before it must not land after it.
  private var generation = 0
  private var clearAfterLoad: [@MainActor (Result<Void, any Error>) -> Void] = []
  /// Why the storage is off, or `nil`.
  private var storageProblem: ShellRequestError.Code?
  /// The storage may hold drafts that nobody could read.
  private var hasUnreadDrafts = false

  init(
    config: ShellConfig, provider: (any RequestProvider)?, drafts: ShellDraftOptions?,
    host: any RequestHost, timing: Timing = Timing(), now: @escaping @MainActor () -> Date = { Date() }
  ) {
    self.config = config
    self.provider = provider
    var seen = Set<String>()
    // `shell.*` and `draft.*` belong to the shell.
    methods = (provider?.methods ?? []).filter {
      !$0.hasPrefix("shell.") && !$0.hasPrefix("draft.") && (1...128).contains($0.utf16.count)
        && seen.insert($0).inserted
    }
    options = drafts
    self.host = host
    self.timing = timing
    self.now = now
    book = DraftBook(limits: drafts?.limits ?? DraftLimits())
    let report = drafts?.storageFailed
    writer = drafts?.storage.map { storage in
      DraftWriter(storage: storage, timeout: timing.write) { report?($0) }
    }
    if let storage = drafts?.storage { load(storage) }
  }

  /// Added to the capabilities that the page sees.
  static func capabilities(
    provider: (any RequestProvider)?, drafts: ShellDraftOptions?
  ) -> [String] { (provider == nil ? [] : ["requests"]) + (drafts == nil ? [] : ["drafts"]) }

  // MARK: - Messages

  /// `body` is what the page posted from a trusted main frame. `document` is the current document
  /// of that web view, or `nil`. Calls `reply` exactly once, now or later, with
  /// `{ ok: true, value }` or `{ ok: false, error: { code, message } }`.
  func receive(
    _ body: Any, from document: RequestDocument?, reply: @escaping @MainActor ([String: Any]) -> Void
  ) {
    let gate = ReplyGate(reply)
    guard !isClosed else { return gate.fail(.closed) }
    guard let message = body as? [String: Any], Self.wholeNumber(message["version"]) == 2,
      let type = message["type"] as? String, type == "request" || type == "cancel",
      let epoch = message["epoch"] as? String,
      let id = message["id"] as? String, (1...64).contains(id.utf16.count)
    else {
      return gate.fail(
        .invalid, "A message needs version 2, the epoch, type \"request\" or \"cancel\", and an id.")
    }
    var method = ""
    if type == "request" {
      guard let name = message["method"] as? String, (1...128).contains(name.utf16.count) else {
        return gate.fail(.invalid, "A request needs a method name of 1 to 128 characters.")
      }
      method = name
    }
    switch MessageMeter.check(message, limit: Self.maxMessageBytes) {
    case .fits: break
    case .tooDeep: return gate.fail(.invalid, "The message has more than 32 levels. Send flat data.")
    case .tooLarge: return gate.fail(.tooLarge)
    }
    guard let document, document.epoch == epoch else { return gate.fail(.staleDocument) }
    if method == "shell.hello" { return hello(epoch, gate) }
    guard document.isConnected else { return gate.fail(.notConnected) }
    if type == "cancel" { return cancel(RequestID(epoch: epoch, id: id), gate) }

    let isDraft = options != nil && ["draft.load", "draft.save", "draft.remove"].contains(method)
    guard isDraft || methods.contains(method) else {
      return gate.fail(.unsupported, "The app has no method \"\(method)\". Check info.methods first.")
    }
    let key = RequestID(epoch: epoch, id: id)
    let raw = message["params"].flatMap { $0 is NSNull ? nil : $0 } ?? [String: Any]()
    guard let params = raw as? [String: Any] else {
      return gate.fail(.invalid, "The parameters must be an object.")
    }
    guard open[key] == nil else {
      return gate.fail(.invalid, "This id belongs to an open request. Use a new id for each request.")
    }
    if isDraft {
      receiveDraft(method, params, key, document, gate)
    } else {
      call(method, params, key, document, gate)
    }
  }

  /// The document is gone. Cancels its open requests. A draft request goes on: the page may return
  /// with Back and then receives the answer.
  func endDocument(epoch: String) {
    for (key, request) in open where key.epoch == epoch && request.call != nil {
      abandon(key, .cancelled)
    }
  }

  /// Cancels every request with `closed`. Writes that already started continue.
  func teardown() {
    guard !isClosed else { return }
    isClosed = true
    for (key, request) in open {
      if request.call == nil { request.gate.fail(.closed) } else { abandon(key, .closed) }
    }
    open = [:]
  }

  private func hello(_ epoch: String, _ gate: ReplyGate) {
    guard let host else { return gate.fail(.closed) }
    let connected = host.connect(epoch: epoch)
    // The host app may have ended the shell when it heard of the handshake.
    guard !isClosed else { return gate.fail(.closed) }
    guard let document = connected else {
      return gate.fail(.unsupported, "The app cannot use version 2 for this page. Work as a web page.")
    }
    gate.succeed([
      "version": 2,
      "lifecycle": document.lifecycle.rawValue,
      "visible": document.isVisible,
      "methods": methods,
      "limits": [
        "messageBytes": Self.maxMessageBytes,
        "draftBytes": options?.limits.entryBytes ?? 0,
        "concurrentRequests": Self.maxOpenRequests,
      ],
    ])
  }

  private func cancel(_ key: RequestID, _ gate: ReplyGate) {
    let isOpen = open[key]?.call != nil
    if isOpen { abandon(key, .cancelled) }
    gate.succeed(["cancelled": isOpen])
  }

  // MARK: - Methods of the host app

  private func call(
    _ method: String, _ params: [String: Any], _ key: RequestID, _ document: RequestDocument,
    _ gate: ReplyGate
  ) {
    guard let provider, let data = Self.json(params) else {
      return gate.fail(.invalid, "The parameters must be plain JSON: no dates and no infinite numbers.")
    }
    guard hasRoom(key.epoch), abandonedCalls < Self.maxAbandonedCalls else { return gate.fail(.busy) }
    let isInFront = document.isVisible && document.lifecycle == .active
    guard isInFront || provider.backgroundMethods.contains(method) else {
      return gate.fail(.inactive)
    }
    let request = ShellRequest(
      id: key.id, method: method, destinationID: document.destinationID, url: document.url,
      params: data)
    let task = Task { [weak self, weak gate] in
      let answer: Answer
      do {
        // A request that was cancelled at once must not open a sheet.
        try Task.checkCancellation()
        let value = try await provider.respond(to: request)
        answer = Self.encode(value, method)
      } catch let error as ShellRequestError {
        answer = .failure(error)
      } catch {
        // The description of this error can hold private data.
        answer = .failure(
          ShellRequestError(.failed, "The app could not finish \"\(method)\". Try again later."))
      }
      self?.ended(key, gate, answer)
    }
    open[key] = OpenRequest(gate: gate, call: task)
  }

  private enum Answer {
    /// JSON data, so that nothing of the host's value is shared with the page.
    case value(Data)
    case failure(ShellRequestError)
  }

  private static func encode(_ value: any Encodable & Sendable, _ method: String) -> Answer {
    guard let data = try? JSONEncoder().encode(value) else {
      return .failure(
        ShellRequestError(.failed, "The answer of \"\(method)\" cannot be written as JSON."))
    }
    guard data.count <= maxMessageBytes else {
      return .failure(
        ShellRequestError(.tooLarge, "The answer of \"\(method)\" is too large. Ask for less at once."))
    }
    return .value(data)
  }

  private func ended(_ key: RequestID, _ gate: ReplyGate?, _ answer: Answer) {
    guard let gate, open[key]?.gate === gate else {
      abandonedCalls -= 1
      return
    }
    open[key] = nil
    switch answer {
    case .failure(let error): gate.fail(error.code, error.message)
    case .value(let data):
      guard let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
      else { return gate.fail(.failed) }
      gate.succeed(value)
    }
  }

  /// Answers now and frees the slot. The call may ignore the cancellation; its result is dropped.
  private func abandon(_ key: RequestID, _ code: ShellRequestError.Code) {
    guard let request = open.removeValue(forKey: key) else { return }
    abandonedCalls += 1
    request.gate.fail(code)
    request.call?.cancel()
  }

  private func hasRoom(_ epoch: String) -> Bool {
    open.keys.reduce(0) { $0 + ($1.epoch == epoch ? 1 : 0) } < Self.maxOpenRequests
  }

  // MARK: - Drafts from the page

  private func receiveDraft(
    _ method: String, _ params: [String: Any], _ key: RequestID, _ document: RequestDocument,
    _ gate: ReplyGate
  ) {
    guard let name = params["key"] as? String, name.utf16.count <= 256 else {
      return gate.fail(.invalid, "A draft needs a key of 0 to 256 characters.")
    }
    guard let tab = tab(params["tab"], for: document) else {
      return gate.fail(.invalid, "This page cannot use the drafts of that tab. Leave \"tab\" out.")
    }
    var covers = false
    if let clean = params["clean"], !(clean is NSNull) {
      guard let flag = Self.boolean(clean) else {
        return gate.fail(.invalid, "\"clean\" must be true or false.")
      }
      covers = flag
    }
    let draft = DraftID(destinationID: tab, key: name.contiguous)
    let work: @MainActor () -> Void
    switch method {
    case "draft.load":
      work = { self.loadDraft(draft, key, gate) }
    case "draft.save":
      guard let text = params["text"] as? String else {
        return gate.fail(.invalid, "A draft needs a text.")
      }
      guard let base = Self.wholeNumber(params["base"]), base >= 0 else {
        return gate.fail(
          .invalid, "\"base\" must be the revision of the last answer, or 0 for a new draft.")
      }
      // WebKit hands over half of a surrogate pair as it is. UTF-8 cannot hold it.
      let clear = text.contiguous
      work = { [generation] in
        if generation == self.generation {
          self.saveDraft(clear, draft, base, covers, key, gate)
        } else {
          let revision = self.book.revision(destinationID: draft.destinationID, key: draft.key)
          let current = self.book.record(destinationID: draft.destinationID, key: draft.key)
          self.finish(key, gate, self.conflict(revision, current))
        }
      }
    default:
      work = { self.removeDraft(draft, covers, key, gate) }
    }
    guard hasRoom(key.epoch) else { return gate.fail(.busy) }
    open[key] = OpenRequest(gate: gate, call: nil)
    guard isLoading else { return work() }
    // After `teardown` the page already has its answer, and nothing may change behind it.
    afterLoad.append { if !self.isClosed { work() } }
  }

  /// The configured tab that a draft belongs to, or `nil` if the page may not use it.
  private func tab(_ value: Any?, for document: RequestDocument) -> String? {
    guard let value, !(value is NSNull) else { return document.destinationID }
    guard let name = value as? String, document.isShared || name == document.destinationID else {
      return nil
    }
    return config.destination(id: name)?.id
  }

  private func loadDraft(_ draft: DraftID, _ key: RequestID, _ gate: ReplyGate) {
    let revision = book.revision(destinationID: draft.destinationID, key: draft.key)
    if let record = book.record(destinationID: draft.destinationID, key: draft.key) {
      finish(key, gate, [
        "found": true, "revision": record.revision, "text": record.text,
        "savedAt": Self.iso8601(record.savedAt), "stored": place(of: record),
      ])
    } else if book.isUnread(draft) {
      open[key] = nil
      gate.fail(
        .tooLarge,
        "The stored draft is over the app's limits, so the app did not read it. It stays in the storage, and new text for this key stays in memory.")
    } else if hasUnreadDrafts, !book.isKnown(destinationID: draft.destinationID, key: draft.key) {
      // "Nothing is stored" would be a guess. The revision does not tell: it can be the number that
      // many other removed drafts left behind.
      open[key] = nil
      gate.fail(
        storageProblem ?? .failed,
        "The app could not read its stored drafts. New drafts stay in memory until it starts again.")
    } else {
      finish(key, gate, ["found": false, "revision": revision])
    }
  }

  private func saveDraft(
    _ text: String, _ draft: DraftID, _ base: Int, _ covers: Bool, _ key: RequestID, _ gate: ReplyGate
  ) {
    let outcome = book.save(
      text, destinationID: draft.destinationID, key: draft.key,
      base: book.acceptsUnknownBase(base, for: draft) ? nil : base, now: now())
    switch outcome {
    case .saved(let record), .unchanged(let record):
      host?.draftChanged(
        record, destinationID: draft.destinationID, key: draft.key, coversPage: covers,
        epoch: key.epoch)
      // The host may save or remove this draft inside that call. Then its change is on the way to the
      // storage already, and this text must not land after it.
      guard book.record(destinationID: draft.destinationID, key: draft.key)?.revision == record.revision
      else { return finish(key, gate, answer(record, .replaced)) }
      // The file of an unread draft holds the only copy of its text.
      let problem: ShellRequestError.Code? = storageProblem ?? (book.isUnread(draft) ? .tooLarge : nil)
      guard let writer, problem == nil else {
        var value: [String: Any] = [
          "status": "saved", "revision": record.revision, "stored": "memory",
        ]
        if let problem { value["storageError"] = problem.rawValue }
        return finish(key, gate, value)
      }
      writer.save(record) { self.finish(key, gate, self.answer(record, $0)) }
    case .conflict(let revision, let current):
      finish(key, gate, conflict(revision, current))
    case .refused(let revision, let limit, let size, let max):
      finish(key, gate, [
        "status": "refused", "revision": revision, "limit": limit.rawValue, "size": size, "max": max,
      ])
    }
  }

  /// "disk" and "memory" are only true for a text that is there. If another change took its place
  /// before the disk had it, the page hears that.
  private func answer(_ record: DraftRecord, _ outcome: DraftWriter.Outcome) -> [String: Any] {
    var value: [String: Any] = ["status": "saved", "revision": record.revision, "stored": "disk"]
    if outcome == .disk { return value }
    let current = book.record(destinationID: record.destinationID, key: record.key)
    guard let current, current.revision == record.revision else {
      return conflict(
        book.revision(destinationID: record.destinationID, key: record.key), current)
    }
    value["stored"] = "memory"
    if case .memory(let code) = outcome { value["storageError"] = code.rawValue }
    return value
  }

  private func removeDraft(_ draft: DraftID, _ covers: Bool, _ key: RequestID, _ gate: ReplyGate) {
    let revision = book.remove(destinationID: draft.destinationID, key: draft.key)
    host?.draftChanged(
      nil, destinationID: draft.destinationID, key: draft.key, coversPage: covers, epoch: key.epoch)
    // If the host saved a new text inside that call, that save replaces the old one in the storage.
    let isGone = book.record(destinationID: draft.destinationID, key: draft.key) == nil
    guard let writer, storageProblem == nil, isGone, !book.isUnread(draft) else {
      return finish(key, gate, ["revision": revision])
    }
    writer.remove(draft) { _ in self.finish(key, gate, ["revision": revision]) }
  }

  private func finish(_ key: RequestID, _ gate: ReplyGate, _ value: [String: Any]) {
    if open[key]?.gate === gate { open[key] = nil }
    gate.succeed(value)
  }

  /// "disk" only if the storage confirmed exactly this text.
  private func place(of record: DraftRecord) -> String {
    writer?.isStored(record) == true ? "disk" : "memory"
  }

  private func conflict(_ revision: Int, _ current: DraftRecord?) -> [String: Any] {
    var shown: Any = NSNull()
    if let current {
      shown = [
        "text": current.text, "revision": current.revision,
        "savedAt": Self.iso8601(current.savedAt), "stored": place(of: current),
      ] as [String: Any]
    }
    return ["status": "conflict", "revision": revision, "current": shown]
  }

  // MARK: - Drafts from the host app

  /// Newest first. Never calls the storage.
  var records: [DraftRecord] { isClosed ? [] : book.records }

  func draft(destinationID: String, key: String) -> DraftRecord? {
    isClosed ? nil : book.record(destinationID: configured(destinationID), key: key)
  }

  /// The host app's own save. It replaces what is stored. Every limit is reported as `oversize`.
  func saveFromHost(_ text: String, destinationID: String, key: String) -> ShellDraftSaveResult {
    let limit = book.limits.entryBytes
    let text = text.contiguous
    func refuse(_ failure: ShellDraftSaveFailure, keptOld: Bool = false) -> ShellDraftSaveResult {
      ShellDraftSaveResult(
        saved: false, failure: failure, byteCount: text.utf8.count, maxEntryBytes: limit,
        preservedPreviousDraft: keptOld)
    }
    if isClosed { return refuse(.tornDown) }
    if destinationID.isEmpty { return refuse(.emptyDestination) }
    guard let tab = config.destination(id: destinationID)?.id else {
      return refuse(.unknownDestination)
    }
    let key = key.contiguous
    switch book.save(text, destinationID: tab, key: key, base: nil, now: now()) {
    case .saved(let record), .unchanged(let record):
      book.forgetUnread(record.id)
      host?.draftChanged(record, destinationID: tab, key: key, coversPage: false, epoch: nil)
      store(record.id)
      return ShellDraftSaveResult(
        saved: true, byteCount: text.utf8.count, maxEntryBytes: limit)
    case .refused, .conflict:
      return refuse(.oversize, keptOld: book.record(destinationID: tab, key: key) != nil)
    }
  }

  func removeFromHost(destinationID: String, key: String) {
    guard !isClosed else { return }
    let draft = DraftID(destinationID: configured(destinationID), key: key.contiguous)
    book.remove(destinationID: draft.destinationID, key: draft.key)
    book.forgetUnread(draft)
    host?.draftChanged(
      nil, destinationID: draft.destinationID, key: draft.key, coversPage: false, epoch: nil)
    store(draft)
  }

  /// Memory first, then the storage. For sign-out. It also works after `teardown`.
  func removeAll() async throws {
    let gone = book.records
    book.removeAll()
    generation += 1
    changedByHost = []
    hasUnreadDrafts = false
    guard let writer else { return tellHost(removed: gone) }
    let result: Result<Void, any Error> = await withCheckedContinuation { continuation in
      if isLoading {
        clearAfterLoad.append { continuation.resume(returning: $0) }
      } else {
        writer.clear { continuation.resume(returning: $0) }
      }
      // After the clear, so that a text that the host saves inside this call stays in the storage.
      tellHost(removed: gone)
    }
    try result.get()
  }

  private func tellHost(removed records: [DraftRecord]) {
    for record in records {
      guard !isClosed, book.record(destinationID: record.destinationID, key: record.key) == nil
      else { continue }
      host?.draftChanged(
        nil, destinationID: record.destinationID, key: record.key, coversPage: false, epoch: nil)
    }
  }

  /// Returns when no write is waiting, or after `seconds`.
  func drain(seconds: Double) async {
    let start = DispatchTime.now().uptimeNanoseconds
    if isLoading, !changedByHost.isEmpty || !afterLoad.isEmpty || !clearAfterLoad.isEmpty {
      await withCheckedContinuation { continuation in
        let answer = FirstAnswer(within: seconds, late: ()) { continuation.resume() }
        afterLoad.append { answer.send(()) }
      }
    }
    let passed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
    if !isLoading { await writer?.drain(seconds: max(0, seconds - passed)) }
  }

  /// Brings the storage in line with the book for one draft.
  private func store(_ draft: DraftID) {
    if isLoading {
      changedByHost.insert(draft)
    } else if let writer, storageProblem == nil {
      if let record = book.record(destinationID: draft.destinationID, key: draft.key) {
        writer.save(record)
      } else {
        writer.remove(draft)
      }
    }
  }

  private func configured(_ destinationID: String) -> String {
    config.destination(id: destinationID)?.id ?? destinationID
  }

  // MARK: - Start

  private func load(_ storage: any DraftPersistence) {
    isLoading = true
    // This keeps the center until the storage answers or the time is over, so a text that the host
    // saved in the meantime still reaches the storage.
    let first = FirstAnswer<Result<DraftArchive, ShellRequestError>>(
      within: timing.load,
      late: .failure(ShellRequestError(.timeout, "The storage did not answer in time."))
    ) { self.loaded($0) }
    Task {
      do {
        first.send(.success(try await storage.load()))
      } catch {
        first.send(.failure(ShellRequestError(.failed, DraftWriter.describe(error))))
      }
    }
  }

  private func loaded(_ result: Result<DraftArchive, ShellRequestError>) {
    isLoading = false
    switch result {
    case .success(let archive): if clearAfterLoad.isEmpty { restore(archive) }
    case .failure(let error):
      // Nothing is written from now on, so files that nobody read stay as they are.
      storageProblem = error.code
      hasUnreadDrafts = clearAfterLoad.isEmpty
      reportLoad("\(error.message) Drafts stay in memory only, and the stored ones stay untouched.")
    }
    for answer in clearAfterLoad { writer?.clear(then: answer) }
    clearAfterLoad = []
    let changed = changedByHost
    changedByHost = []
    for draft in changed { store(draft) }
    let work = afterLoad
    afterLoad = []
    for step in work { step() }
  }

  private func restore(_ archive: DraftArchive) {
    // A draft that the host removed in the meantime must not come back.
    let gone = changedByHost.filter {
      book.record(destinationID: $0.destinationID, key: $0.key) == nil
    }
    let result = book.restore(
      archive.records, now: now(), expiresAfter: options?.expiresAfter, removed: gone)
    // `draftChanged` stays silent: neither the page nor the host app changed anything.
    for record in book.records where !changedByHost.contains(record.id) {
      writer?.markStored(record)
    }
    for record in result.expired { writer?.remove(record.id) }
    var problems: [String] = []
    if archive.damaged > 0 { problems.append("\(archive.damaged) damaged drafts were set aside.") }
    if archive.newerFormat > 0 {
      problems.append("\(archive.newerFormat) drafts of a newer version were not read.")
    }
    if result.refused > 0 {
      problems.append(
        "\(result.refused) drafts did not fit the limits. They stay in the storage, and new text of a page for the same key stays in memory. Raise the limits to read them, or clear them.")
    }
    if !problems.isEmpty { reportLoad(problems.joined(separator: " ")) }
  }

  private func reportLoad(_ message: String) {
    options?.storageFailed?(
      DraftStorageFailure(operation: .load, destinationID: nil, key: nil, message: message))
  }

  // MARK: - Values

  /// WebKit sends every number and Boolean as `NSNumber`.
  private static func wholeNumber(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
      return nil
    }
    return Int(exactly: number)
  }

  private static func boolean(_ value: Any) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }

  private static func json(_ params: [String: Any]) -> Data? {
    if JSONSerialization.isValidJSONObject(params) {
      return try? JSONSerialization.data(withJSONObject: params)
    }
    // Half of a surrogate pair is the one JavaScript text that JSON data cannot hold.
    let repaired = repair(params)
    guard JSONSerialization.isValidJSONObject(repaired) else { return nil }
    return try? JSONSerialization.data(withJSONObject: repaired)
  }

  private static func repair(_ value: Any) -> Any {
    if let text = value as? String { return text.contiguous }
    if let list = value as? [Any] { return list.map(repair) }
    if let object = value as? [String: Any] {
      return [String: Any](
        object.map { ($0.key.contiguous, repair($0.value)) }, uniquingKeysWith: { $1 })
    }
    return value
  }

  private static func iso8601(_ date: Date) -> String { Date.ISO8601FormatStyle().format(date) }
}

extension String {
  /// A native copy in UTF-8. A text from WebKit is UTF-16 until then.
  fileprivate var contiguous: String {
    var copy = self
    copy.makeContiguousUTF8()
    return copy
  }
}

/// Sends the first answer and ignores the rest. If nobody answers, the page still hears `failed`.
@MainActor private final class ReplyGate {
  private var reply: (@MainActor ([String: Any]) -> Void)?

  init(_ reply: @escaping @MainActor ([String: Any]) -> Void) { self.reply = reply }

  deinit {
    guard let reply else { return }
    Task { @MainActor in reply(Self.failure(.failed, Self.text(.failed))) }
  }

  func succeed(_ value: Any) { send(["ok": true, "value": value]) }

  func fail(_ code: ShellRequestError.Code, _ message: String = "") {
    send(Self.failure(code, message.isEmpty ? Self.text(code) : message))
  }

  private func send(_ answer: [String: Any]) {
    guard let reply else { return }
    self.reply = nil
    reply(answer)
  }

  private static func failure(_ code: ShellRequestError.Code, _ message: String) -> [String: Any] {
    ["ok": false, "error": ["code": code.rawValue, "message": message]]
  }

  /// What happened and what to do.
  private static func text(_ code: ShellRequestError.Code) -> String {
    switch code {
    case .staleDocument: return "The app shows another page now. Load this page again."
    case .notConnected: return "The app does not know this page yet. Send shell.hello first."
    case .unsupported: return "The app does not have this. Check info.methods first."
    case .invalid: return "The message is not valid."
    case .tooLarge: return "The message is over 1,114,112 bytes. Send it in smaller parts."
    case .busy: return "Too many requests are open. Wait for an answer, then try again."
    case .inactive: return "The page or the app is not in front. Try again when the user returns."
    case .cancelled: return "The request was cancelled. Send it again if it is still needed."
    case .timeout: return "The app did not answer in time. Try again later."
    case .failed: return "The app could not finish this. Try again later."
    case .closed: return "The app closed this shell. Work as a web page."
    }
  }
}

/// Measures a message without a copy: the UTF-8 bytes of all texts and names, and 8 for a number or a
/// Boolean. It stops at the limit.
private struct MessageMeter {
  enum Verdict { case fits, tooDeep, tooLarge }

  private static let maxDepth = 32
  private let limit: Int
  private var bytes = 0
  /// Empty texts and lists have no bytes, but they cost time.
  private var values = 0

  static func check(_ message: [String: Any], limit: Int) -> Verdict {
    var meter = MessageMeter(limit: limit)
    return meter.add(message, depth: 1)
  }

  private init(limit: Int) { self.limit = limit }

  private mutating func add(_ value: Any, depth: Int) -> Verdict {
    values += 1
    guard values <= limit else { return .tooLarge }
    if let text = value as? String { return add(text) }
    if let object = value as? [String: Any] {
      guard depth <= Self.maxDepth else { return .tooDeep }
      for (name, item) in object {
        let verdict = add(name)
        guard verdict == .fits else { return verdict }
        let inner = add(item, depth: depth + 1)
        guard inner == .fits else { return inner }
      }
    } else if let list = value as? [Any] {
      guard depth <= Self.maxDepth else { return .tooDeep }
      for item in list {
        let verdict = add(item, depth: depth + 1)
        guard verdict == .fits else { return verdict }
      }
    } else if !(value is NSNull) {
      bytes += 8
    }
    return bytes <= limit ? .fits : .tooLarge
  }

  private mutating func add(_ text: String) -> Verdict {
    // The UTF-16 length is known at once, and UTF-8 is never shorter.
    guard text.utf16.count <= limit - bytes else { return .tooLarge }
    bytes += text.utf8.count
    return bytes <= limit ? .fits : .tooLarge
  }
}
