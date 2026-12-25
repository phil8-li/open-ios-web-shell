#if os(macOS)
  import XCTest

  /// The same note in more than one place: another device, another page, a draft that waited, a text over the limit.
  /// "Saved" must mean that the server has the text on screen, and no text goes away without a question.
  final class ConflictTests: XCTestCase {
    private static let changed = "This note changed on the server"

    /// The draft is from version 1, and another device saved version 2 or 3 before the page came back.
    @MainActor private func checkQuestion(
      _ world: World, _ stage: Stage, _ mine: String, _ theirs: String, _ invariant: Invariant, _ place: String
    ) async throws {
      try await stage.until("an answer") { await !stage.problem.isEmpty }
      let problem = await stage.problem
      invariant.check(problem.hasPrefix(Self.changed), "\(place): the page says \"\(problem)\"")
      invariant.same(try await stage.typed, mine, "\(place), on the page")
      invariant.same(world.server.note("bread").text, theirs, "\(place), on the server")
      invariant.same(stage.draftText("bread") ?? "none", mine, "\(place), in the app")
    }

    @MainActor func testOtherWriters() {
      scenario("   Two writers: no text is replaced without a question") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        // Another device saved the note after this page was opened.
        try await stage.open("/notes/bread")
        world.server.change("bread", to: "from another device")
        try await stage.type("mine")
        try await stage.tapSave()
        try await stage.until("a warning") { await stage.problem.hasPrefix("This note changed") }
        invariant.same(world.server.note("bread").text, "from another device", "the other text")
        try await stage.tapSave()
        try await stage.untilSaved()
        invariant.same(world.server.note("bread").text, "mine", "the second tap")

        // The person writes in a newer page of the same note, and then goes Back to the older one.
        try await stage.type("first page")
        try await stage.untilKept()
        try await stage.open("/notes")
        try await stage.open("/notes/bread")
        try await stage.type("newer page")
        try await stage.untilKept()
        stage.back()
        try await stage.ready("/notes")
        stage.back()
        try await stage.ready("/notes/bread")
        try await stage.until("the newer text") { try await stage.typed == "newer page" }
        invariant.same(try await stage.typed, "newer page", "Back to an old page")

        // The person writes at once, while that page still reads what the server and the app have.
        world.server.answerReads(after: 0.4)
        try await stage.open("/notes")
        world.server.change("bread", to: "from another device again")
        stage.back()
        try await stage.ready("/notes/bread")
        try await stage.type("typed at once")
        try await Task.sleep(nanoseconds: 900_000_000)
        invariant.same(try await stage.typed, "typed at once", "a text that was typed during a load")
        world.server.answerReads(after: 0)
        try await stage.untilKept()

        try await stage.tapSave()
        try await stage.until("a warning") { await stage.problem.hasPrefix(Self.changed) }
        invariant.same(world.server.note("bread").text, "from another device again", "the text that came during the load")

        // An answer that this page does not know is not a success.
        world.server.fail(with: .answer(status: 200, outcome: "later"))
        try await stage.tapSave()
        try await stage.until("the page does not know") { await stage.problem.hasPrefix("The server did not confirm") }
        invariant.check(stage.draftText("bread") == "typed at once", "the draft is gone after an unknown answer")
        stage.close()
      }
    }

    /// Two crossings of a kill and another device. In both, the person decides which text stays.
    @MainActor func testAnotherDeviceDuringAKill() {
      scenario("   A draft from an older version replaces nothing without a question") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        for round in 1...Plan.rounds {
          // The server got this save. Then the page ended, and another device wrote a newer text.
          let first = "bread first \(round)", newer = "newer from another device \(round)"
          try await stage.type(first)
          let count = world.server.ledger.count
          world.server.fail(with: .holdAnswer)
          try await stage.tapSave()
          try await stage.until("the server has it") { world.server.ledger.count == count + 1 }
          world.server.change("bread", to: newer)
          try await stage.restartPage("/notes/bread")
          try await self.checkQuestion(world, stage, first, newer, invariant, "a save before the kill")
          try await stage.tap("other")
          try await stage.untilSaved()
          invariant.same(try await stage.typed, newer, "the other copy")
          invariant.check(stage.draft("bread") == nil, "the draft is still there")

          // The same without a kill: only the answer is lost.
          let lost = "bread lost \(round)", late = "late from another device \(round)"
          try await stage.type(lost)
          world.server.fail(with: .holdAnswer)
          try await stage.tapSave()
          try await stage.until("the server has it") { world.server.ledger.count == count + 2 }
          try await stage.tapCancel()
          try await stage.until("the page does not know") { await stage.problem.hasPrefix("The server did not confirm") }
          world.server.change("bread", to: late)
          try await stage.tapSave()
          try await stage.until("an answer") { await stage.kept != "Saving the note…" }
          try await self.checkQuestion(world, stage, lost, late, invariant, "a second try")
          try await stage.tap("other")
          try await stage.untilSaved()

          // Nothing was sent yet. The draft waited while another device wrote.
          let mine = "bread draft \(round)", theirs = "important from another device \(round)"
          try await stage.type(mine)
          try await stage.untilKept()
          world.server.change("bread", to: theirs)
          try await stage.restartPage("/notes/bread")
          try await self.checkQuestion(world, stage, mine, theirs, invariant, "a draft that waited")
          try await stage.type(mine + ", more")
          invariant.check(await stage.problem.hasPrefix(Self.changed), "the warning is gone after the next letter")
          try await stage.tapSave()
          try await stage.untilSaved()
          invariant.same(world.server.note("bread").text, mine + ", more", "after the answer of the person")
        }
        stage.close()
      }
    }

    /// Another page of the app changed or saved the draft of this page.
    @MainActor func testTwoDrafts() {
      scenario("   Two drafts of a note: each button does what it says") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        @MainActor func conflict(_ mine: String, _ other: String?) async throws {
          try await stage.type(mine)
          try await stage.untilKept()
          try await stage.writeDraft("bread", other)
          try await stage.type(mine + "!")
          try await stage.until("the question") { await stage.problem == "This device has another copy of this note" }
          try await stage.tapSave()
          invariant.check(world.server.postCount == 0, "a save during the question")
        }
        try await conflict("mine", "the other draft")
        try await stage.tap("mine")
        try await stage.untilKept()
        invariant.same(stage.draftText("bread") ?? "none", "mine!", "Keep this text")

        try await conflict("mine again", "the other draft again")
        try await stage.tap("other")
        try await stage.untilKept()
        invariant.same(try await stage.typed, "the other draft again", "Use the other copy")
        invariant.same(stage.draftText("bread") ?? "none", "the other draft again", "its draft")

        // The other page saved its text, so there is no other draft. The other copy is what the server has now.
        try await conflict("page 1", nil)
        world.server.change("bread", to: "saved by another page")
        await world.server.stop()
        try await stage.tap("other")
        try await stage.until("a message") { await stage.problem.hasPrefix("The other copy did not load") }
        invariant.same(try await stage.typed, "page 1!", "without a connection")
        try await world.server.start()
        try await stage.tap("other")
        try await stage.untilSaved()
        invariant.same(try await stage.typed, "saved by another page", "the copy of the server")
        invariant.check(stage.draft("bread") == nil, "the draft is still there")

        // Nobody knows which version this draft began with, so the page asks.
        try await stage.writeDraft("bread", "two\nlines", hasVersion: false)
        try await stage.restartPage("/notes/bread")
        invariant.same(try await stage.typed, "two\nlines", "a draft without a version")
        invariant.check(await stage.problem.hasPrefix(Self.changed), "no question about a draft without a version")
        stage.close()
      }
    }

    @MainActor func testLimits() {
      scenario("   A text over a limit stays on the page, and an older draft never replaces it silently") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")

        // Back shows the page again. The field is the only place that has the text.
        let long = String(repeating: "草", count: 100_000)
        try await stage.open("/notes/seed-order")
        try await stage.type(long)
        try await stage.until("refused") { await stage.kept.contains("KB too long to keep a copy") }
        try await stage.open("/notes")
        stage.back()
        try await stage.ready("/notes/seed-order")
        try await Task.sleep(nanoseconds: 300_000_000)
        invariant.same(try await stage.typed, long, "a long text after Back")
        try await stage.open("/notes")

        // As long as a draft can be. The page says so while the person types, not first at Save, when the id must fit.
        try await stage.open("/notes/bike-repair")
        let full = String(repeating: "a", count: 262_144 - 35)
        try await stage.type(full + "a")
        try await stage.until("refused", seconds: 5) { await stage.kept.contains("KB too long to keep a copy") }
        try await stage.type(full)
        try await stage.untilKept()
        world.server.fail(with: .holdAnswer)
        try await stage.tapSave()
        try await stage.until("the server has it") { world.server.ledger.count == 1 }
        invariant.check(
          stage.draft("bike-repair")?.contains(world.server.saveIDs[0]) == true, "the id of the save did not fit")
        try await stage.tapCancel()
        try await stage.until("the page does not know") { await stage.problem.hasPrefix("The server did not confirm") }
        try await stage.tapSave()
        try await stage.untilSaved()

        // An old draft, then a text that the app refuses and the server takes. The page ends before the answer.
        try await stage.open("/notes")
        try await stage.open("/notes/bread")
        try await stage.type("small old draft")
        try await stage.untilKept()
        let large = String(repeating: "b", count: 300_000)
        try await stage.type(large)
        try await stage.until("refused") { await stage.kept.contains("KB too long to keep a copy") }
        invariant.same(try await stage.typed, large, "a long text")
        invariant.same(stage.draftText("bread") ?? "none", "small old draft", "the older draft")
        world.server.fail(with: .holdAnswer)
        try await stage.tapSave()
        try await stage.until("the server has it") { world.server.ledger.count == 2 }
        try await stage.restartPage("/notes/bread")
        try await self.checkQuestion(world, stage, "small old draft", large, invariant, "an old draft")
        try await stage.tap("other")
        try await stage.untilSaved()
        invariant.same(try await stage.typed, large, "the long text of the server")

        // More than one message to the app can hold.
        let posts = world.server.postCount
        try await stage.type(String(repeating: "c", count: 1_200_000))
        try await stage.until("refused") { await stage.kept.contains("KB too long to keep a copy") }
        try await stage.tapSave()
        try await stage.until("an answer") { await !stage.problem.isEmpty }
        let problem = await stage.problem
        invariant.check(problem.hasPrefix("The note is too long. Nothing was sent"), "the page says \"\(problem)\"")
        invariant.check(world.server.postCount == posts, "it was sent")
        stage.close()
      }
    }
  }
#endif
