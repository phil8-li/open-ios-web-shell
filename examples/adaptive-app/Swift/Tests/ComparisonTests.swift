#if os(macOS)
  import AppKit
  import WebKit
  import XCTest

  /// The same steps in three places: WebKit alone, the shell without its bridge, and this app. Only then is it clear who
  /// did it: WebKit, the shell, or the pages with their drafts.
  ///
  /// Only the shell and the app are tested. What WebKit does alone is printed, because no version of it promises that.
  final class ComparisonTests: XCTestCase {
    /// What the person has in the end.
    private enum Outcome: String {
      case right = "right"
      case wrongPage = "another page"
      case dead = "a page that does not run"
      case lostText = "the page without its text"
    }

    @MainActor private struct Place {
      let name: String
      let web: @MainActor () -> WKWebView
      let open: @MainActor (URL) -> Void
      let back: @MainActor () -> Void
      let retry: @MainActor () -> Void
      let close: @MainActor () -> Void
      /// What a failure needs: where WebKit, the shell and the page think that the person is.
      let state: @MainActor () async -> String
    }

    @MainActor private func places(_ world: World) throws -> [Place] {
      let plain = PlainWindow()
      let alone = Place(
        name: "WebKit alone", web: { plain.web }, open: { plain.web.load(URLRequest(url: $0)) },
        back: { plain.web.goBack() }, retry: {}, close: { plain.close() },
        state: { "WebKit loads: \(plain.web.isLoading), \(plain.web.url?.path ?? "-")" })
      return [
        alone, place("the shell without its bridge", try Stage(world.host(), hasBridge: false)),
        place("the app", try world.stage()),
      ]
    }
    @MainActor private func place(_ name: String, _ stage: Stage) -> Place {
      Place(
        name: name, web: { stage.web }, open: { _ = stage.openLinkFromAnotherApp($0) }, back: { stage.back() },
        retry: { if stage.retryTabs.contains(stage.selected) { stage.retry() } }, close: { stage.close() },
        state: { "\(stage.diagnosis), \(await stage.look())" })
    }

    /// Back shows a page that the person left before its scripts were there. The page loads itself again within half a
    /// second. A link from another app that is on its way at that moment must win. These steps are the shortest ones
    /// that left the wrong page on screen.
    @MainActor func testALinkAgainstAPageThatLoadsItselfAgain() {
      compare("a link against a page that loads itself again", expected: "/notes/bread") { world, place in
        try await self.go(place, world, "/notes")
        world.server.answerScripts(after: 0.4)
        try await self.tell(place, "document.querySelector('a[href=\"/notes/seed-order\"]').click()")
        try await self.until("the page without scripts") { await self.path(place) == "/notes/seed-order" }
        try await self.tell(place, "location.href = '/notes/bike-repair'")
        try await self.until("the next page") { await self.path(place) == "/notes/bike-repair" }
        world.server.answerScripts(after: 0)
        try await self.until("its scripts") { await self.isRunning(place) }
        world.server.answerPages(after: 0.7)
        place.back()
        try await self.until("Back") { await self.path(place) == "/notes/seed-order" }
        self.open(place, world, "/notes/bread")
      }
    }

    /// The person taps Back and at once a link from another app. The last one counts.
    @MainActor func testALinkRightAfterBack() {
      compare("a link right after Back", expected: "/notes/seed-order") { world, place in
        try await self.go(place, world, "/notes")
        try await self.go(place, world, "/notes/bread")
        world.server.answerPages(after: 0.2)
        place.back()
        self.open(place, world, "/notes/seed-order")
      }
    }

    /// Only the app has drafts. The shell without its bridge brings the page back, and cannot bring its text.
    @MainActor func testTheEndOfTheWebProcess() {
      let text = "typed before the end"
      compare("the end of the web process", expected: "/notes/bread", text: text, withoutDrafts: .lostText) { world, place in
        try await self.go(place, world, "/notes/bread")
        try await place.web().js(
          """
          const field = document.getElementById("text")
          field.value = text
          field.dispatchEvent(new InputEvent("input", { bubbles: true }))
          await new Promise(done => setTimeout(done, 1_500))  // The app keeps a draft within half a second.
          return 0
          """, ["text": text])
        place.web().killProcess()
        try await Task.sleep(nanoseconds: 300_000_000)
      }
    }

    /// The judge of the three tests above must say no when something is wrong. Each fault here is real, on a real page.
    @MainActor func testTheComparisonSeesEachFault() {
      scenario("   The comparison sees each fault") { world, invariant in
        let places = try self.places(world)
        let place = places[2]
        try await self.go(place, world, "/notes/bread")
        var seen = await self.outcome(place, "/notes/bread", nil)
        invariant.same(seen.rawValue, Outcome.right.rawValue, "the control without a fault")
        seen = await self.outcome(place, "/notes/seed-order", nil)
        invariant.same(seen.rawValue, Outcome.wrongPage.rawValue, "the person asked for another page")
        seen = await self.outcome(place, "/notes/bread", "a text that nobody typed")
        invariant.same(seen.rawValue, Outcome.lostText.rawValue, "the text is not there")
        try await place.web().js("document.getElementById('text').readOnly = true; return 0")
        seen = await self.outcome(place, "/notes/bread", nil)
        invariant.same(seen.rawValue, Outcome.dead.rawValue, "nobody can type")
        for place in places { place.close() }
      }
    }

    // MARK: The steps

    @MainActor private func compare(
      _ name: String, expected path: String, text: String? = nil, withoutDrafts: Outcome = .right,
      _ steps: @escaping @MainActor (World, Place) async throws -> Void
    ) {
      scenario("   In three places: \(name)") { world, invariant in
        for (index, place) in try self.places(world).enumerated() {
          // Each place starts with a fast server.
          world.server.answerPages(after: 0)
          world.server.answerScripts(after: 0)
          let isPlain = index == 0
          var result = "stopped"
          do {
            try await steps(world, place)
            try await self.rest(place)
            result = await self.outcome(place, path, text).rawValue
          } catch {
            result = "stopped: \(error), \(await place.state())"
          }
          let line = "\(place.name): \(result), at \(await self.path(place))"
          print("     \(name), \(line)")
          invariant.note(line)
          if !isPlain {
            let expected = index == 2 ? Outcome.right : withoutDrafts
            invariant.check(result == expected.rawValue, "\(place.name): \(result) in place of \(expected.rawValue)")
          }
          place.close()
        }
      }
    }

    @MainActor private func open(_ place: Place, _ world: World, _ path: String) {
      place.open(URL(string: world.origin + path)!)
    }
    @MainActor private func go(_ place: Place, _ world: World, _ path: String) async throws {
      open(place, world, path)
      try await until("the page \(path)") {
        guard await self.path(place) == path else { return false }
        return await self.isRunning(place)
      }
    }
    @MainActor private func tell(_ place: Place, _ step: String) async throws {
      try await place.web().js("setTimeout(() => { \(step) }); return 0")
    }
    @MainActor private func until(_ what: String, _ condition: @MainActor () async -> Bool) async throws {
      let deadline = Date().addingTimeInterval(30)
      while !(await condition()) {
        guard Date() < deadline else { throw TestError("timed out: \(what)") }
        try await Task.sleep(nanoseconds: 10_000_000)
      }
    }
    @MainActor private func path(_ place: Place) async -> String {
      (try? await place.web().js("return location.pathname", seconds: 1)) ?? "-"
    }
    /// The scripts of the page ran: the list is there, and a note can be changed.
    @MainActor private func isRunning(_ place: Place) async -> Bool {
      let isRunning = "document.querySelectorAll('#list li').length === 5 && (location.pathname === '/notes' || !document.getElementById('text').readOnly)"
      return (try? await place.web().js("return String(\(isRunning))", seconds: 1)) == "true"
    }
    /// Until nothing has moved for longer than a page needs to load itself again.
    @MainActor private func rest(_ place: Place) async throws {
      let deadline = Date().addingTimeInterval(30)
      var last = ""
      var quietSince = Date()
      while Date() < deadline {
        place.retry()
        let now = await path(place)
        if now != last || place.web().isLoading { (last, quietSince) = (now, Date()) }
        // A new web process can be slow, so no answer has to last longer.
        if Date().timeIntervalSince(quietSince) > (now == "-" ? 10 : 1.5) { return }
        try await Task.sleep(nanoseconds: 50_000_000)
      }
    }
    @MainActor private func outcome(_ place: Place, _ path: String, _ text: String?) async -> Outcome {
      guard await self.path(place) == path else { return .wrongPage }
      guard await isRunning(place) else { return .dead }
      guard let text else { return .right }
      return (try? await place.web().js("return document.getElementById('text').value")) == text ? .right : .lostText
    }
  }

  /// A web view as WebKit gives it, in a window like the one of `Stage`.
  @MainActor
  private final class PlainWindow {
    let web: WKWebView
    private let window: NSWindow

    init() {
      _ = NSApplication.shared.setActivationPolicy(.prohibited)
      let settings = WKWebViewConfiguration()
      settings.websiteDataStore = .nonPersistent()
      let frame = CGRect(x: 0, y: 0, width: 390, height: 670)
      web = WKWebView(frame: frame, configuration: settings)
      window = NSWindow(
        contentRect: frame.offsetBy(dx: -6000, dy: 0), styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.animationBehavior = .none
      window.orderFrontRegardless()
      web.setValue(false, forKey: "windowOcclusionDetectionEnabled")
      window.contentView!.addSubview(web)
    }
    func close() {
      web.stopLoading()
      web.removeFromSuperview()
      window.close()
    }
  }
#endif
