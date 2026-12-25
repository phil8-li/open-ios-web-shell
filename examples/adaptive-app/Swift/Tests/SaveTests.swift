#if os(macOS)
  import XCTest

  /// Invariants 3 and 5: one save for one tap, and nothing without a tap.
  final class SaveTests: XCTestCase {
    /// Every text of these tests is new, so the same text twice in the ledger is the same save twice.
    @MainActor private func checkLedger(_ world: World, _ expected: [String], _ invariant: Invariant) {
      let texts = world.server.ledger.map(\.text)
      invariant.check(Set(texts).count == texts.count, "\(texts.count - Set(texts).count) saves ran twice")
      invariant.check(texts == expected, "saved \(texts.suffix(3)), expected \(expected.suffix(3))")
    }

    /// The server has the note, but the web process ends before the answer.
    @MainActor func testAKillBetweenRequestAndAnswer() {
      scenario("3. A save runs once when the page ends before the answer") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        var expected: [String] = []
        for round in 1...Plan.rounds {
          let note = world.random.pick(world.server.ids)
          try await stage.open("/notes/\(note)")
          let text = "\(note) save \(round) 草稿 👩🏽‍🚀"
          try await stage.type(text)
          world.server.fail(with: .holdAnswer)
          try await stage.tapSave()
          try await stage.until("the server has it") { world.server.ledger.count == expected.count + 1 }
          expected.append(text)
          invariant.check(
            stage.draft(note)?.contains(world.server.saveIDs.last ?? "?") == true,
            "the server knew the id of the save before the app kept it")
          try await stage.restartPage("/notes/\(note)")
          try await self.saveAgain(stage)
          invariant.same(try await stage.typed, text, "after the save")
          await self.checkDraft(stage, note, invariant)
          self.checkLedger(world, expected, invariant)
        }
        stage.close()
      }
    }

    /// Nobody knows whether the first try arrived, so the next one after a restart must be the same save.
    @MainActor func testTheSameSaveAfterARestart() {
      scenario("3. A save without an answer has the same id after a restart") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        for round in 1...Plan.rounds {
          try await stage.type("bread again \(round)")
          world.server.fail(with: .breakBeforeSave)
          try await stage.tapSave()
          try await stage.until("the page does not know") { await stage.problem.hasPrefix("The server did not confirm") }
          try await stage.restartPage("/notes/bread")
          invariant.check(await stage.problem.hasPrefix("The server did not confirm"), "the page forgot the open save")
          try await stage.tapSave()
          try await stage.untilSaved()
          let ids = world.server.saveIDs.suffix(2)
          invariant.check(ids.count == 2 && Set(ids).count == 1, "the second try had another id")
          invariant.same(world.server.note("bread").text, "bread again \(round)", "the saved note")
        }
        stage.close()
      }
    }

    /// A person who sees a note that is not saved taps Save. One that is saved has no active button.
    @MainActor private func saveAgain(_ stage: Stage) async throws {
      if await stage.kept != "Saved" { try await stage.tapSave() }
      try await stage.untilSaved()
    }

    /// A draft that stays after its save would come back later in place of a newer text.
    @MainActor private func checkDraft(_ stage: Stage, _ note: String, _ invariant: Invariant) async {
      try? await stage.until("no draft", seconds: 3) { stage.draft(note) == nil }
      invariant.check(stage.draft(note) == nil, "the draft of \(note) is still there after the save")
    }

    /// The same with the whole app, which ends with SIGKILL while its request is open.
    @MainActor func testAKilledAppBetweenRequestAndAnswer() {
      scenario("3. A save runs once when the app ends before the answer") { world, invariant in
        var expected: [String] = []
        for round in 1...Plan.rounds {
          let seed = world.random.next() >> 1
          let isLate = round % 2 == 0
          world.server.fail(with: isLate ? .breakBeforeSave : .holdAnswer)
          let before = world.server.postCount
          let app = try HostProcess(world, job: "save \(seed)")
          while let line = await app.nextLine(), line != "typed" {}
          let deadline = Date().addingTimeInterval(20)
          while world.server.postCount == before, Date() < deadline {
            try await Task.sleep(nanoseconds: 2_000_000)
          }
          _ = await app.end()
          let text = "bread save \(seed)"
          let stage = try world.stage()
          try await stage.ready("/notes")
          try await stage.open("/notes/bread")
          invariant.same(try await stage.typed, text, "after the end of the app")
          invariant.check(world.server.postCount == before + 1, "the app sent something by itself after a new start")
          try await self.saveAgain(stage)
          await self.checkDraft(stage, "bread", invariant)
          expected.append(text)
          self.checkLedger(world, expected, invariant)
          stage.close()
        }
      }
    }

    /// Lost answers, broken connections and Cancel, each followed by another tap or by more text.
    @MainActor func testSavesThatFail() {
      scenario("3. A save runs once after a cancel or a lost answer") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/seed-order")
        var expected: [String] = []
        for round in 1...Plan.rounds * 4 {
          let text = "seed-order save \(round)"
          let isStored = round % 2 == 0
          try await stage.type(text)
          world.server.fail(with: isStored ? .holdAnswer : .breakBeforeSave)
          let before = world.server.postCount
          try await stage.tapSave()
          try await stage.until("the request") { world.server.postCount == before + 1 }
          if isStored {
            expected.append(text)
            try await stage.until("the server has it") { world.server.ledger.count == expected.count }
            try await stage.tapCancel()
          }
          try await stage.until("the page does not know") { await stage.problem.hasPrefix("The server did not confirm") }
          if world.random.below(2) == 0 {  // The person writes more before the next try. That is a new save.
            let more = text + " and more"
            try await stage.type(more)
            expected.append(more)
          } else if !isStored { expected.append(text) }
          try await stage.tapSave()
          try await stage.untilSaved()
          self.checkLedger(world, expected, invariant)
        }
        stage.close()
      }
    }

    @MainActor func testOffline() {
      scenario("5. Offline, typing goes on and nothing is sent without a tap") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        for round in 1...Plan.rounds {
          try await stage.open("/notes/reading-group")
          let sent = world.server.postCount
          let saved = world.server.ledger.count
          await world.server.stop()
          let text = "reading-group offline \(round)"
          try await stage.type(text)
          try await stage.untilKept()
          try await stage.tapSave()
          try await stage.until("an answer") { await !stage.problem.isEmpty }
          let problem = await stage.problem
          invariant.check(problem.contains("Nothing was sent"), "the page says \"\(problem)\"")
          try await stage.type(text + ", more")
          try await stage.untilKept()
          try await world.server.start()
          // The connection is back. The app comes to the front, the person changes tabs and goes through the pages.
          stage.leaveAndReturn()
          stage.selectTab("settings")
          try await stage.ready("/settings")
          stage.selectTab("notes")
          try await stage.open("/notes")
          try await stage.open("/notes/reading-group")
          try await Task.sleep(nanoseconds: 300_000_000)
          invariant.check(world.server.postCount == sent, "\(world.server.postCount - sent) requests without a tap")
          invariant.same(try await stage.typed, text + ", more", "after the connection came back")
          try await stage.tapSave()
          try await stage.untilSaved()
          invariant.check(world.server.ledger.count == saved + 1, "the tap did not save once")
        }
        stage.close()
      }
    }

    @MainActor func testWithoutTheApp() {
      scenario("   In a browser the page works, and says that no copy is kept") { world, invariant in
        let stage = try Stage(world.host(), hasBridge: false)
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        try await stage.type("in a browser")
        let kept = await stage.kept  // At once, because "Keeping a copy" would be wrong here.
        invariant.check(kept.contains("No copy is kept"), "the page says \"\(kept)\"")
        world.server.fail(with: .answer(status: 500, outcome: "saved"))
        try await stage.tapSave()
        try await stage.until("the page does not know") { await stage.problem.hasPrefix("The server did not confirm") }
        invariant.check(await stage.peek("getComputedStyle(document.querySelector('.places')).display") == "flex",
          "the page does not show its own links")
        try await stage.tapSave()
        try await stage.untilSaved()
        invariant.same(world.server.note("bread").text, "in a browser", "the saved note")
        stage.close()
      }
    }
  }
#endif
