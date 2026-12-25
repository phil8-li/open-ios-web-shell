#if os(macOS)
  import AppKit
  import Network
  import WebKit
  import XCTest

  @testable import WebShell

  /// Stands in for UIKit: one off-screen window that shows the web view of the selected tab. The
  /// runtime, the web view and the pages behind it are real.
  @MainActor
  final class TestStage: ShellStage {
    let runtime: ShellRuntime
    let host = HostLog()
    let base: String
    private let window: NSWindow
    private(set) var selected = ""
    private(set) var webs: [String: WKWebView] = [:]
    private(set) var retryTabs: Set<String> = []
    private(set) var canGoBack: [String: Bool] = [:]
    private(set) var questions: [String] = []
    /// Each time the runtime asked for a tab, also when it was selected already.
    private(set) var selections: [String] = []

    init(
      base: String, tabs: [String] = ["home", "guide"], bridge: Bool = true,
      configure: (inout ShellOptions) -> Void = { _ in }
    ) throws {
      _ = NSApplication.shared.setActivationPolicy(.prohibited)
      self.base = base
      let config = try ShellConfig(
        origin: base, destinations: tabs.map { Destination(id: $0, title: $0, path: "/p/\($0)") },
        allowLoopback: true)
      var options = ShellOptions(handshakeTimeout: 30)
      options.navigationProvider = host
      if bridge {
        options.bridgeProvider = host
        options.hapticProvider = host
      }
      configure(&options)
      window = NSWindow(
        contentRect: CGRect(x: -4000, y: -4000, width: 390, height: 700), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      runtime = ShellRuntime(config: config, options: options)
      runtime.stage = self
      selectTab(tabs[0])
    }

    var web: WKWebView { webs[selected]! }
    var coordinator: ShellCoordinator { runtime.coordinator }
    func url(_ path: String) -> URL { URL(string: base + path)! }

    func attach(_ web: WKWebView, to destinationID: String) {
      webs = webs.filter { $0.value !== web }
      webs[destinationID] = web
      if web.superview == nil {
        web.frame = window.contentView!.bounds
        window.contentView!.addSubview(web)
      }
    }
    func showWeb(_ destinationID: String) { retryTabs.remove(destinationID) }
    private(set) var retryCount = 0
    func showRetry(_ destinationID: String) {
      retryCount += 1
      retryTabs.insert(destinationID)
    }
    /// What the app does when its Back button changes, for example nothing else for a while.
    var onBackButton: (() -> Void)?
    func setCanGoBack(_ canGoBack: Bool, for destinationID: String) {
      self.canGoBack[destinationID] = canGoBack
      onBackButton?()
    }
    func selectTab(_ destinationID: String) {
      selections.append(destinationID)
      guard destinationID != selected else { return }
      selected = destinationID
      runtime.tabWillAppear(destinationID)
      runtime.tabDidLayout(destinationID)
    }
    func isOnScreen(_ destinationID: String) -> Bool { destinationID == selected }
    var showsNativeControls: Bool { true }
    func viewport(for destinationID: String, web: WKWebView, keyboard: CGRect?) -> ShellViewport? {
      guard isOnScreen(destinationID) else { return nil }
      return ShellViewport(
        width: 390, height: 700, safeArea: BridgeInsets(top: 0, right: 0, bottom: 0, left: 0),
        keyboard: Double(keyboard?.height ?? 0))
    }
    func ask(
      _ message: String, title: String?, offersCancel: Bool, for destinationID: String
    ) async -> Bool {
      questions.append(message)
      return true
    }
    func showKeyboard(frame: CGRect) {
      runtime.keyboardWillShow()
      runtime.keyboardChanged(to: frame)
    }
    func cancelQuestion() {}
    func style(_ web: WKWebView) {}

    /// Forgets web views that the runtime released, so a test can see whether they are gone.
    func dropReleasedViews() { webs = webs.filter { $0.value.navigationDelegate != nil } }

    // MARK: Driving a page

    /// Runs the body of an async function in the page and returns its result as text. WebKit gives
    /// no answer while a page hangs, so it stops waiting after `seconds`.
    @discardableResult
    func js(
      _ body: String, in view: WKWebView? = nil, seconds: Double = 20
    ) async throws -> String {
      let web = view ?? self.web
      return try await withCheckedThrowingContinuation { continuation in
        let answer = PageAnswer(continuation)
        web.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
          answer.finish(result.map { "\($0)" })
        }
        Task { @MainActor in
          try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
          answer.finish(
            .failure(LiveTestError(description: "no answer from the page: \(body.prefix(60))")))
        }
      }
    }

    /// Like `js`, for a page that may be gone or busy. It never throws.
    func peek(_ expression: String, seconds: Double = 20) async -> String {
      (try? await js("return String(\(expression))", seconds: seconds)) ?? "none"
    }

    /// The page at this path runs, and it connected and loaded its draft if it has a bridge.
    func ready(_ path: String) async throws {
      try await until("page \(path)") {
        // WebKit never answers a call to a page that is just leaving, so ask only the new page. The
        // address and `isLoading` change a moment after the shell asked for a load; the coordinator
        // knows it at once.
        guard self.web.url?.path == path, !self.web.isLoading,
          self.coordinator.provisionalTransition(for: self.selected) == nil,
          self.coordinator.isDocumentCurrent(for: self.selected)
        else { return false }
        // This question changes nothing, so a call that WebKit lost is asked again.
        let state = await self.peek("location.pathname + (window.p && p.ready)", seconds: 3)
        return state == "\(path)true"
      }
    }

    func follow(_ path: String) async throws {
      try await js("location.href = '\(path)'; return 0")
      try await ready(String(path.prefix { $0 != "?" }))
    }

    func back(to path: String) async throws {
      runtime.goBack(from: selected)
      try await ready(path)
    }

    func type(_ text: String) async throws { try await js("p.type('\(text)'); return 0") }
    var typed: String { get async { await peek("t.value") } }

    /// The process of this stage's own web view. There is no public way to read it, so only the tests
    /// do. 0 without a process.
    var webProcess: Int32 { process(of: web) }

    func process(of view: WKWebView) -> Int32 {
      (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
    }

    /// Kills the web process, as the system does for memory.
    func killWebProcess() {
      let id = webProcess
      precondition(id > 1)
      kill(id, SIGKILL)
    }

    /// Asks the web process something and goes on. The flag is set when the answer comes.
    func askProcess(_ answered: Flag) {
      web.evaluateJavaScript("1") { _, error in answered.isSet = error == nil }
    }

    /// How often the shell asked again, because WebKit began nothing.
    var repeatedLoads: Int { (web.navigationDelegate as? WebViewHost)?.repeatedLoads ?? 0 }

    /// Nobody sees this window, so WebKit lets the process of its page sleep. The answer of the server
    /// then waits, for a minute or longer, until something runs in the page.
    private func keepLoadsAwake() {
      for web in webs.values where web.isLoading && web.navigationDelegate != nil {
        web.evaluateJavaScript("0", completionHandler: nil)
      }
    }

    func until(
      _ what: String, seconds: Double = 45, _ condition: () async throws -> Bool
    ) async throws {
      let deadline = Date().addingTimeInterval(seconds)
      var nextCall = Date().addingTimeInterval(1)
      while !(try await condition()) {
        guard Date() < deadline else { throw LiveTestError(description: "timed out: \(what)") }
        if Date() > nextCall {
          keepLoadsAwake()
          nextCall = Date().addingTimeInterval(1)
        }
        try await Task.sleep(nanoseconds: 5_000_000)
      }
    }
  }

  /// Takes the first of an answer and a time limit.
  @MainActor
  private final class PageAnswer {
    private var continuation: CheckedContinuation<String, any Error>?

    init(_ continuation: CheckedContinuation<String, any Error>) {
      self.continuation = continuation
    }

    func finish(_ result: Result<String, any Error>) {
      continuation?.resume(with: result)
      continuation = nil
    }
  }

  /// Something that a callback saw.
  @MainActor
  final class Flag { var isSet = false }

  struct LiveTestError: Error, CustomStringConvertible { let description: String }

  /// Records what the host app hears.
  final class HostLog: BridgeProvider, NavigationProvider, HapticProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var refused: [NavigationRefusal] = []
    /// What the host app does in `shouldAllowNavigation`. Set it on the main thread.
    var onDecide: (@MainActor () -> Void)?
    /// What the host app does in `didCommitNavigation`. Set it on the main thread.
    var onCommit: (@MainActor () -> Void)?
    /// Called synchronously when the first shell.hello has connected the page.
    var onHandshake: (@MainActor () -> Void)?
    /// The epoch of the next load, for a test that must know it before. Set it on the main thread.
    var nextEpoch: String?
    private var lost: [ShellRecoveryState] = []
    var losses: [ShellRecoveryState] { lock.withLock { lost } }
    /// What the host app does in `didLosePage`.
    var onLoss: (@MainActor () -> Void)?

    let capabilities = [
      "navigation", "menu", "action", "viewport", "lifecycle", "chrome", "haptics",
    ]
    var events: [String] { lock.withLock { log } }
    var refusals: [NavigationRefusal] { lock.withLock { refused } }
    func count(_ prefix: String) -> Int { events.filter { $0.hasPrefix(prefix) }.count }
    private func add(_ event: String) { lock.withLock { log.append(event) } }

    func makeEpoch() -> String {
      defer { nextEpoch = nil }
      return nextEpoch ?? UUID().uuidString
    }

    func didReceiveValidatedMessage(_ message: ValidatedBridgeMessage) {
      switch message {
      case .handshake:
        add("handshake")
        MainActor.assumeIsolated { onHandshake?() }
      case .navigate(let tab, _): add("navigate \(tab)")
      case .navigated(let tab, _): add("navigated \(tab)")
      case .menu: add("menu")
      case .action(_, let id, _): add("action \(id)")
      }
    }
    func didFallbackToWeb(destinationID: String, epoch: String) { add("fallback") }
    func shouldAllowNavigation(_ context: NavigationContext) -> Bool {
      MainActor.assumeIsolated { onDecide?() }
      return true
    }
    func didCommitNavigation(_ context: NavigationContext) {
      add("commit \(context.url.path)")
      MainActor.assumeIsolated { onCommit?() }
    }
    func didRequestExternalURL(_ url: URL, destinationID: String) { add("external") }
    func didRefuseNavigation(_ refusal: NavigationRefusal) {
      lock.withLock { refused.append(refusal) }
    }
    func didLosePage(_ state: ShellRecoveryState) {
      add("lost \(state.destinationID)")
      lock.withLock { lost.append(state) }
      MainActor.assumeIsolated { onLoss?() }
    }
    @MainActor func requestHaptic(_ style: HapticStyle, destinationID: String) { add("haptic") }
  }

  /// The pages of the live tests. `?old` connects with a message, as pages for 0.1.0 do; the others
  /// use `request`. `?late=ms` starts its script late, and the server answers `?slow` after three
  /// seconds and `?never` after a minute. `?picture` has a picture that takes three seconds. `p.type`
  /// edits as a user does.
  enum TestSite {
    static func page(_ title: String) -> String {
      """
      <!doctype html><meta charset=utf-8><title>\(title)</title>
      <textarea id=t></textarea><a id=out href="https://foreign.example/">out</a>
      <a id=hop href="/hop">hop</a><a id=missing href="/missing">missing</a>
      <a id=file href="/p/file" download="file.csv">file</a><a id=blank href="/p/two" target=_blank>two</a>
      <form id=f method=post action="/p/posted"><input name=m value=hello></form>
      <div style="height:4000px"></div>
      <script>
      const b = window.__webShellBridge, query = new URLSearchParams(location.search)
      window.t = document.querySelector("#t")
      window.p = { ready: false, seq: 0, ids: 0, revision: 0, got: [], shows: [], answers: [] }
      addEventListener("pageshow", e => p.shows.push(e.persisted))
      addEventListener("webshell:message", e => {
        p.got.push(e.detail)
        if (e.detail.type === "navigate" && !p.mute) {
          document.title = e.detail.tab
          p.send("navigated", { tab: e.detail.tab, seq: e.detail.seq })
        }
      })
      p.send = (type, fields) => b.postMessage({ version: 2, epoch: b.epoch, type, seq: ++p.seq, ...fields })
      p.ask = (method, params) => b.request(
        { version: 2, epoch: b.epoch, type: "request", id: "r" + ++p.ids, method, params })
      p.type = text => { t.value = text; t.dispatchEvent(new InputEvent("input", { bubbles: true })) }
      p.save = async clean => {
        const params = { key: "note", text: t.value, base: p.revision, clean }
        const answer = await p.ask("draft.save", params)
        if (answer.ok) p.revision = answer.value.revision
        return JSON.stringify(answer)
      }
      p.start = async () => {
        if (b && query.has("old")) {
          p.send("handshake", { seq: undefined, supportedVersions: [1, 2] })
        } else if (b) {
          p.hello = await p.ask("shell.hello")
          const stored = await p.ask("draft.load", { key: "note" })
          if (stored.ok && stored.value.found) t.value = stored.value.text
          if (stored.ok) p.revision = stored.value.revision
        }
        p.ready = true
      }
      const late = Number(query.get("late") || 0)
      late ? setTimeout(p.start, late) : p.start()
      </script>
      """
    }

    /// While set, the server ends the connection for `/p/broken` without an answer, so its load fails
    /// with a real error.
    static let isBroken = TestFlag()
    /// Set when a request for a `?slow` page arrives.
    static let isAnsweringSlowly = TestFlag()

    static func start() throws -> LoopbackServer {
      try LoopbackServer { path in
        let name = path.split(separator: "?").first.map(String.init) ?? "/"
        if name == "/hop" || name == "/p/home/refused" {
          return .init(status: 302, headers: ["Location": "https://foreign.example/"])
        }
        if name == "/p/broken", isBroken.value {
          return .init(isCut: true)
        }
        if name.hasPrefix("/p/half") {
          return .init(body: page("half"), breaksAfter: isBroken.value ? 1 : 0)
        }
        if name.hasPrefix("/p/") {
          let delay = path.hasSuffix("?slow") ? 3.0 : path.hasSuffix("?never") ? 60 : 0
          if delay > 0 { isAnsweringSlowly.set(true) }
          let picture = path.hasSuffix("?picture") ? "<img src='/p/picture?slow'>" : ""
          return .init(body: page(String(name.dropFirst(3))) + picture, delay: delay)
        }
        return .init(status: 404, body: "missing")
      }
    }
  }

  final class TestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false
    var value: Bool { lock.withLock { isSet } }
    func set(_ value: Bool) { lock.withLock { isSet = value } }
  }

  /// Serves the same pages and remembers the method of each request, which `LoopbackServer` does
  /// not pass on.
  final class MethodServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "method-server")
    private let lock = NSLock()
    private var requests: [String] = []

    init() throws {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      listener = try NWListener(using: parameters)
    }

    func methods(of path: String) -> [String] {
      lock.withLock { requests }.filter { $0.hasSuffix(" \(path)") }
        .map { String($0.prefix { $0 != " " }) }
    }

    func start() async throws -> String {
      listener.newConnectionHandler = { [weak self, queue] connection in
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
          [weak self] data, _, _, _ in
          let line = String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\r\n").first
          let words = (line ?? "").split(separator: " ")
          guard let self, words.count > 1 else { return connection.cancel() }
          self.lock.withLock { self.requests.append("\(words[0]) \(words[1])") }
          let body = TestSite.page(String(words[1].dropFirst(3)))
          let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
          connection.send(
            content: Data((head + body).utf8),
            completion: .contentProcessed { _ in connection.cancel() })
        }
      }
      listener.start(queue: queue)
      while listener.port == nil || listener.port == .any {
        try await Task.sleep(nanoseconds: 2_000_000)
      }
      return "http://127.0.0.1:\(listener.port!.rawValue)"
    }

    func stop() { listener.cancel() }
  }

  extension XCTestCase {
    /// Runs one live test. A synchronous test method that starts a task works with every runner.
    @MainActor
    func live(
      timeout: TimeInterval = 170, file: StaticString = #filePath, line: UInt = #line,
      site: @escaping @MainActor () throws -> LoopbackServer = { try TestSite.start() },
      _ body: @escaping @MainActor (_ base: String) async throws -> Void
    ) {
      let done = expectation(description: "live test")
      Task { @MainActor in
        // A test that failed must not break the pages of the next one.
        defer { TestSite.isBroken.set(false) }
        do {
          let server = try site()
          defer { server.stop() }
          try await body(try await server.start())
        } catch {
          XCTFail("\(error)", file: file, line: line)
        }
        done.fulfill()
      }
      waitForExpectations(timeout: timeout)
    }
  }
#endif
