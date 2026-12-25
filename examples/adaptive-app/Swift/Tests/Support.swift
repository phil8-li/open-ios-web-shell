#if os(macOS)
  import Foundation
  import XCTest

  /// The same seed gives the same run.
  struct Seeded: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
    mutating func pick<T>(_ all: [T]) -> T { all[Int(next() % UInt64(all.count))] }
    mutating func below(_ limit: Int) -> Int { Int(next() % UInt64(limit)) }

    /// Invented text with exactly this many characters as a reader counts them.
    mutating func text(_ count: Int, mark: String) -> String {
      let pieces: [(String, Int)] = [
        ("stone ", 6), ("bridge ", 7), ("water, ", 7), ("later\n", 6), ("a\u{301}rbol ", 6), ("草稿文字", 4),
        ("明天早上出发。", 7), ("山路很滑", 4), ("🌧️", 1), ("👩🏽‍🚀", 1), ("👨‍👩‍👧", 1), ("🇳🇴", 1),
      ]
      var text = mark + "\n"
      var left = count - text.count
      while left >= 7 { let (piece, size) = pick(pieces); text += piece; left -= size }
      return text + String(repeating: ".", count: max(0, left))
    }
  }

  /// Values from the command line of `npm test` and `npm run stress`.
  enum Plan {
    private static let values = ProcessInfo.processInfo.environment
    static let isStress = values["ADAPTIVE_APP_ROUNDS"] != nil
    /// Seconds for one scenario. CI stops the whole job after 25 minutes, and then nobody learns which test hung.
    static let timeout = isStress ? 7_200.0 : 300
    static let rounds = Int(values["ADAPTIVE_APP_ROUNDS"] ?? "") ?? 2
    static let seed = UInt64(values["ADAPTIVE_APP_SEED"] ?? "") ?? 1
    static let results = values["ADAPTIVE_APP_RESULTS"].map { URL(fileURLWithPath: $0) }
    static let pictures = values["ADAPTIVE_APP_PICTURES"].map { URL(fileURLWithPath: $0) }
    static let hostOrigin = values["ADAPTIVE_APP_HOST_ORIGIN"]
    static let hostFolder = values["ADAPTIVE_APP_HOST_FOLDER"]
    static let hostJob = values["ADAPTIVE_APP_HOST_JOB"]
    static let hostCommand = values["ADAPTIVE_APP_HOST_COMMAND"]
  }

  /// Counts what was checked, so that a line without checks cannot look like success.
  @MainActor
  final class Invariant {
    private let name: String
    private var checks = 0
    private var problems: [String] = []
    private var samples: [String: [Double]] = [:]
    private var trace: [String] = []
    private(set) var isFinished = false
    init(_ name: String) { self.name = name }

    func check(_ isTrue: Bool, _ problem: @autoclosure () -> String) {
      checks += 1
      if !isTrue { problems.append(problem()) }
    }
    func same(_ text: String, _ expected: String, _ place: String) {
      check(
        text == expected,
        "\(place): \(text.count) characters \"\(text.prefix(24))\" in place of \(expected.count) \"\(expected.prefix(24))\"")
    }
    /// What the test did, and what it saw then. Only a failure prints it.
    func note(_ line: String) { trace.append("\(trace.count + 1). \(line)") }
    func sample(_ id: String, _ value: Double) { samples[id, default: []].append(value) }

    /// Prints one line, writes it for the report, and fails the test if anything was wrong or nothing was checked.
    func finish(file: StaticString = #filePath, line: UInt = #line) {
      isFinished = true
      let isGood = problems.isEmpty && checks > 0
      print("\(isGood ? "ok  " : "FAIL") \(name): \(checks) checks, \(problems.count) problems, seed \(Plan.seed)")
      for problem in problems.prefix(5) { print("       \(problem)") }
      if !isGood { for line in trace.suffix(60) { print("       \(line)") } }
      if let results = Plan.results {
        let line: [String: Any] = [
          "name": name, "checks": checks, "problems": problems.count, "examples": Array(problems.prefix(20)),
          "samples": samples, "seed": Plan.seed, "trace": isGood ? [] : Array(trace.suffix(200)),
        ]
        let data = try! JSONSerialization.data(withJSONObject: line, options: .sortedKeys) + Data("\n".utf8)
        if let file = try? FileHandle(forWritingTo: results) {
          _ = try? file.seekToEnd()
          file.write(data)
          try? file.close()
        } else { try? data.write(to: results) }
      }
      if !isGood { XCTFail("\(name): \(problems.first ?? "nothing was checked")", file: file, line: line) }
    }
  }

  extension XCTestCase {
    /// Gives a test its own server, its own folder for drafts and one line for its invariant.
    @MainActor
    func scenario(
      _ name: String, file: StaticString = #filePath, line: UInt = #line,
      _ body: @escaping @MainActor (_ world: World, _ invariant: Invariant) async throws -> Void
    ) {
      let done = expectation(description: name)
      let invariant = Invariant(name)
      let work = Task { @MainActor in
        do {
          let world = try await World()
          defer { world.end() }
          try await body(world, invariant)
        } catch { invariant.check(false, "stopped: \(error)") }
        guard !invariant.isFinished else { return }  // It took too long, and the next test runs already.
        invariant.finish(file: file, line: line)
        done.fulfill()
      }
      waitForExpectations(timeout: Plan.timeout)
      guard !invariant.isFinished else { return }
      work.cancel()
      invariant.check(false, "no end after \(Int(Plan.timeout)) seconds")
      invariant.finish(file: file, line: line)
    }
  }

  @MainActor
  final class World {
    let server: NoteServer
    let origin: String
    let drafts: URL
    var random = Seeded(Plan.seed)

    init() async throws {
      server = try NoteServer()
      origin = try await server.start()
      drafts = FileManager.default.temporaryDirectory.appendingPathComponent("adaptive-app-\(UUID().uuidString)")
    }
    func host() -> NotesHost { NotesHost(origin: origin, drafts: drafts, isLoopbackAllowed: true) }
    func stage() throws -> Stage { try Stage(host()) }
    /// The app on another device: the same server, and no drafts.
    func otherStage() throws -> Stage {
      try Stage(NotesHost(origin: origin, drafts: otherDrafts, isLoopbackAllowed: true))
    }
    private var otherDrafts: URL { drafts.appendingPathExtension("other") }
    func pause(upTo milliseconds: Int) async throws {
      try await Task.sleep(nanoseconds: UInt64(random.below(milliseconds + 1)) * 1_000_000)
    }
    func end() {
      let server = server
      Task { await server.stop() }
      try? FileManager.default.removeItem(at: drafts)
      try? FileManager.default.removeItem(at: otherDrafts)
    }
  }

  func milliseconds(since start: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
  }
#endif
