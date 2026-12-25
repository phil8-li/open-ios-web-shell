#if os(macOS)
  import XCTest

  /// Invariant 2: a draft of 50,000 characters is there again after each way to lose a page.
  final class DraftTests: XCTestCase {
    private static let size = 50_000

    /// One round for each kind: type a new text, let something happen, come back, compare.
    @MainActor
    private func rounds(
      _ name: String, _ body: @escaping @MainActor (World, Stage, String, Invariant) async throws -> Void
    ) {
      scenario("2. A draft survives \(name)") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        for round in 1...Plan.rounds {
          let note = world.random.pick(world.server.ids)
          try await stage.open("/notes/\(note)")
          try await body(world, stage, world.random.text(Self.size, mark: "\(note) \(round)"), invariant)
        }
        invariant.check(world.server.postCount == 0, "something was sent")
        stage.close()
      }
    }

    @MainActor func testATabChange() {
      rounds("a tab change") { world, stage, text, invariant in
        try await stage.type(text)
        try await world.pause(upTo: 400)
        stage.selectTab("settings")
        try await stage.ready("/settings")
        let start = DispatchTime.now()
        stage.selectTab("notes")
        invariant.same(try await stage.typed, text, "tab change")
        invariant.sample("tab", milliseconds(since: start))
      }
    }

    @MainActor func testBack() {
      rounds("Back, and a link to the same note") { world, stage, text, invariant in
        let path = stage.web.url!.path
        try await stage.type(text)  // The page leaves before the client's 250 ms are over.
        try await stage.open("/notes")
        try await stage.until("the list says that \(path) is not saved") {
          await stage.peek("document.querySelector('a[href=\"\(path)\"] .badge').hidden") == "false"
        }
        let start = DispatchTime.now()
        stage.back()
        try await stage.ready(path)
        invariant.same(try await stage.typed, text, "Back")
        invariant.sample("back", milliseconds(since: start))
        try await stage.open("/notes")
        try await stage.open(path)
        invariant.same(try await stage.typed, text, "link")
      }
    }

    @MainActor func testMemoryPressure() {
      rounds("the release of its tab") { world, stage, text, invariant in
        let path = stage.web.url!.path
        try await stage.type(text)
        try await stage.untilKept()
        stage.selectTab("settings")
        try await stage.ready("/settings")
        stage.warnAboutMemory()
        invariant.check(stage.webViewCount == 1, "the tab was not released")
        let start = DispatchTime.now()
        stage.selectTab("notes")
        try await stage.ready(path)
        invariant.same(try await stage.typed, text, "release")
        invariant.sample("release", milliseconds(since: start))
      }
    }

    /// The process ends at any time after an edit. What the page called kept must be there, or a newer text.
    @MainActor func testAKilledWebProcess() {
      rounds("the end of the web process") { world, stage, text, invariant in
        let path = stage.web.url!.path
        try await stage.type(text)
        try await stage.untilKept()
        let newer = "newer\n" + text
        var isNewerKept = false
        if world.random.below(2) == 0 {
          try await stage.type(newer)
          try await world.pause(upTo: 500)
          isNewerKept = await stage.kept == Stage.isKept
        }
        let start = DispatchTime.now()
        stage.killWebProcess()
        try await stage.until("the end of the page") { stage.web.isLoading || !stage.retryTabs.isEmpty }
        // The host recovers by itself three times in a minute. After that the person taps Retry.
        if !stage.retryTabs.isEmpty { stage.retry() }
        try await stage.ready(path)
        let typed = try await stage.typed
        invariant.check(
          typed == newer || (typed == text && !isNewerKept),
          "\(typed.count) characters \"\(typed.prefix(24))\" after a kill, the newer text was kept: \(isNewerKept)")
        invariant.sample("web-process", milliseconds(since: start))
      }
    }

    @MainActor func testOffline() {
      rounds("the loss of the connection") { world, stage, text, invariant in
        let path = stage.web.url!.path
        await world.server.stop()
        try await stage.type(text)
        try await stage.untilKept()
        stage.killWebProcess()  // Now the page cannot load again.
        try await stage.until("Retry") { !stage.retryTabs.isEmpty }
        try await world.server.start()
        stage.retry()
        try await stage.ready(path)
        invariant.same(try await stage.typed, text, "offline")
      }
    }

    /// The person is offline and taps a link right after the last word. The page stays behind Retry.
    @MainActor func testALinkWhileOffline() {
      rounds("a link that cannot load") { world, stage, text, invariant in
        let path = stage.web.url!.path
        await world.server.stop()
        try await stage.type(text)
        try await stage.follow("/notes")
        try await stage.until("Retry") { !stage.retryTabs.isEmpty }
        try await world.server.start()
        stage.retry()
        try await stage.ready("/notes")
        try await stage.open(path)
        invariant.same(try await stage.typed, text, "a link while offline")
      }
    }

    /// A second process is the app. It types, and this one ends it with SIGKILL at any time.
    @MainActor func testAKilledApp() {
      scenario("2. A draft survives the end of the app") { world, invariant in
        for round in 1...(Plan.isStress ? Plan.rounds : 1) {  // Each one starts a program, which is slow.
          let app = try HostProcess(world, job: "type \(world.random.next() >> 1)")
          var confirmed: String?
          let wait = (Plan.isStress ? 4 : 2) + world.random.below(5)
          while let line = await app.nextLine() {
            if line.hasPrefix("typed "), line.hasSuffix(" \(wait)") { break }
            if line.hasPrefix("kept ") { confirmed = String(line.dropFirst(5)) }
          }
          try await world.pause(upTo: 120)
          for line in await app.end() where line.hasPrefix("kept ") { confirmed = String(line.dropFirst(5)) }
          let start = DispatchTime.now()
          let stage = try world.stage()
          try await stage.ready("/notes")
          try await stage.open("/notes/bread")
          let typed = try await stage.typed
          invariant.sample("app", milliseconds(since: start))
          let mark = typed.prefix { $0 != "\n" }.split(separator: " ")
          let edit = mark.count == 3 ? Int(mark[2]) ?? -1 : -1
          let last = confirmed.flatMap { Int($0.split(separator: " ").last ?? "") } ?? -1
          invariant.check(last >= 0 && edit >= last, "round \(round): edit \(edit) came back, \(last) was kept")
          invariant.check(edit < 0 || typed.count == Self.size, "round \(round): \(typed.count) characters came back")
          stage.close()
          try FileManager.default.removeItem(at: world.drafts)
        }
        invariant.check(world.server.postCount == 0, "something was sent")
      }
    }
  }

  /// This test is the app when `HostProcess` starts it. Otherwise it does nothing.
  final class HostProcessTests: XCTestCase {
    @MainActor func testRunsAsTheApp() {
      guard let origin = Plan.hostOrigin, let folder = Plan.hostFolder, let job = Plan.hostJob else { return }
      let done = expectation(description: "killed")
      Task { @MainActor in
        do {
          let words = job.split(separator: " ").map(String.init)
          var random = Seeded(UInt64(words[1])!)
          let stage = try Stage(
            NotesHost(origin: origin, drafts: URL(fileURLWithPath: folder), isLoopbackAllowed: true))
          try await stage.ready("/notes")
          try await stage.open("/notes/bread")
          if words[0] == "save" {
            try await stage.type("bread save \(words[1])")
            try await stage.untilKept()
            say("typed")
            try await stage.tapSave()
          } else {
            for edit in 0..<10_000 {
              let mark = "bread text \(edit)"
              try await stage.type(random.text(50_000, mark: mark))
              say("typed \(mark)")
              if edit < 3 || random.below(2) == 0 {
                try await stage.untilKept()
                say("kept \(mark)")
              } else {
                try await Task.sleep(nanoseconds: UInt64(random.below(300)) * 1_000_000)
              }
            }
          }
          try await Task.sleep(nanoseconds: 60_000_000_000)
        } catch { say("stopped \(error)") }
        done.fulfill()
      }
      waitForExpectations(timeout: 120)
    }
  }

  private func say(_ line: String) { FileHandle.standardOutput.write(Data("app: \(line)\n".utf8)) }

  @MainActor
  final class HostProcess {
    private let process = Process()
    private let said = Lines()

    init(_ world: World, job: String) throws {
      let out = Pipe()
      if let command = Plan.hostCommand {
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exec \(command)"]
      } else {
        // The same test bundle again, with one test.
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["-XCTest", "AdaptiveAppTests.HostProcessTests/testRunsAsTheApp",
          Bundle(for: HostProcessTests.self).bundlePath]
      }
      process.environment = ProcessInfo.processInfo.environment.merging([
        "ADAPTIVE_APP_HOST_ORIGIN": world.origin, "ADAPTIVE_APP_HOST_FOLDER": world.drafts.path,
        "ADAPTIVE_APP_HOST_JOB": job,
      ]) { $1 }
      process.standardOutput = out
      out.fileHandleForReading.readabilityHandler = { [said] file in
        let data = file.availableData
        if data.isEmpty { file.readabilityHandler = nil }
        said.add(data)
      }
      try process.run()
    }

    /// The next thing the app said, or `nil` after its end.
    func nextLine() async -> String? {
      while true {
        let (line, isClosed) = said.take()
        if line != nil || isClosed { return line }
        try? await Task.sleep(nanoseconds: 1_000_000)
      }
    }

    /// SIGKILL: the app gets no time for anything. Returns what it said before.
    func end() async -> [String] {
      kill(process.processIdentifier, SIGKILL)
      var rest: [String] = []
      while let line = await nextLine() { rest.append(line) }
      process.waitUntilExit()
      return rest
    }
  }

  /// What the app printed, line by line. An empty read is its end.
  private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var rest = Data()
    private var isClosed = false

    func add(_ data: Data) {
      lock.withLock {
        isClosed = data.isEmpty
        rest += data
        while let end = rest.firstIndex(of: 10) {
          let line = String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
          if line.hasPrefix("app: ") { lines.append(String(line.dropFirst(5))) }
          rest = Data(rest[(end + 1)...])
        }
      }
    }
    func take() -> (line: String?, isClosed: Bool) {
      lock.withLock { lines.isEmpty ? (nil, isClosed) : (lines.removeFirst(), false) }
    }
  }
#endif
