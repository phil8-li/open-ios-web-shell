#if canImport(WebKit)
  import Foundation
  import WebKit

  /// What the runtime needs from the user interface. UIKit implements it in `WebShell.swift`, and
  /// tests implement it without UIKit, so the same runtime runs on macOS against a real web view.
  @MainActor
  protocol ShellStage: AnyObject {
    func attach(_ web: WKWebView, to destinationID: String)
    func showWeb(_ destinationID: String)
    func showRetry(_ destinationID: String)
    func setCanGoBack(_ canGoBack: Bool, for destinationID: String)
    /// Brings a tab on screen. The stage then calls `tabWillAppear`.
    func selectTab(_ destinationID: String)
    func isOnScreen(_ destinationID: String) -> Bool
    /// The native tab bar and the Back button are visible.
    var showsNativeControls: Bool { get }
    /// `nil` while the tab is not on screen. `keyboard` is in screen coordinates.
    func viewport(for destinationID: String, web: WKWebView, keyboard: CGRect?) -> ShellViewport?
    /// Shows one dialog and returns the answer, `false` when it could not be shown.
    func ask(
      _ message: String, title: String?, offersCancel: Bool, for destinationID: String
    ) async -> Bool
    /// Closes the open dialog and answers it with `false`.
    func cancelQuestion()
    func style(_ web: WKWebView)
  }

  /// Owns the coordinator and the web views, and carries out the coordinator's answers.
  @MainActor
  final class ShellRuntime {
    let config: ShellConfig
    let options: ShellOptions
    let storage = WKWebsiteDataStore.nonPersistent()
    var coordinator: ShellCoordinator
    weak var stage: (any ShellStage)?
    private var hosts: [String: WebViewHost] = [:]
    private var backObservations: [String: NSKeyValueObservation] = [:]
    /// Observers that the stage installed. It removes them itself.
    var stageObserverCount = 0 {
      didSet { coordinator.setActiveObserverCount(activeObserverCount) }
    }
    /// Recovery that backgrounding interrupted, to restart when the app is active again.
    private var recoveryToResume: String?
    /// Last reported keyboard frame in screen coordinates. Kept here because the keyboard can
    /// close while its tab is hidden.
    private var keyboardFrame: CGRect?

    init(config: ShellConfig, options: ShellOptions) {
      self.config = config
      self.options = options
      coordinator = ShellCoordinator(
        config: config,
        mode: options.sharedWebView ? .sharedWebView : .perTab,
        supportedVersions: options.bridgeProvider?.supportedVersions
          ?? BridgeProtocol.supportedVersions,
        capabilities: options.enabledCapabilities
      )
    }

    /// `nil` when the host supplied no bridge or an unusable handler name.
    var handlerName: String? {
      guard let name = options.bridgeProvider?.handlerName, !name.isEmpty else { return nil }
      return name
    }

    var activeObserverCount: Int { stageObserverCount + backObservations.count }
    var activeViewCount: Int { hosts.count }

    private var activeHost: WebViewHost? {
      hosts[coordinator.slotKey(for: coordinator.activeDestinationID)]
    }

    func teardown() {
      guard !coordinator.isTornDown else { return }
      for observation in backObservations.values { observation.invalidate() }
      backObservations.removeAll()
      for host in hosts.values { host.teardown() }
      hosts.removeAll()
      recoveryToResume = nil
      coordinator.teardown()
    }

    // MARK: Web views

    private func host(for destinationID: String) -> WebViewHost {
      let key = coordinator.slotKey(for: destinationID)
      if let existing = hosts[key] { return existing }
      let created = WebViewHost(
        runtime: self,
        fixedDestinationID: options.sharedWebView ? nil : destinationID,
        handlerName: handlerName
      )
      hosts[key] = created
      // WebKit changes `canGoBack` on the main thread.
      backObservations[key] = created.web.observe(\.canGoBack, options: [.new]) {
        [weak self, weak created] _, _ in
        MainActor.assumeIsolated {
          if let created { self?.updateBackButton(of: created) }
        }
      }
      coordinator.noteViewCreated(for: destinationID)
      coordinator.setActiveObserverCount(activeObserverCount)
      return created
    }

    func evictCleanInactive(keeping limit: Int) {
      for id in coordinator.evictCleanInactive(keeping: limit) {
        let key = coordinator.slotKey(for: id)
        backObservations.removeValue(forKey: key)?.invalidate()
        hosts.removeValue(forKey: key)?.teardown()
      }
      coordinator.setActiveObserverCount(activeObserverCount)
    }

    private func stopLoading(_ destinationID: String) {
      hosts[coordinator.slotKey(for: destinationID)]?.stopLoading()
    }

    // MARK: Tabs

    func tabWillAppear(_ id: String) {
      guard !coordinator.isTornDown else { return }
      noteActiveURL()
      guard let selection = coordinator.selectDestination(id) else { return }
      let host = self.host(for: id)
      host.shownID = id
      stage?.attach(host.web, to: id)
      carryOut(selection)
      updateBackButton(of: host)
      if let limit = options.maxActiveWebViews { evictCleanInactive(keeping: limit) }
    }

    private func carryOut(_ selection: ShellSelection) {
      for id in selection.interrupted { stopLoading(id) }
      let id = selection.destinationID
      let host = self.host(for: id)
      switch selection.action {
      case .stay:
        showRetry(on: host)
      case .show:
        showWeb(on: host)
      case .load(let url, let kind):
        load(url, kind: kind, for: id)
      case .postNavigate(let request):
        guard let payload = coordinator.navigatePayload(for: request) else { return }
        showWeb(on: host)
        host.dispatch(payload)
        host.scheduleAckTimeout(for: request, nanoseconds: options.ackTimeoutNanoseconds)
      }
    }

    private func showActiveTab() {
      stage?.selectTab(coordinator.activeDestinationID)
    }

    private func showWeb(on host: WebViewHost) {
      if let id = host.shownID { stage?.showWeb(id) }
    }

    private func showRetry(on host: WebViewHost) {
      if let id = host.shownID { stage?.showRetry(id) }
    }

    func updateBackButton(of host: WebViewHost) {
      if let id = host.shownID { stage?.setCanGoBack(host.web.canGoBack, for: id) }
    }

    private func isOnScreen(_ host: WebViewHost) -> Bool {
      guard let id = host.shownID else { return false }
      return stage?.isOnScreen(id) ?? false
    }

    private func noteActiveURL() {
      coordinator.noteCurrentURL(activeHost?.web.url, for: coordinator.activeDestinationID)
    }

    func openDeepLink(_ url: URL) -> Bool {
      guard !coordinator.isTornDown,
        let destination = NavigationPolicy.deepLinkDestination(for: url, config: config)
      else { return false }
      let id = destination.id
      let decision = NavigationPolicy.action(
        url: url, targetFrameIsNil: false, isMainFrame: true, destinationID: id,
        config: config, provider: options.navigationProvider)
      guard decision.isAllowed else { return false }
      noteActiveURL()
      let host = self.host(for: id)
      let epoch = makeEpoch(for: id)
      tick()
      guard let link = coordinator.openDeepLink(url, epoch: epoch, currentURL: host.web.url)
      else { return false }
      for interrupted in link.interrupted { stopLoading(interrupted) }
      host.cancelAck()
      if let transition = link.transition {
        start(transition, on: host)
      } else {
        showWeb(on: host)
        host.web.load(URLRequest(url: url))
      }
      // The load has begun, so the page appearing now does not begin another.
      showActiveTab()
      return true
    }

    func goBack(from destinationID: String) {
      guard destinationID == coordinator.activeDestinationID, let host = activeHost,
        let gesture = coordinator.beginBackGesture(canGoBack: host.web.canGoBack),
        coordinator.commitBackGesture(id: gesture.id)
      else { return }
      host.goBack(gestureID: gesture.id)
    }

    /// WebKit did not start a load for this gesture, so allow the next one.
    func settleBack(_ gestureID: UInt64) { coordinator.settleBack(id: gestureID) }

    func openPopup(_ request: URLRequest, from host: WebViewHost) {
      let id = host.destinationID
      guard coordinator.canCauseVisibleEffects(id) else { return }
      let decision = NavigationPolicy.popup(
        url: request.url, config: config,
        allowSameOriginInPlace: options.allowSameOriginPopupsInPlace)
      switch decision {
      case .loadInPlace(let url):
        // Loading only the URL would silently drop a form's body.
        guard (request.httpMethod ?? "GET").uppercased() == "GET" else { return }
        if NavigationPolicy.isSameDocumentNavigation(from: host.web.url, to: url) {
          host.web.load(URLRequest(url: url))
        } else {
          load(url, kind: .link, for: id)
        }
      case .externalToHost(let url):
        options.navigationProvider?.didRequestExternalURL(url, destinationID: id)
      case .cancel:
        break
      }
    }

    // MARK: Loads

    private func tick() {
      coordinator.setClock(nanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    /// Uses the host's epoch unless it is empty or already in use for this web view.
    private func makeEpoch(for destinationID: String) -> String {
      let epoch = options.bridgeProvider?.makeEpoch() ?? ""
      if epoch.isEmpty || epoch == coordinator.session(for: destinationID)?.epoch
        || epoch == coordinator.provisionalTransition(for: destinationID)?.epoch
      {
        return UUID().uuidString
      }
      return epoch
    }

    private func load(_ url: URL, kind: ShellTransitionKind, for destinationID: String) {
      guard let transition = begin(url, kind: kind, for: destinationID) else { return }
      start(transition, on: host(for: destinationID))
    }

    private func begin(
      _ url: URL, kind: ShellTransitionKind, for destinationID: String
    ) -> ShellTransition? {
      let epoch = makeEpoch(for: destinationID)
      tick()
      return coordinator.begin(destinationID: destinationID, url: url, kind: kind, epoch: epoch)
    }

    private func start(_ transition: ShellTransition, on host: WebViewHost) {
      host.cancelAck()
      showWeb(on: host)
      host.stage(coordinator.handshake(for: transition))
      if !host.load(transition) { cancel(transition, on: host) }
    }

    func recover(_ destinationID: String) {
      let epoch = makeEpoch(for: destinationID)
      tick()
      guard let transition = coordinator.beginRecovery(for: destinationID, epoch: epoch)
      else { return }
      start(transition, on: host(for: destinationID))
    }

    func isCurrent(_ transition: ShellTransition) -> Bool {
      coordinator.provisionalTransition(for: transition.destinationID) == transition
    }

    /// WebKit started a main-frame load the shell did not ask for, such as a link or a swipe.
    func beginPageLoad(
      _ url: URL?, kind: ShellTransitionKind, on host: WebViewHost
    ) -> ShellTransition? {
      guard let url, let transition = begin(url, kind: kind, for: host.destinationID)
      else { return nil }
      host.stage(coordinator.handshake(for: transition))
      return transition
    }

    func markReady(_ transition: ShellTransition) {
      tick()
      _ = coordinator.markReady(transitionID: transition.id, epoch: transition.epoch)
    }

    func didCommit(_ transition: ShellTransition?, on host: WebViewHost) {
      tick()
      var outcome = ShellCallbackOutcome.stale
      if let transition {
        // Pages restored from memory commit without a response, so they are not ready yet.
        outcome = coordinator.commit(
          transitionID: transition.id, epoch: transition.epoch, url: host.web.url)
        if outcome == .notReady {
          markReady(transition)
          outcome = coordinator.commit(
            transitionID: transition.id, epoch: transition.epoch, url: host.web.url)
        }
      }
      host.cancelTimers()
      guard outcome == .applied else {
        replacedByUnknownDocument(on: host, isTrusted: outcome != .untrusted)
        return
      }

      let id = host.destinationID
      host.keepStagedHandshake()
      showWeb(on: host)
      if let url = coordinator.lastCommittedURL(for: id) {
        options.navigationProvider?.didCommitNavigation(
          NavigationContext(destinationID: id, url: url, isMainFrame: true))
      }
      // Going back in a shared web view can return to a page that belongs to another tab.
      if id != transition?.destinationID { showActiveTab() }
      updateBackButton(of: host)
      if handlerName != nil, let session = coordinator.session(for: id), session.isActive {
        host.scheduleHandshakeTimeout(
          epoch: session.epoch, nanoseconds: options.handshakeTimeoutNanoseconds)
      }
    }

    /// WebKit committed a load that was already replaced or cancelled. Its page must not use
    /// the previous page's session, so end that and load the tab again unless a load is running.
    private func replacedByUnknownDocument(on host: WebViewHost, isTrusted: Bool) {
      let id = host.destinationID
      let isLoading = coordinator.provisionalTransition(for: id) != nil
      coordinator.invalidateDocument(for: id)
      guard !isLoading else { return }
      host.loseDocument()
      showRetry(on: host)
      if isTrusted, id == coordinator.activeDestinationID { recover(id) }
    }

    func cancel(_ transition: ShellTransition, on host: WebViewHost) {
      guard coordinator.cancel(transitionID: transition.id, epoch: transition.epoch) == .applied
      else { return }
      host.restoreCommittedHandshake()
      // The previous page is still there. Only a tab left without its own page needs Retry.
      let id = transition.destinationID
      if id == coordinator.activeDestinationID, !coordinator.isDocumentCurrent(for: id) {
        coordinator.invalidateDocument(for: id)
        host.loseDocument()
        showRetry(on: host)
      }
      updateBackButton(of: host)
    }

    func fail(_ transition: ShellTransition, on host: WebViewHost) {
      guard coordinator.fail(transitionID: transition.id, epoch: transition.epoch) == .applied
      else { return }
      host.loseDocument()
      showRetry(on: host)
    }

    func documentFailed(on host: WebViewHost) {
      guard coordinator.provisionalTransition(for: host.destinationID) == nil else { return }
      coordinator.invalidateDocument(for: host.destinationID)
      host.loseDocument()
      showRetry(on: host)
    }

    func contentProcessTerminated(on host: WebViewHost) {
      let id = host.destinationID
      coordinator.noteCurrentURL(host.web.url, for: id)
      coordinator.handleWebContentProcessTerminated(for: id)
      host.loseDocument()
      showRetry(on: host)
    }

    // MARK: Bridge

    func handshakeTimedOut(on host: WebViewHost, epoch: String) {
      let id = host.destinationID
      guard coordinator.handleHandshakeTimeout(for: id, epoch: epoch) else { return }
      options.bridgeProvider?.didFallbackToWeb(destinationID: id, epoch: epoch)
    }

    func ackTimedOut(_ request: PendingNavigationRequest) {
      guard coordinator.handleNavigationAckTimeout(for: request),
        let destination = config.destination(id: request.tab)
      else { return }
      load(config.startURL(for: destination), kind: .tabSwitch, for: request.tab)
    }

    func receive(_ message: WKScriptMessage, on host: WebViewHost) {
      guard let provider = options.bridgeProvider, message.name == handlerName,
        let body = message.body as? [String: Any]
      else { return }
      let origin = message.frameInfo.securityOrigin
      let frame = BridgeFrameInfo(
        isMainFrame: message.frameInfo.isMainFrame,
        requestURL: message.frameInfo.request.url,
        securityOrigin: WebOrigin(scheme: origin.protocol, host: origin.host, port: origin.port)
      )
      let id = host.destinationID
      let previousURL = host.web.url
      let previousID = coordinator.activeDestinationID
      let result = coordinator.receive(body, frame: frame, from: id)
      guard case .accepted(let delivery, let selection) = result else { return }

      let validated: ValidatedBridgeMessage
      switch delivery {
      case .rejected:
        return
      case .haptic(let style, _):
        guard isOnScreen(host) else { return }
        options.hapticProvider?.requestHaptic(style, destinationID: id)
        return
      case .sheet(let sheetID, let detents, _):
        guard isOnScreen(host) else { return }
        options.sheetProvider?.requestSheet(id: sheetID, detents: detents, destinationID: id)
        return
      case .message(let message):
        validated = message
      }

      provider.didReceiveValidatedMessage(validated)
      // The host may have opened another page or torn the shell down in that callback.
      guard !coordinator.isTornDown else { return }
      switch validated {
      case .handshake:
        host.cancelHandshake()
        publishGeometry(on: host)
        updateChrome(on: host)
      case .navigate:
        if let selection, selection.destinationID == coordinator.activeDestinationID {
          if !options.sharedWebView { coordinator.noteCurrentURL(previousURL, for: previousID) }
          carryOut(selection)
          showActiveTab()
        }
      case .navigated(let tab, _):
        host.cancelAck()
        updateChrome(on: host)
        options.navigationProvider?.didAcknowledgeNavigation(
          destinationID: tab, epoch: coordinator.session(for: tab)?.epoch ?? "")
      case .menu, .action:
        break
      }
    }

    /// Sends the size, safe area and keyboard overlap if any of them changed.
    func publishGeometry(on host: WebViewHost) {
      guard let id = host.shownID,
        let viewport = stage?.viewport(for: id, web: host.web, keyboard: keyboardFrame)
      else { return }
      if let payload = coordinator.viewportPayload(for: id, viewport: viewport) {
        host.dispatch(payload)
      }
      if let payload = coordinator.insetsPayload(for: id, bottom: viewport.keyboard) {
        host.dispatch(payload)
      }
    }

    /// Confirms the takeover only while the native tab bar and Back button are on screen.
    func updateChrome(on host: WebViewHost) {
      guard let stage, let id = host.shownID, stage.isOnScreen(id) else { return }
      let payload = coordinator.chromePayload(
        for: id, status: stage.showsNativeControls ? .confirmed : .released)
      if let payload { host.dispatch(payload) }
    }

    // MARK: Device events

    func tabDidLayout(_ destinationID: String) {
      guard let host = activeHost, host.shownID == destinationID else { return }
      publishGeometry(on: host)
      updateChrome(on: host)
    }

    /// A hardware keyboard may cover nothing, so this is separate from the overlap.
    func keyboardWillShow() {
      guard let host = activeHost, isOnScreen(host) else { return }
      coordinator.setEditing(true, for: coordinator.activeDestinationID)
    }

    func keyboardChanged(to frame: CGRect?) {
      keyboardFrame = frame
      if frame == nil { coordinator.setEditing(false, for: coordinator.activeDestinationID) }
      if let host = activeHost { publishGeometry(on: host) }
    }

    func lifecycleChanged(to state: ShellLifecycleState) {
      guard state != coordinator.lifecycleState else { return }
      let active = coordinator.activeDestinationID
      for id in coordinator.setLifecycle(state) {
        stopLoading(id)
        if id == active { recoveryToResume = id }
      }
      for destination in config.destinations
      where !options.sharedWebView || destination.id == active {
        guard let host = hosts[coordinator.slotKey(for: destination.id)],
          let payload = coordinator.lifecyclePayload(for: destination.id)
        else { continue }
        host.dispatch(payload)
      }
      guard state == .active else { return }
      if let id = recoveryToResume {
        recoveryToResume = nil
        if id == active { recover(id) }
      }
      if let host = activeHost {
        publishGeometry(on: host)
        updateChrome(on: host)
      }
    }
  }
#endif
