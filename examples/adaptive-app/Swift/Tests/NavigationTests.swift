#if os(macOS)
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
        while done < total {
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
          do { try await self.settle(stage) } catch {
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
