#if os(macOS)
  import AppKit
  import WebKit
  import XCTest

  @testable import WebShell

  /// Plays the part of `WebShellController`, which needs UIKit: one window far off the screen, a tab bar and a Back
  /// button without pictures. The host, the shell's runtime, WebKit, the page and the files are real. The package has
  /// no public way to run a shell on macOS, so this file, and only this one, uses `@testable`.
  @MainActor
  final class Stage: ShellStage {
    private let runtime: ShellRuntime
    private let window: NSWindow
    private let hasBridge: Bool
    private(set) var selected = ""
    private(set) var retryTabs: Set<String> = []
    private var webs: [String: WKWebView] = [:]
    /// The whole view, and what the native bars cover: `WebShellController` ends the web view at the safe area.
    private(set) var size = CGSize(width: 390, height: 844)
    var bars = BridgeInsets(top: 91, right: 0, bottom: 83, left: 0)
    private var keyboardHeight = 0.0

    /// Without a bridge the page works as in a browser.
    init(_ host: NotesHost, hasBridge: Bool = true) throws {
      self.hasBridge = hasBridge
      _ = NSApplication.shared.setActivationPolicy(.prohibited)
      var options = host.options()
      options.websiteDataStore = nil  // Nothing of a test stays on this Mac.
      options.handshakeTimeout = 30
      if !hasBridge { options.bridgeProvider = nil }
      window = NSWindow(
        contentRect: CGRect(x: -6000, y: 0, width: 390, height: 844), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.animationBehavior = .none  // Each animation of a window off the screen would keep a thread for ever.
      window.orderFrontRegardless()  // Far off the screen, but WebKit then draws and runs the page as a visible one.
      runtime = ShellRuntime(config: try host.config(), options: options)
      runtime.stage = self
      selectTab("notes")
    }

    var web: WKWebView { webs[selected]! }

    // MARK: What the runtime asks for

    func attach(_ web: WKWebView, to destinationID: String) {
      webs = webs.filter { $0.value !== web }
      webs[destinationID] = web
      if web.superview == nil {
        web.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        window.contentView!.addSubview(web)
      }
      layout()
    }
    func showWeb(_ destinationID: String) { retryTabs.remove(destinationID) }
    func showRetry(_ destinationID: String) { retryTabs.insert(destinationID) }
    func setCanGoBack(_ canGoBack: Bool, for destinationID: String) {}
    func selectTab(_ destinationID: String) {
      guard destinationID != selected else { return }
      selected = destinationID
      runtime.tabWillAppear(destinationID)
      layout()
    }
    func isOnScreen(_ destinationID: String) -> Bool { destinationID == selected }
    var showsNativeControls: Bool { true }
    /// The same values as `WebShellController`: only what covers the web view, which ends at the bars.
    func viewport(for destinationID: String, web: WKWebView, keyboard: CGRect?) -> ShellViewport? {
      guard isOnScreen(destinationID) else { return nil }
      return ShellViewport(
        width: web.frame.width, height: web.frame.height,
        safeArea: BridgeInsets(top: 0, right: 0, bottom: 0, left: 0), keyboard: max(0, keyboardHeight - bars.bottom))
    }
    func ask(_ message: String, title: String?, offersCancel: Bool, for destinationID: String) async -> Bool { true }
    func cancelQuestion() {}
    func style(_ web: WKWebView) {}

    // MARK: What a person or the system does

    func resize(_ width: Double, _ height: Double, bars: BridgeInsets? = nil) {
      size = CGSize(width: width, height: height)
      if let bars { self.bars = bars }
      layout()
    }
    func showKeyboard(height: Double) {
      keyboardHeight = height
      if height > 0 { runtime.keyboardWillShow() }
      runtime.keyboardChanged(to: height > 0 ? CGRect(x: 0, y: 0, width: size.width, height: height) : nil)
    }
    private func layout() {
      window.setContentSize(size)
      for (id, web) in webs {
        web.frame = CGRect(
          x: bars.left, y: bars.bottom, width: size.width - bars.left - bars.right,
          height: size.height - bars.top - bars.bottom)
        web.isHidden = id != selected
      }
      runtime.tabDidLayout(selected)
    }
    /// What `didReceiveMemoryWarning` does.
    func warnAboutMemory() { runtime.evictCleanInactive(keeping: 1) }
    var metrics: ShellMetrics { runtime.coordinator.metrics }
    var webViewCount: Int { runtime.activeViewCount }
    /// What the shell knows about the page on screen.
    var activeTab: String { runtime.coordinator.activeDestinationID }
    var epoch: String { runtime.coordinator.session(for: activeTab)?.epoch ?? "-" }
    var isLoadingPage: Bool { runtime.coordinator.provisionalTransition(for: selected) != nil }
    var diagnosis: String {
      let load = runtime.coordinator.provisionalTransition(for: selected)
      return "WebKit loads: \(web.isLoading), the shell loads: \(load?.url.path ?? "nothing") (\(load.map { "\($0.kind)" } ?? "-"))"
    }
    func openLinkFromAnotherApp(_ url: URL) -> Bool { runtime.openDeepLink(url) }
    /// Home and back.
    func leaveAndReturn() {
      runtime.lifecycleChanged(to: .background)
      runtime.lifecycleChanged(to: .active)
    }
    /// The draft of a note in the app, as `WebShellController.draft(for:key:)` gives it.
    func draft(_ note: String) -> String? { runtime.draft(for: "notes", key: note)?.text }
    /// Its text, without the first line, which names the version and the save.
    func draftText(_ note: String) -> String? {
      draft(note).map { String($0[$0.index(after: $0.firstIndex(of: "\n")!)...]) }
    }
    func back() { runtime.goBack(from: selected) }
    func retry() { runtime.recover(selected) }
    /// The end of the app without a goodbye: no page is told, and nothing is flushed.
    func close() {
      runtime.teardown()
      webs = [:]
      window.close()
    }
    func killWebProcess() { web.killProcess() }
    /// Text from an input method that the person has not confirmed yet, through the interface that macOS uses too.
    func compose(_ text: String) {
      window.makeFirstResponder(web)
      (web as NSView as! NSTextInputClient).setMarkedText(
        text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    func insert(_ text: String) {
      window.makeFirstResponder(web)
      (web as NSView as! NSTextInputClient).insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    func snapshot(dark: Bool) async throws -> Data {
      web.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      try await Task.sleep(nanoseconds: 400_000_000)
      let settings = WKSnapshotConfiguration()
      settings.afterScreenUpdates = true
      let image = try await web.takeSnapshot(configuration: settings)
      let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
      return bitmap.representation(using: .png, properties: [:])!
    }

    // MARK: Asking the page

    @discardableResult
    func js(_ body: String, _ arguments: [String: Any] = [:], seconds: Double = 20) async throws -> String {
      try await web.js(body, arguments, seconds: seconds)
    }
    func peek(_ expression: String) async -> String {
      guard !web.isLoading else { return "loading" }
      return (try? await js("return String(\(expression))", seconds: 3)) ?? "none"
    }
    func until(_ what: String, seconds: Double = 40, _ condition: () async throws -> Bool) async throws {
      let deadline = Date().addingTimeInterval(seconds)
      while !(try await condition()) {
        guard Date() < deadline else {
          throw TestError("timed out: \(what), at \(web.url?.path ?? "-") in \(selected), retry \(retryTabs)")
        }
        try await Task.sleep(nanoseconds: 4_000_000)
      }
    }

    // MARK: The pages of this app

    /// The page at this path runs, is connected, and its field can be used.
    func ready(_ path: String) async throws {
      let isReady = path == "/settings" ? "true" : path == "/notes"
        ? "document.querySelectorAll('#list li').length === 5" : "document.getElementById('text').readOnly === false"
      do { try await until("page \(path)") {
        guard web.url?.path == path, !web.isLoading else { return false }
        return await peek("location.pathname + (!window.isLeaving && \(isReady) && document.documentElement.hasAttribute('data-native-tabs') === \(hasBridge))")
          == "\(path)true"
      } } catch {
        let page = await peek("""
          JSON.stringify({ state: document.readyState, visible: document.visibilityState, isReadOnly: document.getElementById("text")?.readOnly,
            rows: document.querySelectorAll("#list li").length, note: document.getElementById("list-problem")?.textContent,
            isLeaving: window.isLeaving, isNative: document.documentElement.hasAttribute("data-native-tabs") })
          """)
        throw TestError("\(error), \(diagnosis), the shell knows \(epoch), the page \(page)")
      }
    }
    /// Taps a link of the page.
    func follow(_ path: String) async throws {
      try await js(
        """
        window.isLeaving = true  // Until the next page is there, or Back shows this one again.
        addEventListener("pageshow", () => { window.isLeaving = false }, { once: true })
        setTimeout(() => document.querySelector(`a[href="${path}"]`).click())
        return 0
        """, ["path": path])
    }
    func open(_ path: String) async throws {
      try await follow(path)
      try await ready(path)
    }
    /// Replaces the text as an edit of a person does.
    func type(_ text: String) async throws {
      try await js(
        """
        const field = document.getElementById("text")
        field.focus()
        field.value = text
        field.dispatchEvent(new InputEvent("input", { bubbles: true }))
        return 0
        """, ["text": text])
    }
    var typed: String { get async throws { try await js("return document.getElementById('text').value") } }
    /// What the page says about the text and about the last save.
    var kept: String { get async { await peek("document.getElementById('kept').textContent") } }
    var problem: String {
      get async { await peek("document.getElementById('problem').hidden ? '' : document.getElementById('problem-text').textContent") }
    }
    /// Taps a button that the person can see.
    func tap(_ id: String) async throws {
      let isVisible = try await js(
        "const button = document.getElementById(id), is = button.checkVisibility(); button.click(); return is", ["id": id])
      if isVisible != "1" { throw TestError("the button \(id) is not on screen") }
    }
    func tapSave() async throws { try await tap("save") }
    func tapCancel() async throws { try await js("document.getElementById('cancel').click(); return 0") }
    /// What a newer page of the same note does with the draft in the app. `nil` removes it.
    func writeDraft(_ note: String, _ text: String?, hasVersion: Bool = true) async throws {
      try await js(
        """
        const { createShellClient } = await import("/lib/shell/client.js")
        const other = createShellClient()
        const draft = other.draft(note, { coversPage: true })
        await draft.load()
        if (text === null) await draft.clear()
        else await draft.overwrite((hasVersion ? `1 ${"-".repeat(32)}\\n` : "") + text)
        other.dispose()
        return 0
        """, ["note": note, "text": text as Any? ?? NSNull(), "hasVersion": hasVersion])
    }
    func restartPage(_ path: String) async throws {
      killWebProcess()
      try await until("the end of the page") { web.isLoading || !retryTabs.isEmpty }
      if !retryTabs.isEmpty { retry() }
      try await ready(path)
    }
    func untilKept() async throws { try await until("a kept copy") { await kept == Self.isKept } }
    func untilSaved() async throws { try await until("a saved note") { await kept == "Saved" } }
    static let isKept = "Not saved yet. A copy is kept on this device"
  }

  /// What everybody says about the page on screen after one step of a test.
  struct Look: CustomStringConvertible {
    var tab = "", shellTab = "", url = "", history = "", epoch = ""
    /// Loads that the shell began, and those that brought a page.
    var begun = 0, loads = 0
    /// What the page says. The document has the time of its start as its name, so Back can bring the same one again.
    var path = "?", pageEpoch = "?", document = "?", focus = "?"
    /// How far the text is from the place where it should be, as a part of its height.
    var scrollError: Double?

    var description: String {
      let scroll = scrollError.map { String(format: "%.3f", $0) } ?? "-"
      return "tab \(tab), shell \(shellTab), WebKit \(url), history \(history), epoch \(epoch.prefix(8)), loads \(loads) of \(begun); "
        + "page \(path), epoch \(pageEpoch.prefix(8)), document \(document), focus \(focus), scroll error \(scroll)"
    }
  }

  extension Stage {
    /// `place` is the part of the text that should be at the top.
    func look(place: Double? = nil) async -> Look {
      let list = web.backForwardList
      var pages = list.backList.suffix(3).map { $0.url.path }
      pages.append("[\(list.currentItem?.url.path ?? "-")]")
      pages += list.forwardList.prefix(3).map { $0.url.path }
      var look = Look(
        tab: selected, shellTab: activeTab, url: web.url?.path ?? "-", history: pages.joined(separator: " "),
        epoch: epoch, begun: metrics.begunTransitions, loads: metrics.committedTransitions)
      let says = await peek(
        """
        (() => {
          const field = document.getElementById("text")
          // WebKit can round timeOrigin differently across reads of the same page.
          // Keep identity on the Document so even a reload of the same URL gets a new marker.
          const identity = Symbol.for("adaptive-app.navigation-test.document")
          document[identity] ??= "\(UUID().uuidString)"
          return [location.pathname, window.__webShellBridge?.epoch, document[identity],
            document.activeElement?.id || document.activeElement?.tagName, field?.scrollTop / field?.scrollHeight].join("|")
        })()
        """
      ).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
      guard says.count == 5 else { return look }
      (look.path, look.pageEpoch, look.document, look.focus) = (says[0], says[1], says[2], says[3])
      if let place, let part = Double(says[4]) { look.scrollError = abs(part - place) }
      return look
    }
  }

  extension WKWebView {
    /// Runs the body of an async function in the page. WebKit gives no answer for a page that is leaving, so this
    /// stops after `seconds`.
    @discardableResult
    func js(_ body: String, _ arguments: [String: Any] = [:], seconds: Double = 20) async throws -> String {
      try await withCheckedThrowingContinuation { continuation in
        let answer = FirstAnswer(continuation)
        callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
          answer.finish(result.map { "\($0)" })
        }
        Task { @MainActor in
          try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
          answer.finish(.failure(TestError("no answer from the page: \(body.prefix(70))")))
        }
      }
    }
    /// Kills the web process of this page, as the system does for memory. There is no public way to do that, so only
    /// this helper reads the process number.
    func killProcess() {
      let id = (value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
      precondition(id > 1)
      kill(id, SIGKILL)
    }
  }

  @MainActor
  private final class FirstAnswer {
    private var continuation: CheckedContinuation<String, any Error>?
    init(_ continuation: CheckedContinuation<String, any Error>) { self.continuation = continuation }
    func finish(_ result: Result<String, any Error>) {
      continuation?.resume(with: result)
      continuation = nil
    }
  }

  struct TestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
  }
#endif
