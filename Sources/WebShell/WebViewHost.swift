#if canImport(WebKit)
  import Foundation
  import WebKit

  /// The content controller keeps its handlers alive, so it gets this instead of the host.
  @MainActor
  final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler,
    WKScriptMessageHandlerWithReply
  {
    weak var target: WebViewHost?

    override init() {
      super.init()
    }

    func userContentController(
      _ userContentController: WKUserContentController,
      didReceive message: WKScriptMessage
    ) {
      target?.receive(message)
    }

    func userContentController(
      _ userContentController: WKUserContentController,
      didReceive message: WKScriptMessage,
      replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
      guard let target else { return replyHandler(nil, "The app closed this page.") }
      target.receiveRequest(message) { replyHandler($0, nil) }
    }
  }

  /// An answer of the web process. It comes after everything that the shell asked the process before.
  @MainActor private final class ProcessAnswer {
    private var time: DispatchTime?
    var hasCome: Bool { time != nil }
    /// WebKit asks the shell about a load before this answer comes. `decidePolicyFor` is `async`, so it
    /// can still wait for its turn then. Half a second later the decision is out.
    var isSettled: Bool { time.map { $0 + .milliseconds(500) <= .now() } ?? false }
    /// Also when no answer comes in a minute.
    var isOver: Bool { isSettled || start + .seconds(60) <= .now() }
    private let start: DispatchTime = .now()
    /// A leaving page may drop a question altogether. Double the gap after each unanswered
    /// question, but an explicit error lets the next check ask again at once.
    private var nextTry: DispatchTime = .now()
    private var gap = 500
    func begin() -> Bool {
      guard !hasCome, nextTry <= .now() else { return false }
      nextTry = .now() + .milliseconds(gap)
      gap = min(gap * 2, 60_000)
      return true
    }
    func finish(success: Bool) {
      if success { time = time ?? .now() } else { nextTry = .now() }
    }
  }

  /// One web view and its WebKit callbacks. It reports what happened; the runtime decides.
  @MainActor
  final class WebViewHost: NSObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    /// The tab whose page holds this web view. `nil` until the first one attaches it.
    var shownID: String?
    private weak var runtime: ShellRuntime?
    private let fixedDestinationID: String?
    private let handlerName: String?
    private let proxy: WeakScriptMessageProxy

    /// Epoch of the document whose requests the request center holds. Empty without a document.
    var documentEpoch = ""
    /// Where the last trusted request of that document came from.
    var requestFrame: BridgeFrameInfo?
    /// Notices WebKit has not confirmed. A page that floods the app gets no more than this.
    private var openNotices = 0
    private static let maximumOpenNotices = 64
    /// The load that a saved session started, until it commits.
    private(set) var restoredTransitionID: UInt64?
    private var restoreTask: Task<Void, Never>?
    /// The page before a form's answer, while the shell steps back to it without loading it.
    private var steppingTo: URL?
    private var stepTask: Task<Void, Never>?
    /// The document's address when WebKit began to leave it, or `nil` if a swipe was faster.
    private(set) var committedURL: URL?
    /// The load that WebKit is about to start sends a form with POST.
    private var isSendingForm = false
    /// The load that asks WebKit for the page on screen again, and not for an address.
    private var reloadedID: UInt64?
    /// WebKit has not asked the app about the load of `goBack()` yet. A stop before that does nothing.
    private var isBackUnasked = false
    /// Back from one entry of the page on screen to another one, which the web process does later.
    private var innerBack: (from: WKBackForwardListItem, to: WKBackForwardListItem)?
    /// The user took that Back away again, so the answer to WebKit's question is no.
    private var ignoresBack = false
    private var ignoreTask: Task<Void, Never>?
    /// The link or tab that WebKit stopped loading last. A reload that the page asks for does that, and
    /// WebKit asks about the reload before the web process gives this answer.
    private var stoppedLoad: (transition: ShellTransition, answer: ProcessAnswer)?
    /// How often the page on screen has reloaded itself since the user asked for something.
    private var refusedReloads = 0
    private static let maximumRefusedReloads = 3
    /// Ends when WebKit begins a load that the page or the user asked for.
    private var actionTask: Task<Void, Never>?
    /// The web process has a page, so WebKit can reload it, also behind Retry.
    private var hasPage = false
    /// The web process ended and nothing has loaded since. Reload then starts a new one.
    private var isProcessGone = false

    /// The page is still in the web view, but the tab shows Retry in front of it.
    var isBehindRetry = false
    /// The epoch of the document that each entry of WebKit's history belongs to.
    private let entries = NSMapTable<WKBackForwardListItem, NSString>.weakToStrongObjects()
    /// The address of the current entry when WebKit asked about the last load.
    private var askedEntryURL: URL?
    /// That load gave its entry another address, so another page is there now.
    private var isEntryReplaced = false
    /// Documents that ran the scripts of a later load, so their reports name the document of that load.
    private var misnamed: [String] = []
    private static let maximumMisnamed = 64
    /// How often WebKit began nothing, so that the shell asked again by address. Such a load has lost
    /// the scroll position.
    private(set) var repeatedLoads = 0
    /// Ends when WebKit begins the load that the shell asked for.
    private var startTask: Task<Void, Never>?

    /// How many documents have their scripts in the content controller. The last one counts.
    private var installedHandshakes = 0
    private static let maximumInstalledHandshakes = 16
    private var latestHandshake: BridgeHandshake?
    /// The epoch that the shell's own script reported last, when a document began or came back.
    var reportedEpoch = ""
    /// Looks at a page from memory whose load WebKit never ends.
    private var lookTask: Task<Void, Never>?
    /// The document that was loaded again because its scripts were missing. It gets no third try.
    var repairedEpoch = ""
    private var tracker = ProvisionalNavigationTracker()
    /// Monotonic identity per live `WKNavigation`, weakly keyed so deallocated navigations
    /// are reclaimed automatically without `ObjectIdentifier` reuse collisions.
    private final class NavigationRecord {
      let token: UInt64
      var hasCommitted = false
      init(_ token: UInt64) { self.token = token }
    }
    private let navigationIDs = NSMapTable<WKNavigation, NavigationRecord>.weakToStrongObjects()
    /// Weak set of retired `WKNavigation` instances retained across `loseDocument()` and
    /// arbitrary load counts until WebKit deallocates them.
    private let retiredNavigations = NSHashTable<WKNavigation>.weakObjects()
    private weak var requestedNavigation: WKNavigation?
    private weak var startedNavigation: WKNavigation?
    private var nextNavigationID: UInt64 = 0

    private var handshakeGeneration = TimeoutGeneration()
    private var ackGeneration = TimeoutGeneration()
    private var handshakeTask: Task<Void, Never>?
    private var ackTask: Task<Void, Never>?
    private var backTask: Task<Void, Never>?
    private var backGestureID: UInt64?
    private var backNavigation: WKNavigation?
    /// The dialog that is open now, so a late answer to an older one changes nothing.
    private var openQuestion: UInt64?
    private var questionCount: UInt64 = 0

    init(runtime: ShellRuntime, fixedDestinationID: String?, handlerName: String?) {
      self.runtime = runtime
      self.fixedDestinationID = fixedDestinationID
      self.handlerName = handlerName
      let proxy = WeakScriptMessageProxy()
      self.proxy = proxy
      let settings = WKWebViewConfiguration()
      settings.websiteDataStore = runtime.storage
      let scripts = settings.userContentController
      scripts.add(proxy, contentWorld: .defaultClient, name: DocumentScripts.handlerName)
      if let handlerName {
        scripts.add(proxy, name: handlerName)
        scripts.addScriptMessageHandler(
          proxy, contentWorld: .page, name: Self.requestHandlerName(handlerName))
      }
      web = WKWebView(frame: .zero, configuration: settings)
      super.init()
      proxy.target = self
      web.navigationDelegate = self
      web.uiDelegate = self
      web.allowsBackForwardNavigationGestures = true
      runtime.stage?.style(web)
    }

    private static func requestHandlerName(_ handlerName: String) -> String {
      handlerName + "Request"
    }

    /// The tab this web view serves now. A shared web view always serves the active tab.
    var destinationID: String {
      fixedDestinationID ?? runtime?.coordinator.activeDestinationID ?? ""
    }

    func teardown() {
      loseDocument()
      heedBack()
      web.stopLoading()
      web.navigationDelegate = nil
      web.uiDelegate = nil
      web.configuration.userContentController.removeAllUserScripts()
      web.configuration.userContentController.removeAllScriptMessageHandlers()
      proxy.target = nil
      web.removeFromSuperview()
      shownID = nil
      runtime = nil
    }

    // MARK: Bootstrap script

    /// Installs the next document's scripts. The committed page already ran its own.
    ///
    /// WebKit can only remove all scripts at once, and the web process hears of that before it hears
    /// of the new ones. A load that commits in between makes a page without a bridge. So while a load
    /// can commit, the new scripts go on top of the old ones and win, because they run last.
    func stage(_ handshake: BridgeHandshake?) {
      guard let handshake else { return }
      latestHandshake = handshake
      if !canCommitAnyTime || installedHandshakes >= Self.maximumInstalledHandshakes {
        removeScripts()
      }
      install(handshake)
    }

    /// Leaves only the scripts of the last document, when no load can commit.
    func removeOldScripts() {
      guard installedHandshakes > 1, !canCommitAnyTime, let latestHandshake else { return }
      removeScripts()
      install(latestHandshake)
    }

    /// WebKit asks the app before a load can commit. This is `false` while no answer allows one.
    private var canCommitAnyTime: Bool {
      web.isLoading || isLeavingPage || tracker.requested != nil || tracker.restoring != nil
    }

    private func removeScripts() {
      web.configuration.userContentController.removeAllUserScripts()
      installedHandshakes = 0
    }

    private func install(_ handshake: BridgeHandshake) {
      let controller = web.configuration.userContentController
      installedHandshakes += 1
      controller.addUserScript(
        WKUserScript(
          source: DocumentScripts.makeScript(epoch: handshake.epoch),
          injectionTime: .atDocumentStart,
          // An editor can live in a frame. Only this script runs there, never the bridge.
          forMainFrameOnly: false,
          in: .defaultClient
        )
      )
      guard let handlerName else { return }
      controller.addUserScript(
        WKUserScript(
          source: BridgeProtocol.makeBootstrapScript(
            handshake: handshake, handlerName: handlerName),
          injectionTime: .atDocumentStart,
          forMainFrameOnly: true
        )
      )
    }

    private func navigationRecord(_ navigation: WKNavigation?) -> NavigationRecord? {
      guard let navigation else { return nil }
      if let existing = navigationIDs.object(forKey: navigation) { return existing }
      nextNavigationID += 1
      let record = NavigationRecord(nextNavigationID)
      navigationIDs.setObject(record, forKey: navigation)
      return record
    }

    /// The document is gone or unusable. The web view itself can still load another.
    func loseDocument() {
      startTask?.cancel()
      actionTask?.cancel()
      lookTask?.cancel()
      cancelTimers()
      cancelRestore()
      cancelDialog()
      stoppedLoad = nil
      innerBack = nil
      if let prev = requestedNavigation {
        retiredNavigations.add(prev)
        requestedNavigation = nil
      }
      if let prev = startedNavigation {
        retiredNavigations.add(prev)
        startedNavigation = nil
      }
      tracker.resetForLostDocument()
    }

    // MARK: Loading

    /// The address of the page on screen. `web.url` names the next page as soon as a load is asked
    /// for. The history entry does so only when Back or Forward has left the page.
    var documentURL: URL? {
      if isLeavingThroughHistory { return committedURL }
      return (innerBackItem ?? web.backForwardList.currentItem)?.url ?? web.url
    }

    /// Back or Forward is on its way, so WebKit's history can name the next page already. A link moves the
    /// history only when its page is there.
    var isLeavingThroughHistory: Bool {
      backNavigation != nil || tracker.started?.transition.kind == .back
        || (tracker.nextActionURL != nil && tracker.nextKind == .back)
    }

    /// Back or another load may take the page on screen away at any moment.
    var isLeavingPage: Bool { backNavigation != nil || tracker.isLeavingPage }

    /// Returns `false` if WebKit did not accept the request.
    func load(_ transition: ShellTransition) -> Bool {
      cancelRestore()
      let isShown = documentURL == transition.url
      if hasPage { retireUnaskedBack() }
      var navigation: WKNavigation?
      // Loading the current URL again could be treated as a jump within the page, and would add a
      // second history entry. Reload always means the page on screen, also while another one loads.
      if let current = web.backForwardList.currentItem, isShown {
        // Back would win against a reload. WebKit also puts its history right after a stop only.
        if web.isLoading { web.stopLoading() }
        // A new process has nothing to reload until a page is on screen, but it knows the history.
        navigation = hasPage || isProcessGone ? web.reload() : web.go(to: current)
      }
      isProcessGone = false
      reloadedID = navigation == nil ? nil : transition.id
      return begin(navigation ?? web.load(URLRequest(url: transition.url)), for: transition)
    }

    /// WebKit can take a request and begin nothing: a reload without a page, an entry of the history
    /// in a new process of WebKit 18, or an address that is only a jump within the page. It reports
    /// nothing then, and the tab would wait for ever.
    private func startAgain(_ transition: ShellTransition, isLastTry: Bool) {
      guard let runtime, runtime.isCurrent(transition) else { return }
      repeatedLoads += 1
      guard !isLastTry else { return runtime.fail(transition, on: self) }
      let isReload = reloadedID != transition.id && hasPage && documentURL == transition.url
      reloadedID = isReload ? transition.id : nil
      let navigation = isReload ? web.reload() : web.load(URLRequest(url: transition.url))
      if !begin(navigation, for: transition, isLastTry: true) { runtime.cancel(transition, on: self) }
    }

    /// Calls `body` once if `isWaiting` is still `true` after the web process answered two questions. A
    /// process that starts or hangs begins its load later: after it was killed, the next one can need
    /// more than a second on a busy device. One answer is not enough. The process asks the shell about
    /// the load, answers this question too, and begins only when it gets the decision. So the second
    /// question waits for that decision, and the load begins before the process can answer it.
    private func whenNothingBegins(
      while isWaiting: @escaping @MainActor (WebViewHost) -> Bool,
      then body: @escaping @MainActor (WebViewHost) -> Void
    ) -> Task<Void, Never> {
      Task { @MainActor [weak self] in
        let first = ProcessAnswer()
        let second = ProcessAnswer()
        for _ in 1...120 {
          try? await Task.sleep(nanoseconds: 500_000_000)
          guard !Task.isCancelled, let self, isWaiting(self) else { return }
          guard !second.hasCome else { return body(self) }
          self.ask(first.isSettled ? second : first)
        }
        // No answer in a minute. Do not wait for ever.
        if !Task.isCancelled, let self, isWaiting(self) { body(self) }
      }
    }

    /// The user stays at the page that Back or a link is about to leave.
    func stay() {
      // Before WebKit asks about Back, there is no load to clear.
      let hasAsked = !isBackUnasked
      stopLoading()
      if hasAsked { clearDroppedLoad() }
    }

    /// After WebKit dropped a load that it had asked for, `web.url` stays at that address and
    /// `isLoading` stays `true`. A change of the history that changes nothing ends that.
    private func clearDroppedLoad() {
      guard hasPage, web.isLoading else { return }
      web.evaluateJavaScript(
        "history.replaceState(history.state, '')", in: nil, in: .defaultClient,
        completionHandler: { _ in })
    }

    /// An error is no answer: it can come from WebKit itself, when there is no process.
    private func ask(_ answer: ProcessAnswer) {
      guard answer.begin() else { return }
      web.evaluateJavaScript("1") { _, error in answer.finish(success: error == nil) }
    }

    // MARK: History

    /// Notes which document each entry belongs to, when a new one is on screen. `previous` made the
    /// entries that nobody noted, for example with `pushState`. After Back the entry can belong to a
    /// document from memory. The report of the document says which one it is.
    func noteEntries(of epoch: String, after previous: String, isBack: Bool) {
      guard let current = web.backForwardList.currentItem else { return }
      noteOwnEntries(of: previous, except: current)
      let old = entries.object(forKey: current) as String?
      if isBack, old != nil { return }
      entries.setObject(epoch as NSString, forKey: current)
      // WebKit loaded the page of this entry again. The entries that a page made stay part of it, and
      // Back between them loads nothing. A redirect or `location.replace` puts another page there.
      guard let old, !old.isEmpty, old != epoch, !isEntryReplaced else { return }
      for item in historyItems where entries.object(forKey: item) as String? == old {
        entries.setObject(epoch as NSString, forKey: item)
      }
    }

    /// The entries that nobody noted come from the page that was on screen until now.
    private func noteOwnEntries(of epoch: String, except new: WKBackForwardListItem? = nil) {
      for item in historyItems where item !== new && entries.object(forKey: item) == nil {
        entries.setObject(epoch as NSString, forKey: item)
      }
    }

    private var historyItems: [WKBackForwardListItem] {
      let list = web.backForwardList
      return list.backList + [list.currentItem].compactMap { $0 } + list.forwardList
    }

    /// The document of each entry. One without a note belongs to the page on screen.
    var historyNotes: [String] {
      historyItems.map { entries.object(forKey: $0) as String? ?? documentEpoch }
    }

    /// The document on screen came from a load that the shell had replaced. A reload keeps the entry of
    /// the document before it, so the entry can have the name of that one.
    func noteUnknownDocument() {
      guard let current = web.backForwardList.currentItem else { return }
      entries.setObject("", forKey: current)
    }

    /// The document of this entry came from a load that the shell had replaced already, so its scripts
    /// can come from two different loads.
    var showsUnknownDocument: Bool {
      web.backForwardList.currentItem.flatMap { entries.object(forKey: $0) } == ""
    }

    /// Which document a report is about, when it names `epoch` and the document on screen is not known
    /// by that name. `shown` is the epoch of the session on screen.
    ///
    /// A replaced load can commit after the scripts of the next load came, and then it reports under
    /// the epoch of that next document. Two entries of the history cannot be one document unless they
    /// were noted so. So a page of unknown origin that takes the name of another entry is not that one.
    func documentEpoch(named epoch: String, shown: String) -> String {
      let list = web.backForwardList
      guard let current = list.currentItem, !shown.isEmpty,
        let entry = entries.object(forKey: current) as String?, entry != epoch
      else { return epoch }
      if misnamed.contains(entry) { return entry }
      guard entry.isEmpty,
        (list.backList + list.forwardList).contains(where: {
          entries.object(forKey: $0) as String? == epoch
        })
      else { return epoch }
      // Only a page still in the history can report under the wrong name again.
      let history = documentsInHistory
      misnamed.removeAll { !history.contains($0) || $0 == shown }
      misnamed.append(shown)
      if misnamed.count > Self.maximumMisnamed { misnamed.removeFirst() }
      entries.setObject(shown as NSString, forKey: current)
      return shown
    }

    /// The documents that Back or Forward can reach. WebKit drops an entry without a word when the page
    /// replaces it, and when the user goes back and then somewhere else.
    var documentsInHistory: Set<String> {
      Set(historyItems.compactMap { entries.object(forKey: $0) as String? })
    }

    /// The entry of a form's answer would send the form again when the user goes back to it. So go
    /// one page back first, and stop before that page loads. The address then replaces the entry.
    private func loadAddressInPlace(_ transition: ShellTransition) {
      guard let previous = web.backForwardList.backItem, transition.kind == .recovery,
        runtime?.isCurrent(transition) == true
      else { return loadAddress(transition) }
      cancelRestore()
      steppingTo = previous.url
      if let step = web.go(to: previous) { retiredNavigations.add(step) }
      stepTask = whenNothingBegins(while: { $0.steppingTo == previous.url }) {
        // WebKit did not ask, so the page returns with one entry too many.
        $0.loadAddress(transition)
      }
    }

    /// The user asks for something new. What WebKit stopped before is over.
    func noteUserRequest() {
      stoppedLoad = nil
      refusedReloads = 0
    }

    /// Only a load by address can be safely repeated. A page link may send a form and Back must
    /// return to a history entry, not load its URL as a new page.
    private func protects(_ load: ShellTransition) -> Bool {
      (load.kind.activatesDestination || load.kind == .recovery) && load.id != reloadedID
        && refusedReloads < Self.maximumRefusedReloads && runtime?.isCurrent(load) == true
    }

    private func loadLostToReload() -> ShellTransition? {
      if let load = tracker.requested?.transition ?? tracker.started?.transition {
        return protects(load) ? load : nil
      }
      // A reload that comes later has nothing to do with that load.
      guard refusedReloads < Self.maximumRefusedReloads, let stoppedLoad, !stoppedLoad.answer.isOver
      else { return nil }
      return stoppedLoad.transition
    }

    private func loadAddress(_ transition: ShellTransition) {
      guard let runtime, runtime.isCurrent(transition) else { return }
      cancelRestore()
      if !begin(web.load(URLRequest(url: transition.url)), for: transition) {
        runtime.cancel(transition, on: self)
      }
    }

    private func begin(
      _ navigation: WKNavigation?, for transition: ShellTransition, isLastTry: Bool = false
    ) -> Bool {
      guard let navigation, let token = navigationRecord(navigation)?.token else { return false }
      stoppedLoad = nil
      if let prev = requestedNavigation, prev !== navigation {
        retiredNavigations.add(prev)
      }
      requestedNavigation = navigation
      tracker.recordRequested(token: token, transition: transition)
      startTask?.cancel()
      startTask = whenNothingBegins(while: { $0.tracker.requested?.token == token }) {
        $0.startAgain(transition, isLastTry: isLastTry)
      }
      return true
    }

    /// Gives a new web view the history of the one that was released. WebKit then loads the last
    /// page and scrolls to its old position.
    func restore(_ transition: ShellTransition, from state: Any, notes: [String] = []) {
      cancelRestore()
      tracker.recordRestoring(transition)
      restoredTransitionID = transition.id
      web.interactionState = state
      if historyItems.count == notes.count {
        for (item, note) in zip(historyItems, notes) {
          entries.setObject(note as NSString, forKey: item)
        }
      }
      restoreTask = whenNothingBegins(while: { $0.tracker.restoring == transition }) {
        // WebKit did not accept the state, so only the address comes back.
        $0.restoreDidNotStart()
      }
    }

    private func restoreDidNotStart() {
      restoredTransitionID = nil
      restoreTask = nil
      guard let transition = tracker.takeRestoring() else { return }
      runtime?.discardSnapshot(for: transition.destinationID)
      repeatedLoads += 1
      loadAddress(transition)
    }

    private func cancelRestore() {
      restoreTask?.cancel()
      restoreTask = nil
      restoredTransitionID = nil
      stepTask?.cancel()
      stepTask = nil
      steppingTo = nil
    }

    /// WebKit has not asked about Back yet, so `stopLoading()` alone cannot take it back.
    private func retireUnaskedBack() {
      guard isBackUnasked, let backNavigation else { return }
      retiredNavigations.add(backNavigation)
      ignoresBack = true
      ignoreTask?.cancel()
      ignoreTask = whenBackIsDecided { $0.ignoresBack = false }
      settleBack()
    }

    func stopLoading() {
      startTask?.cancel()
      actionTask?.cancel()
      cancelRestore()
      stoppedLoad = nil
      retireUnaskedBack()
      if let back = backNavigation {
        retiredNavigations.add(back)
        settleBack()
      }
      if let prev = requestedNavigation {
        retiredNavigations.add(prev)
        requestedNavigation = nil
      }
      if let prev = startedNavigation {
        retiredNavigations.add(prev)
        startedNavigation = nil
      }
      tracker.stopLoading()
      web.stopLoading()
    }

    func dispatch(
      _ payload: [String: Any], completion: (@MainActor @Sendable () -> Void)? = nil
    ) {
      guard let safeJSON = BridgeProtocol.jsonString(for: payload) else { return }
      let script =
        "window.dispatchEvent(new CustomEvent('webshell:message', { detail: \(safeJSON) }));"
      guard let completion else {
        web.evaluateJavaScript(script, completionHandler: nil)
        return
      }
      web.evaluateJavaScript(script) { _, _ in completion() }
    }

    func dispatchNotice(_ payload: [String: Any]) {
      guard openNotices < Self.maximumOpenNotices else { return }
      openNotices += 1
      let epoch = documentEpoch
      dispatch(payload) { [weak self] in
        guard let self, self.documentEpoch == epoch else { return }
        self.openNotices = max(0, self.openNotices - 1)
      }
    }

    /// Runs `body` if an HTML page lacks the scripts for this epoch. A PDF or an image has none by
    /// design, and a page that gives no answer is not judged.
    func whenScriptsAreMissing(epoch: String, then body: @escaping @MainActor @Sendable () -> Void) {
      let script =
        "JSON.stringify([document.contentType, String((window.__webShellBridge || {}).epoch)])"
      web.evaluateJavaScript(script) { [weak self] value, _ in
        guard let self, let data = (value as? String)?.data(using: .utf8),
          let answer = try? JSONDecoder().decode([String].self, from: data), answer.count == 2,
          ["text/html", "application/xhtml+xml"].contains(answer[0]),
          self.reportedEpoch != epoch || (self.handlerName != nil && answer[1] != epoch)
        else { return }
        body()
      }
    }

    /// WebKit can commit Back, and then end that load with a cancellation or not at all.
    func lookLater() {
      lookTask?.cancel()
      lookTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if !Task.isCancelled { self?.loadEnded() }
      }
    }

    /// The load of the page on screen ended, also if WebKit cancelled the rest of it.
    private func loadEnded() {
      lookTask?.cancel()
      runtime?.didFinish(on: self)
      // `isLoading` changes after this callback.
      Task { @MainActor [weak self] in self?.removeOldScripts() }
    }

    /// Runs `completion` when the page has time to run a script. A page that hangs never does.
    func whenResponsive(_ completion: @escaping @MainActor @Sendable () -> Void) {
      web.evaluateJavaScript("1") { _, _ in completion() }
    }

    /// Returns the epoch of the document that is no longer on screen, if it changed.
    func documentDidChange(to epoch: String) -> String? {
      guard epoch != documentEpoch else { return nil }
      let previous = documentEpoch
      if epoch.isEmpty { noteOwnEntries(of: previous) }
      documentEpoch = epoch
      requestFrame = nil
      openNotices = 0
      return previous.isEmpty ? nil : previous
    }

    func receive(_ message: WKScriptMessage) {
      if message.name == DocumentScripts.handlerName, message.world == .defaultClient {
        runtime?.receiveReport(message, on: self)
      } else {
        runtime?.receive(message, on: self)
      }
    }

    func receiveRequest(
      _ message: WKScriptMessage, reply: @escaping @MainActor ([String: Any]) -> Void
    ) {
      guard let runtime else {
        let error = ["code": ShellRequestError.Code.closed.rawValue,
          "message": "The app closed this page."]
        return reply(["ok": false, "error": error])
      }
      runtime.receiveRequest(message, on: self, reply: reply)
    }

    // MARK: Timers

    func cancelHandshake() {
      handshakeGeneration.advance()
      handshakeTask?.cancel()
      handshakeTask = nil
    }

    func cancelAck() {
      ackGeneration.advance()
      ackTask?.cancel()
      ackTask = nil
    }

    func cancelTimers() {
      cancelHandshake()
      cancelAck()
      settleBack()
    }

    /// Goes back one page. The coordinator refuses another gesture until a load begins. Going
    /// back within a document begins none, and WebKit asks nothing.
    func goBack(gestureID: UInt64) {
      // A second request for the entry that a busy web process still goes to would load the page again.
      if innerBackItem != nil {
        endInnerBackLater()  // WebKit loses a question to a page that is just leaving.
        runtime?.settleBack(gestureID)
        return
      }
      settleBack()
      heedBack()
      noteUserRequest()
      let list = web.backForwardList
      let (current, item) = (list.currentItem, list.backItem)
      committedURL = documentURL
      backGestureID = gestureID
      if let current, let item, isInDocument(item) { innerBack = (current, item) }
      backNavigation = web.goBack()
      if innerBack != nil {
        endInnerBackLater()
        backNavigation = nil
      }
      guard backNavigation != nil else {
        settleBack()
        return
      }
      isBackUnasked = true
      backTask = whenBackIsDecided { $0.settleBack() }
    }

    /// Where Back within the page goes, until the web process has moved.
    private var innerBackItem: WKBackForwardListItem? {
      guard let innerBack, web.backForwardList.currentItem === innerBack.from else { return nil }
      return innerBack.to
    }

    private func endInnerBackLater() {
      let item = innerBack?.to
      web.evaluateJavaScript("1") { [weak self] _, _ in
        if self?.innerBack?.to === item { self?.innerBack = nil }
      }
    }

    /// The entry belongs to the page on screen, which can make more of them with `pushState` or a jump.
    /// The entries of the pages before it have a note, so one without a note is its own.
    private func isInDocument(_ item: WKBackForwardListItem) -> Bool {
      guard !documentEpoch.isEmpty else { return false }
      let epoch = entries.object(forKey: item) as String?
      return epoch == nil || epoch == documentEpoch
    }

    /// Calls `body` when WebKit has asked about the load of Back. That is half a second after the web
    /// process answers, so it can take seconds on a busy device. It waits for a minute at most.
    private func whenBackIsDecided(
      then body: @escaping @MainActor (WebViewHost) -> Void
    ) -> Task<Void, Never> {
      let answer = ProcessAnswer()
      ask(answer)
      return Task { @MainActor [weak self] in
        for look in 1...600 {
          if Task.isCancelled || answer.isSettled { break }
          try? await Task.sleep(nanoseconds: 100_000_000)
          // WebKit loses a question to a page that is just leaving.
          if !Task.isCancelled, look % 10 == 0, !answer.hasCome { self?.ask(answer) }
        }
        guard !Task.isCancelled, let self else { return }
        body(self)
      }
    }

    private func heedBack() {
      ignoreTask?.cancel()
      ignoreTask = nil
      ignoresBack = false
    }

    private func settleBack() {
      backTask?.cancel()
      backTask = nil
      backNavigation = nil
      isBackUnasked = false
      guard let gestureID = backGestureID else { return }
      backGestureID = nil
      runtime?.settleBack(gestureID)
    }

    func scheduleHandshakeTimeout(epoch: String, nanoseconds: UInt64) {
      cancelHandshake()
      let generation = handshakeGeneration.value
      handshakeTask = Task { @MainActor [weak self] in
        if nanoseconds > 0 { try? await Task.sleep(nanoseconds: nanoseconds) }
        guard !Task.isCancelled, let self, self.handshakeGeneration.value == generation
        else { return }
        self.runtime?.handshakeTimedOut(on: self, epoch: epoch)
      }
    }

    func scheduleAckTimeout(for request: PendingNavigationRequest, nanoseconds: UInt64) {
      cancelAck()
      let generation = ackGeneration.value
      ackTask = Task { @MainActor [weak self] in
        if nanoseconds > 0 { try? await Task.sleep(nanoseconds: nanoseconds) }
        guard !Task.isCancelled, let self, self.ackGeneration.value == generation else { return }
        self.runtime?.ackTimedOut(request, on: self)
      }
    }

    /// Replaces the acknowledgement timer while the shell waits for a busy page. The result
    /// tells whether this is still the timer that counts.
    @discardableResult
    func scheduleAck(nanoseconds: UInt64, then body: @escaping @MainActor () -> Void) -> UInt64 {
      cancelAck()
      let generation = ackGeneration.value
      ackTask = Task { @MainActor [weak self] in
        if nanoseconds > 0 { try? await Task.sleep(nanoseconds: nanoseconds) }
        guard !Task.isCancelled, let self, self.ackGeneration.value == generation else { return }
        body()
      }
      return generation
    }

    func isCurrentAck(_ generation: UInt64) -> Bool { ackGeneration.value == generation }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      guard let runtime else { return .cancel }
      guard let targetFrame = action.targetFrame else {
        // A link that wants a new window. Cancelling means createWebViewWith is not called too.
        runtime.openPopup(
          action.request, isUserTap: action.navigationType == .linkActivated, from: self)
        return .cancel
      }
      // WebKit 18 can give another type than `backForward` after the process ended.
      if targetFrame.isMainFrame, let steppingTo, action.request.url == steppingTo {
        guard let transition = runtime.coordinator.provisionalTransition(for: destinationID)
        else { return .cancel }
        // The history stands at that page now.
        cancelRestore()
        Task { @MainActor [weak self] in self?.loadAddress(transition) }
        return .cancel
      }
      if targetFrame.isMainFrame, action.navigationType == .backForward {
        isBackUnasked = false
        if ignoresBack {
          heedBack()
          return .cancel
        }
      }
      if targetFrame.isMainFrame, action.navigationType == .reload,
        let load = tracker.requested?.transition, load.id == reloadedID, action.request.url != load.url
      {
        // Back was faster than the reload, and WebKit would load the wrong page again.
        Task { @MainActor [weak self] in self?.loadAddress(load) }
        return .cancel
      }
      if targetFrame.isMainFrame, action.navigationType == .reload, let load = loadLostToReload(),
        load.destinationID == runtime.coordinator.activeDestinationID
      {
        // A late cancellation of the first navigation must not end the replacement with the
        // same transition ID. WebKit can ask about a reload before or after it sends -999.
        refusedReloads += 1
        let wasStopped = stoppedLoad != nil
        stoppedLoad = nil
        if tracker.started?.transition == load { _ = cancelStarted() }
        if tracker.requested?.transition == load {
          _ = tracker.cancelMainFrameAction(url: load.url)
          if let requestedNavigation { retiredNavigations.add(requestedNavigation) }
          requestedNavigation = nil
        }
        Task { @MainActor [weak self] in
          guard let self else { return }
          if wasStopped { runtime.openAgain(load) } else { self.loadAddress(load) }
        }
        return .cancel
      }
      if targetFrame.isMainFrame { stoppedLoad = nil }
      let refusal = runtime.refusal(of: action, isMainFrame: targetFrame.isMainFrame, on: self)
      if let refusal {
        // WebKit reports nothing for a request cancelled before it starts.
        if targetFrame.isMainFrame, action.navigationType == .backForward { settleBack() }
        if targetFrame.isMainFrame,
          let cancelled = tracker.cancelMainFrameAction(url: action.request.url)
        {
          if let prev = requestedNavigation {
            retiredNavigations.add(prev)
            requestedNavigation = nil
          }
          runtime.cancel(cancelled, on: self)
        }
        if targetFrame.isMainFrame {
          runtime.refused(
            action.request.url, because: refusal,
            // A redirect of a followed link arrives here too, after its load has started.
            isUserTap: action.navigationType == .linkActivated && tracker.started == nil, on: self)
        }
        return .cancel
      }
      if targetFrame.isMainFrame, (action.request.httpMethod ?? "GET").uppercased() != "GET",
        let transition = tracker.shellLoad(of: action.request.url)
      {
        // Reload and a restored history send a form again. The shell only returns to an address.
        // Forget this load first, so that its cancellation cannot end the next one.
        _ = tracker.cancelMainFrameAction(url: action.request.url)
        if let prev = requestedNavigation {
          retiredNavigations.add(prev)
          requestedNavigation = nil
        }
        Task { @MainActor [weak self] in self?.loadAddressInPlace(transition) }
        return .cancel
      }
      if targetFrame.isMainFrame {
        // Back and Forward have already moved the history here. Only `goBack` read it before.
        if action.navigationType != .backForward {
          committedURL = documentURL
          if !documentEpoch.isEmpty { noteOwnEntries(of: documentEpoch) }
        } else if backNavigation == nil {
          committedURL = nil
        }
        askedEntryURL = web.backForwardList.currentItem?.url
        let kind: ShellTransitionKind
        switch action.navigationType {
        case .backForward: kind = .back
        case .reload: kind = .reload
        default: kind = .link
        }
        let isSameDocument: Bool
        if let url = action.request.url {
          isSameDocument = NavigationPolicy.isSameDocumentNavigation(
            from: webView.url,
            to: url,
            isReload: action.navigationType == .reload,
            hasActiveSession: runtime.coordinator.session(for: destinationID)?.isActive ?? false,
            isBackForward: action.navigationType == .backForward
          ) || isFinishedJump(action)
        } else {
          isSameDocument = false
        }
        tracker.recordAllowedMainFrameAction(
          url: action.request.url, kind: kind, isSameDocument: isSameDocument)
        isSendingForm = kind == .link
          && (action.request.httpMethod ?? "GET").uppercased() == "POST"
        actionTask?.cancel()
        if isSameDocument {
          // WebKit drops a load that has not begun when the page jumps, and reports nothing.
          tracker.forgetAction()
        } else if let url = action.request.url {
          actionTask = whenNothingBegins(while: { $0.tracker.nextActionURL == url }) {
            $0.tracker.forgetAction()
            $0.clearDroppedLoad()
          }
        }
      }
      return .allow
    }

    /// A jump within the page can be over before this code gets its turn, and then the web view is at the
    /// target already. Only the shell loads an address with a fragment again.
    private func isFinishedJump(_ action: WKNavigationAction) -> Bool {
      guard [.linkActivated, .other].contains(action.navigationType), let url = action.request.url
      else { return false }
      return url.fragment != nil && NavigationPolicy.isSameURL(web.url, url)
        && tracker.shellLoad(of: url) == nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async
      -> WKNavigationResponsePolicy
    {
      guard let runtime else { return .cancel }
      let statusCode = (response.response as? HTTPURLResponse)?.statusCode
      let url = response.response.url
      let decision = NavigationPolicy.response(
        url: url,
        statusCode: statusCode,
        canShowMIME: response.canShowMIMEType,
        isMainFrame: response.isForMainFrame,
        config: runtime.config
      )
      guard response.isForMainFrame else {
        // A document that the page wrote itself has no server, so only its address counts.
        let isOwnDocument = url.map { !runtime.config.permits($0) } == true
          && NavigationPolicy.subframe(url: url, config: runtime.config).isAllowed
        return decision.isAllowed || (isOwnDocument && response.canShowMIMEType) ? .allow : .cancel
      }
      if decision.isAllowed {
        if let started = tracker.started { runtime.markReady(started.transition) }
        return .allow
      }
      // Keeps the current page and anything typed into it. A tab without one shows Retry.
      // Clear and retire the active load once so WebKit's subsequent error-102 callback does
      // not double-cancel and inflate metrics.rejectedStaleCallbacks.
      let cancelled = cancelStarted()
      if let cancelled { runtime.cancel(cancelled, on: self) }
      if cancelled != nil, NavigationPolicy.shouldPresentFailure(for: decision, isMainFrame: true),
        case .cancel(let reason) = decision
      {
        runtime.refused(
          url, because: NavigationRefusal.Reason(reason, url: url), isUserTap: false, on: self)
      }
      return .cancel
    }

    private func cancelStarted() -> ShellTransition? {
      actionTask?.cancel()
      guard let cancelled = tracker.cancelStartedForDisallowedResponse() else { return nil }
      if let prev = startedNavigation {
        if prev === backNavigation { settleBack() }
        retiredNavigations.add(prev)
        startedNavigation = nil
      }
      return cancelled
    }

    // WebKit calls this only when a new document is loading, never for a jump within the page.
    // The response policy above waits for this process, so the script is in place by then.
    func webView(
      _ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!
    ) {
      guard let runtime, let navigation, !retiredNavigations.contains(navigation),
        let record = navigationRecord(navigation), !record.hasCommitted
      else { return }
      let token = record.token
      switch tracker.resolveProvisionalStart(token: token, webViewURL: webView.url) {
      case .ignore:
        return
      case .promoteRequested(let transition):
        requestedNavigation = nil
        if let prev = startedNavigation, prev !== navigation {
          retiredNavigations.add(prev)
        }
        let active = runtime.isCurrent(transition) ? transition : nil
        startedNavigation = active == nil ? nil : navigation
        tracker.markStarted(token: token, transition: active)
      case .beginPageLoad(let url, let kind):
        if let prev = requestedNavigation, prev !== navigation {
          retiredNavigations.add(prev)
          requestedNavigation = nil
        }
        if let prev = startedNavigation, prev !== navigation {
          retiredNavigations.add(prev)
        }
        let transition = runtime.beginPageLoad(url, kind: kind, on: self)
        if isSendingForm, let transition { runtime.noteFormSent(transition) }
        isSendingForm = false
        startedNavigation = transition == nil ? nil : navigation
        tracker.markStarted(token: token, transition: transition)
      }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
      if let navigation {
        if navigation === startedNavigation { startedNavigation = nil }
        if navigation === requestedNavigation { requestedNavigation = nil }
      }
      // A replaced navigation can really commit. Only ignore one we have already seen commit.
      let record = navigationRecord(navigation)
      guard record?.hasCommitted != true else { return }
      record?.hasCommitted = true
      let result = tracker.commit(record?.token)
      if result.isDuplicate { return }
      lookTask?.cancel()
      isEntryReplaced = askedEntryURL != web.url
      committedURL = web.url
      stoppedLoad = nil
      refusedReloads = 0
      innerBack = nil
      hasPage = true
      isProcessGone = false
      cancelDialog()
      runtime?.didCommit(result.transition, on: self)
      // A page that nobody asked for did not answer the restore, so its timer goes on.
      if result.transition != nil { cancelRestore() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      if let navigation, let record = navigationRecord(navigation),
        record.token != tracker.committedToken,
        record.hasCommitted || retiredNavigations.contains(navigation) || tracker.isRetired(record.token)
      { return }
      loadEnded()
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      loadFailed(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      loadFailed(navigation, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      hasPage = false
      isProcessGone = true
      misnamed.removeAll()
      reportedEpoch = ""
      repairedEpoch = ""
      refusedReloads = 0
      isSendingForm = false
      reloadedID = nil
      // The runtime reads documentURL before loseDocument clears the pending history entry.
      heedBack()
      runtime?.contentProcessTerminated(on: self)
    }

    private func loadFailed(_ navigation: WKNavigation?, error: Error) {
      if let navigation, navigation === backNavigation { settleBack() }
      if let navigation {
        if navigation === startedNavigation { startedNavigation = nil }
        if navigation === requestedNavigation { requestedNavigation = nil }
        if retiredNavigations.contains(navigation) {
          Task { @MainActor [weak self] in self?.removeOldScripts() }
          return
        }
      }
      let isIgnorable = NavigationPolicy.isIgnorableNavigationError(error)
      // The history can name the next page already.
      let isLeaving = isLeavingPage
      let nextAction = tracker.nextActionURL
      let outcome = tracker.fail(navigationRecord(navigation)?.token)
      if let transition = outcome.transition {
        if isIgnorable {
          // Before provisional start the pending action can belong to this very load.
          let hasNewAction = nextAction != nil && nextAction != transition.url
          let canReopen = !hasNewAction && backNavigation == nil && protects(transition)
            && (error as NSError).code == NSURLErrorCancelled
          runtime?.cancel(transition, on: self)
          if canReopen {
            let answer = ProcessAnswer()
            stoppedLoad = (transition, answer)
            ask(answer)
          }
          Task { @MainActor [weak self] in self?.removeOldScripts() }
        } else {
          runtime?.fail(transition, on: self)
        }
      } else if !isIgnorable, outcome.isCommitted {
        runtime?.documentFailed(on: self)
      } else if outcome.isCommitted, !isLeaving {
        loadEnded()
      }
    }

    // MARK: WKUIDelegate

    /// Never creates a window, so a page cannot add web views.
    func webView(
      _ webView: WKWebView,
      createWebViewWith configuration: WKWebViewConfiguration,
      for navigationAction: WKNavigationAction,
      windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
      runtime?.openPopup(
        navigationAction.request, isUserTap: navigationAction.navigationType == .linkActivated,
        from: self)
      return nil
    }

    func webView(
      _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo
    ) async {
      _ = await ask(message, frame: frame, offersCancel: false)
    }

    func webView(
      _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
      await ask(message, frame: frame, offersCancel: true)
    }

    /// Shows one dialog for the visible, trusted page. Anything else is answered at once.
    private func ask(_ message: String, frame: WKFrameInfo, offersCancel: Bool) async -> Bool {
      guard let runtime, let stage = runtime.stage, let shownID, frame.isMainFrame,
        let url = frame.request.url, runtime.config.permits(url),
        runtime.coordinator.canCauseVisibleEffects(destinationID), stage.isOnScreen(shownID),
        openQuestion == nil
      else { return false }
      questionCount += 1
      let question = questionCount
      openQuestion = question
      defer { if openQuestion == question { openQuestion = nil } }
      return await stage.ask(
        String(message.prefix(2000)), title: url.host(), offersCancel: offersCancel, for: shownID)
    }

    private func cancelDialog() {
      guard openQuestion != nil else { return }
      openQuestion = nil
      runtime?.stage?.cancelQuestion()
    }
  }
#endif
