#if canImport(WebKit)
  import Foundation
  import WebKit

  @MainActor
  final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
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
      if let handlerName { settings.userContentController.add(proxy, name: handlerName) }
      web = WKWebView(frame: .zero, configuration: settings)
      super.init()
      proxy.target = self
      web.navigationDelegate = self
      web.uiDelegate = self
      web.allowsBackForwardNavigationGestures = true
      runtime.stage?.style(web)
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
      if let handlerName {
        web.configuration.userContentController.removeScriptMessageHandler(forName: handlerName)
      }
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
      guard let handshake, let handlerName else { return }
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

    /// Returns `false` if WebKit did not accept the request.
    func load(_ transition: ShellTransition) -> Bool {
      var navigation: WKNavigation?
      // Loading the current URL again could be treated as a jump within the page.
      if web.url == transition.url, web.backForwardList.currentItem != nil {
        navigation = web.reload()
      }
      navigation = navigation ?? web.load(URLRequest(url: transition.url))
      guard let navigation, let token = navigationToken(navigation) else { return false }
      if let prev = requestedNavigation, prev !== navigation {
        retiredNavigations.add(prev)
      }
      requestedNavigation = navigation
      tracker.recordRequested(token: token, transition: transition)
      return true
    }

    func stopLoading() {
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

    func dispatch(_ payload: [String: Any]) {
      guard let safeJSON = BridgeProtocol.jsonString(for: payload) else { return }
      let script =
        "window.dispatchEvent(new CustomEvent('webshell:message', { detail: \(safeJSON) }));"
      web.evaluateJavaScript(script, completionHandler: nil)
    }

    func receive(_ message: WKScriptMessage) {
      runtime?.receive(message, on: self)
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
        self.runtime?.ackTimedOut(request)
      }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      guard let runtime else { return .cancel }
      guard let targetFrame = action.targetFrame else {
        // A link that wants a new window. Cancelling means createWebViewWith is not called too.
        runtime.openPopup(action.request, from: self)
        return .cancel
      }
      let decision = NavigationPolicy.action(
        url: action.request.url,
        targetFrameIsNil: false,
        isMainFrame: targetFrame.isMainFrame,
        destinationID: destinationID,
        config: runtime.config,
        provider: runtime.options.navigationProvider
      )
      guard decision.isAllowed else {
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
        return .cancel
      }
      if targetFrame.isMainFrame {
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
      }
      return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async
      -> WKNavigationResponsePolicy
    {
      guard let runtime else { return .cancel }
      let statusCode = (response.response as? HTTPURLResponse)?.statusCode
      let decision = NavigationPolicy.response(
        url: response.response.url,
        statusCode: statusCode,
        canShowMIME: response.canShowMIMEType,
        isMainFrame: response.isForMainFrame,
        config: runtime.config
      )
      guard response.isForMainFrame else { return decision.isAllowed ? .allow : .cancel }
      if decision.isAllowed {
        if let started = tracker.started { runtime.markReady(started.transition) }
        return .allow
      }
      // Keeps the current page and anything typed into it. A tab without one shows Retry.
      // Clear and retire the active load once so WebKit's subsequent error-102 callback does
      // not double-cancel and inflate metrics.rejectedStaleCallbacks.
      if let cancelled = tracker.cancelStartedForDisallowedResponse() {
        if let prev = startedNavigation {
          retiredNavigations.add(prev)
          startedNavigation = nil
        }
        runtime.cancel(cancelled, on: self)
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
      cancelDialog()
      runtime?.didCommit(result.transition, on: self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      runtime?.updateBackButton(of: self)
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
      runtime?.openPopup(navigationAction.request, from: self)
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
