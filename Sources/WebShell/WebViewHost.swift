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
    /// The web process has a page, so WebKit can reload it, also behind Retry.
    private var hasPage = false
    /// The web process ended and nothing has loaded since. Reload then starts a new one.
    private var isProcessGone = false

    private var stagedHandshake: BridgeHandshake?
    private var committedHandshake: BridgeHandshake?
    private var tracker = ProvisionalNavigationTracker()
    /// Monotonic identity per live `WKNavigation`, weakly keyed so deallocated navigations
    /// are reclaimed automatically without `ObjectIdentifier` reuse collisions.
    private let navigationIDs = NSMapTable<WKNavigation, NSNumber>.weakToStrongObjects()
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
      web.stopLoading()
      web.navigationDelegate = nil
      web.uiDelegate = nil
      web.configuration.userContentController.removeAllScriptMessageHandlers()
      proxy.target = nil
      web.removeFromSuperview()
      shownID = nil
      runtime = nil
    }

    // MARK: Bootstrap script

    /// Installs the next document's script. The committed page already ran its own.
    func stage(_ handshake: BridgeHandshake?) {
      stagedHandshake = handshake
      install(handshake)
    }

    func keepStagedHandshake() {
      committedHandshake = stagedHandshake
    }

    func restoreCommittedHandshake() {
      stagedHandshake = committedHandshake
      install(committedHandshake)
    }

    private func install(_ handshake: BridgeHandshake?) {
      let controller = web.configuration.userContentController
      controller.removeAllUserScripts()
      guard let handshake else { return }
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

    private func navigationToken(_ navigation: WKNavigation?) -> UInt64? {
      guard let navigation else { return nil }
      if let existing = navigationIDs.object(forKey: navigation) {
        return existing.uint64Value
      }
      nextNavigationID += 1
      navigationIDs.setObject(NSNumber(value: nextNavigationID), forKey: navigation)
      return nextNavigationID
    }

    /// The document is gone or unusable. The web view itself can still load another.
    func loseDocument() {
      cancelTimers()
      cancelRestore()
      cancelDialog()
      if let prev = requestedNavigation {
        retiredNavigations.add(prev)
        requestedNavigation = nil
      }
      if let prev = startedNavigation {
        retiredNavigations.add(prev)
        startedNavigation = nil
      }
      tracker.resetForLostDocument()
      stagedHandshake = nil
      committedHandshake = nil
      install(nil)
    }

    // MARK: Loading

    /// The address of the page on screen. `web.url` names the next page as soon as a load is asked
    /// for. The history entry does so only when Back or Forward has left the page.
    var documentURL: URL? {
      tracker.isLeavingPage ? committedURL : web.backForwardList.currentItem?.url ?? web.url
    }

    /// Returns `false` if WebKit did not accept the request.
    func load(_ transition: ShellTransition) -> Bool {
      cancelRestore()
      var navigation: WKNavigation?
      // Loading the current URL again could be treated as a jump within the page, and would add a
      // second history entry. Reload always means the page on screen, also while another one loads.
      if let current = web.backForwardList.currentItem, documentURL == transition.url {
        // A new process has nothing to reload until a page is on screen, but it knows the history.
        navigation = hasPage || isProcessGone ? web.reload() : web.go(to: current)
      }
      isProcessGone = false
      return begin(navigation ?? web.load(URLRequest(url: transition.url)), for: transition)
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
      stepTask = Task { @MainActor [weak self] in
        repeat {
          try? await Task.sleep(nanoseconds: 1_000_000_000)
          guard !Task.isCancelled else { return }
        } while self?.web.isLoading == true
        // WebKit did not ask, so the page returns with one entry too many.
        self?.loadAddress(transition)
      }
    }

    private func loadAddress(_ transition: ShellTransition) {
      guard let runtime, runtime.isCurrent(transition) else { return }
      cancelRestore()
      if !begin(web.load(URLRequest(url: transition.url)), for: transition) {
        runtime.cancel(transition, on: self)
      }
    }

    private func begin(_ navigation: WKNavigation?, for transition: ShellTransition) -> Bool {
      guard let navigation, let token = navigationToken(navigation) else { return false }
      if let prev = requestedNavigation, prev !== navigation {
        retiredNavigations.add(prev)
      }
      requestedNavigation = navigation
      tracker.recordRequested(token: token, transition: transition)
      return true
    }

    /// Gives a new web view the history of the one that was released. WebKit then loads the last
    /// page and scrolls to its old position.
    func restore(_ transition: ShellTransition, from state: Any) {
      cancelRestore()
      tracker.recordRestoring(transition)
      restoredTransitionID = transition.id
      web.interactionState = state
      restoreTask = Task { @MainActor [weak self] in
        repeat {
          try? await Task.sleep(nanoseconds: 1_000_000_000)
          guard !Task.isCancelled, let self, self.tracker.restoring == transition else { return }
        } while self?.web.isLoading == true
        // WebKit did not accept the state, so only the address comes back.
        self?.restoreDidNotStart()
      }
    }

    private func restoreDidNotStart() {
      restoredTransitionID = nil
      restoreTask = nil
      guard let transition = tracker.takeRestoring(), let runtime else { return }
      if !load(transition) { runtime.cancel(transition, on: self) }
    }

    private func cancelRestore() {
      restoreTask?.cancel()
      restoreTask = nil
      restoredTransitionID = nil
      stepTask?.cancel()
      stepTask = nil
      steppingTo = nil
    }

    func stopLoading() {
      cancelRestore()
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
      restoreCommittedHandshake()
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

    /// Runs `completion` when the page has time to run a script. A page that hangs never does.
    func whenResponsive(_ completion: @escaping @MainActor @Sendable () -> Void) {
      web.evaluateJavaScript("1") { _, _ in completion() }
    }

    /// Returns the epoch of the document that is no longer on screen, if it changed.
    func documentDidChange(to epoch: String) -> String? {
      guard epoch != documentEpoch else { return nil }
      let previous = documentEpoch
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
    /// back within a document begins none and has no callback, so allow one after half a second.
    func goBack(gestureID: UInt64) {
      settleBack()
      committedURL = documentURL
      backGestureID = gestureID
      backNavigation = web.goBack()
      guard backNavigation != nil else {
        settleBack()
        return
      }
      backTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard !Task.isCancelled else { return }
        self?.settleBack()
      }
    }

    private func settleBack() {
      backTask?.cancel()
      backTask = nil
      backNavigation = nil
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
      if targetFrame.isMainFrame, action.navigationType == .backForward, let steppingTo,
        action.request.url == steppingTo
      {
        guard let transition = runtime.coordinator.provisionalTransition(for: destinationID)
        else { return .cancel }
        // The history stands at that page now.
        cancelRestore()
        Task { @MainActor [weak self] in self?.loadAddress(transition) }
        return .cancel
      }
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
        } else if backNavigation == nil {
          committedURL = nil
        }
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
          )
        } else {
          isSameDocument = false
        }
        tracker.recordAllowedMainFrameAction(
          url: action.request.url, kind: kind, isSameDocument: isSameDocument)
        isSendingForm = kind == .link
          && (action.request.httpMethod ?? "GET").uppercased() == "POST"
      }
      return .allow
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
      let cancelled = tracker.cancelStartedForDisallowedResponse()
      if let cancelled {
        if let prev = startedNavigation {
          retiredNavigations.add(prev)
          startedNavigation = nil
        }
        runtime.cancel(cancelled, on: self)
      }
      if cancelled != nil, case .cancel(let reason) = decision {
        runtime.refused(
          url, because: NavigationRefusal.Reason(reason, url: url), isUserTap: false, on: self)
      }
      return .cancel
    }

    // WebKit calls this only when a new document is loading, never for a jump within the page.
    // The response policy above waits for this process, so the script is in place by then.
    func webView(
      _ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!
    ) {
      guard let runtime, let navigation, !retiredNavigations.contains(navigation),
        let token = navigationToken(navigation)
      else { return }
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
      let result = tracker.commit(navigationToken(navigation))
      if result.isDuplicate { return }
      committedURL = web.url
      hasPage = true
      cancelDialog()
      runtime?.didCommit(result.transition, on: self)
      // A page that nobody asked for did not answer the restore, so its timer goes on.
      if result.transition != nil { cancelRestore() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      runtime?.didFinish(on: self)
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
      runtime?.contentProcessTerminated(on: self)
    }

    private func loadFailed(_ navigation: WKNavigation?, error: Error) {
      if let navigation, navigation === backNavigation { settleBack() }
      if let navigation {
        if navigation === startedNavigation { startedNavigation = nil }
        if navigation === requestedNavigation { requestedNavigation = nil }
        if retiredNavigations.contains(navigation) { return }
      }
      let isIgnorable = NavigationPolicy.isIgnorableNavigationError(error)
      let outcome = tracker.fail(navigationToken(navigation))
      if let transition = outcome.transition {
        if isIgnorable {
          runtime?.cancel(transition, on: self)
        } else {
          runtime?.fail(transition, on: self)
        }
      } else if !isIgnorable, outcome.isCommitted {
        runtime?.documentFailed(on: self)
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
