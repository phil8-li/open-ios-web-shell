#if os(macOS)
  import WebKit
  import XCTest

  @testable import WebShell

  /// The real runtime with a real `WKWebView` and real pages. Each number in a test name is the
  /// finding of the 0.1.0 review that the test keeps fixed. This is macOS WebKit: it says nothing
  /// about touch, the software keyboard or memory pressure on an iPhone.
  final class LiveShellTests: XCTestCase {
    enum EndOfLoad { case finished, cancelled, none }

    /// Passes everything to the shell, but ends a load in the way that a test needs.
    @MainActor
    private final class EndingDelegate: NSObject, WKNavigationDelegate {
      private(set) var count = 0
      private(set) var finished: WKNavigation?
      var onFinish: (@MainActor () -> Void)?
      private let end: EndOfLoad
      private let host: WebViewHost

      init(host: WebViewHost, end: EndOfLoad) {
        self.host = host
        self.end = end
      }

      nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || host.responds(to: selector)
      }

      nonisolated override func forwardingTarget(for selector: Selector!) -> Any? { host }

      func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        count += 1
        finished = navigation
        defer { onFinish?() }
        switch end {
        case .finished: host.webView(web, didFinish: navigation)
        case .cancelled: host.webView(web, didFail: navigation, withError: URLError(.cancelled))
        case .none: break
        }
      }
    }

    /// Observe the shell's isolated document-start report, without changing how it is delivered.
    @MainActor
    private final class StartObserver: NSObject, WKScriptMessageHandler {
      weak var host: WebViewHost?
      var onStart: (@MainActor () -> Void)?

      func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
      ) {
        host?.receive(message)
        if message.frameInfo.isMainFrame, let report = DocumentScripts.report(from: message.body),
          case .new = report
        {
          onStart?()
        }
      }
    }

    /// Control: no policy, session, history management or automatic recovery.
    @MainActor
    private final class BareObserver: NSObject, WKNavigationDelegate {
      var finished: [String] = []
      var losses = 0

      func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        if let path = web.url?.path { finished.append(path) }
      }

      func webViewWebContentProcessDidTerminate(_ web: WKWebView) { losses += 1 }
    }

    // MARK: Text that a load could delete

    @MainActor
    func test01DeepLinkToTheOpenPageKeepsTypedText() {
      live { base in
        let stage = try TestStage(base: base)
        try await stage.ready("/p/home")
        // Without text the page loads again, as before.
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home")))
        try await stage.until("reload") { stage.host.count("commit /p/home") == 2 }
        try await stage.ready("/p/home")
        try await stage.type("unsaved")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home")))
        XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
        let text = await stage.typed
        XCTAssertEqual(text, "unsaved")
        // Another page is a normal navigation, and Back returns to the text.
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/more")))
        try await stage.ready("/p/home/more")
        try await stage.back(to: "/p/home")
        let again = await stage.typed
        XCTAssertEqual(again, "unsaved")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test01DeepLinkToTheOpenPageKeepsTypedTextWhileAnotherPageLoads() {
      live { base in
        let stage = try TestStage(base: base)
        try await stage.ready("/p/home")
        try await stage.type("unsaved")
        // The page gives itself an address that no load ever had.
        try await stage.js("history.pushState(null, '', '/p/home/42'); return 0")
        @MainActor func startSlowLink() async throws {
          try await stage.js("location.href = '/p/home/next?slow'; return 0")
          try await stage.until("a load") {
            stage.coordinator.provisionalTransition(for: "home") != nil
          }
        }
        for (link, hash) in [("/p/home/42", ""), ("/p/home/42#part", "#part")] {
          try await startSlowLink()
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url(link)))
          XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"), link)
          try await stage.until(link) { await stage.peek("location.hash") == hash }
          let text = await stage.typed
          XCTAssertEqual(text, "unsaved", link)
        }
        try await stage.js("p.send('haptic', { style: 'light' }); return 0")
        try await stage.until("haptic") { stage.host.count("haptic") == 1 }
        XCTAssertEqual(stage.host.count("commit"), 1)

        // A deep link to the page that is on its way must not load the open page again.
        try await startSlowLink()
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/next?slow")))
        try await stage.ready("/p/home/next")
        try await stage.back(to: "/p/home/42")
        let again = await stage.typed
        XCTAssertEqual(again, "unsaved")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test01DeepLinkBringsBackThePageBehindRetryWithItsText() {
      live { base in
        for isShared in [false, true] {
          TestSite.isBroken.set(true)
          let stage = try TestStage(base: base) { $0.sharedWebView = isShared }
          try await stage.ready("/p/home")
          try await stage.type("typed before the dead link")
          try await stage.js("location.href = '/p/broken'; return 0")
          try await stage.until("Retry") { stage.retryTabs.contains("home") }
          TestSite.isBroken.set(false)
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home")))
          XCTAssertEqual(stage.retryTabs, [])
          XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
          let text = await stage.typed
          XCTAssertEqual(text, "typed before the dead link")
          XCTAssertEqual(stage.host.count("commit"), 1)
          let hello = try await stage.js("return JSON.stringify(await p.ask('shell.hello'))")
          XCTAssertTrue(hello.contains("\"ok\":true"), hello)
          // The dead link is over, so Retry goes to this page again.
          XCTAssertEqual(stage.runtime.recoveryState(for: "home").recoveryURL, stage.url("/p/home"))
          stage.runtime.teardown()
        }
      }
    }

    @MainActor
    func test01DeepLinkBackToASharedPageThatDidNotAnswerKeepsItsText() {
      live { base in
        let stage = try TestStage(base: base) { $0.sharedWebView = true }
        try await stage.ready("/p/home")
        try await stage.type("unsaved")
        try await stage.js("p.mute = true; return 0")
        stage.selectTab("guide")
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home")))
        XCTAssertEqual(stage.selected, "home")
        XCTAssertTrue(stage.coordinator.canCauseVisibleEffects("home"))
        // The page hears about both changes, so it cannot stay at the other tab.
        try await stage.until("both changes") {
          await stage.peek("p.got.filter(m => m.type === 'navigate').map(m => m.tab)") == "guide,home"
        }
        let text = await stage.typed
        XCTAssertEqual(text, "unsaved")
        XCTAssertEqual(stage.host.count("commit"), 1)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test02BackKeepsTheBridgeTwentyTimes() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        let epoch = stage.coordinator.session(for: "home")?.epoch
        try await stage.type("typed once")
        for round in 1...20 {
          try await stage.follow("/p/next")
          XCTAssertNotEqual(stage.coordinator.session(for: "home")?.epoch, epoch)
          try await stage.back(to: "/p/home")
          try await stage.until("resumed \(round)") {
            stage.coordinator.metrics.resumedDocuments == round
          }
          XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, epoch)
          let hello = try await stage.js("return JSON.stringify(await p.ask('shell.hello'))")
          XCTAssertTrue(hello.contains("\"ok\":true"), hello)
          try await stage.js("p.send('action', { revision: \(round), id: 'send' }); return 0")
          try await stage.until("action \(round)") { stage.host.count("action send") == round }
          // The app tells the page again what it shows.
          let told = await stage.peek("p.got.filter(m => m.type === 'chrome').length")
          XCTAssertEqual(told, "\(round + 1)")
        }
        XCTAssertTrue(stage.coordinator.chromeTakeoverConfirmed)
        XCTAssertEqual(stage.host.count("fallback"), 0)
        let text = await stage.typed
        XCTAssertEqual(text, "typed once")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test02ForwardAndOldPagesKeepTheBridgeToo() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.follow("/p/one?old")
        try await stage.back(to: "/p/home")
        try await stage.js("history.forward(); return 0")
        try await stage.ready("/p/one")
        try await stage.until("resumed") { stage.coordinator.metrics.resumedDocuments == 2 }
        try await stage.js("p.send('haptic', { style: 'light' }); return 0")
        try await stage.until("haptic") { stage.host.count("haptic") == 1 }
        stage.runtime.teardown()
      }
    }

    /// The shell remembers 16 pages. Pages that WebKit dropped from its history must not use them up.
    @MainActor
    func testPagesThatAreGoneDoNotPushOutTheOnesBehindBack() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        let epoch = stage.coordinator.session(for: "home")?.epoch
        try await stage.type("on the first page")
        try await stage.follow("/p/list")
        for number in 1...17 {
          try await stage.js("setTimeout(() => location.replace('/p/list-\(number)')); return 0")
          try await stage.ready("/p/list-\(number)")
        }
        try await stage.back(to: "/p/home")
        try await stage.until("resumed") {
          stage.coordinator.session(for: "home")?.epoch == epoch
        }
        let hello = try await stage.js("return JSON.stringify(await p.ask('shell.hello'))")
        XCTAssertTrue(hello.contains("\"ok\":true"), hello)
        XCTAssertEqual(stage.coordinator.textState(for: "home"), .edited)
        XCTAssertEqual(stage.coordinator.metrics.resumedDocuments, 1)
        XCTAssertTrue(stage.coordinator.session(for: "home")?.didCompleteHandshake == true)
        stage.runtime.teardown()
      }
    }

    /// WebKit goes back some milliseconds after it was asked. A link that comes in between wins.
    @MainActor
    func testADeepLinkJustAfterBackOpensItsPage() {
      live { base in
        for gap in 0..<40 {
          let stage = try TestStage(base: base, tabs: ["home"])
          try await stage.ready("/p/home")
          try await stage.follow("/p/home/a")
          try await stage.follow("/p/home/b")
          let hasText = gap % 4 == 0
          if hasText {
            try await stage.type("unsaved")
            try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
          }
          stage.runtime.goBack(from: "home")
          // With text the page stays, and WebKit must not have left it yet.
          try await Task.sleep(nanoseconds: hasText ? 0 : UInt64(gap) * 500_000)
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/b")))
          try await stage.ready("/p/home/b")
          try await Task.sleep(nanoseconds: 50_000_000)
          try await stage.ready("/p/home/b")
          let hello = try await stage.js("return JSON.stringify(await p.ask('shell.hello'))")
          XCTAssertTrue(hello.contains("\"ok\":true"), hello)
          if hasText {
            let text = await stage.typed
            XCTAssertEqual(text, "unsaved")
          }
          try await stage.back(to: "/p/home/a")
          stage.runtime.teardown()
        }
      }
    }

    /// On a busy device WebKit asks about Back seconds after the user took it away again. The web process
    /// stops here, so that this happens each time.
    @MainActor
    func testADeepLinkJustAfterBackKeepsThePageOnABusyDevice() {
      live { base in
        // Seconds until the link, whether another page loads, and whether the user is in another tab.
        for (gap, isLoading, isAway) in [
          (0, false, false), (0.7, false, true), (0, true, true), (0.7, true, false),
        ] {
          let name = "after \(gap) s, loading \(isLoading), away \(isAway)"
          let stage = try TestStage(base: base)
          defer { stage.runtime.teardown() }
          try await stage.ready("/p/home")
          try await stage.follow("/p/home/a")
          try await stage.follow("/p/home/b")
          try await stage.type("unsaved")
          try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
          if isLoading {
            XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/c?slow")))
            try await stage.until("a load") { stage.web.isLoading }
          }
          let process = stage.webProcess
          kill(process, SIGSTOP)
          defer { kill(process, SIGCONT) }
          stage.runtime.goBack(from: "home")
          try await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000))
          if isAway { stage.selectTab("guide") }
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/b")))
          try await Task.sleep(nanoseconds: 1_500_000_000)
          kill(process, SIGCONT)
          try await stage.ready("/p/home/b")
          try await Task.sleep(nanoseconds: 500_000_000)
          try await stage.ready("/p/home/b")
          let text = await stage.typed
          XCTAssertEqual(text, "unsaved", name)
          try await stage.back(to: "/p/home/a")
        }
      }
    }

    @MainActor
    func testBusyBackCannotReplaceADifferentDeepLinkOrFragment() {
      live { base in
        for link in ["/p/home/c", "/p/home/b#part"] {
          let stage = try TestStage(base: base, tabs: ["home"])
          defer { stage.runtime.teardown() }
          try await stage.ready("/p/home")
          try await stage.follow("/p/home/b")
          let epoch = stage.coordinator.session(for: "home")?.epoch
          let process = stage.webProcess
          guard process > 1 else { throw LiveTestError(description: "no page process") }
          let host = try XCTUnwrap(stage.web.navigationDelegate as? WebViewHost)
          do {
            XCTAssertEqual(kill(process, SIGSTOP), 0)
            defer { kill(process, SIGCONT) }
            stage.runtime.goBack(from: "home")
            XCTAssertNotNil(stage.coordinator.pendingBackID)
            XCTAssertTrue(stage.runtime.openDeepLink(stage.url(link)))
            XCTAssertFalse(host.isLeavingPage)
          }
          try await stage.until("the last address") {
            await stage.peek("location.pathname + location.hash", seconds: 2) == link
          }
          try await stage.ready(stage.url(link).path)
          XCTAssertEqual(stage.host.count("commit"), link.contains("#") ? 2 : 3)
          if link.contains("#") { XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, epoch) }
          XCTAssertEqual(stage.retryCount, 0)
        }
      }
    }

    @MainActor
    func testBareAndHostedViewsAfterDelayedBackAndProcessLoss() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        try await stage.follow("/p/home/b")
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        let bare = WKWebView(frame: .zero, configuration: settings)
        let observer = BareObserver()
        bare.navigationDelegate = observer
        stage.attach(bare, to: "control")
        defer {
          bare.navigationDelegate = nil
          bare.stopLoading()
          bare.removeFromSuperview()
        }
        for path in ["/p/home", "/p/home/b"] {
          bare.load(URLRequest(url: stage.url(path)))
          try await stage.until("control: \(path)") { observer.finished.last == path }
        }
        for view in [bare, stage.web] {
          let process = stage.process(of: view)
          guard process > 1 else { throw LiveTestError(description: "no page process") }
          XCTAssertEqual(kill(process, SIGSTOP), 0)
          defer { kill(process, SIGCONT) }
          if view === bare {
            XCTAssertNotNil(bare.goBack())
            bare.load(URLRequest(url: stage.url("/p/home/c")))
          } else {
            stage.runtime.goBack(from: "home")
            XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/c")))
          }
        }
        // WebKit alone does not promise which request wins. Compare the actual committed pages.
        try await stage.until("control settled") { observer.finished.count > 2 && !bare.isLoading }
        let control = try XCTUnwrap(bare.url?.path)
        XCTAssertTrue(["/p/home", "/p/home/c"].contains(control))
        try await stage.ready("/p/home/c")
        let process = stage.process(of: bare)
        guard process > 1 else { throw LiveTestError(description: "no control process") }
        XCTAssertEqual(kill(process, SIGKILL), 0)
        try await stage.until("control lost") { observer.losses == 1 }
        let previous = observer.finished.count
        bare.reload()
        try await stage.until("control reloaded") { observer.finished.count > previous }
        XCTAssertEqual(observer.finished.last, control)
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        XCTAssertTrue(stage.runtime.recover("home"))
        try await stage.ready("/p/home/c")
        XCTAssertEqual(stage.host.count("commit /p/home/c"), 2)
        XCTAssertEqual(stage.repeatedLoads, 0)
      }
    }

    /// Back within one document loads nothing, so WebKit never asks about it, and the address is known at
    /// once. That also holds after the page was loaded again: WebKit keeps the entries of a page together.
    @MainActor
    func testBackWithinAPageKeepsItsTextAndItsAddress() {
      live { base in
        enum Past: CaseIterable {
          case loaded, reloaded, opened, clicked, killed, released, returned
        }
        for past in Past.allCases {
          let stage = try TestStage(base: base) {
            if past == .released { $0.maxActiveWebViews = 1 }
          }
          defer { stage.runtime.teardown() }
          try await stage.ready("/p/home")
          try await stage.follow("/p/home/a")
          try await stage.js("history.pushState(null, '', '/p/home/a/part'); return 0")
          try await stage.until("the part") { stage.web.url?.path == "/p/home/a/part" }
          switch past {
          case .loaded: break
          case .reloaded:
            stage.web.evaluateJavaScript("location.reload()", completionHandler: nil)
            try await stage.until("reload") { stage.host.count("commit /p/home/a/part") == 1 }
          case .opened:
            // Without text in it, a link to the open page loads it again.
            XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/a/part")))
          case .clicked:
            // A link to the page's own address does so too.
            try await stage.js("out.href = location.href; out.click(); return 0")
            try await stage.until("reload") { stage.host.count("commit /p/home/a/part") == 1 }
          case .returned:
            try await stage.follow("/p/home/b")
            try await stage.back(to: "/p/home/a/part")
          case .killed:
            stage.killWebProcess()
            try await stage.until("Retry") { stage.retryTabs.contains("home") }
            stage.runtime.recover("home")
          case .released:
            stage.selectTab("guide")
            try await stage.ready("/p/guide")
            stage.selectTab("home")
          }
          try await stage.ready("/p/home/a/part")
          try await stage.type("unsaved")
          try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
          let commits = stage.host.count("commit /p/home")

          // The web process is busy, so it goes back later. The user taps twice, and then a link comes.
          let process = stage.webProcess
          kill(process, SIGSTOP)
          defer { kill(process, SIGCONT) }
          stage.runtime.goBack(from: "home")
          stage.runtime.goBack(from: "home")
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/a")))
          XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"), "\(past)")
          stage.runtime.goBack(from: "home")
          stage.selectTab("guide")
          XCTAssertEqual(
            stage.coordinator.lastCommittedURL(for: "home"), stage.url("/p/home/a"), "\(past)")
          stage.selectTab("home")
          kill(process, SIGCONT)
          try await stage.until("Back") { await stage.peek("location.pathname") == "/p/home/a" }
          let text = await stage.typed
          XCTAssertEqual(text, "unsaved", "\(past)")
          XCTAssertEqual(stage.host.count("commit /p/home"), commits, "\(past)")
          // The next tap works as soon as the page has moved, and the last one leaves the page.
          try await stage.js("for (const n of [1, 2]) history.pushState(null, '', '/p/home/a/' + n); return 0")
          for path in ["/p/home/a/1", "/p/home/a"] {
            stage.runtime.goBack(from: "home")
            try await stage.until(path) { await stage.peek("location.pathname") == path }
          }
          try await stage.back(to: "/p/home")
        }
      }
    }

    /// The server can answer a reload with another page, for example to sign in. Back from there leaves it.
    @MainActor
    func testAReloadThatEndsOnAnotherPageIsNoBackWithinAPage() {
      let isSignedOut = TestFlag()
      live(site: {
        try LoopbackServer { path in
          isSignedOut.value && path == "/p/home/a/part"
            ? .init(status: 302, headers: ["Location": "/p/home/login"])
            : .init(body: TestSite.page(String(path.dropFirst(3))))
        }
      }) { base in
        let stage = try TestStage(base: base)
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        try await stage.follow("/p/home/a")
        try await stage.js("history.pushState(null, '', '/p/home/a/part'); return 0")
        try await stage.until("the part") { stage.web.url?.path == "/p/home/a/part" }
        isSignedOut.set(true)
        stage.web.evaluateJavaScript("location.reload()", completionHandler: nil)
        try await stage.ready("/p/home/login")
        try await stage.type("name")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        stage.runtime.goBack(from: "home")
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/login")))
        try await Task.sleep(nanoseconds: 500_000_000)
        try await stage.ready("/p/home/login")
        let text = await stage.typed
        XCTAssertEqual(text, "name")
        try await stage.back(to: "/p/home/a")
      }
    }

    /// WebKit had dropped the page behind Back, so it loads again. The shell knows the new page before its
    /// load ends, so text that is typed early keeps the tab too.
    @MainActor
    func testTextTypedWhileThePageBehindBackLoadsKeepsTheTab() {
      live { base in
        let stage = try TestStage(base: base) { $0.maxActiveWebViews = 1 }
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        try await stage.follow("/p/home/a?picture")
        try await stage.follow("/p/home/b")
        stage.killWebProcess()  // A new process has no page in memory.
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        stage.runtime.recover("home")
        try await stage.ready("/p/home/b")
        stage.runtime.goBack(from: "home")
        try await stage.until("the page") { stage.host.count("commit /p/home/a") == 2 }
        try await stage.until("its script") {
          await stage.peek("location.pathname + (window.p && p.ready)", seconds: 3) == "/p/home/atrue"
        }
        XCTAssertTrue(stage.web.isLoading)  // The picture is still on its way.
        try await stage.type("unsaved")
        try await stage.follow("/p/home/c")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        XCTAssertEqual(stage.runtime.activeViewCount, 2)
        stage.selectTab("home")
        stage.runtime.goBack(from: "home")
        try await stage.until("Back") { await stage.peek("location.pathname") == "/p/home/a" }
        let text = await stage.typed
        XCTAssertEqual(text, "unsaved")
      }
    }

    /// A jump within the page can be over before the shell answers WebKit's question about it. Then the
    /// page is not on its way to another one.
    @MainActor
    func testAJumpWithinThePageLeavesTheAddressRight() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        for number in 1...20 {
          stage.web.evaluateJavaScript("location.hash = '\(number)'", completionHandler: nil)
          usleep(5_000)  // The app is busy, so its answer comes after the jump.
          try await stage.until("the jump") { stage.web.url?.fragment == "\(number)" }
          try await stage.js("history.pushState(null, '', '/p/home/\(number)'); return 0")
          try await stage.until("the entry") {
            stage.web.backForwardList.currentItem?.url.path == "/p/home/\(number)"
          }
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/\(number)#end")))
          XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"), "\(number)")
          try await stage.until("the end") { await stage.peek("location.hash") == "#end" }
        }
        XCTAssertEqual(stage.host.count("commit"), 1)
      }
    }

    /// A jump within the page can end a link without a word, or the link goes on. In both cases the shell
    /// knows where the page on screen is, so a link to it keeps the text.
    @MainActor
    func testALinkThatIsOnItsWayLeavesTheAddressRight() {
      live { base in
        for isBusy in [false, true, false, true] {
          let stage = try TestStage(base: base)
          defer { stage.runtime.teardown() }
          try await stage.ready("/p/home")
          try await stage.follow("/p/home/a")
          try await stage.js("history.pushState(null, '', '/p/home/a/part'); return 0")
          try await stage.until("the part") { stage.web.url?.path == "/p/home/a/part" }
          try await stage.type("unsaved")
          try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
          let process = stage.webProcess
          if isBusy { kill(process, SIGSTOP) }  // It hears of both at once.
          defer { kill(process, SIGCONT) }
          stage.web.evaluateJavaScript("location.href = '/p/home/b?slow'", completionHandler: nil)
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/a/part#end")))
          kill(process, SIGCONT)
          try await stage.until("the end") {
            await stage.peek("location.hash", seconds: 3) == "#end"
          }
          for path in ["/p/home/a/part", "/p/home/a"] {
            stage.runtime.goBack(from: "home")
            try await stage.until(path) {
              await stage.peek("location.pathname + location.hash", seconds: 3) == path
            }
          }
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/a")))
          XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"), "busy \(isBusy)")
          try await stage.ready("/p/home/a")
          let text = await stage.typed
          XCTAssertEqual(text, "unsaved", "busy \(isBusy)")
        }
      }
    }

    /// A page that reloads itself, for example after an update, stops the load of a link. The user still
    /// gets the page of the link.
    @MainActor
    func testALinkWinsAgainstAPageThatReloadsItself() {
      live { base in
        @MainActor func run(_ script: String, _ stage: TestStage) {
          stage.web.evaluateJavaScript(script, completionHandler: nil)
        }
        @MainActor func open(_ path: String, _ stage: TestStage) {
          TestSite.isAnsweringSlowly.set(false)
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url(path + "?slow")))
        }
        for isShared in [false, true] {
          let stage = try TestStage(base: base) { $0.sharedWebView = isShared }
          defer { stage.runtime.teardown() }
          try await stage.ready("/p/home")
          let path = isShared ? "/p/guide" : "/p/home/next"
          // The web process hears of both at once, so the reload comes before the load begins.
          let process = stage.webProcess
          kill(process, SIGSTOP)
          defer { kill(process, SIGCONT) }
          open(path, stage)
          run("location.reload()", stage)
          kill(process, SIGCONT)
          try await stage.until("a load") { TestSite.isAnsweringSlowly.value }
          run("location.reload()", stage)  // While it runs.
          try await stage.ready(path)
          XCTAssertEqual(stage.web.backForwardList.backList.map(\.url.path), ["/p/home"])
          XCTAssertEqual(stage.retryTabs, [])
        }

        // A busy app hears of the reload long after WebKit stopped the link.
        let busy = try TestStage(base: base)
        defer { busy.runtime.teardown() }
        try await busy.ready("/p/home")
        open("/p/home/next", busy)
        try await busy.until("a load") { TestSite.isAnsweringSlowly.value }
        busy.onBackButton = {
          busy.onBackButton = nil
          DispatchQueue.main.async { usleep(1_500_000) }
        }
        run("location.reload()", busy)
        try await busy.ready("/p/home/next")

        // Without a bridge, a shared page loads each tab.
        let shared = try TestStage(base: base, bridge: false) { $0.sharedWebView = true }
        defer { shared.runtime.teardown() }
        try await shared.ready("/p/home")
        let process = shared.webProcess
        kill(process, SIGSTOP)
        defer { kill(process, SIGCONT) }
        shared.selectTab("guide")
        run("location.reload()", shared)
        kill(process, SIGCONT)
        try await shared.ready("/p/guide")
      }
    }

    @MainActor
    func testReloadCannotBringBackARefusedRedirect() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/refused")))
        try await stage.until("redirect refused") {
          !stage.host.refusals.isEmpty && stage.coordinator.provisionalTransition(for: "home") == nil
        }
        stage.web.evaluateJavaScript("location.reload()", completionHandler: nil)
        try await stage.until("reloaded") { stage.host.count("commit /p/home") == 2 }
        try await stage.ready("/p/home")
        XCTAssertEqual(stage.host.refusals.map(\.reason), [.untrustedOrigin])
        XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0)
      }
    }

    /// The shell refuses a reload of the page only for the last link, and only three times.
    @MainActor
    func testAPageMayReloadItselfWhenNoLinkWaits() {
      live { base in
        let stage = try TestStage(base: base)
        defer { stage.runtime.teardown() }
        @MainActor func run(_ script: String) {
          stage.web.evaluateJavaScript(script, completionHandler: nil)
        }
        @MainActor func open(_ path: String) async throws {
          TestSite.isAnsweringSlowly.set(false)
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url(path)))
          try await stage.until("a load") { TestSite.isAnsweringSlowly.value }
        }
        try await stage.ready("/p/home")
        try await stage.type("unsaved")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        // The page stopped this link, and then the user asked for the page on screen.
        try await open("/p/home/next?never")
        run("window.stop()")
        try await stage.until("no load") {
          stage.coordinator.provisionalTransition(for: "home") == nil
        }
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home")))
        run("location.reload()")
        try await stage.until("the reload") { stage.host.count("commit /p/home") == 2 }
        try await stage.ready("/p/home")

        // A page that never stops is stronger than a slow link, so both come to an end.
        try await open("/p/home/next?never")
        run("setInterval(() => location.reload(), 100)")
        try await stage.until("the page") { stage.host.count("commit /p/home") == 3 }
        try await stage.ready("/p/home")
        XCTAssertEqual(stage.host.count("commit /p/home/next"), 0)

        // The next link starts from the beginning.
        try await open("/p/home/next?slow")
        run("location.reload()")
        try await stage.ready("/p/home/next")
      }
    }

    /// WebKit removes scripts and adds others in two messages. A page that begins between them would
    /// have no bridge, so the shell must not remove scripts while a load can commit.
    @MainActor
    func testScriptsAreNeverRemovedWhileALoadCanCommit() {
      live { base in
        let selector = #selector(WKUserContentController.removeAllUserScripts)
        let method = try XCTUnwrap(
          class_getInstanceMethod(WKUserContentController.self, selector))
        let original = method_getImplementation(method)
        typealias Remove = @convention(c) (AnyObject, Selector) -> Void
        let remove = unsafeBitCast(original, to: Remove.self)
        var removals = 0
        var wrong = 0
        var web: WKWebView?
        let replacement: @convention(block) (AnyObject) -> Void = { controller in
          removals += 1
          if web?.isLoading == true { wrong += 1 }
          remove(controller, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
        defer { method_setImplementation(method, original) }

        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        web = stage.web
        for number in 1...4 {
          // The second link replaces the first one while it loads, and the third one stops it.
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/a\(number)?slow")))
          try await stage.until("a load") { stage.web.isLoading }
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/b\(number)")))
          try await stage.ready("/p/home/b\(number)")
          let epoch = await stage.peek("window.__webShellBridge.epoch")
          XCTAssertEqual(epoch, stage.coordinator.session(for: "home")?.epoch)
          try await stage.follow("/p/home/c\(number)")
          try await stage.back(to: "/p/home/b\(number)")
        }
        XCTAssertEqual(wrong, 0, "Scripts were removed during a load")
        XCTAssertGreaterThan(removals, 0)
        // The old scripts go when the page is quiet.
        try await stage.until("only the last scripts") {
          stage.web.configuration.userContentController.userScripts.count == 2
        }
        XCTAssertEqual(stage.coordinator.metrics.missingScripts, 0)
        web = nil
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testAPageWithoutTheScriptsIsLoadedAgainOnce() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        @MainActor func openWithoutScripts(_ path: String) async throws {
          try await stage.js("location.href = '\(path)?slow'; return 0")
          try await stage.until("a load") {
            stage.coordinator.provisionalTransition(for: "home") != nil
          }
          stage.web.configuration.userContentController.removeAllUserScripts()
        }
        try await openWithoutScripts("/p/two")
        try await stage.until("the bridge") {
          guard !stage.web.isLoading, stage.web.url?.path == "/p/two" else { return false }
          let epoch = await stage.peek("(window.__webShellBridge || {}).epoch", seconds: 3)
          return epoch == stage.coordinator.session(for: "home")?.epoch
        }
        try await stage.ready("/p/two")
        XCTAssertEqual(stage.coordinator.metrics.missingScripts, 1)
        XCTAssertEqual(stage.coordinator.metrics.scriptRepairs, 1)
        XCTAssertEqual(stage.retryTabs, [])
        let hello = try await stage.js("return JSON.stringify(await p.ask('shell.hello'))")
        XCTAssertTrue(hello.contains("\"ok\":true"), hello)
        // The page is one step in the history.
        try await stage.back(to: "/p/home")

        // A second page without scripts in a row is counted and stays.
        var commits = 0
        stage.host.onCommit = {
          commits += 1
          stage.web.configuration.userContentController.removeAllUserScripts()
        }
        try await openWithoutScripts("/p/three")
        try await stage.until("two pages without scripts") {
          let web = stage.web
          if web.isLoading { web.configuration.userContentController.removeAllUserScripts() }
          return stage.coordinator.metrics.missingScripts == 3
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(stage.coordinator.metrics.scriptRepairs, 2)
        XCTAssertEqual(commits, 2)
        stage.host.onCommit = nil
        stage.runtime.teardown()
      }
    }

    /// The user left the page before it was complete, so only Back shows that it has no scripts.
    @MainActor
    func testAPageWithoutTheScriptsThatBackShowsIsLoadedAgain() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.js("location.href = '/p/two?slow'; return 0")
        try await stage.until("a load") {
          stage.coordinator.provisionalTransition(for: "home") != nil
        }
        stage.web.configuration.userContentController.removeAllUserScripts()
        stage.host.onCommit = {
          stage.host.onCommit = nil
          _ = stage.runtime.openDeepLink(stage.url("/p/home/three"))
        }
        try await stage.ready("/p/home/three")
        XCTAssertEqual(stage.coordinator.metrics.missingScripts, 0)
        stage.runtime.goBack(from: "home")
        try await stage.until("the bridge") {
          guard !stage.web.isLoading, stage.web.url?.path == "/p/two" else { return false }
          let epoch = await stage.peek("(window.__webShellBridge || {}).epoch", seconds: 3)
          return epoch == stage.coordinator.session(for: "home")?.epoch
        }
        XCTAssertEqual(stage.coordinator.metrics.scriptRepairs, 1)
        stage.runtime.teardown()
      }
    }

    /// Opens page A as a load that the shell has replaced: it runs the scripts of page B too, and it
    /// commits while B is on its way.
    @MainActor
    private func replaceWithB(
      on stage: TestStage, bridge: String, text: String?, isReload: Bool
    ) async throws {
      let web = stage.web
      let host = try XCTUnwrap(web.navigationDelegate as? WebViewHost)
      var other = stage.coordinator
      let replaced = try XCTUnwrap(
        other.begin(
          destinationID: "home", url: stage.url("/p/home/a"), kind: .link, epoch: bridge))
      host.stage(other.handshake(for: replaced))
      web.configuration.userContentController.addUserScript(
        WKUserScript(
          source: DocumentScripts.makeScript(epoch: "B"), injectionTime: .atDocumentStart,
          forMainFrameOnly: false, in: .defaultClient))
      // The shell hears of this load only when it commits, as from one that it replaced.
      web.navigationDelegate = nil
      let navigation = isReload
        ? web.reload() : web.load(URLRequest(url: stage.url("/p/home/a")))
      try await stage.until("the replaced page") {
        guard !web.isLoading, web.url?.path == "/p/home/a" else { return false }
        let state = await stage.peek("window.p && p.ready && b.epoch", seconds: 3)
        return state == bridge
      }
      if let text { try await stage.type(text) }
      web.navigationDelegate = host
      stage.host.nextEpoch = "B"
      XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/b")))
      host.webView(web, didCommit: navigation)
    }

    /// WebKit can commit Back and then cancel the rest of that load, or say nothing more.
    @MainActor
    func testAPageIsLookedAtHoweverItsLoadEnds() {
      live { base in
        for isReload in [false, true] {
          for end in [EndOfLoad.finished, .cancelled, .none] {
            for hasText in [false, true] {
              let name = "reload \(isReload), end \(end), text \(hasText)"
              let stage = try TestStage(base: base, tabs: ["home"])
              try await stage.ready("/p/home")
              if isReload { try await stage.follow("/p/home/a") }
              let web = stage.web
              let host = try XCTUnwrap(web.navigationDelegate as? WebViewHost)
              try await self.replaceWithB(
                on: stage, bridge: "A", text: hasText ? "text of A" : nil, isReload: isReload)
              try await stage.ready("/p/home/b")
              try await stage.type("text of B")
              try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }

              let delegate = EndingDelegate(host: host, end: end)
              web.navigationDelegate = delegate
              stage.runtime.goBack(from: "home")
              try await stage.until("the end of Back") { delegate.count > 0 }
              web.navigationDelegate = host
              if hasText {
                try await Task.sleep(nanoseconds: 1_500_000_000)
                let text = await stage.typed
                XCTAssertEqual(text, "text of A", name)
                XCTAssertEqual(stage.coordinator.textState(for: "home"), .edited, name)
                XCTAssertNotEqual(stage.coordinator.session(for: "home")?.epoch, "B", name)
              } else {
                try await stage.until("the bridge, \(name)", seconds: 10) {
                  guard !web.isLoading, web.url?.path == "/p/home/a" else { return false }
                  let epoch = await stage.peek("(window.__webShellBridge || {}).epoch", seconds: 3)
                  return epoch == stage.coordinator.session(for: "home")?.epoch
                }
                try await stage.ready("/p/home/a")
                XCTAssertNil(stage.coordinator.textState(for: "home"), name)
              }
              XCTAssertEqual(stage.coordinator.metrics.missingScripts, 1, name)
              XCTAssertEqual(stage.coordinator.metrics.scriptRepairs, hasText ? 0 : 1, name)

              web.goForward()
              try await stage.ready("/p/home/b")
              XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, "B", name)
              let text = await stage.typed
              XCTAssertEqual(text, "text of B", name)
              stage.runtime.teardown()
            }
          }
        }
      }
    }

    /// A replaced load can commit after the scripts of the next load came. That page then says that it
    /// is the next page. Back must not give it the session and the text of that one.
    @MainActor
    func testAPageWithTheScriptsOfTheNextOneNeverTakesItsSession() {
      live { base in
        // The bridge comes in its own message, so it can be the one of either load.
        for (bridge, isShared) in [("A", false), ("B", false), ("A", true), ("B", true)] {
          for hasText in [false, true] {
            let name = "bridge \(bridge), shared \(isShared), text \(hasText)"
            let stage = try TestStage(base: base, tabs: ["home"]) { $0.sharedWebView = isShared }
            try await stage.ready("/p/home")
            let web = stage.web
            try await self.replaceWithB(
              on: stage, bridge: bridge, text: hasText ? "text of A" : nil, isReload: false)
            try await stage.ready("/p/home/b")
            XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, "B", name)
            if !hasText {
              try await stage.type("text of B")
              try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
            }

            for round in 1...2 {
              let name = "\(name), round \(round)"
              stage.runtime.goBack(from: "home")
              try await stage.ready("/p/home/a")
              try await Task.sleep(nanoseconds: 300_000_000)
              try await stage.ready("/p/home/a")
              XCTAssertNotEqual(stage.coordinator.session(for: "home")?.epoch, "B", name)
              let text = await stage.typed
              if hasText {
                // A second load would delete the text, so the page stays.
                XCTAssertEqual(text, round == 1 ? "text of A" : "more text of A", name)
                XCTAssertEqual(stage.coordinator.textState(for: "home"), .edited, name)
                try await stage.type("more text of A")
              } else {
                XCTAssertEqual(text, "", name)
                XCTAssertNil(stage.coordinator.textState(for: "home"), name)
                let hello = try await stage.js("return JSON.stringify(await p.ask('shell.hello'))")
                XCTAssertTrue(hello.contains("\"ok\":true"), "\(name): \(hello)")
              }

              web.goForward()
              try await stage.ready("/p/home/b")
              XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, "B", name)
              XCTAssertEqual(
                stage.coordinator.textState(for: "home"), hasText ? nil : .edited, name)
              let next = await stage.typed
              XCTAssertEqual(next, hasText ? "" : "text of B", name)
              let hello = try await stage.js("return JSON.stringify(await p.ask('shell.hello'))")
              XCTAssertTrue(hello.contains("\"ok\":true"), "\(name): \(hello)")
            }
            XCTAssertEqual(stage.coordinator.metrics.scriptRepairs, hasText ? 0 : 1, name)
            stage.runtime.teardown()
          }
        }
      }
    }

    /// WebKit begins nothing here, because the address is only a jump within the page. It reports
    /// nothing either, and the tab would wait for ever.
    @MainActor
    func testALoadThatWebKitNeverBeginsIsAskedForAgain() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        let host = try XCTUnwrap(stage.web.navigationDelegate as? WebViewHost)
        let transition = try XCTUnwrap(
          stage.runtime.coordinator.begin(
            destinationID: "home", url: stage.url("/p/home#part"), kind: .link, epoch: "again"))
        host.stage(stage.coordinator.handshake(for: transition))
        XCTAssertTrue(host.load(transition))
        try await stage.until("the page", seconds: 20) {
          stage.coordinator.session(for: "home")?.epoch == "again"
        }
        XCTAssertEqual(stage.repeatedLoads, 1)
        try await stage.ready("/p/home")
        XCTAssertEqual(stage.retryTabs, [])
        stage.runtime.teardown()
      }
    }

    private enum Boundary: CaseIterable { case documentStart, hello, commit, finish, retry }

    /// Kill from the callback itself. Never guess a page's phase from a sleep or its URL.
    @MainActor
    func testTerminationAtDocumentStartHelloCommitFinishAndBehindRetry() {
      live { base in
        for boundary in Boundary.allCases {
          let stage = try TestStage(base: base, tabs: ["home"])
          let start = StartObserver()
          defer {
            TestSite.isBroken.set(false)
            stage.host.onHandshake = nil
            stage.host.onCommit = nil
            start.onStart = nil
            stage.runtime.teardown()
          }
          try await stage.ready("/p/home")
          let host = try XCTUnwrap(stage.web.navigationDelegate as? WebViewHost)
          let end = EndingDelegate(host: host, end: .finished)
          let fired = Flag()
          let stop: @MainActor () -> Void = {
            guard !fired.isSet else { return }
            fired.isSet = true
            stage.killWebProcess()
          }
          let target = boundary == .retry ? "/p/broken" : "/p/next"
          switch boundary {
          case .documentStart:
            let scripts = stage.web.configuration.userContentController
            scripts.removeScriptMessageHandler(
              forName: DocumentScripts.handlerName, contentWorld: .defaultClient)
            start.host = host
            start.onStart = stop
            scripts.add(start, contentWorld: .defaultClient, name: DocumentScripts.handlerName)
          case .hello: stage.host.onHandshake = stop
          case .commit: stage.host.onCommit = stop
          case .finish:
            end.onFinish = stop
            stage.web.navigationDelegate = end
          case .retry:
            try await stage.type("unsaved")
            try await stage.until("an edit") { stage.coordinator.textState(for: "home") == .edited }
            TestSite.isBroken.set(true)
          }
          stage.web.evaluateJavaScript("location.href = '\(target)'", completionHandler: nil)
          if boundary == .retry {
            try await stage.until("failed link") { host.isBehindRetry && !stage.retryTabs.isEmpty }
            TestSite.isBroken.set(false)
            stop()
          }
          try await stage.until("loss at \(boundary)") { stage.host.losses.count == 1 }
          end.onFinish = nil
          stage.web.navigationDelegate = host
          XCTAssertTrue(fired.isSet)
          XCTAssertEqual(stage.host.losses.first?.recoveryURL, stage.url(target), "\(boundary)")
          XCTAssertEqual(stage.host.losses.first?.reason,
            boundary == .retry ? .unsavedWebContentLost : .processTerminated)
          XCTAssertEqual(stage.retryTabs, ["home"])
          XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
          XCTAssertFalse(stage.coordinator.chromeTakeoverConfirmed)
          XCTAssertEqual(host.documentEpoch, "")
          XCTAssertEqual(host.reportedEpoch, "")
          XCTAssertTrue(stage.runtime.recover("home"))
          try await stage.ready(target)
          XCTAssertEqual(stage.retryTabs, [])
          XCTAssertEqual(stage.host.count("fallback"), 0)
          XCTAssertTrue(stage.coordinator.session(for: "home")?.didCompleteHandshake == true)
          XCTAssertEqual(stage.host.losses.count, 1)
        }
      }
    }

    @MainActor
    func testLateNavigationCallbacksCannotFinishOrReplaceTheNextPage() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        let web = stage.web
        let host = try XCTUnwrap(web.navigationDelegate as? WebViewHost)
        let observer = EndingDelegate(host: host, end: .finished)
        web.navigationDelegate = observer
        try await stage.follow("/p/old")
        let old = try XCTUnwrap(observer.finished)
        web.navigationDelegate = host
        try await stage.follow("/p/new")
        let before = stage.coordinator
        host.webView(web, didStartProvisionalNavigation: old)
        host.webView(web, didFailProvisionalNavigation: old, withError: URLError(.cancelled))
        host.webView(web, didCommit: old)
        host.webView(web, didFinish: old)
        host.webView(web, didFail: old, withError: URLError(.timedOut))
        XCTAssertEqual(stage.coordinator, before)
        XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0)
        XCTAssertEqual(stage.retryCount, 0)
        try await stage.ready("/p/new")
      }
    }

    @MainActor
    func testRetryAndAutomaticRecoveryStartOneLoadAndKeepScroll() {
      live { base in
        for automatic in [false, true] {
          let stage = try TestStage(base: base, tabs: ["home"]) { $0.recoversAutomatically = automatic }
          defer { stage.runtime.teardown() }
          try await stage.ready("/p/home")
          try await stage.js("scrollTo(0, 1500); return 0")
          try await stage.until("scroll") { await stage.peek("scrollY") == "1500" }
          // Give WebKit time to record this position, as in the single-Retry control below.
          try await Task.sleep(nanoseconds: 500_000_000)
          let count = stage.coordinator.metrics.begunTransitions
          let observed = Flag()
          stage.host.onDecide = {
            guard !observed.isSet else { return }
            observed.isSet = true
            let recovery = stage.coordinator.provisionalTransition(for: "home")
            XCTAssertEqual(recovery?.kind, .recovery)
            XCTAssertFalse(stage.runtime.recover("home"))
            XCTAssertEqual(stage.coordinator.provisionalTransition(for: "home"), recovery)
          }
          defer { stage.host.onDecide = nil }
          stage.killWebProcess()
          if !automatic {
            try await stage.until("Retry") { stage.retryTabs.contains("home") }
            XCTAssertTrue(stage.runtime.recover("home"))
            XCTAssertFalse(stage.runtime.recover("home"))
          }
          try await stage.until("recovered") { stage.host.count("commit /p/home") == 2 }
          try await stage.ready("/p/home")
          XCTAssertTrue(observed.isSet)
          XCTAssertEqual(stage.coordinator.metrics.begunTransitions, count + 1)
          XCTAssertEqual(stage.repeatedLoads, 0)
          try await stage.until("restored") { await stage.peek("Math.round(scrollY)") == "1500" }
        }
      }
    }

    @MainActor
    func test03RecoveryKeepsPlaceScrollPositionAndHistory() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.js("history.pushState(null, '', '/p/home-42'); scrollTo(0, 1500); return 0")
        try await stage.until("scrolled") { await stage.peek("scrollY") == "1500" }
        // WebKit records the position a moment later.
        try await Task.sleep(nanoseconds: 500_000_000)
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        stage.runtime.recover("home")
        try await stage.ready("/p/home-42")
        XCTAssertEqual(stage.repeatedLoads, 0, "A load by address has no scroll position")
        try await stage.until("scroll position") { await stage.peek("Math.round(scrollY)") == "1500" }
        XCTAssertEqual(stage.web.backForwardList.backList.count, 1)
        stage.runtime.teardown()
      }
    }

    /// On a busy device the new web process needs its time. That is no load that did not begin.
    @MainActor
    func test03ASlowWebProcessKeepsTheScrollPosition() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.js("scrollTo(0, 1500); return 0")
        try await Task.sleep(nanoseconds: 500_000_000)
        let old = stage.webProcess
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        stage.runtime.recover("home")
        try await stage.until("a new process") { stage.webProcess > 1 && stage.webProcess != old }
        let new = stage.webProcess
        kill(new, SIGSTOP)
        defer { kill(new, SIGCONT) }
        try await Task.sleep(nanoseconds: 3_000_000_000)
        kill(new, SIGCONT)
        try await stage.ready("/p/home")
        XCTAssertEqual(stage.repeatedLoads, 0)
        try await stage.until("scroll position") { await stage.peek("Math.round(scrollY)") == "1500" }
        stage.runtime.teardown()
      }
    }

    /// A process asks the shell about its load, answers other questions, and begins the load only when
    /// it gets the decision. So an answer does not say that nothing begins, also when the app was busy
    /// and decided late.
    @MainActor
    func test03AWebProcessThatStopsBeforeItsLoadKeepsTheScrollPosition() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        try await stage.js("scrollTo(0, 1500); return 0")
        // A process that is faster than this test does not stop at the right moment. Then try again.
        for _ in 1...5 {
          try await stage.until("scroll position") {
            await stage.peek("Math.round(scrollY)") == "1500"
          }
          // WebKit records the position a moment later.
          try await Task.sleep(nanoseconds: 500_000_000)
          let old = stage.webProcess
          stage.killWebProcess()
          try await stage.until("Retry") { stage.retryTabs.contains("home") }
          let asked = Flag()
          let answered = Flag()
          stage.host.onDecide = { asked.isSet = true }
          stage.runtime.recover("home")
          try await stage.until("a new process") { stage.webProcess > 1 && stage.webProcess != old }
          let new = stage.webProcess
          kill(new, SIGSTOP)
          defer {
            stage.host.onDecide = nil
            kill(new, SIGCONT)
          }
          // The questions of the shell now wait for the process, behind its load. So does this one.
          try await Task.sleep(nanoseconds: 1_200_000_000)
          stage.askProcess(answered)
          let isInTime = !asked.isSet
          if isInTime {
            stage.host.onDecide = {
              asked.isSet = true
              usleep(300_000)  // The process answers, but it has no decision yet.
              kill(new, SIGSTOP)
            }
            kill(new, SIGCONT)
            usleep(700_000)  // The app is busy, so its decision waits behind other work.
            try await stage.until("the question about the load") { asked.isSet }
            stage.host.onDecide = nil
            try await Task.sleep(nanoseconds: 3_000_000_000)
          }
          let isRightMoment = isInTime && answered.isSet
          kill(new, SIGCONT)
          try await stage.ready("/p/home")
          XCTAssertEqual(stage.repeatedLoads, 0)
          try await stage.until("scroll position") {
            await stage.peek("Math.round(scrollY)") == "1500"
          }
          if isRightMoment { return }
        }
        XCTFail("The process never answered before it began its load")
      }
    }

    /// The new web process has no page yet, so WebKit has nothing to reload.
    @MainActor
    func test03RetryWorksAgainAfterARecoveryThatFailed() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.follow("/p/broken")
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        TestSite.isBroken.set(true)
        for _ in 1...2 {
          stage.runtime.recover("home")
          XCTAssertEqual(stage.retryTabs, [])
          try await stage.until("Retry again") { stage.retryTabs.contains("home") }
        }
        TestSite.isBroken.set(false)
        stage.runtime.recover("home")
        try await stage.ready("/p/broken")
        XCTAssertEqual(stage.web.backForwardList.backList.map(\.url.path), ["/p/home"])
        stage.runtime.teardown()
      }
    }

    /// Reload and a restored history repeat the request of the page, also when it was a form.
    @MainActor
    func testRecoveryNeverSendsAFormAgain() {
      live { _ in
        let server = try MethodServer()
        defer { server.stop() }
        let stage = try TestStage(base: try await server.start(), tabs: ["home", "guide"])
        try await stage.ready("/p/home")
        try await stage.js("document.querySelector('#f').submit(); return 0")
        try await stage.ready("/p/posted")
        XCTAssertEqual(server.methods(of: "/p/posted"), ["POST"])
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        stage.runtime.recover("home")
        try await stage.ready("/p/posted")
        XCTAssertEqual(server.methods(of: "/p/posted"), ["POST", "GET"])
        // The entry that would send the form again is gone.
        XCTAssertEqual(stage.web.backForwardList.backList.map(\.url.path), ["/p/home"])
        // The shell only passed that page. WebKit 18 asks for it once more all the same and drops the
        // answer, so there the count of commits below is the proof.
        let passed = server.methods(of: "/p/home")
        if #available(macOS 26, *) {
          XCTAssertEqual(passed, ["GET"])
        } else {
          XCTAssertTrue(passed == ["GET"] || passed == ["GET", "GET"], "\(passed)")
        }
        XCTAssertEqual(stage.host.count("commit"), 3)
        try await stage.back(to: "/p/home")
        try await stage.js("history.forward(); return 0")
        try await stage.ready("/p/posted")
        XCTAssertEqual(server.methods(of: "/p/posted").filter { $0 == "POST" }.count, 1)

        let gets = server.methods(of: "/p/posted").count
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home")))
        try await stage.ready("/p/home")
        try await stage.js("document.querySelector('#f').submit(); return 0")
        try await stage.ready("/p/posted")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 1)
        stage.selectTab("home")
        try await stage.ready("/p/posted")
        XCTAssertEqual(server.methods(of: "/p/posted").dropFirst(gets), ["POST", "GET"])
        try await stage.back(to: "/p/home")
        XCTAssertEqual(server.methods(of: "/p/posted").dropFirst(gets), ["POST", "GET"])
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test04TextThatBackRestoredKeepsTheTabInMemory() {
      live { base in
        let stage = try TestStage(base: base)
        try await stage.ready("/p/home")
        try await stage.type("before the link")
        try await stage.follow("/p/next")
        try await stage.back(to: "/p/home")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 2)
        stage.selectTab("home")
        let text = await stage.typed
        XCTAssertEqual(text, "before the link")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test05ABusySharedPageIsAskedAgainInsteadOfReplaced() {
      live { base in
        let stage = try TestStage(base: base) {
          $0.sharedWebView = true
          $0.navigationAckTimeout = 0.2
        }
        try await stage.ready("/p/home")
        try await stage.type("unsaved")
        try await stage.js(
          "setTimeout(() => { const end = Date.now() + 900; while (Date.now() < end); }, 0); return 0")
        try await Task.sleep(nanoseconds: 50_000_000)
        stage.selectTab("guide")
        try await stage.until("answer") { stage.host.count("navigated guide") == 1 }
        XCTAssertEqual(stage.host.count("commit"), 1)
        XCTAssertEqual(stage.selected, "guide")
        let text = await stage.typed
        XCTAssertEqual(text, "unsaved")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test05APageThatNeverAnswersKeepsItsTextAndItsTab() {
      live { base in
        let stage = try TestStage(base: base) {
          $0.sharedWebView = true
          $0.navigationAckTimeout = 0.2
          self.drafts(&$0)
        }
        try await stage.ready("/p/home")
        try await stage.type("unsaved")
        try await stage.js("p.mute = true; return 0")
        stage.selectTab("guide")
        try await stage.until("the old tab") { stage.selected == "home" }
        XCTAssertEqual(stage.coordinator.activeDestinationID, "home")
        XCTAssertTrue(stage.coordinator.canCauseVisibleEffects("home"))
        XCTAssertEqual(
          stage.host.refusals,
          [NavigationRefusal(
            url: stage.url("/p/guide"), destinationID: "guide", reason: .unansweredTabChange,
            isUserTap: false)])
        // The page hears about both changes, so it can catch up later.
        let tabs = await stage.peek("p.got.filter(m => m.type === 'navigate').map(m => m.tab)")
        XCTAssertEqual(tabs, "guide,home")
        XCTAssertEqual(stage.host.count("commit"), 1)
        // A page whose draft covers its text is replaced at once, as before.
        try await stage.js("p.type(''); return p.save(true)")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        XCTAssertEqual(stage.host.count("commit"), 2)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test06LostTextIsReportedForTheTabThatHadIt() {
      live { base in
        let shared = try TestStage(base: base) { $0.sharedWebView = true }
        try await shared.ready("/p/home")
        try await shared.type("never saved")
        shared.selectTab("guide")
        try await shared.until("answer") { shared.host.count("navigated guide") == 1 }
        shared.killWebProcess()
        try await shared.until("Retry") { shared.retryTabs.contains("guide") }
        XCTAssertEqual(shared.runtime.recoveryState(for: "home").reason, .unsavedWebContentLost)
        XCTAssertEqual(shared.runtime.recoveryState(for: "guide").reason, .processTerminated)
        shared.runtime.teardown()

        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        XCTAssertTrue(stage.runtime.saveDraft("first sentence", for: "home").saved)
        try await stage.type("first sentence and much more")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        let state = stage.runtime.recoveryState(for: "home")
        XCTAssertEqual(state.reason, .unsavedWebContentLost)
        XCTAssertTrue(state.hasInMemoryDraft)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testAFailedLinkDoesNotLoseThePageBehindRetry() {
      live { base in
        TestSite.isBroken.set(true)
        let stage = try TestStage(base: base)
        try await stage.ready("/p/home")
        try await stage.type("typed before the dead link")
        try await stage.js("location.href = '/p/broken'; return 0")
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        // The page is still there, behind Retry, so a memory warning must not release it.
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 2)
        TestSite.isBroken.set(false)
        stage.selectTab("home")
        try await stage.ready("/p/broken")
        try await stage.back(to: "/p/home")
        try await stage.until("resumed") { stage.coordinator.metrics.resumedDocuments == 1 }
        let text = await stage.typed
        XCTAssertEqual(text, "typed before the dead link")
        try await stage.js("p.send('haptic', { style: 'light' }); return 0")
        try await stage.until("haptic") { stage.host.count("haptic") == 1 }
        stage.runtime.teardown()
      }
    }

    /// The page is behind Retry then. It can save its text and ask for nothing that the user sees.
    @MainActor
    func testAPageBehindRetryConnectsAndSaves() {
      live { base in
        for page in ["/p/home", "/p/home?late=900", "/p/half"] {
          TestSite.isBroken.set(true)
          let stage = try TestStage(base: base) {
            self.drafts(&$0)
            $0.requestProvider = SlowProvider()
          }
          if page == "/p/half" {
            // This page fails itself, a second after it came on screen.
            try await stage.ready("/p/home")
            try await stage.js("location.href = '/p/half'; return 0")
            try await stage.until("half a page") { stage.host.count("commit /p/half") == 1 }
          } else {
            _ = stage.runtime.openDeepLink(stage.url(page))
          }
          try await stage.until("the page") { await stage.peek("Boolean(window.p)") == "true" }
          try await stage.type("typed")
          try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
          if page != "/p/half" { try await stage.js("location.href = '/p/broken'; return 0") }
          try await stage.until("Retry") { stage.retryTabs.contains("home") }
          try await stage.until("connected") { await stage.peek("p.ready") == "true" }
          let answer = try await stage.js("t.value = 'typed'; return p.save(true)")
          XCTAssertTrue(answer.contains("\"saved\""), "\(page): \(answer)")
          XCTAssertEqual(stage.runtime.draft(for: "home", key: "note")?.text, "typed", page)
          let slow = try await stage.js("return JSON.stringify(await p.ask('slow', {}))")
          XCTAssertTrue(slow.contains("inactive"), slow)
          try await stage.js("p.send('haptic', { style: 'light' }); return 0")
          try await Task.sleep(nanoseconds: 100_000_000)
          XCTAssertEqual(stage.host.count("haptic"), 0, page)
          XCTAssertTrue(stage.retryTabs.contains("home"))
          // The draft has all the text, so the tab may go.
          stage.selectTab("guide")
          try await stage.ready("/p/guide")
          stage.runtime.evictCleanInactive(keeping: 1)
          XCTAssertEqual(stage.runtime.activeViewCount, 1, page)
          stage.runtime.teardown()
        }
      }
    }

    @MainActor
    func testASharedPageStaysWhenAnotherTabCannotLoad() {
      live { base in
        TestSite.isBroken.set(true)
        let stage = try TestStage(base: base, tabs: ["home", "broken"], bridge: false) {
          $0.sharedWebView = true
        }
        try await stage.ready("/p/home")
        try await stage.type("unsaved")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        stage.selectTab("broken")
        try await stage.until("Retry") { stage.retryTabs.contains("broken") }
        stage.selectTab("home")
        XCTAssertFalse(stage.retryTabs.contains("home"))
        XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
        let text = await stage.typed
        XCTAssertEqual(text, "unsaved")
        XCTAssertEqual(stage.host.count("commit"), 1)
        stage.runtime.teardown()

        // With a bridge the page is connected again.
        let connected = try TestStage(base: base, tabs: ["home", "broken"]) { $0.sharedWebView = true }
        try await connected.ready("/p/home")
        try await connected.type("unsaved")
        XCTAssertTrue(connected.runtime.openDeepLink(connected.url("/p/broken")))
        try await connected.until("Retry") { connected.retryTabs.contains("broken") }
        connected.selectTab("home")
        let hello = try await connected.js("return JSON.stringify(await p.ask('shell.hello'))")
        XCTAssertTrue(hello.contains("\"ok\":true"), hello)
        try await connected.js("p.send('haptic', { style: 'light' }); return 0")
        try await connected.until("haptic") { connected.host.count("haptic") == 1 }
        let kept = await connected.typed
        XCTAssertEqual(kept, "unsaved")
        TestSite.isBroken.set(false)
        connected.runtime.teardown()
      }
    }

    /// A tab that loads again alone looks as if nothing had happened, so the host must hear first.
    @MainActor
    func testTheHostHearsThatTextIsLostBeforeThePageLoadsAgain() {
      live { base in
        for isAutomatic in [true, false] {
          let stage = try TestStage(base: base, tabs: ["home"]) {
            $0.recoversAutomatically = isAutomatic
          }
          try await stage.ready("/p/home")
          try await stage.type("half a sentence")
          try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
          let isFirst = TestFlag()
          stage.host.onLoss = { [weak stage] in
            isFirst.set(stage?.coordinator.metrics.begunTransitions == 1)
          }
          stage.killWebProcess()
          try await stage.until("the loss") { !stage.host.losses.isEmpty }
          XCTAssertTrue(isFirst.value, "Before the next load")
          stage.host.onLoss = nil
          XCTAssertEqual(stage.host.losses.map(\.reason), [.unsavedWebContentLost])
          XCTAssertEqual(stage.host.losses.first?.recoveryURL, stage.url("/p/home"))
          if !isAutomatic { stage.runtime.recover("home") }
          try await stage.ready("/p/home")
          // Without text it is a loss of the page only.
          stage.killWebProcess()
          try await stage.until("the second loss") { stage.host.losses.count == 2 }
          XCTAssertEqual(stage.host.losses.last?.reason, .processTerminated)
          stage.runtime.teardown()
        }

        let shared = try TestStage(base: base) { $0.sharedWebView = true }
        try await shared.ready("/p/home")
        try await shared.type("never saved")
        shared.selectTab("guide")
        try await shared.until("answer") { shared.host.count("navigated guide") == 1 }
        // The host answers the loss with another page. Retry must not hide it.
        shared.host.onLoss = { [weak shared] in
          guard let shared else { return }
          shared.host.onLoss = nil
          XCTAssertTrue(shared.runtime.openDeepLink(shared.url("/p/guide/after")))
        }
        shared.killWebProcess()
        try await shared.ready("/p/guide/after")
        XCTAssertEqual(shared.host.losses.map(\.destinationID), ["home", "guide"])
        XCTAssertEqual(
          shared.host.losses.map(\.reason), [.unsavedWebContentLost, .processTerminated])
        XCTAssertEqual(shared.retryTabs, [])
        shared.runtime.teardown()

        let ended = try TestStage(base: base, tabs: ["home"]) { $0.recoversAutomatically = true }
        try await ended.ready("/p/home")
        ended.host.onLoss = { [weak ended] in ended?.runtime.teardown() }
        ended.killWebProcess()
        try await ended.until("the end") { ended.coordinator.isTornDown }
        XCTAssertEqual(ended.runtime.activeViewCount, 0)
      }
    }

    @MainActor
    func testTextBehindBackKeepsTheTabInMemory() {
      live { base in
        let stage = try TestStage(base: base)
        try await stage.ready("/p/home")
        try await stage.type("on the first page")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        try await stage.follow("/p/next")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 2)
        stage.selectTab("home")
        try await stage.ready("/p/next")
        try await stage.back(to: "/p/home")
        let text = await stage.typed
        XCTAssertEqual(text, "on the first page")
        // Text that went to the server with a form is not lost with the page.
        try await stage.js("document.querySelector('#f').submit(); return 0")
        try await stage.ready("/p/posted")
        stage.selectTab("guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 1)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testTextInAFrameKeepsTheTabInMemory() {
      live { base in
        let frames = [
          ("an address", "f.src = '/p/inner'"),
          ("srcdoc", "f.srcdoc = '<textarea></textarea>'"),
          ("a sandbox", "f.setAttribute('sandbox', 'allow-scripts allow-same-origin'); f.srcdoc = '<input>'"),
          ("a document that the page writes", "blank = '<body contenteditable>x</body>'"),
        ]
        for (name, make) in frames {
          let stage = try TestStage(base: base)
          try await stage.ready("/p/home")
          try await stage.js(
            """
            let blank; const f = document.createElement('iframe'); \(make)
            const loaded = blank ? 0 : new Promise(done => f.onload = done)
            document.body.append(f)
            if (blank) { const d = f.contentDocument; d.open(); d.write(blank); d.close() }
            await loaded
            const view = f.contentWindow, field = view.document.querySelector('textarea, input') || view.document.body
            field.dispatchEvent(new view.InputEvent('input', { bubbles: true }))
            return 0
            """)
          try await stage.until("edited in \(name)", seconds: 10) {
            stage.coordinator.textState(for: "home") == .edited
          }
          stage.selectTab("guide")
          try await stage.ready("/p/guide")
          stage.runtime.evictCleanInactive(keeping: 1)
          XCTAssertEqual(stage.runtime.activeViewCount, 2, name)
          stage.runtime.teardown()
        }
      }
    }

    /// The limit for all drafts can refuse a text that is small enough for one draft.
    @MainActor
    func testARefusedHostDraftIsNotTakenForASavedOne() {
      live { base in
        let stage = try TestStage(base: base) {
          $0.drafts = ShellDraftOptions(limits: DraftLimits(entryBytes: 100, totalBytes: 100, entries: 5))
        }
        try await stage.ready("/p/home")
        XCTAssertTrue(
          stage.runtime.saveDraft(String(repeating: "x", count: 100), for: "guide").saved)
        try await stage.type("hello and more")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        let result = stage.runtime.saveDraft("hello", for: "home")
        XCTAssertEqual(result.failure, .oversize)
        XCTAssertNil(stage.runtime.draft(for: "home", key: ""))
        XCTAssertNil(stage.coordinator.drafts.draft(for: "home"))
        XCTAssertEqual(stage.runtime.recoveryState(for: "home").reason, .draftCapacityRejected)
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        XCTAssertEqual(stage.runtime.recoveryState(for: "home").reason, .unsavedWebContentLost)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testRecoveryStateCountsADraftWithAKey() {
      live { base in
        let stage = try TestStage(base: base, configure: self.drafts)
        try await stage.ready("/p/home")
        XCTAssertFalse(stage.runtime.recoveryState(for: "home").hasInMemoryDraft)
        try await stage.type("first part")
        _ = try await stage.js("return p.save(false)")
        try await stage.type("first part and more")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        XCTAssertEqual(stage.host.losses.map(\.hasInMemoryDraft), [true])
        XCTAssertTrue(stage.runtime.recoveryState(for: "home").hasInMemoryDraft)
        XCTAssertFalse(stage.runtime.recoveryState(for: "guide").hasInMemoryDraft)
        stage.runtime.teardown()
      }
    }

    /// Before the first page says which tab it shows, Back wrote its address to the other tab.
    @MainActor
    func testBackInASharedWebViewReturnsToTheRightAddresses() {
      live { base in
        let stage = try TestStage(base: base, bridge: false) { $0.sharedWebView = true }
        try await stage.ready("/p/home")
        try await stage.follow("/p/home/one")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        try await stage.follow("/p/guide/one")
        try await stage.js("history.go(-2); return 0")
        try await stage.until("home") { stage.selected == "home" }
        try await stage.ready("/p/home/one")
        XCTAssertEqual(stage.coordinator.lastCommittedURL(for: "home"), stage.url("/p/home/one"))
        XCTAssertEqual(stage.coordinator.lastCommittedURL(for: "guide"), stage.url("/p/guide/one"))
        stage.selectTab("guide")
        try await stage.ready("/p/guide/one")
        stage.runtime.teardown()
      }
    }

    // MARK: Bridge

    @MainActor
    func test09AScriptThatStartsLateStillConnects() {
      live { base in
        for page in ["/p/home?late=600&old", "/p/home?late=600"] {
          let stage = try TestStage(base: base, tabs: ["home"]) { $0.handshakeTimeout = 0.1 }
          _ = stage.runtime.openDeepLink(stage.url(page))
          try await stage.until("fallback") { stage.host.count("fallback") >= 1 }
          try await stage.ready("/p/home")
          try await stage.until("connected") {
            stage.coordinator.session(for: "home")?.negotiatedVersion == .v2
          }
          try await stage.js("p.send('haptic', { style: 'light' }); return 0")
          try await stage.until("haptic") { stage.host.count("haptic") == 1 }
          stage.runtime.teardown()
        }
      }
    }

    @MainActor
    func test10ARefusedMessageTellsThePageWhy() {
      live { base in
        let stage = try TestStage(base: base)
        try await stage.ready("/p/home")
        stage.runtime.lifecycleChanged(to: .inactive)
        try await stage.js("p.send('action', { revision: 1, id: 'send' }); return 0")
        try await stage.until("notice") { await stage.peek("p.got.at(-1).type") == "rejected" }
        let notice = await stage.peek("JSON.stringify(p.got.at(-1), Object.keys(p.got.at(-1)).sort())")
        let epoch = stage.coordinator.session(for: "home")?.epoch ?? ""
        XCTAssertEqual(
          notice,
          #"{"epoch":"\#(epoch)","of":"action","reason":"inactive","ref":1,"type":"rejected","version":2}"#)
        stage.runtime.lifecycleChanged(to: .active)
        try await stage.js(
          """
          p.got = []
          p.send('action', { revision: 1, id: 'send' })
          p.send('menu', { seq: 1 })
          p.send('sheet', { id: 'x', detents: ['large'] })
          p.send('navigate', { tab: 'nowhere' })
          p.send('action', { revision: 'x', id: 'send' })
          p.send('menu', { version: 1 })
          return 0
          """)
        try await stage.until("notices") {
          await stage.peek("p.got.filter(m => m.type === 'rejected').length") == "5"
        }
        let reasons = await stage.peek("p.got.filter(m => m.type === 'rejected').map(m => m.reason)")
        XCTAssertEqual(
          reasons,
          "stale-sequence,missing-capability,unknown-destination,invalid,unsupported-version")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        let home = stage.webs["home"]
        try await stage.js("p.got = []; p.send('menu'); return 0", in: home)
        try await stage.until("hidden") {
          try await stage.js("return p.got.map(m => m.reason).join()", in: home) == "hidden"
        }
        XCTAssertEqual(stage.host.count("action"), 1)
        XCTAssertEqual(stage.coordinator.metrics.rejectionNotices, 7)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test11ARepeatedActionWithoutASequenceReachesTheHostOnce() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.js(
          "for (const id of ['send', 'send', 'stop', 'send']) p.send('action', { revision: 1, id, seq: undefined }); return 0")
        try await stage.until("actions") { stage.host.count("action") == 3 }
        try await stage.until("notice") { await stage.peek("p.got.at(-1).reason") == "duplicate" }
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test12FramesThatThePageWritesItselfLoad() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.js(
          """
          window.alive = []; addEventListener('message', e => alive.push(e.data))
          for (const kind of ['srcdoc', 'blob', 'foreign']) {
            const html = '<script>parent.postMessage("' + kind + ' " + typeof window.__webShellBridge, "*")<\\/script>'
            const f = document.createElement('iframe')
            f.setAttribute('sandbox', 'allow-scripts')
            if (kind === 'srcdoc') f.srcdoc = html
            if (kind === 'blob') f.src = URL.createObjectURL(new Blob([html], { type: 'text/html' }))
            if (kind === 'foreign') f.src = 'https://foreign.example/'
            document.body.append(f)
          }
          return 0
          """)
        try await stage.until("two frames") {
          await stage.peek("alive.sort()") == "blob undefined,srcdoc undefined"
        }
        XCTAssertEqual(stage.host.refusals, [], "Only the main frame is reported")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test13TheHostHearsOfEachRefusedLinkOnce() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        let cases: [(String, NavigationRefusal.Reason, Bool)] = [
          ("document.querySelector('#out').click()", .untrustedOrigin, true),
          ("document.querySelector('#hop').click()", .untrustedOrigin, false),
          ("document.querySelector('#missing').click()", .httpStatus(404), false),
          ("location.href = 'mailto:a@example.org'", .externalScheme, false),
          ("location.href = 'tel:+15550100'", .externalScheme, false),
          ("open('mailto:a@example.org')", .externalScheme, false),
          ("document.querySelector('#blank').click()", .newWindow, true),
          ("open('/p/two')", .newWindow, false),
        ]
        for (index, (script, reason, isUserTap)) in cases.enumerated() {
          try await stage.js("\(script); return 0")
          try await stage.until(script) { stage.host.refusals.count > index }
          try await Task.sleep(nanoseconds: 100_000_000)
          XCTAssertEqual(stage.host.refusals.count, index + 1, script)
          XCTAssertEqual(stage.host.refusals[index].reason, reason, script)
          XCTAssertEqual(stage.host.refusals[index].isUserTap, isUserTap, script)
        }
        XCTAssertEqual(stage.coordinator.metrics.refusedNavigations, cases.count)
        let path = await stage.peek("location.pathname")
        XCTAssertEqual(path, "/p/home")
        try await stage.js("p.send('haptic', { style: 'light' }); return 0")
        try await stage.until("the bridge still works") { stage.host.count("haptic") == 1 }
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test14SharedModeWithoutABridgeReturnsToTheLastPage() {
      live { base in
        let stage = try TestStage(base: base, bridge: false) { $0.sharedWebView = true }
        try await stage.ready("/p/home")
        try await stage.follow("/p/home-2")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.selectTab("home")
        try await stage.ready("/p/home-2")
        stage.runtime.teardown()
      }
    }

    private struct InsetsOnly: BridgeProvider { let capabilities = ["insets"] }

    @MainActor
    func testKeyboardPublishesGeometryAndAnEditingTabStaysInMemory() {
      live { base in
        for viewport in [true, false] {
          let stage = try TestStage(base: base) {
            if !viewport { $0.bridgeProvider = InsetsOnly() }
          }
          defer { stage.runtime.teardown() }
          try await stage.ready("/p/home")
          let inset = viewport
            ? "p.got.filter(m => m.type === 'viewport').at(-1)?.keyboard"
            : "p.got.filter(m => m.type === 'insets').at(-1)?.bottom"
          stage.showKeyboard(frame: CGRect(x: 0, y: 420, width: 390, height: 280))
          try await stage.until("keyboard shown") { await stage.peek(inset) == "280" }
          XCTAssertTrue(stage.coordinator.isEditing("home"))
          stage.selectTab("guide")
          try await stage.ready("/p/guide")
          stage.runtime.evictCleanInactive(keeping: 1)
          XCTAssertEqual(stage.runtime.activeViewCount, 2)
          stage.runtime.keyboardChanged(to: nil)
          XCTAssertFalse(stage.coordinator.isEditing("home"))
          XCTAssertEqual(stage.coordinator.textState(for: "home"), .edited)
          stage.selectTab("home")
          try await stage.until("keyboard hidden") { await stage.peek(inset) == "0" }
          XCTAssertEqual(stage.host.count("commit /p/home"), 1)
        }
      }
    }

    @MainActor
    func testSamePathAfterBackAndRecoveryRejectsPreviousEpochs() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"], configure: self.drafts)
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        let first = try XCTUnwrap(stage.coordinator.session(for: "home")?.epoch)
        try await stage.type("first page")
        try await stage.follow("/p/next")
        stage.host.nextEpoch = first
        try await stage.follow("/p/home")
        let second = try XCTUnwrap(stage.coordinator.session(for: "home")?.epoch)
        XCTAssertNotEqual(first, second)
        let empty = await stage.typed
        XCTAssertEqual(empty, "")
        try await stage.type("second page")
        try await stage.back(to: "/p/next")
        try await stage.back(to: "/p/home")
        let original = await stage.typed
        XCTAssertEqual(original, "first page")
        XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, first)
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        stage.host.nextEpoch = first
        XCTAssertTrue(stage.runtime.recover("home"))
        try await stage.ready("/p/home")
        let current = try XCTUnwrap(stage.coordinator.session(for: "home")?.epoch)
        XCTAssertFalse([first, second].contains(current))
        let prior = try XCTUnwrap(stage.coordinator.session(for: "home")?.stats().droppedStaleEpoch)
        for old in [first, second] {
          let reason = try await stage.js("""
            p.send('haptic', { epoch: '\(old)', style: 'light' });
            const result = await b.request({ version: 2, type: 'request', epoch: '\(old)',
              id: 'old', method: 'draft.save', params: { key: 'note', text: 'stale', base: 0 } });
            return result.error?.code;
            """)
          XCTAssertEqual(reason, "stale-document")
        }
        try await stage.js("p.send('haptic', { style: 'light' }); return 0")
        try await stage.until("one current haptic") { stage.host.count("haptic") > 0 }
        XCTAssertEqual(stage.host.count("haptic"), 1)
        XCTAssertEqual(stage.coordinator.session(for: "home")?.stats().droppedStaleEpoch, prior + 2)
        XCTAssertFalse(stage.runtime.recoveryState(for: "home").hasInMemoryDraft)
        let found = await stage.peek("(await p.ask('draft.load', { key: 'note' })).value.found")
        XCTAssertEqual(found, "false")

        // The URL is not a session key. A new runtime must not inherit the first one's draft.
        try await stage.type("first session")
        let saved = await stage.peek("JSON.parse(await p.save(true)).ok")
        XCTAssertEqual(saved, "true")
        stage.runtime.teardown()
        let fresh = try TestStage(base: base, tabs: ["home"], configure: self.drafts)
        defer { fresh.runtime.teardown() }
        try await fresh.ready("/p/home")
        XCTAssertNotEqual(fresh.coordinator.session(for: "home")?.epoch, current)
        let restored = await fresh.typed
        XCTAssertEqual(restored, "")
        try await fresh.js("p.send('haptic', { style: 'light' }); return 0")
        try await fresh.until("fresh haptic") { fresh.host.count("haptic") == 1 }
        XCTAssertEqual(stage.host.count("haptic"), 1)
      }
    }

    @MainActor
    func test15TheHostChoosesTheWebsiteDataStore() {
      live { base in
        let store = WKWebsiteDataStore.nonPersistent()
        for expected in ["null", "kept"] {
          let stage = try TestStage(base: base, tabs: ["home"]) { $0.websiteDataStore = { store } }
          try await stage.ready("/p/home")
          let value = await stage.peek("localStorage.getItem('note')")
          XCTAssertEqual(value, expected)
          try await stage.js("localStorage.setItem('note', 'kept'); return 0")
          stage.runtime.teardown()
        }
      }
    }

    @MainActor
    func test16AHugeMessageIsRefused() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.js("p.send('haptic', { style: 'light', pad: 'x'.repeat(2 << 20) }); return 0")
        try await stage.until("notice") { await stage.peek("p.got.at(-1).reason") == "too-large" }
        try await stage.js("p.send('haptic', { style: 'light', pad: 'x'.repeat(1 << 20) }); return 0")
        try await stage.until("haptic") { stage.host.count("haptic") == 1 }
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test17APageThatConnectsWhileTheAppIsInactiveIsTold() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        stage.runtime.lifecycleChanged(to: .inactive)
        try await stage.ready("/p/home")
        try await stage.until("lifecycle") { await stage.peek("p.got[0] && p.got[0].state") == "inactive" }
        let hello = await stage.peek("p.hello.value.lifecycle")
        XCTAssertEqual(hello, "inactive")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func test18ADownloadLinkKeepsThePageAndGoesToTheHost() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        try await stage.js("document.querySelector('#file').click(); return 0")
        try await stage.until("refusal") { !stage.host.refusals.isEmpty }
        XCTAssertEqual(stage.host.refusals.map(\.reason), [.download])
        XCTAssertEqual(stage.host.refusals.first?.url, stage.url("/p/file"))
        XCTAssertEqual(stage.host.count("commit"), 1)
        stage.runtime.teardown()
      }
    }

    // MARK: Release and return

    /// Loads home with a draft that covers its text, one link deep and scrolled, then hides it.
    @MainActor private func hiddenTabWithDraft(_ stage: TestStage) async throws {
      try await stage.ready("/p/home")
      try await stage.follow("/p/home-2")
      try await stage.js("history.pushState(null, '', '/p/home-42'); return 0")
      try await stage.type("kept text")
      let answer = try await stage.js("return p.save(true)")
      XCTAssertTrue(answer.contains("\"saved\""), answer)
      XCTAssertEqual(stage.coordinator.textState(for: "home"), .covered)
      try await stage.js("scrollTo(0, 1200); return 0")
      try await stage.until("scrolled") { await stage.peek("scrollY") == "1200" }
      // WebKit records the position a moment later.
      try await Task.sleep(nanoseconds: 500_000_000)
      stage.selectTab("guide")
      try await stage.ready("/p/guide")
    }

    @MainActor private func drafts(_ options: inout ShellOptions) {
      options.drafts = ShellDraftOptions()
    }

    @MainActor
    func testAReleasedTabReturnsWithTextPlaceScrollPositionAndHistory() {
      live { base in
        let stage = try TestStage(base: base, configure: self.drafts)
        try await self.hiddenTabWithDraft(stage)
        for round in 1...3 {
          stage.runtime.evictCleanInactive(keeping: 1)
          XCTAssertEqual(stage.runtime.activeViewCount, 1)
          XCTAssertEqual(stage.coordinator.metrics.releasedTabs, round)
          XCTAssertEqual(stage.runtime.recoveryState(for: "home").reason, .cleanViewEvicted)
          stage.selectTab("home")
          try await stage.ready("/p/home-42")
          XCTAssertEqual(stage.coordinator.metrics.restoredTabs, round)
          let text = await stage.typed
          XCTAssertEqual(text, "kept text")
          try await stage.until("scroll position") {
            await stage.peek("Math.round(scrollY)") == "1200"
          }
          XCTAssertEqual(stage.web.backForwardList.backList.map(\.url.path), ["/p/home", "/p/home-2"])
          stage.selectTab("guide")
        }
        stage.selectTab("home")
        try await stage.back(to: "/p/home-2")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testOneEditAfterTheDraftKeepsTheTab() {
      live { base in
        let stage = try TestStage(base: base, configure: self.drafts)
        try await self.hiddenTabWithDraft(stage)
        let home = try XCTUnwrap(stage.webs["home"])
        try await stage.js("p.type('kept text and more'); return 0", in: home)
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 2)
        // A save that does not cover the page is not enough either.
        _ = try await stage.js("return p.save(false)", in: home)
        XCTAssertEqual(stage.coordinator.textState(for: "home"), .saved)
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 2)
        _ = try await stage.js("return p.save(true)", in: home)
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 1)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testASaveThatWaitedCannotCoverNewerText() {
      live { base in
        let stage = try TestStage(base: base, configure: self.drafts)
        try await stage.ready("/p/home")
        let epoch = try XCTUnwrap(stage.coordinator.session(for: "home")?.epoch)
        try await stage.type("typed after the save was sent")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        // The request center answers late while the storage loads.
        let record = DraftRecord(
          destinationID: "home", key: "note", text: "typed", revision: 1, savedAt: Date())
        stage.runtime.draftChanged(
          record, destinationID: "home", key: "note", coversPage: true, epoch: epoch)
        XCTAssertEqual(stage.coordinator.textState(for: "home"), .saved)
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 2)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testAKillOrATabChangeDuringTheReturnStillReturns() {
      live { base in
        let stage = try TestStage(base: base, configure: self.drafts)
        try await self.hiddenTabWithDraft(stage)
        stage.runtime.evictCleanInactive(keeping: 1)
        stage.selectTab("home")
        // Leave before the page is there, and come back.
        stage.selectTab("guide")
        stage.selectTab("home")
        try await stage.ready("/p/home-42")
        stage.selectTab("guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        stage.selectTab("home")
        try await stage.until("a web process") {
          (stage.web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0 > 1
        }
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        XCTAssertNotEqual(stage.runtime.recoveryState(for: "home").reason, .unsavedWebContentLost)
        stage.runtime.recover("home")
        try await stage.ready("/p/home-42")
        let text = await stage.typed
        XCTAssertEqual(text, "kept text")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testAStateThatWebKitDoesNotAcceptReturnsByAddress() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        stage.runtime.recover("home")
        let transition = try XCTUnwrap(stage.coordinator.provisionalTransition(for: "home"))
        let host = try XCTUnwrap(stage.web.navigationDelegate as? WebViewHost)
        stage.web.stopLoading()
        host.restore(transition, from: Data("not a session".utf8))
        try await stage.ready("/p/home")
        XCTAssertEqual(stage.repeatedLoads, 1)
        XCTAssertEqual(stage.coordinator.metrics.restoredTabs, 0)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testTheTabLimitReleasesAndReturnsTabsWithoutABridge() {
      live { base in
        let stage = try TestStage(base: base, bridge: false) { $0.maxActiveWebViews = 1 }
        try await stage.ready("/p/home")
        try await stage.follow("/p/home-2")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        XCTAssertEqual(stage.runtime.activeViewCount, 1)
        stage.selectTab("home")
        try await stage.ready("/p/home-2")
        XCTAssertEqual(stage.web.backForwardList.backList.count, 1)
        try await stage.type("text without a draft")
        try await stage.until("edited") { stage.coordinator.textState(for: "home") == .edited }
        stage.selectTab("guide")
        XCTAssertEqual(stage.runtime.activeViewCount, 2, "A page with text stays")
        stage.runtime.teardown()
      }
    }

    // MARK: Requests, recovery and the end

    @MainActor
    func testBackWhileARequestIsOpenGivesOneAnswerAndAWorkingPage() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"]) {
          $0.requestProvider = SlowProvider()
        }
        try await stage.ready("/p/home")
        try await stage.js(
          "p.ask('slow', {}).then(a => p.answers.push(a.ok), e => p.answers.push('gone')); return 0")
        try await stage.follow("/p/next")
        try await stage.back(to: "/p/home")
        try await stage.until("one answer") { await stage.peek("p.answers.length") == "1" }
        let hello = try await stage.js("return JSON.stringify(await p.ask('shell.hello'))")
        XCTAssertTrue(hello.contains("\"ok\":true") && hello.contains("slow"), hello)
        try await Task.sleep(nanoseconds: 200_000_000)
        let answers = await stage.peek("p.answers.length")
        XCTAssertEqual(answers, "1")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testTheLastWordsOfAPageStillBelongToIt() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"], configure: self.drafts)
        try await stage.ready("/p/home")
        try await stage.js(
          """
          addEventListener('pagehide', () => {
            p.save(true); p.send('action', { revision: 1, id: 'last-words' })
          }); return 0
          """)
        try await stage.type("typed a moment ago")
        try await stage.follow("/p/next")
        XCTAssertEqual(stage.runtime.draft(for: "home", key: "note")?.text, "typed a moment ago")
        XCTAssertEqual(stage.host.count("action last-words"), 1)
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testOnlyTheMainFrameCanSendRequestsAndNoPageCanSendReports() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        try await stage.ready("/p/home")
        let seen = await stage.peek("Boolean(webkit.messageHandlers.webShellDocument)")
        XCTAssertEqual(seen, "false")
        try await stage.js(
          """
          const f = document.createElement('iframe'); f.src = '/p/frame'
          const loaded = new Promise(done => f.onload = done); document.body.append(f); await loaded
          const w = f.contentWindow
          window.fromFrame = await w.webkit.messageHandlers.webShellRequest.postMessage(
            { version: 2, epoch: b.epoch, type: 'request', id: 'x', method: 'shell.hello' })
          return 0
          """)
        let answer = await stage.peek("fromFrame.ok + fromFrame.error.code")
        XCTAssertEqual(answer, "falseinvalid")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testAutomaticRecoveryStopsAfterThreeKillsInAMinute() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"]) { $0.recoversAutomatically = true }
        try await stage.ready("/p/home")
        for round in 1...3 {
          stage.killWebProcess()
          try await stage.until("commit \(round)") {
            stage.host.count("commit /p/home") == round + 1
          }
          try await stage.ready("/p/home")
          XCTAssertEqual(stage.retryTabs, [])
        }
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
        stage.runtime.recover("home")
        try await stage.ready("/p/home")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testAutomaticRecoveryWaitsForTheAppToReturn() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"]) { $0.recoversAutomatically = true }
        try await stage.ready("/p/home")
        stage.runtime.lifecycleChanged(to: .background)
        stage.killWebProcess()
        try await stage.until("the loss") { stage.coordinator.needsRecovery("home") }
        XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
        stage.runtime.lifecycleChanged(to: .active)
        try await stage.ready("/p/home")
        stage.runtime.teardown()
      }
    }

    /// The user, or a deep link, was faster than the return to the app.
    @MainActor
    func testARecoveryThatIsNoLongerNeededIsForgotten() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"]) { $0.recoversAutomatically = true }
        try await stage.ready("/p/home")
        stage.runtime.lifecycleChanged(to: .inactive)
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }
        stage.runtime.recover("home")
        // The load that the user asked for goes on when the app returns.
        let retry = stage.coordinator.provisionalTransition(for: "home")
        stage.runtime.lifecycleChanged(to: .active)
        XCTAssertEqual(stage.coordinator.provisionalTransition(for: "home"), retry)
        try await stage.ready("/p/home")
        XCTAssertEqual(stage.host.count("commit"), 2)
        // None of the three automatic recoveries was used.
        for round in 1...3 {
          stage.killWebProcess()
          try await stage.until("recovery \(round)") { stage.host.count("commit") == round + 2 }
          try await stage.ready("/p/home")
        }
        stage.killWebProcess()
        try await stage.until("Retry") { stage.retryTabs.contains("home") }

        stage.runtime.recover("home")
        stage.runtime.lifecycleChanged(to: .background)
        XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/linked")))
        stage.runtime.lifecycleChanged(to: .active)
        try await stage.ready("/p/home/linked")
        XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testAReleasedTabThatTheBackgroundInterruptedStillReturns() {
      live { base in
        let stage = try TestStage(base: base)
        try await stage.ready("/p/home")
        try await stage.follow("/p/home/42?slow")
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 1)
        TestSite.isAnsweringSlowly.set(false)
        stage.selectTab("home")
        try await stage.until("the request") { TestSite.isAnsweringSlowly.value }
        stage.runtime.lifecycleChanged(to: .background)
        XCTAssertNil(stage.coordinator.provisionalTransition(for: "home"))
        try await stage.until("the end of the load") { !stage.web.isLoading }
        stage.runtime.lifecycleChanged(to: .active)
        try await stage.ready("/p/home/42")
        XCTAssertEqual(stage.web.backForwardList.backList.map(\.url.path), ["/p/home"])
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testTheHostCanEndTheShellInACommitCallback() {
      live { base in
        let stage = try TestStage(base: base, tabs: ["home"]) { $0.sharedWebView = true }
        try await stage.ready("/p/home")
        let selections = stage.selections
        stage.host.onCommit = { [weak stage] in stage?.runtime.teardown() }
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home/last")))
        try await stage.until("teardown") { stage.coordinator.isTornDown }
        XCTAssertEqual(stage.selections, selections + ["home"], "Only the deep link asked for a tab")
        XCTAssertEqual(stage.runtime.activeViewCount, 0)
      }
    }

    @MainActor
    func testARequestAfterTheShellIsGoneIsClosed() {
      live { base in
        var stage: TestStage? = try TestStage(base: base, tabs: ["home"])
        try await stage?.ready("/p/home")
        let web = try XCTUnwrap(stage?.web)
        let host = try XCTUnwrap(web.navigationDelegate as? WebViewHost)
        weak var runtime: ShellRuntime?
        runtime = stage?.runtime
        stage = nil
        let deadline = Date().addingTimeInterval(20)
        while runtime != nil, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(runtime)
        let answer = try await web.callAsyncJavaScript(
          "const a = await p.ask('shell.hello'); return a.ok + a.error.code",
          arguments: [:], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(answer, "falseclosed")
        host.teardown()
      }
    }

    @MainActor
    func testHostDraftsStillWorkWithoutTheNewOptions() {
      live { base in
        let stage = try TestStage(base: base)
        try await stage.ready("/p/home")
        XCTAssertTrue(stage.runtime.saveDraft("one", for: "home").saved)
        XCTAssertEqual(stage.runtime.saveDraft("one", for: "nowhere").failure, .unknownDestination)
        let tooLong = String(repeating: "x", count: 65_537)
        XCTAssertEqual(stage.runtime.saveDraft(tooLong, for: "home").failure, .oversize)
        XCTAssertEqual(stage.runtime.recoveryState(for: "home").reason, .draftCapacityRejected)
        XCTAssertEqual(stage.runtime.draft(for: "home", key: "")?.text, "one")
        XCTAssertEqual(stage.runtime.storedDrafts.map(\.text), ["one"])
        stage.selectTab("guide")
        try await stage.ready("/p/guide")
        stage.runtime.evictCleanInactive(keeping: 1)
        XCTAssertEqual(stage.runtime.activeViewCount, 2, "Its page cannot load the draft itself")
        try await stage.runtime.removeAllDrafts()
        XCTAssertEqual(stage.runtime.storedDrafts, [])
        XCTAssertNil(stage.coordinator.drafts.draft(for: "home"))
        let capabilities = stage.coordinator.session(for: "home")?.capabilities
        XCTAssertEqual(capabilities, stage.host.capabilities)
        stage.runtime.teardown()
        XCTAssertNil(stage.runtime.draft(for: "home", key: ""))
      }
    }

    @MainActor
    func testTheHostCanRemoveAStoredDraftWhoseTabIsGone() {
      live { base in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
          "webshell-gone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = FileDraftStorage(directory: folder)
        for (tab, key) in [("old-tab", ""), ("old-tab", "chat-1"), ("home", "")] {
          try await storage.save(
            DraftRecord(
              destinationID: tab, key: key, text: tab + key, revision: 1,
              savedAt: Date(timeIntervalSince1970: 1)))
        }
        let stage = try TestStage(base: base) { $0.drafts = ShellDraftOptions(storage: storage) }
        try await stage.until("the stored drafts") { stage.runtime.storedDrafts.count == 3 }
        XCTAssertEqual(stage.runtime.draft(for: "old-tab", key: "chat-1")?.text, "old-tabchat-1")
        stage.runtime.clearDraft(for: "old-tab", key: "")
        stage.runtime.clearDraft(for: "old-tab", key: "chat-1")
        XCTAssertEqual(stage.runtime.storedDrafts.map(\.text), ["home"])
        await stage.runtime.finishDraftWrites(seconds: 20)
        let left = try await FileDraftStorage(directory: folder).load().records
        XCTAssertEqual(left.map(\.text), ["home"], "The files are gone too")
        stage.runtime.teardown()
      }
    }

    @MainActor
    func testTeardownLeavesNoWebViewAlive() {
      live { base in
        weak var web: WKWebView?
        weak var hidden: WKWebView?
        weak var runtime: ShellRuntime?
        do {
          let stage = try TestStage(base: base, configure: self.drafts)
          try await stage.ready("/p/home")
          hidden = stage.web
          stage.selectTab("guide")
          try await stage.ready("/p/guide")
          web = stage.web
          runtime = stage.runtime
          XCTAssertEqual(stage.runtime.activeObserverCount, 2)
          stage.runtime.teardown()
          XCTAssertEqual(stage.runtime.activeObserverCount, 0)
          XCTAssertEqual(stage.runtime.activeViewCount, 0)
        }
        let deadline = Date().addingTimeInterval(20)
        while web != nil || hidden != nil || runtime != nil, Date() < deadline {
          try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(web)
        XCTAssertNil(hidden)
        XCTAssertNil(runtime)
      }
    }

    @MainActor
    func testDelayedNoContentKeepsPageAndAllowsClickAgainReloadAndBack() {
      let hits = TestCounter()
      live(site: {
        try LoopbackServer { path in
          let name = path.split(separator: "?").first.map(String.init) ?? "/"
          if name == "/p/home/no-content-bare" {
            return .init(status: 204, type: nil, delay: 0.4, onSent: { hits.increment() })
          }
          if name == "/p/home/no-content-html" {
            return .init(
              status: 204, type: "text/html; charset=utf-8", delay: 0.4,
              onSent: { hits.increment() })
          }
          if name.hasPrefix("/p/") {
            return .init(body: TestSite.page(String(name.dropFirst(3))))
          }
          return .init(status: 404, body: "missing")
        }
      }) { base in
        for variant in ["/p/home/no-content-bare", "/p/home/no-content-html"] {
          let stage = try TestStage(base: base, tabs: ["home"])
          defer { stage.runtime.teardown() }
          try await stage.ready("/p/home")
          try await stage.follow("/p/two")
          try await stage.type("unsaved on two")
          try await stage.until("edited \(variant)") {
            stage.coordinator.textState(for: "home") == .edited
          }

          let epoch = try XCTUnwrap(stage.coordinator.session(for: "home")?.epoch)
          let commits = stage.host.count("commit")
          let pageContentNs = stage.coordinator.metrics.pageContentNanoseconds
          let cancelled = stage.coordinator.metrics.cancelledTransitions
          let refused = stage.coordinator.metrics.refusedNavigations
          let haptics = stage.host.count("haptic")
          let hitsBefore = hits.value

          // First delayed 204 via page link.
          try await stage.js("location.href = '\(variant)'; return 0")
          try await stage.until("provisional \(variant)") {
            stage.coordinator.provisionalTransition(for: "home")?.url.path == variant
          }
          try await stage.until("204 settled \(variant)") {
            hits.value == hitsBefore + 1
              && stage.coordinator.metrics.cancelledTransitions == cancelled + 1
              && stage.coordinator.provisionalTransition(for: "home") == nil
              && !stage.web.isLoading
          }
          _ = try await stage.js("return 1")
          try await stage.until("scripts cleaned \(variant)") {
            stage.web.configuration.userContentController.userScripts.count == 2
          }

          XCTAssertEqual(stage.coordinator.metrics.pageContentNanoseconds, pageContentNs, variant)
          XCTAssertEqual(stage.coordinator.metrics.cancelledTransitions, cancelled + 1, variant)
          XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0, variant)
          XCTAssertEqual(stage.coordinator.metrics.refusedNavigations, refused, variant)
          XCTAssertEqual(stage.host.refusals, [], variant)
          XCTAssertEqual(stage.retryTabs, [], variant)
          XCTAssertEqual(stage.retryCount, 0, variant)
          XCTAssertEqual(stage.host.count("commit"), commits, variant)
          XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, epoch, variant)
          XCTAssertTrue(stage.coordinator.isDocumentCurrent(for: "home"), variant)
          XCTAssertTrue(stage.coordinator.canCauseVisibleEffects("home"), variant)
          XCTAssertTrue(stage.coordinator.chromeTakeoverConfirmed, variant)
          XCTAssertEqual(stage.web.url?.path, "/p/two", variant)
          XCTAssertEqual((stage.web.navigationDelegate as? WebViewHost)?.isLeavingPage, false, variant)
          let typedAfterFirst = await stage.typed
          XCTAssertEqual(typedAfterFirst, "unsaved on two", variant)
          XCTAssertEqual(stage.coordinator.textState(for: "home"), .edited, variant)
          XCTAssertEqual(stage.web.backForwardList.backList.map(\.url.path), ["/p/home"], variant)
          XCTAssertEqual(stage.web.backForwardList.currentItem?.url.path, "/p/two", variant)
          XCTAssertTrue(stage.web.canGoBack, variant)

          try await stage.js("p.send('haptic', { style: 'light' }); return 0")
          try await stage.until("bridge alive \(variant)") {
            stage.host.count("haptic") == haptics + 1
          }

          // Second delayed 204 click behaves identically.
          try await stage.js("location.href = '\(variant)'; return 0")
          try await stage.until("second 204 settled \(variant)") {
            hits.value == hitsBefore + 2
              && stage.coordinator.metrics.cancelledTransitions == cancelled + 2
              && stage.coordinator.provisionalTransition(for: "home") == nil
              && !stage.web.isLoading
          }
          _ = try await stage.js("return 1")
          XCTAssertEqual(stage.coordinator.metrics.pageContentNanoseconds, pageContentNs, variant)
          XCTAssertEqual(stage.coordinator.metrics.cancelledTransitions, cancelled + 2, variant)
          XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0, variant)
          XCTAssertEqual(stage.host.refusals, [], variant)
          XCTAssertEqual(stage.retryCount, 0, variant)
          let typedAfterSecond = await stage.typed
          XCTAssertEqual(typedAfterSecond, "unsaved on two", variant)
          XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, epoch, variant)

          // Deep-link 204 followed immediately by reload must reload /p/two, never hijack to the 204 URL.
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url(variant)))
          try await stage.until("deep link 204 settled \(variant)") {
            hits.value == hitsBefore + 3
              && stage.coordinator.metrics.cancelledTransitions == cancelled + 3
              && stage.coordinator.provisionalTransition(for: "home") == nil
              && !stage.web.isLoading
          }
          _ = try await stage.js("return 1")
          XCTAssertEqual(stage.coordinator.metrics.pageContentNanoseconds, pageContentNs, variant)
          XCTAssertEqual(stage.host.refusals, [], variant)
          XCTAssertEqual(stage.retryCount, 0, variant)

          try await stage.js("location.reload(); return 0")
          try await stage.until("reloaded /p/two \(variant)") {
            stage.host.count("commit /p/two") == 2
          }
          try await stage.ready("/p/two")
          XCTAssertEqual(hits.value, hitsBefore + 3, "reload must not re-fetch 204: \(variant)")
          XCTAssertNotEqual(stage.coordinator.session(for: "home")?.epoch, epoch, variant)
          XCTAssertEqual(stage.host.refusals, [], variant)
          XCTAssertEqual(stage.retryCount, 0, variant)
          XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0, variant)

          // Normal navigation and Back navigation still work cleanly afterwards.
          try await stage.follow("/p/three")
          XCTAssertEqual(
            stage.web.backForwardList.backList.map(\.url.path), ["/p/home", "/p/two"], variant)
          try await stage.back(to: "/p/two")
          try await stage.back(to: "/p/home")
          XCTAssertFalse(stage.web.canGoBack, variant)
          XCTAssertEqual(stage.host.refusals, [], variant)
          XCTAssertEqual(stage.retryCount, 0, variant)
          XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0, variant)
          try await stage.js("p.send('haptic', { style: 'light' }); return 0")
          try await stage.until("bridge alive on home \(variant)") {
            stage.host.count("haptic") == haptics + 2
          }
        }
      }
    }

    @MainActor
    func testNoContentOnInitialLoadSubframeAndRedirects() {
      let initialIsEmpty = TestFlag()
      let initialUsesHTML = TestFlag()
      let hits = TestCounter()
      live(site: {
        try LoopbackServer { path in
          let name = path.split(separator: "?").first.map(String.init) ?? "/"
          if name == "/p/home", initialIsEmpty.value {
            return .init(
              status: 204, type: initialUsesHTML.value ? "text/html; charset=utf-8" : nil,
              delay: 0.2, onSent: { hits.increment() })
          }
          if name == "/p/redir-204" {
            return .init(status: 302, headers: ["Location": "/p/no-content-bare"])
          }
          if name == "/p/no-content-bare" {
            return .init(status: 204, type: nil, delay: 0.2, onSent: { hits.increment() })
          }
          if name == "/p/no-content-html" {
            return .init(
              status: 204, type: "text/html; charset=utf-8", delay: 0.2,
              onSent: { hits.increment() })
          }
          if name == "/p/inner" {
            return .init(
              body: "<!doctype html><meta charset=utf-8><script>window.marker = 'kept'</script>")
          }
          if name.hasPrefix("/p/") {
            return .init(body: TestSite.page(String(name.dropFirst(3))))
          }
          return .init(status: 404, body: "missing")
        }
      }) { base in
        // An empty first response ends loading without a failure. A later deep link still works.
        for useHTML in [false, true] {
          initialIsEmpty.set(true)
          initialUsesHTML.set(useHTML)
          let before = hits.value
          let stage = try TestStage(base: base, tabs: ["home"])
          defer { stage.runtime.teardown() }
          try await stage.until("initial 204 settled html=\(useHTML)") {
            hits.value == before + 1 && !stage.web.isLoading
              && stage.coordinator.metrics.cancelledTransitions == 1
              && stage.coordinator.provisionalTransition(for: "home") == nil
          }
          XCTAssertEqual(stage.coordinator.metrics.pageContentNanoseconds, 0)
          XCTAssertEqual(stage.host.refusals, [])
          XCTAssertEqual(stage.coordinator.metrics.refusedNavigations, 0)
          XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0)

          XCTAssertEqual(stage.retryCount, 0)
          XCTAssertFalse(stage.coordinator.needsRecovery("home"))
          initialIsEmpty.set(false)
          XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/home")))
          try await stage.ready("/p/home")
          XCTAssertEqual(stage.retryTabs, [])
        }

        // Subframe 204 and same-origin redirect -> 204 keep the active page intact.
        let stage = try TestStage(base: base, tabs: ["home"])
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        try await stage.type("main page text")
        let epoch = try XCTUnwrap(stage.coordinator.session(for: "home")?.epoch)

        try await stage.js(
          """
          const f = document.createElement('iframe'); f.id = 'sub'; f.src = '/p/inner'
          document.body.appendChild(f); return 0
          """)
        try await stage.until("subframe loaded") {
          await stage.peek("document.querySelector('#sub')?.contentWindow?.marker") == "kept"
        }

        for target in ["/p/no-content-bare", "/p/no-content-html"] {
          let before = hits.value
          try await stage.js(
            "document.querySelector('#sub').contentWindow.location.href = '\(target)'; return 0")
          try await stage.until("subframe 204 \(target)") { hits.value == before + 1 }
          try await Task.sleep(nanoseconds: 400_000_000)
          let marker = await stage.peek("document.querySelector('#sub')?.contentWindow?.marker")
          XCTAssertEqual(marker, "kept", target)
          XCTAssertEqual(stage.host.refusals, [], target)
          XCTAssertEqual(stage.retryCount, 0, target)
          XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, epoch, target)
        }

        let pageContentBeforeRedir = stage.coordinator.metrics.pageContentNanoseconds
        let cancelledBeforeRedir = stage.coordinator.metrics.cancelledTransitions
        let hitsBeforeRedir = hits.value
        try await stage.js("location.href = '/p/redir-204'; return 0")
        try await stage.until("redirect to 204 settled") {
          hits.value == hitsBeforeRedir + 1
            && stage.coordinator.metrics.cancelledTransitions == cancelledBeforeRedir + 1
            && stage.coordinator.provisionalTransition(for: "home") == nil
            && !stage.web.isLoading
        }
        _ = try await stage.js("return 1")
        XCTAssertEqual(stage.coordinator.metrics.pageContentNanoseconds, pageContentBeforeRedir)
        XCTAssertEqual(stage.host.refusals, [])
        XCTAssertEqual(stage.retryCount, 0)
        XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0)
        XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, epoch)
        let typed = await stage.typed
        XCTAssertEqual(typed, "main page text")
      }
    }

    @MainActor
    func testNoContentDuringRecoveryRestoresRetry() {
      let recovering = TestFlag()
      let evict = TestFlag()
      let types = [
        "html": "text/html", "plain": "text/plain", "json": "application/json",
        "binary": "application/octet-stream",
      ]
      live(site: {
        try LoopbackServer { path in
          let id = path.dropFirst("/p/".count).split(separator: "/").first.map(String.init) ?? ""
          if recovering.value { return .init(status: 204, type: types[id]) }
          return evict.value ? .init(body: TestSite.page(id)) : .init(isCut: true)
        }
      }) { base in
        for (shared, evicted, deepLink) in [(false, false, false), (true, false, false),
                                            (false, true, false), (false, true, true)] {
          for id in ["untyped"] + types.keys.sorted() {
            recovering.set(false)
            evict.set(evicted)
            let stage = try TestStage(base: base, tabs: evicted ? [id, "guide"] : [id]) {
              $0.sharedWebView = shared
              if evicted { $0.maxActiveWebViews = 1 }
            }
            defer { stage.runtime.teardown() }
            if evicted {
              try await stage.ready("/p/\(id)")
              stage.selectTab("guide")
              try await stage.ready("/p/guide")
              XCTAssertEqual(stage.runtime.activeViewCount, 1)
              XCTAssertFalse(stage.coordinator.needsRecovery(id))
            } else {
              try await stage.until("failed load") { stage.retryTabs.contains(id) }
            }
            recovering.set(true)
            let cancellations = stage.coordinator.metrics.cancelledTransitions
            if deepLink {
              XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/\(id)/empty")))
            } else if evicted {
              stage.selectTab(id)
            } else {
              XCTAssertTrue(stage.runtime.recover(id))
            }
            XCTAssertEqual(stage.coordinator.provisionalTransition(for: id)?.kind, deepLink ? .deepLink : .recovery)
            XCTAssertEqual(stage.retryTabs, [])
            try await stage.until("recovery cancelled") {
              stage.coordinator.metrics.cancelledTransitions == cancellations + 1
                && stage.coordinator.provisionalTransition(for: id) == nil
            }
            XCTAssertTrue(stage.coordinator.needsRecovery(id))
            XCTAssertEqual(stage.retryTabs, [id], "shared=\(shared), evicted=\(evicted), tab=\(id)")
          }
        }
      }
    }

    @MainActor
    func testSharedDeepLinkNoContentKeepsVisibleTab() {
      let hits = TestCounter()
      live(site: {
        try LoopbackServer { path in
          if path == "/p/guide/empty" {
            return .init(status: 204, type: nil, onSent: { hits.increment() })
          }
          return .init(body: TestSite.page("home"))
        }
      }) { base in
        let stage = try TestStage(base: base) { $0.sharedWebView = true }
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        try await stage.type("keep this")
        let epoch = try XCTUnwrap(stage.coordinator.session(for: "home")?.epoch)
        XCTAssertTrue(stage.runtime.openDeepLink(stage.url("/p/guide/empty")))
        XCTAssertEqual(stage.selected, "guide")
        try await stage.until("shared 204 settled") {
          hits.value == 1 && stage.coordinator.metrics.cancelledTransitions == 1
            && stage.coordinator.provisionalTransition(for: "guide") == nil && !stage.web.isLoading
        }
        XCTAssertEqual(stage.retryCount, 0)
        XCTAssertEqual(stage.selected, "home")
        XCTAssertTrue(stage.coordinator.canCauseVisibleEffects("home"))
        XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, epoch)
        let typed = await stage.typed
        XCTAssertEqual(typed, "keep this")
        XCTAssertEqual(stage.host.refusals, [])
      }
    }

    @MainActor
    func testLateNoContentFailureDuringNewLoad() {
      live(site: {
        try LoopbackServer { path in
          if path == "/p/empty" { return .init(status: 204, type: nil) }
          return .init(body: TestSite.page(String(path.dropFirst(3))), delay: path == "/p/new" ? 0.5 : 0)
        }
      }) { base in
        let stage = try TestStage(base: base, tabs: ["home"])
        defer { stage.runtime.teardown() }
        try await stage.ready("/p/home")
        let web = stage.web
        let host = try XCTUnwrap(web.navigationDelegate as? WebViewHost)
        let old = try XCTUnwrap(web.load(URLRequest(url: stage.url("/p/empty"))))
        try await stage.until("204 cancelled") {
          stage.coordinator.metrics.cancelledTransitions == 1 && !web.isLoading
        }
        try await stage.js("location.href = '/p/new'; return 0")
        try await stage.until("new navigation started") {
          stage.coordinator.provisionalTransition(for: "home")?.url == stage.url("/p/new")
        }
        let before = stage.coordinator
        let next = try XCTUnwrap(before.provisionalTransition(for: "home"))
        let error = NSError(
          domain: NavigationPolicy.webKitErrorDomain,
          code: NavigationPolicy.frameLoadInterruptedByPolicyChangeCode)
        host.webView(web, didFailProvisionalNavigation: old, withError: error)
        XCTAssertEqual(stage.coordinator, before)
        try await stage.ready("/p/new")
        XCTAssertEqual(stage.coordinator.session(for: "home")?.epoch, next.epoch)
        XCTAssertEqual(stage.coordinator.metrics.cancelledTransitions, 1)
        XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0)
        XCTAssertEqual(stage.retryCount, 0)
      }
    }

    func testSendErrorDoesNotCountAsSent() {
      let sent = TestCounter()
      let reply = LoopbackServer.Reply(onSent: { sent.increment() })
      reply.didSend(error: URLError(.networkConnectionLost))
      XCTAssertEqual(sent.value, 0)
      reply.didSend(error: nil)
      XCTAssertEqual(sent.value, 1)
    }

    @MainActor
    func testStandardHTTPResponsesUnchangedByNoContentHandling() {
      let sent304 = TestCounter()
      let validations = TestCounter()
      let cachedRequestCount = TestCounter()
      live(site: {
        try LoopbackServer(handling: { path, headers in
          let name = path.split(separator: "?").first.map(String.init) ?? "/"
          if name == "/p/cached" {
            cachedRequestCount.increment()
            let cacheHeaders = [
              "ETag": "\"v1\"",
              "Cache-Control": "public, max-age=0, must-revalidate",
            ]
            if let validator = headers["if-none-match"] {
              validations.increment()
              XCTAssertEqual(cachedRequestCount.value, 2)
              XCTAssertEqual(validator, cacheHeaders["ETag"])
            }
            if headers["if-none-match"] == cacheHeaders["ETag"] {
              return .init(
                status: 304, type: nil, headers: cacheHeaders,
                onSent: { sent304.increment() })
            }
            return .init(headers: cacheHeaders, body: TestSite.page("cached"))
          }
          if name == "/p/go-there" {
            return .init(status: 302, headers: ["Location": "/p/there"])
          }
          if name == "/hop" {
            return .init(status: 302, headers: ["Location": "https://foreign.example/"])
          }
          if name == "/p/bin" {
            return .init(
              type: "application/octet-stream",
              headers: ["Content-Disposition": "attachment; filename=\"x.bin\""],
              body: "binary")
          }
          if name.hasPrefix("/p/") {
            return .init(body: TestSite.page(String(name.dropFirst(3))))
          }
          return .init(status: 404, body: "missing")
        })
      }) { base in
        // Ephemeral stores disable WebKit's NetworkCache; use an isolated persistent store for 304.
        let storeID = UUID()
        let stage = try TestStage(base: base, tabs: ["home"]) {
          if #available(macOS 14.0, iOS 17.0, *) {
            $0.websiteDataStore = { WKWebsiteDataStore(forIdentifier: storeID) }
          }
        }
        defer { stage.runtime.teardown() }

        // 200 OK navigation commits normally.
        try await stage.ready("/p/home")
        XCTAssertGreaterThan(stage.coordinator.metrics.pageContentNanoseconds, 0)

        // 304 Not Modified revalidation succeeds with working bridge.
        try await stage.follow("/p/cached")
        // Allow WebKit's NetworkCache to finish writing the entry asynchronously before revalidating.
        try await Task.sleep(nanoseconds: 500_000_000)
        try await stage.follow("/p/mid")
        try await stage.follow("/p/cached")
        XCTAssertEqual(cachedRequestCount.value, 2)
        XCTAssertEqual(stage.host.count("commit /p/cached"), 2)
        // Older ephemeral stores may send two unconditional GETs. Check every validator
        // we see, even when the store cannot guarantee a revalidation.
        XCTAssertEqual(sent304.value, validations.value)
        if #available(macOS 14.0, iOS 17.0, *) {
          XCTAssertEqual(sent304.value, 1)
        }
        XCTAssertEqual(stage.host.refusals, [])
        XCTAssertEqual(stage.retryCount, 0)

        // Same-origin 302 redirect follows and commits /p/there.
        try await stage.js("location.href = '/p/go-there'; return 0")
        try await stage.ready("/p/there")

        // Cross-origin 302 redirect still refuses with .untrustedOrigin.
        try await stage.js("document.querySelector('#hop').click(); return 0")
        try await stage.until("cross-origin redirect refused") {
          stage.host.refusals.count == 1
            && stage.coordinator.provisionalTransition(for: "home") == nil
            && !stage.web.isLoading
        }
        XCTAssertEqual(stage.host.refusals[0].reason, .untrustedOrigin)
        XCTAssertFalse(stage.host.refusals[0].isUserTap)

        // Download attribute link still refuses with .download.
        try await stage.js("document.querySelector('#file').click(); return 0")
        try await stage.until("download refused") {
          stage.host.refusals.count == 2
            && stage.coordinator.provisionalTransition(for: "home") == nil
            && !stage.web.isLoading
        }
        XCTAssertEqual(stage.host.refusals[1].reason, .download)
        XCTAssertTrue(stage.host.refusals[1].isUserTap)

        // Binary attachment (200, unshowable MIME) still refuses with .unsupportedType.
        try await stage.js("location.href = '/p/bin'; return 0")
        try await stage.until("binary refused") {
          stage.host.refusals.count == 3
            && stage.coordinator.provisionalTransition(for: "home") == nil
            && !stage.web.isLoading
        }
        XCTAssertEqual(stage.host.refusals[2].reason, .unsupportedType)
        XCTAssertFalse(stage.host.refusals[2].isUserTap)

        // 404 still refuses with .httpStatus(404).
        try await stage.js("document.querySelector('#missing').click(); return 0")
        try await stage.until("404 refused") {
          stage.host.refusals.count == 4
            && stage.coordinator.provisionalTransition(for: "home") == nil
            && !stage.web.isLoading
        }
        XCTAssertEqual(stage.host.refusals[3].reason, .httpStatus(404))
        XCTAssertFalse(stage.host.refusals[3].isUserTap)

        XCTAssertEqual(stage.retryCount, 0)
        XCTAssertEqual(stage.coordinator.metrics.rejectedStaleCallbacks, 0)
        let path = await stage.peek("location.pathname")
        XCTAssertEqual(path, "/p/there")
        stage.runtime.teardown()
        if #available(macOS 14.0, iOS 17.0, *) {
          try? await WKWebsiteDataStore.remove(forIdentifier: storeID)
        }
      }
    }
  }

  private final class TestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
  }

  private struct SlowProvider: RequestProvider {
    let methods = ["slow"]
    @MainActor func respond(to request: ShellRequest) async throws -> any Encodable & Sendable {
      try await Task.sleep(nanoseconds: 60_000_000_000)
      return "late"
    }
  }
#endif
