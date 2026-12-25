#if os(macOS)
  import WebShell
  import XCTest

  /// Invariant 1: after quick navigations, many of which cancel the one before, the page, the selected tab and the bridge agree.
  final class NavigationTests: XCTestCase {
    @MainActor func testQuickNavigations() {
      scenario("1. The page, the tab and the bridge agree") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        world.server.answerPages(after: 0.03)  // So a load can be cancelled while it runs.
        let total = Plan.isStress ? Plan.rounds * 10 : 200
        var tab = "notes"
        var done = 0
        var late = 0
        var link: String?  // The last step, if it was a link from another app.
        var steps: [String] = []
        invariant.note("start: \(await stage.look())")
        while done < total {
          let first = steps.count
          for _ in 0..<(1 + world.random.below(6)) {
            done += 1
            link = nil
            switch world.random.below(9) {
            case 0...2:  // The tab bar.
              tab = world.random.pick(["notes", "settings"])
              steps.append("tab \(tab)")
              stage.selectTab(tab)
            case 3...5:  // A link in the page.
              guard !stage.web.isLoading, stage.web.url?.path.hasPrefix("/\(tab)") == true else { continue }
              let path = tab == "settings" ? "/settings"
                : world.random.pick(["/notes"] + world.server.ids.map { "/notes/\($0)" })
              steps.append("link \(path)")
              try await stage.follow(path)
            case 6...7:  // Back, also while another page loads. That cancels it.
              steps.append("back")
              stage.back()
            default:  // A link from another app.
              let note = world.random.pick(world.server.ids)
              steps.append("deep link \(note)")
              invariant.check(
                stage.openLinkFromAnotherApp(URL(string: "\(world.origin)/notes/\(note)")!), "a deep link was refused")
              tab = "notes"
              link = "/notes/\(note)"
            }
            try await world.pause(upTo: 40)
          }
          let burst = steps[first...].joined(separator: ", ")
          do { try await self.settle(stage) } catch {
            invariant.note("\(burst): \(await stage.look())")
            throw TestError("\(error), \(stage.diagnosis), after \(steps.suffix(8).joined(separator: ", "))")
          }
          // A page that was left before its scripts were there loads itself again. It has two seconds for that, and it is counted.
          var problems = await self.disagreements(stage, tab, link)
          let deadline = Date().addingTimeInterval(2)
          if !problems.isEmpty { late += 1 }
          while !problems.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            problems = await self.disagreements(stage, tab, link)
          }
          invariant.note("\(burst): \(await stage.look())")
          invariant.check(
            problems.isEmpty, "\(problems.joined(separator: "; ")), after \(steps.suffix(8).joined(separator: ", "))")
        }
        print("     \(done) navigations. \(late) pages loaded themselves again, the shell loaded \(stage.metrics.scriptRepairs)")
        invariant.sample("navigations", Double(done))
        invariant.sample("pages-that-loaded-themselves-again", Double(late))
        invariant.sample("pages-without-scripts", Double(stage.metrics.missingScripts))
        invariant.sample("repaired-pages", Double(stage.metrics.scriptRepairs))
        stage.close()
      }
    }

    /// Notes, Settings, a link to a note, Back, Notes, Settings twice, a link to another note: these steps once left the
    /// wrong page on screen. Here each one comes at its worst moment, and nothing is random. Then a second app does the
    /// same on the same server, while the page that the first one asked for last is still on its way.
    @MainActor func testTheFailedPathInTwoApps() {
      scenario("1. The path that failed once works in two apps, and the second gets nothing of the first") { world, invariant in
        var closed: (stage: Stage, metrics: ShellMetrics, epoch: String)?
        var seen: [Set<String>] = []
        for app in 1...2 {
          let stage = try (app == 1 ? world.stage() : world.otherStage())
          let names = Names()
          @discardableResult
          @MainActor func expect(_ step: String, _ tab: String, _ path: String, place: Double? = nil) async throws -> Look {
            do { try await self.settle(stage) } catch {
              invariant.note("app \(app), \(step): \(await stage.look(place: place))")
              throw error
            }
            var problems = await self.disagreements(stage, tab, path)
            let deadline = Date().addingTimeInterval(2)
            while !problems.isEmpty, Date() < deadline {
              try await Task.sleep(nanoseconds: 100_000_000)
              problems = await self.disagreements(stage, tab, path)
            }
            let look = await stage.look(place: place)
            invariant.note("app \(app), \(step): \(look)")
            invariant.check(problems.isEmpty, "app \(app), \(step): \(problems.joined(separator: "; "))")
            names.all.formUnion(["epoch \(look.epoch)", "document \(look.document)"].filter { !$0.hasSuffix(" ?") })
            return look
          }
          @MainActor func open(_ note: String) {
            let isOpen = stage.openLinkFromAnotherApp(URL(string: "\(world.origin)/notes/\(note)")!)
            invariant.check(isOpen, "app \(app): the link to \(note) was refused")
          }

          try await stage.ready("/notes")
          try await expect("start", "notes", "/notes")
          for note in world.server.ids { invariant.check(stage.draft(note) == nil, "app \(app) begins with a draft of \(note)") }
          if let closed {
            let answer = try await stage.js(
              """
              const reply = await window.__webShellBridge.request({ version: 2, type: "request", id: "from-before", epoch,
                method: "draft.load", params: { key: "bread" } })
              return reply.ok ? "an answer" : reply.error.code
              """, ["epoch": closed.epoch])
            invariant.same(answer, "stale-document", "a message of the first app")
          }

          // Settings answers late, when the link has already taken the person away.
          world.server.answerPages(after: 0.4)
          stage.selectTab("settings")
          try await Task.sleep(nanoseconds: 50_000_000)
          open("seed-order")
          try await Task.sleep(nanoseconds: 600_000_000)
          try await expect("Settings, and a link before it is there", "notes", "/notes/seed-order")
          world.server.answerPages(after: 0)
          try await stage.ready("/notes/seed-order")
          invariant.same(try await stage.typed, world.server.note("seed-order").text, "app \(app): the text of the server")
          let first = "app \(app)\n" + world.random.text(9_000, mark: "seed-order")
          try await stage.type(first)
          try await stage.untilKept()
          try await stage.restartPage("/notes/seed-order")
          let restarted = try await expect("the web process ended", "notes", "/notes/seed-order")
          invariant.same(try await stage.typed, first, "app \(app): after the web process ended")
          // The person goes on typing. Without that, a link to this page loads it again, and its draft brings the text back.
          let text = first + "more"
          try await stage.type(text)
          try await stage.untilKept()

          // Two ways to leave that the person takes back: a link of the page, and Back.
          world.server.answerPages(after: 0.5)
          try await stage.follow("/notes/ridge-trail")
          try await stage.until("the next page is on its way") { stage.isLoadingPage }
          open("seed-order")
          let stayed = try await expect("a link, taken back", "notes", "/notes/seed-order")
          stage.back()
          open("seed-order")
          try await Task.sleep(nanoseconds: 1_000_000_000)
          let still = try await expect("Back, taken back", "notes", "/notes/seed-order")
          invariant.check(
            stayed.document == restarted.document && still.document == restarted.document, "app \(app): the page loaded again")
          invariant.same(try await stage.typed, text, "app \(app): after two steps that were taken back")
          world.server.answerPages(after: 0)

          stage.back()
          try await expect("Back", "notes", "/notes")
          try await stage.ready("/notes")
          stage.selectTab("notes")
          try await expect("Notes", "notes", "/notes")
          for time in ["", " again"] {
            stage.selectTab("settings")
            try await stage.ready("/settings")
            try await expect("Settings\(time)", "settings", "/settings")
          }
          open("bread")
          try await expect("a link", "notes", "/notes/bread")
          try await stage.ready("/notes/bread")
          invariant.same(try await stage.typed, world.server.note("bread").text, "app \(app): the text of the server")

          // A tab change keeps the page. A warning about memory does not, and then the draft brings the text back.
          let bread = "app \(app)\n" + world.random.text(9_000, mark: "bread")
          try await stage.type(bread)
          try await stage.untilKept()
          try await stage.js(
            """
            const field = document.getElementById("text")
            field.scrollTop = field.scrollHeight / 2
            await new Promise(done => setTimeout(done, 300))
            return 0
            """)
          stage.selectTab("settings")
          try await stage.ready("/settings")
          stage.selectTab("notes")
          let back = try await expect("Settings and back", "notes", "/notes/bread", place: 0.5)
          invariant.check(back.scrollError.map { $0 < 0.03 } ?? false, "app \(app): a tab change moved the text by \(back.scrollError ?? -1)")
          invariant.same(try await stage.typed, bread, "app \(app): after a tab change")
          stage.selectTab("settings")
          try await stage.ready("/settings")
          stage.warnAboutMemory()
          invariant.check(stage.webViewCount == 1, "app \(app): the tab was not released")
          stage.selectTab("notes")
          try await stage.ready("/notes/bread")
          let returned = try await expect("a released tab", "notes", "/notes/bread", place: 0.5)
          invariant.check(returned.document != back.document, "app \(app): the released page is still there")
          invariant.same(try await stage.typed, bread, "app \(app): after the release")
          invariant.same(stage.draftText("seed-order") ?? "none", text, "app \(app): the other draft")

          if let closed { invariant.check(closed.stage.metrics == closed.metrics, "the first app went on after its end") } else {
            world.server.answerPages(after: 0.5)
            try await stage.follow("/notes/bike-repair")
            try await stage.until("the last page is on its way") { stage.isLoadingPage }
          }
          let epoch = stage.epoch
          stage.close()
          if app == 1 { closed = (stage, stage.metrics, epoch) }
          seen.append(names.all)
        }
        invariant.check(seen[0].isDisjoint(with: seen[1]), "both apps had \(seen[0].intersection(seen[1]))")
        invariant.check(world.server.postCount == 0, "something was sent")
      }
    }

    /// Rare ends of quick steps, made on purpose: Back shows a page that is older than the 16 that the shell remembers,
    /// or one that the person left before its scripts were there, and a script does not arrive.
    @MainActor func testPagesThatLoadAgain() {
      scenario("1. An old page behind Back and a page without its script work again") { world, invariant in
        let stage = try world.stage()
        try await stage.ready("/notes")
        try await stage.open("/notes/bread")
        try await stage.type("before")
        try await stage.open("/notes")
        // More pages than the shell remembers, and WebKit still has the first one in memory.
        for number in 0..<18 {
          let path = "/notes/\(world.server.ids[number % 4])"
          try await stage.js("window.isLeaving = true; setTimeout(() => location.replace(path)); return 0", ["path": path])
          try await stage.ready(path)
        }
        stage.back()
        try await stage.until("Back") { await stage.peek("location.pathname") == "/notes/bread" }
        try await Task.sleep(nanoseconds: 500_000_000)
        try await stage.ready("/notes/bread")
        invariant.same(try await stage.typed, "before", "the old page")
        try await stage.type("after")
        try await stage.untilKept()
        invariant.same(stage.draftText("bread") ?? "none", "after", "its draft")

        world.server.answerScripts(after: 0.4)
        try await stage.follow("/notes/seed-order")
        try await stage.until("the page without scripts") {
          (try? await stage.js("return location.pathname", seconds: 1)) == "/notes/seed-order"
        }
        try await stage.js("setTimeout(() => { location.href = '/settings' }); return 0")
        try await stage.until("the next page") { stage.web.url?.path == "/settings" && !stage.web.isLoading }
        world.server.answerScripts(after: 0)
        stage.back()
        try await stage.ready("/notes/seed-order")
        try await stage.type("after an early Back")
        try await stage.untilKept()
        invariant.same(stage.draftText("seed-order") ?? "none", "after an early Back", "a page that was left early")

        world.server.breakScripts(2)
        try await stage.open("/notes/bike-repair")
        try await stage.type("after a broken script")
        try await stage.untilKept()
        invariant.same(stage.draftText("bike-repair") ?? "none", "after a broken script", "the page without its script")

        // The third try was the last one. After that, the page stays as it is and nothing goes on in it.
        try await stage.open("/notes")
        try await stage.js("sessionStorage.setItem('repairs', '3'); return 0")
        world.server.breakScripts(1)
        try await stage.follow("/notes/ridge-trail")
        try await Task.sleep(nanoseconds: 1_200_000_000)
        invariant.same(await stage.peek("location.pathname + sessionStorage.getItem('repairs')"), "/notes/ridge-trail3", "after the last try")
        stage.close()
      }
    }

    /// Epochs and documents that one app had.
    @MainActor private final class Names { var all: Set<String> = [] }

    @MainActor private func settle(_ stage: Stage) async throws {
      var quietSince: Date?
      try await stage.until("a quiet page") {
        if !stage.retryTabs.isEmpty, stage.retryTabs.contains(stage.selected) { stage.retry() }
        let isQuiet = !stage.web.isLoading && !stage.isLoadingPage
        quietSince = isQuiet ? quietSince ?? Date() : nil
        return quietSince.map { Date().timeIntervalSince($0) > 0.1 } ?? false
      }
    }

    /// Asks four parties where the person is: the tab bar, the shell, WebKit, and the page itself. Then it sends a
    /// request through the bridge: only the document that the shell knows gets one.
    @MainActor private func disagreements(_ stage: Stage, _ tab: String, _ link: String?) async -> [String] {
      let path = stage.web.url?.path ?? "-"
      let answer: String
      do {
        answer = try await stage.js(
          """
          const { client } = await import("/app/shell.js")
          const ask = client.request("note.save", { id: "x", note: "NO SUCH NOTE", base: 1, text: "" }).catch(e => e)
          const late = new Promise(done => setTimeout(done, 3_000, { code: `late, client ${client.mode}` }))
          const reply = await Promise.race([ask, late])
          return [location.pathname, window.__webShellBridge.epoch, reply.code].join(" ")
          """, seconds: 4)
      } catch { answer = "nothing (\(error))" }
      let expected = "\(path) \(stage.epoch) invalid"
      var problems: [String] = []
      if stage.selected != tab { problems.append("the tab bar shows \(stage.selected), the person chose \(tab)") }
      if stage.activeTab != tab { problems.append("the shell thinks that \(stage.activeTab) is on screen, not \(tab)") }
      if !path.hasPrefix("/\(tab)") { problems.append("\(path) is in the tab \(tab)") }
      if let link, path != link { problems.append("the last step was a link to \(link), and \(path) is there") }
      if answer != expected { problems.append("the page says \(answer), expected \(expected)") }
      return problems
    }
  }
#endif
