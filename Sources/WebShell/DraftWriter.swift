import Foundation

/// Hands over the first value and ignores the rest. With a time limit, `late` is the value that
/// comes when nothing else did.
@MainActor final class FirstAnswer<Value: Sendable> {
  private var receive: (@MainActor (Value) -> Void)?
  private var timer: Task<Void, Never>?

  init(_ receive: @escaping @MainActor (Value) -> Void) { self.receive = receive }

  init(within seconds: Double, late: Value, _ receive: @escaping @MainActor (Value) -> Void) {
    self.receive = receive
    timer = Task { [weak self] in
      try? await Task.sleep(nanoseconds: ShellOptions.nanoseconds(seconds))
      if !Task.isCancelled { self?.send(late) }
    }
  }

  func send(_ value: Value) {
    guard let receive else { return }
    self.receive = nil
    timer?.cancel()
    receive(value)
  }
}

/// Brings accepted drafts to the storage, one operation at a time for each draft. A newer save takes
/// the place of a save that still waits. A remove waits its turn, so an old write cannot land after it.
///
/// Work that was accepted goes on after the shell ends. Only a storage call that never returns can
/// keep this object alive.
@MainActor final class DraftWriter {
  enum Outcome: Equatable, Sendable {
    /// The storage confirmed exactly this record.
    case disk
    /// It is not on the disk now. The code says why.
    case memory(ShellRequestError.Code)
    /// A newer change took its place before it was written.
    case replaced
  }

  @MainActor private final class Operation {
    let id: DraftID
    /// `nil` removes the draft.
    let record: DraftRecord?
    var callers: [FirstAnswer<Outcome>] = []
    /// The host already knows that this one takes too long.
    var isReported = false

    init(_ id: DraftID, _ record: DraftRecord?) {
      self.id = id
      self.record = record
    }

    func finish(_ outcome: Outcome) {
      for caller in callers { caller.send(outcome) }
      callers = []
    }
  }

  private struct Lane {
    var running: Operation?
    /// At most a remove and then a save.
    var waiting: [Operation] = []
  }

  /// A storage that hangs must not collect an endless list of drafts.
  static let maxLanes = 2_000

  private let storage: any DraftPersistence
  private let timeout: Double
  private let report: @MainActor (DraftStorageFailure) -> Void
  private var lanes: [DraftID: Lane] = [:]
  /// The revision that the storage confirmed last for each draft.
  private var confirmed: [DraftID: Int] = [:]
  private var mustClear = false
  private var isClearing = false
  private var clearCallers: [FirstAnswer<Result<Void, any Error>>] = []
  private var idleCallers: [FirstAnswer<Void>] = []

  init(
    storage: any DraftPersistence, timeout: Double,
    report: @escaping @MainActor (DraftStorageFailure) -> Void
  ) {
    self.storage = storage
    self.timeout = timeout
    self.report = report
  }

  var isIdle: Bool { lanes.isEmpty && !mustClear && !isClearing }

  /// The storage already holds this record.
  func markStored(_ record: DraftRecord) { confirmed[record.id] = record.revision }

  /// The storage confirmed this record, and nothing on its way changes that.
  func isStored(_ record: DraftRecord) -> Bool {
    confirmed[record.id] == record.revision && lanes[record.id] == nil && !mustClear && !isClearing
  }

  func save(_ record: DraftRecord, then answer: (@MainActor (Outcome) -> Void)? = nil) {
    let id = record.id
    if confirmed[id] == record.revision {
      answer?(.disk)
      return
    }
    let last = lanes[id]?.waiting.last ?? lanes[id]?.running
    if let last, last.record?.revision == record.revision {
      wait(for: last, answer)
      return
    }
    guard hasRoom(for: id) else {
      report(failure(.save, id, "Too many drafts wait for the storage."))
      answer?(.memory(.failed))
      return
    }
    let old = takeWaitingSave(id)
    enqueue(Operation(id, record), answer)
    old?.finish(.replaced)
  }

  /// `answer` comes when the draft is out of the storage, or after the time limit.
  func remove(_ id: DraftID, then answer: (@MainActor (Outcome) -> Void)? = nil) {
    confirmed[id] = nil
    let old = takeWaitingSave(id)
    defer { old?.finish(.replaced) }
    let last = lanes[id]?.waiting.last ?? lanes[id]?.running
    if let last, last.record == nil {
      wait(for: last, answer)
      return
    }
    guard hasRoom(for: id) else {
      report(failure(.remove, id, "Too many drafts wait for the storage."))
      answer?(.memory(.failed))
      return
    }
    enqueue(Operation(id, nil), answer)
  }

