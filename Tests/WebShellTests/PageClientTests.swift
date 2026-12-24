#if os(macOS)
  import WebKit
  import XCTest

  @testable import WebShell

  /// The page client that the npm package ships, `dist/client.js`, against the real runtime in a
  /// real `WKWebView`. Every other test replaces one of the two sides.
  final class PageClientTests: XCTestCase {
    @MainActor
    func testTheClientKeepsTextThroughBackAReleaseAKillAndARestart() {
      live(site: ClientSite.start) { base in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
          "webshell-client-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        @MainActor func open() throws -> TestStage {
          try TestStage(base: base) {
            $0.drafts = ShellDraftOptions(storage: FileDraftStorage(directory: folder))
            $0.requestProvider = Echo()
          }
        }
        @MainActor func check(_ stage: TestStage, _ text: String, _ step: String) async {
          let typed = await stage.typed
          XCTAssertEqual(typed, text, step)
          let answer = await stage.peek("(await p.client.request('echo', { text: 'hi' })).text")
          XCTAssertEqual(answer, "hi", "The app still answers: \(step)")
        }

        var stage = try open()
        try await stage.ready("/p/home")
        try await stage.type("kept text")
        try await stage.until("disk") { await stage.peek("p.draft.status") == "disk" }
        XCTAssertEqual(stage.coordinator.textState(for: "home"), .covered)

        try await stage.follow("/p/home/next")
        try await stage.back(to: "/p/home")
        await check(stage, "kept text", "Back")

        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 1)
        stage.selectTab("home")
        try await stage.ready("/p/home")
        await check(stage, "kept text", "release")

        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        XCTAssertEqual(stage.runtime.recoveryState(for: "home").reason, .processTerminated)
        stage.runtime.recover("home")
        try await stage.ready("/p/home")
        await check(stage, "kept text", "kill")
        stage.runtime.teardown()

        // The next start of the app has another shell and the same folder.
        stage = try open()
        try await stage.ready("/p/home")
        await check(stage, "kept text", "restart")
        let status = try await stage.js("await p.draft.clear(); return p.draft.status")
        XCTAssertEqual(status, "idle")
        XCTAssertEqual(stage.runtime.storedDrafts, [])
        stage.runtime.teardown()
      }
    }

    /// The client saves 250 ms after the last change. Within that time the user follows a link, and
    /// there is no network.
    @MainActor
    func testTextTypedRightBeforeALinkThatFailsIsSaved() {
      live(site: ClientSite.start) { base in
        let stage = try TestStage(base: base, tabs: ["home"]) { $0.drafts = ShellDraftOptions() }
        try await stage.ready("/p/home")
        TestSite.isBroken.set(true)
        // The window of the test is never on screen, and a hidden page saves at once.
        try await stage.js(
          "Object.defineProperty(document, 'visibilityState', { get: () => 'visible' }); return 0")
        try await stage.js(
          "p.type('typed a moment ago'); setTimeout(() => location.href = '/p/broken'); return 0")
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        try await stage.until("saved") { await stage.peek("p.draft.status") == "memory" }
        XCTAssertEqual(stage.runtime.draft(for: "home", key: "note")?.text, "typed a moment ago")
        XCTAssertTrue(stage.retryTabs.contains("home"))
        TestSite.isBroken.set(false)
        stage.runtime.recover("home")
        try await stage.ready("/p/broken")
        try await stage.follow("/p/home")
        let typed = await stage.typed
        XCTAssertEqual(typed, "typed a moment ago")
        stage.runtime.teardown()
      }
    }

    /// WebKit can keep more pages than the shell remembers.
    @MainActor
    func testAPageThatTheShellForgotConnectsAgainAfterBack() {
      live(site: ClientSite.start) { base in
        let stage = try TestStage(base: base, tabs: ["home"]) {
          $0.drafts = ShellDraftOptions()
          $0.requestProvider = Echo()
        }
        try await stage.ready("/p/home")
        let epoch = await stage.peek("__webShellBridge.epoch")
        for state in [ShellLifecycleState.inactive, .active, .inactive, .active] {
          stage.runtime.lifecycleChanged(to: state)
        }
        try await stage.follow("/p/home/next")
        stage.runtime.coordinator.noteHistory([], for: "home")
        XCTAssertFalse(stage.coordinator.isEpochInUse(epoch, for: "home"))
        try await stage.back(to: "/p/home")
        try await stage.until("connected") {
          stage.coordinator.session(for: "home")?.didCompleteHandshake == true
        }
        XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, epoch)
        try await stage.type("after Back")
        try await stage.until("saved") { await stage.peek("p.draft.status") == "memory" }
        // The page still hears the app.
        try await stage.js("p.states = []; return 0")
        stage.runtime.lifecycleChanged(to: .inactive)
        try await stage.until("lifecycle") { await stage.peek("p.states") == "inactive" }
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testEachTabOfASharedPageKeepsItsOwnText() {
      live(site: ClientSite.start) { base in
        let stage = try TestStage(base: base) {
          $0.sharedWebView = true
          $0.drafts = ShellDraftOptions()
        }
        @MainActor func stored(_ tab: String, _ key: String) -> String? {
          stage.runtime.draft(for: tab, key: key)?.text
        }
        try await stage.ready("/p/home")
        // The client waits 250 ms before it saves. The tab changes in that time.
        try await stage.js("p.of('home').update('for home'); return 0")
        try await stage.type("no tab named")
        stage.selectTab("guide")
        try await stage.until("the answer") { stage.host.count("navigated guide") == 1 }
        XCTAssertEqual(stored("home", "note"), "no tab named", "Saved before the page answered")
        try await stage.js("p.of('guide').update('for guide'); return 0")
        try await stage.until("both drafts") {
          stored("home", "own") == "for home" && stored("guide", "own") == "for guide"
        }
        // Back on the first tab, its editor still knows its revision.
        stage.selectTab("home")
        try await stage.until("home") { stage.host.count("navigated home") == 1 }
        let again = try await stage.js("p.of('home').update('more'); return p.of('home').flush()")
        XCTAssertEqual(again, "memory")
        XCTAssertEqual(stored("home", "own"), "more")
        XCTAssertEqual(stored("guide", "own"), "for guide")
        XCTAssertNil(stored("guide", "note"))
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testTheClientHearsErrorsAndCancelsARequest() {
      live(site: ClientSite.start) { base in
        let provider = Echo()
        let stage = try TestStage(base: base, tabs: ["home"]) { $0.requestProvider = provider }
        try await stage.ready("/p/home")
        let code = """
          const code = async (method, options) =>
            p.client.request(method, {}, options).then(() => "ok", e => e.code)
          """
        let unknown = try await stage.js("\(code); return code('nothing')")
        XCTAssertEqual(unknown, "unsupported")
        let cancelled = try await stage.js(
          """
          \(code)
          const stop = new AbortController()
          const answer = code("wait", { signal: stop.signal })
          await new Promise(done => setTimeout(done, 100))
          stop.abort()
          return answer
          """)
        XCTAssertEqual(cancelled, "cancelled")
        try await stage.until("the cancel in the app") { provider.wasCancelled.value }
        // Without `drafts` in the options the client says that nothing is saved.
        try await stage.type("only on the page")
        try await stage.until("unsaved") { await stage.peek("p.draft.status") == "unsaved" }
        stage.runtime.teardown()
      }
    }
  }

  private struct Echo: RequestProvider {
    struct Text: Codable, Sendable { let text: String }
    let methods = ["echo", "wait"]
    let wasCancelled = TestFlag()

    @MainActor func respond(to request: ShellRequest) async throws -> any Encodable & Sendable {
      if request.method == "echo" { return try request.decode(Text.self) }
      do {
        try await Task.sleep(nanoseconds: 60_000_000_000)
      } catch {
        wasCancelled.set(true)
        throw error
      }
      return Text(text: "late")
    }
  }

  private enum ClientSite {
    static let page = """
      <!doctype html><meta charset=utf-8><textarea id=t></textarea>
      <script type=module>
      import { createShellClient } from "/dist/client.js"
      const p = window.p = { ready: false }
      const t = document.querySelector("#t")
      p.client = createShellClient({
        tabs: ["home", "guide"], timeoutMs: 20000, onNavigate: tab => { document.title = tab },
        onEvent: event => { if (event.type === "lifecycle") (p.states ??= []).push(event.state) },
      })
      p.draft = p.client.draft("note", { coversPage: true })
      p.of = tab => p.client.draft("own", { tab })
      t.oninput = () => p.draft.update(t.value)
      p.type = text => { t.value = text; t.dispatchEvent(new InputEvent("input", { bubbles: true })) }
      try {
        const stored = await p.draft.load()
        if (stored && !t.value) t.value = stored.text
      } catch (error) {
        if (error.code !== "unsupported") throw error
      }
      p.ready = true
      </script>
      """

    @MainActor static func start() throws -> LoopbackServer {
      let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      var scripts: [String: String] = [:]
      for name in ["/dist/client.js", "/dist/index.js"] {
        scripts[name] = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
      }
      return try LoopbackServer { [scripts] path in
        if let script = scripts[path] { return .init(type: "text/javascript", body: script) }
        if path == "/p/broken", TestSite.isBroken.value { return .init(isCut: true) }
        return path.hasPrefix("/p/") ? .init(body: page) : .init(status: 404, body: "missing")
      }
    }
  }
#endif