  /// Drops every save that waits, lets the running ones end, and then empties the storage. Later
  /// saves wait until that is done.
  func clear(then answer: @escaping @MainActor (Result<Void, any Error>) -> Void) {
    let old = lanes.values.flatMap(\.waiting)
    for (id, lane) in lanes {
      lanes[id]?.waiting = []
      if lane.running == nil { lanes[id] = nil }
    }
    confirmed = [:]
    mustClear = true
    clearCallers.append(
      FirstAnswer(
        within: timeout,
        late: .failure(
          ShellRequestError(
            .timeout, "The storage did not remove the drafts in time. Remove its files, or try again.")),
        answer))
    startAll()
    for operation in old { operation.finish(.replaced) }
  }

  /// Returns when no work is left, or after `seconds`.
  func drain(seconds: Double) async {
    guard !isIdle else { return }
    await withCheckedContinuation { continuation in
      idleCallers.append(FirstAnswer(within: seconds, late: ()) { continuation.resume() })
    }
  }

  private func hasRoom(for id: DraftID) -> Bool { lanes[id] != nil || lanes.count < Self.maxLanes }

  /// The caller answers it as its last step, because an answer can lead to the next save at once, and
  /// that one must find its place after this change.
  private func takeWaitingSave(_ id: DraftID) -> Operation? {
    guard let last = lanes[id]?.waiting.last, last.record != nil else { return nil }
    return lanes[id]?.waiting.removeLast()
  }

  private func enqueue(_ operation: Operation, _ answer: (@MainActor (Outcome) -> Void)?) {
    wait(for: operation, answer)
    lanes[operation.id, default: Lane()].waiting.append(operation)
    start(operation.id)
  }

  private func wait(for operation: Operation, _ answer: (@MainActor (Outcome) -> Void)?) {
    guard let answer else { return }
    operation.callers.append(FirstAnswer(within: timeout, late: .memory(.timeout), answer))
  }

  private func startAll() {
    if mustClear, !isClearing {
      startClearing()
    } else {
      for id in Array(lanes.keys) { start(id) }
    }
    if isIdle {
      for caller in idleCallers { caller.send(()) }
      idleCallers = []
    }
  }

  private func start(_ id: DraftID) {
    guard !mustClear, !isClearing, let lane = lanes[id], lane.running == nil,
      let next = lane.waiting.first
    else { return }
    lanes[id]?.waiting.removeFirst()
    lanes[id]?.running = next
    let storage = storage
    let watch = Task { [timeout] in
      try? await Task.sleep(nanoseconds: ShellOptions.nanoseconds(timeout))
      guard !Task.isCancelled else { return }
      next.isReported = true
      report(failure(next, "The storage did not answer in time."))
    }
    Task {
      var problem: (any Error)?
      do {
        if let record = next.record {
          try await storage.save(record)
        } else {
          try await storage.remove(destinationID: id.destinationID, key: id.key)
        }
      } catch { problem = error }
      watch.cancel()
      ended(next, problem)
    }
  }

  private func ended(_ operation: Operation, _ problem: (any Error)?) {
    let id = operation.id
    lanes[id]?.running = nil
    if lanes[id]?.waiting.isEmpty == true { lanes[id] = nil }
    if let problem {
      if !operation.isReported { report(failure(operation, Self.describe(problem))) }
      operation.finish(.memory(.failed))
    } else {
      confirmed[id] = operation.record?.revision
      operation.finish(.disk)
    }
    if mustClear || lanes.isEmpty { startAll() } else { start(id) }
  }

  private func startClearing() {
    guard lanes.values.allSatisfy({ $0.running == nil }) else { return }
    mustClear = false
    isClearing = true
    let callers = clearCallers
    clearCallers = []
    let storage = storage
    Task {
      let result: Result<Void, any Error>
      do { result = .success(try await storage.removeAll()) } catch { result = .failure(error) }
      confirmed = [:]
      isClearing = false
      for caller in callers { caller.send(result) }
      startAll()
    }
  }

  private func failure(_ operation: Operation, _ message: String) -> DraftStorageFailure {
    failure(operation.record == nil ? .remove : .save, operation.id, message)
  }

  private func failure(
    _ kind: DraftStorageFailure.Operation, _ id: DraftID, _ message: String
  ) -> DraftStorageFailure {
    let effect =
      kind == .save
      ? "The text is in memory only, until the next save works."
      : "The old text can come back when the app starts again."
    return DraftStorageFailure(
      operation: kind, destinationID: id.destinationID, key: id.key, message: "\(message) \(effect)")
  }

  /// The text of a foreign error can contain a draft, so only its domain and code go further.
  static func describe(_ error: any Error) -> String {
    if let own = error as? DraftFileError { return own.localizedDescription }
    var cause = error as NSError
    if let inner = cause.userInfo[NSUnderlyingErrorKey] as? NSError { cause = inner }
    let reason =
      cause.domain == NSPOSIXErrorDomain ? String(cString: strerror(Int32(cause.code))) + ", " : ""
    return "The storage reported an error (\(reason)\(cause.domain) \(cause.code))."
  }
}
