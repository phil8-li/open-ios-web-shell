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
    /// What brings a released tab back: WebKit's own record of its pages and scroll positions.
    /// It stays in memory, because it contains addresses and has no stable format.
    private struct TabSnapshot {
      static let maximumBytes = 524_288
      let state: Any
      let url: URL
      let notes: [String]
    }

    private static let maximumAutomaticRecoveries = 3
    private static let automaticRecoveryWindow: UInt64 = 60_000_000_000
    private static let busyPageLimit: UInt64 = 10_000_000_000

    let config: ShellConfig
    let options: ShellOptions
    let storage: WKWebsiteDataStore
    var coordinator: ShellCoordinator
    weak var stage: (any ShellStage)?
    private var hosts: [String: WebViewHost] = [:]
    private var center: RequestCenter!
    /// `true` while the request center handles a message that arrived just now.
    private var isReceivingRequest = false
    private var snapshots: [String: TabSnapshot] = [:]
    /// A provider can repeat a name after WebKit lost its session. Keep recent names across losses.
    private var recentEpochs: [String] = []
    private static let maximumRecentEpochs = 64
    /// Start times of recoveries without a tap, for each tab.
    private var automaticRecoveries: [String: [UInt64]] = [:]
    private var backObservations: [String: NSKeyValueObservation] = [:]
    /// Observers that the stage installed. It removes them itself.
    var stageObserverCount = 0 {
      didSet { coordinator.setActiveObserverCount(activeObserverCount) }
    }
    /// Recovery that backgrounding interrupted, to restart when the app is active again.
    private var recoveryToResume: String?
    /// Tab whose process ended while the app was not active, to recover without a tap.
    private var lossToRecover: String?
    /// Last reported keyboard frame in screen coordinates. Kept here because the keyboard can
    /// close while its tab is hidden.
    private var keyboardFrame: CGRect?

    init(config: ShellConfig, options: ShellOptions) {
      self.config = config
      self.options = options
      storage = options.websiteDataStore?() ?? .nonPersistent()
      let extra = RequestCenter.capabilities(
        provider: options.requestProvider, drafts: options.drafts)
      var capabilities = options.enabledCapabilities
      if options.bridgeProvider != nil {
        capabilities += extra.filter { !capabilities.contains($0) }
      }
      coordinator = ShellCoordinator(
        config: config,
        mode: options.sharedWebView ? .sharedWebView : .perTab,
        supportedVersions: options.bridgeProvider?.supportedVersions
          ?? BridgeProtocol.supportedVersions,
        capabilities: capabilities,
        drafts: ShellDraftStore(maxEntryBytes: options.drafts?.limits.entryBytes ?? 65_536)
      )
      center = RequestCenter(
        config: config, provider: options.requestProvider, drafts: options.drafts, host: self)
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
      snapshots.removeAll()
      recentEpochs.removeAll()
      recoveryToResume = nil
      lossToRecover = nil
      coordinator.teardown()
      center.teardown()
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
      adoptStoredDrafts()
      if !options.sharedWebView {
        // A hidden page can change its own address.
        for (id, host) in hosts { coordinator.noteShownURL(host.documentURL, for: id) }
      }
      for id in coordinator.evictCleanInactive(keeping: limit) {
        let key = coordinator.slotKey(for: id)
        backObservations.removeValue(forKey: key)?.invalidate()
        guard let host = hosts.removeValue(forKey: key) else { continue }
        if host.web.backForwardList.currentItem != nil {
          snapshots[id] = snapshot(of: host, url: coordinator.lastCommittedURL(for: id))
        }
        if let epoch = host.documentDidChange(to: "") { center.endDocument(epoch: epoch) }
        host.teardown()
      }
      coordinator.setActiveObserverCount(activeObserverCount)
    }

    private func snapshot(of host: WebViewHost, url: URL?) -> TabSnapshot? {
      guard let url, let state = host.web.interactionState else { return nil }
      if let data = state as? Data, data.count > TabSnapshot.maximumBytes { return nil }
      return TabSnapshot(state: state, url: url, notes: host.historyNotes)
    }

    /// Tells the request center when a document leaves the web view, so its open requests end. The page
    /// behind Retry is still there.
    private func documentChanged(on host: WebViewHost) {
      let epoch = coordinator.presentDocument(for: host.destinationID)?.session.epoch ?? ""
      if let previous = host.documentDidChange(to: epoch) { center.endDocument(epoch: previous) }
    }

    private func stopLoading(_ destinationID: String) {
      hosts[coordinator.slotKey(for: destinationID)]?.stopLoading()
    }

    // MARK: Tabs

    func tabWillAppear(_ id: String) {
      guard !coordinator.isTornDown else { return }
      noteActiveURL()
      let isNew = id != coordinator.activeDestinationID
      guard let selection = coordinator.selectDestination(id) else { return }
      let host = self.host(for: id)
      if isNew { host.noteUserRequest() }  // The tab can also appear again after a dialog.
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
        resumeIfNeeded(on: host)
      case .load(let url, let kind):
        load(url, kind: kind, for: id)
      case .postNavigate(let request):
        guard let payload = coordinator.navigatePayload(for: request) else { return }
        showWeb(on: host)
        host.dispatch(payload)
        host.scheduleAckTimeout(for: request, nanoseconds: options.ackTimeoutNanoseconds)
      }
    }

    /// The page was behind a Retry button and has its session again.
    private func resumeIfNeeded(on host: WebViewHost) {
      guard let epoch = coordinator.session(for: host.destinationID)?.epoch, !epoch.isEmpty,
        host.isBehindRetry
      else { return }
      documentResumed(on: host)
    }

    private func showActiveTab() {
      stage?.selectTab(coordinator.activeDestinationID)
    }

    /// The page may still be in the web view with text that it is about to save. So the shell goes on
    /// to take its drafts, and nothing else, until another page is there.
    private func hideBehindRetry(_ host: WebViewHost) {
      documentChanged(on: host)
      host.loseDocument()
      host.isBehindRetry = true
      showRetry(on: host)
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
      coordinator.noteShownURL(activeHost?.documentURL, for: coordinator.activeDestinationID)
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
      coordinator.noteShownURL(host.documentURL, for: id)
      let epoch = makeEpoch()
      tick()
      guard let link = coordinator.openDeepLink(url, epoch: epoch, currentURL: host.documentURL)
      else { return false }
      host.noteUserRequest()
      for interrupted in link.interrupted { stopLoading(interrupted) }
      host.cancelAck()
      if let transition = link.transition {
        start(transition, on: host)
      } else {
        if host.isLeavingPage { host.stay() }
        showWeb(on: host)
        resumeIfNeeded(on: host)
        // The page did not answer the last tab change and may still make it.
        if let request = coordinator.session(for: id)?.pendingNavigation,
          let payload = coordinator.navigatePayload(for: request)
        {
          host.dispatch(payload)
        }
        if !link.keepsPage { host.web.load(URLRequest(url: url)) }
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

    func openPopup(_ request: URLRequest, isUserTap: Bool, from host: WebViewHost) {
      let id = host.destinationID
      guard coordinator.canCauseVisibleEffects(id) else {
        // A page that nobody sees cannot ask the app for a window.
        coordinator.noteRefusedNavigation()
        return
      }
      let decision = NavigationPolicy.popup(
        url: request.url, config: config,
        allowSameOriginInPlace: options.allowSameOriginPopupsInPlace)
      switch decision {
      case .loadInPlace(let url):
        // Loading only the URL would silently drop a form's body.
        guard (request.httpMethod ?? "GET").uppercased() == "GET" else {
          return refused(url, because: .newWindow, isUserTap: isUserTap, on: host)
        }
        if NavigationPolicy.isSameDocumentNavigation(from: host.web.url, to: url) {
          host.web.load(URLRequest(url: url))
        } else {
          load(url, kind: .link, for: id)
        }
      case .externalToHost(let url):
        options.navigationProvider?.didRequestExternalURL(url, destinationID: id)
      case .cancel(.untrustedOrigin):
        // For example a `mailto:` link that asks for a new window.
        refused(
          request.url, because: NavigationRefusal.Reason(.untrustedOrigin, url: request.url),
          isUserTap: isUserTap, on: host)
      case .cancel:
        refused(request.url, because: .newWindow, isUserTap: isUserTap, on: host)
      }
    }

    /// Why this load may not start, or `nil`.
    func refusal(
      of action: WKNavigationAction, isMainFrame: Bool, on host: WebViewHost
    ) -> NavigationRefusal.Reason? {
      let url = action.request.url
      if isMainFrame, action.shouldPerformDownload { return .download }
      var decision = NavigationPolicy.action(
        url: url, targetFrameIsNil: false, isMainFrame: isMainFrame,
        destinationID: host.destinationID, config: config, provider: options.navigationProvider)
      if !isMainFrame, case .cancel(.untrustedOrigin) = decision, let url,
        NavigationPolicy.subframe(url: url, config: config).isAllowed
      {
        let context = NavigationContext(
          destinationID: host.destinationID, url: url, isMainFrame: false)
        let isPermitted = options.navigationProvider?.shouldAllowNavigation(context) ?? true
        decision = isPermitted ? .allow : .cancel(.providerDenied)
      }
      guard case .cancel(let reason) = decision else { return nil }
      return NavigationRefusal.Reason(reason, url: url)
    }

    func refused(
      _ url: URL?, because reason: NavigationRefusal.Reason, isUserTap: Bool, on host: WebViewHost
    ) {
      coordinator.noteRefusedNavigation()
      options.navigationProvider?.didRefuseNavigation(
        NavigationRefusal(
          url: url, destinationID: host.destinationID, reason: reason, isUserTap: isUserTap))
    }

    // MARK: Loads

    private func tick() {
      coordinator.setClock(nanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    /// Requests are keyed by epoch across all views, including a tab that is not on screen.
    private func makeEpoch() -> String {
      let proposed = options.bridgeProvider?.makeEpoch() ?? ""
      let inUse = proposed.isEmpty || recentEpochs.contains(proposed)
        || config.destinations.contains { coordinator.isEpochInUse(proposed, for: $0.id) }
        || hosts.values.contains { $0.documentsInHistory.contains(proposed) }
      let epoch = inUse ? UUID().uuidString : proposed
      recentEpochs.append(epoch)
      if recentEpochs.count > Self.maximumRecentEpochs { recentEpochs.removeFirst() }
      return epoch
    }

    private func load(_ url: URL, kind: ShellTransitionKind, for destinationID: String) {
      guard let transition = begin(url, kind: kind, for: destinationID) else { return }
      start(transition, on: host(for: destinationID))
    }

    func discardSnapshot(for destinationID: String) { snapshots[destinationID] = nil }

    /// The page took this load away when it reloaded itself.
    func openAgain(_ transition: ShellTransition) {
      let id = transition.destinationID
      guard !coordinator.isTornDown, id == coordinator.activeDestinationID,
        coordinator.provisionalTransition(for: id) == nil
      else { return }
      load(transition.url, kind: transition.kind, for: id)
    }

    private func begin(
      _ url: URL, kind: ShellTransitionKind, for destinationID: String
    ) -> ShellTransition? {
      let epoch = makeEpoch()
      tick()
      return coordinator.begin(destinationID: destinationID, url: url, kind: kind, epoch: epoch)
    }

    private func start(_ transition: ShellTransition, on host: WebViewHost) {
      host.cancelAck()
      if transition.destinationID == lossToRecover { lossToRecover = nil }
      showWeb(on: host)
      host.stage(coordinator.handshake(for: transition))
      // A tab change or process loss can interrupt restoration before WebKit takes the history.
      if transition.kind != .recovery { snapshots[transition.destinationID] = nil }
      if let snapshot = snapshots[transition.destinationID], snapshot.url == transition.url,
        host.web.backForwardList.currentItem == nil
      {
        host.restore(transition, from: snapshot.state, notes: snapshot.notes)
        return
      }
      if !host.load(transition) { cancel(transition, on: host) }
    }

    /// Recovers without a tap. Returns `false` if the tab failed too often in the last minute, or if
    /// nothing began. Only a load that began counts.
    private func recoverAutomatically(_ destinationID: String) -> Bool {
      let now = DispatchTime.now().uptimeNanoseconds
      let starts = automaticRecoveries[destinationID, default: []].filter {
        now - $0 <= Self.automaticRecoveryWindow
      }
      guard starts.count < Self.maximumAutomaticRecoveries else { return false }
      guard recover(destinationID) else { return false }
      automaticRecoveries[destinationID] = starts + [now]
      return true
    }

    @discardableResult
    func recover(_ destinationID: String) -> Bool {
      // A tap can race automatic recovery. Do not replace it with a second recovery.
      guard coordinator.provisionalTransition(for: destinationID)?.kind != .recovery else {
        return false
      }
      adoptStoredDrafts()
      let epoch = makeEpoch()
      tick()
      guard let transition = coordinator.beginRecovery(for: destinationID, epoch: epoch)
      else { return false }
      start(transition, on: host(for: destinationID))
      return true
    }

    func isCurrent(_ transition: ShellTransition) -> Bool {
      coordinator.provisionalTransition(for: transition.destinationID) == transition
    }

    /// WebKit started a main-frame load the shell did not ask for, such as a link or a swipe.
    func beginPageLoad(
      _ url: URL?, kind: ShellTransitionKind, on host: WebViewHost
    ) -> ShellTransition? {
      // A page can change its own address before the user leaves it.
      coordinator.noteShownURL(host.committedURL, for: host.destinationID)
      guard let url, let transition = begin(url, kind: kind, for: host.destinationID)
      else { return nil }
      snapshots[host.destinationID] = nil
      host.stage(coordinator.handshake(for: transition))
      return transition
    }

    func noteFormSent(_ transition: ShellTransition) {
      coordinator.noteFormSent(transitionID: transition.id, epoch: transition.epoch)
    }

    func markReady(_ transition: ShellTransition) {
      tick()
      _ = coordinator.markReady(transitionID: transition.id, epoch: transition.epoch)
    }

    func didCommit(_ transition: ShellTransition?, on host: WebViewHost) {
      tick()
      let previous = coordinator.presentDocument(for: host.destinationID)?.session.epoch ?? ""
      var outcome = ShellCallbackOutcome.stale
      var hasReported = false
      if let transition {
        // Only now the history says which entry is on screen.
        hasReported = coordinator.nameReturningDocument(
          for: host.destinationID, host.documentEpoch)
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
      host.isBehindRetry = false
      guard outcome == .applied else {
        replacedByUnknownDocument(on: host, isTrusted: outcome != .untrusted)
        return
      }

      let id = host.destinationID
      snapshots[id] = nil
      if let transition {
        host.noteEntries(of: transition.epoch, after: previous, isBack: transition.kind == .back)
        coordinator.noteHistory(host.documentsInHistory, for: id)
      }
      if let transition, transition.id == host.restoredTransitionID {
        coordinator.noteRestoredTab()
      }
      documentChanged(on: host)
      showWeb(on: host)
      if let url = coordinator.lastCommittedURL(for: id) {
        options.navigationProvider?.didCommitNavigation(
          NavigationContext(destinationID: id, url: url, isMainFrame: true))
        // The host may have torn the shell down in that callback.
        guard !coordinator.isTornDown else { return }
      }
      // Going back in a shared web view can return to a page that belongs to another tab.
      if id != transition?.destinationID { showActiveTab() }
      updateBackButton(of: host)
      if coordinator.session(for: id)?.epoch == transition?.epoch {
        waitForHandshake(on: host)
      } else {
        documentResumed(on: host)
      }
      if hasReported, isDoubtful(host) { host.lookLater() }
    }

    private func waitForHandshake(on host: WebViewHost) {
      guard handlerName != nil, let session = coordinator.session(for: host.destinationID),
        session.isActive, !session.didCompleteHandshake
      else { return }
      host.scheduleHandshakeTimeout(
        epoch: session.epoch, nanoseconds: options.handshakeTimeoutNanoseconds)
    }

    func didFinish(on host: WebViewHost) {
      updateBackButton(of: host)
      let id = host.destinationID
      guard coordinator.provisionalTransition(for: id) == nil else { return }
      coordinator.documentFinished(for: id)
      if let epoch = coordinator.session(for: id)?.epoch, !epoch.isEmpty {
        let isDoubtful = isDoubtful(host)
        noteHistory(of: epoch, on: host)
        if isDoubtful { repairScripts(on: host, epoch: epoch) }
      }
    }

    /// The current entry holds the document with this epoch.
    private func noteHistory(of epoch: String, on host: WebViewHost) {
      guard !host.isLeavingThroughHistory else { return }
      host.noteEntries(of: epoch, after: epoch, isBack: false)
      coordinator.noteHistory(host.documentsInHistory, for: host.destinationID)
    }

    /// The page on screen did not report under the name of its session, or its scripts can come from two
    /// loads.
    private func isDoubtful(_ host: WebViewHost) -> Bool {
      host.reportedEpoch != coordinator.session(for: host.destinationID)?.epoch
        || host.showsUnknownDocument
    }

    /// A page without the shell's scripts works like a web page, and the shell would never hear of
    /// text in it. Load its address again, once, unless that could delete text.
    private func repairScripts(on host: WebViewHost, epoch: String) {
      host.whenScriptsAreMissing(epoch: epoch) { [weak self, weak host] in
        guard let self, let host else { return }
        let id = host.destinationID
        guard self.coordinator.session(for: id)?.epoch == epoch,
          self.coordinator.provisionalTransition(for: id) == nil, !host.isLeavingPage
        else { return }
        self.coordinator.noteMissingScripts()
        let text = self.coordinator.textState(for: id)
        guard host.repairedEpoch != epoch, text == nil || text == .covered,
          let url = host.documentURL, let transition = self.begin(url, kind: .reload, for: id)
        else { return }
        host.repairedEpoch = transition.epoch
        self.coordinator.noteScriptRepair()
        self.start(transition, on: host)
      }
    }

    /// A report of the shell's own script, which page code cannot send. An edit in a frame counts
    /// from any frame: it only keeps the page in memory.
    func receiveReport(_ message: WKScriptMessage, on host: WebViewHost) {
      guard message.frameInfo.isMainFrame else {
        if DocumentScripts.isEditInFrame(message.body) {
          coordinator.frameEdited(for: host.destinationID)
        }
        return
      }
      guard frameInfo(of: message).isTrusted(by: config),
        let report = DocumentScripts.report(from: message.body)
      else { return }
      switch report {
      case .new(let epoch), .back(let epoch, _): host.reportedEpoch = epoch
      case .edited: break
      }
      let isResumed = coordinator.documentReported(
        report, for: host.destinationID, naming: host.documentEpoch)
      if isResumed { documentResumed(on: host) }
      // WebKit had dropped the page behind Back, so the entry holds a new one.
      if case .new(let epoch) = report, !host.showsUnknownDocument,
        epoch == coordinator.session(for: host.destinationID)?.epoch
      {
        noteHistory(of: epoch, on: host)
      }
      // Before the commit the page is not on screen yet, and `didCommit` does this.
      if case .back = report, coordinator.provisionalTransition(for: host.destinationID) == nil,
        isDoubtful(host)
      {
        host.lookLater()
      }
    }

    /// Back or Forward returned to a document that still knows its epoch and its last messages, so
    /// tell it what changed while it was away.
    private func documentResumed(on host: WebViewHost) {
      host.isBehindRetry = false
      host.cancelHandshake()
      documentChanged(on: host)
      if options.sharedWebView, host.shownID != coordinator.activeDestinationID { showActiveTab() }
      waitForHandshake(on: host)
      if let payload = coordinator.lifecyclePayload(for: host.destinationID) {
        host.dispatch(payload)
      }
      publishGeometry(on: host)
      updateChrome(on: host)
    }

    /// WebKit committed a load that was already replaced or cancelled. Its page must not use
    /// the previous page's session, so end that and load the tab again unless a load is running.
    private func replacedByUnknownDocument(on host: WebViewHost, isTrusted: Bool) {
      let id = host.destinationID
      let isLoading = coordinator.provisionalTransition(for: id) != nil
      host.noteUnknownDocument()
      coordinator.documentReplaced(for: id)
      documentChanged(on: host)
      guard !isLoading else { return }
      host.loseDocument()
      showRetry(on: host)
      if isTrusted, id == coordinator.activeDestinationID { recover(id) }
    }

    func cancel(_ transition: ShellTransition, on host: WebViewHost, noContent: Bool = false) {
      guard coordinator.cancel(transitionID: transition.id, epoch: transition.epoch) == .applied
      else { return }
      let id = transition.destinationID
      // Returning to an evicted tab is a recovery even without a prior failure.
      if noContent, transition.kind != .recovery, !coordinator.needsRecovery(id),
        !coordinator.isCleanlyEvicted(id)
      {
        // A shared deep link selected its target before the response. Keep the visible page's tab.
        let shown = coordinator.shownDestinationID(for: id)
        if options.sharedWebView, shown != id, id == coordinator.activeDestinationID {
          _ = coordinator.selectDestination(shown, source: .web)
          showActiveTab()
        }
      } else if id == coordinator.activeDestinationID, !coordinator.isDocumentCurrent(for: id) {
        coordinator.hideDocument(for: id)
        hideBehindRetry(host)
      }
      updateBackButton(of: host)
    }

    func fail(_ transition: ShellTransition, on host: WebViewHost) {
      guard coordinator.fail(transitionID: transition.id, epoch: transition.epoch) == .applied
      else { return }
      hideBehindRetry(host)
    }

    func documentFailed(on host: WebViewHost) {
      guard coordinator.provisionalTransition(for: host.destinationID) == nil else { return }
      coordinator.documentBroke(for: host.destinationID)
      hideBehindRetry(host)
    }

    func contentProcessTerminated(on host: WebViewHost) {
      let id = host.destinationID
      coordinator.noteShownURL(host.documentURL, for: id)
      let knownLosses = coordinator.tabsWithLostText(for: id)
      coordinator.handleWebContentProcessTerminated(for: id)
      host.isBehindRetry = false
      documentChanged(on: host)
      host.loseDocument()
      reportLoss(on: host, except: knownLosses)
      // The host may have torn the shell down, or opened another page, in that callback.
      guard !coordinator.isTornDown, coordinator.needsRecovery(id),
        coordinator.provisionalTransition(for: id) == nil
      else { return }
      if options.recoversAutomatically, id == coordinator.activeDestinationID {
        if coordinator.lifecycleState != .active {
          lossToRecover = id
        } else if recoverAutomatically(id) {
          return
        }
      }
      showRetry(on: host)
    }

    /// Tells the host while `recoveryState` still describes the loss. The next page clears it.
    private func reportLoss(on host: WebViewHost, except known: Set<String>) {
      guard let provider = options.navigationProvider else { return }
      let id = host.destinationID
      let lost = coordinator.tabsWithLostText(for: id).subtracting(known)
      let states = config.destinations.map(\.id).filter { $0 == id || lost.contains($0) }.map {
        // A process that ends again before a page is back takes no text with it.
        known.contains($0)
          ? recoveryState(for: $0).with(memoryState: .recoverableProcess, reason: .processTerminated)
          : recoveryState(for: $0)
      }
      for state in states where !coordinator.isTornDown { provider.didLosePage(state) }
    }

    // MARK: Bridge

    func handshakeTimedOut(on host: WebViewHost, epoch: String) {
      let id = host.destinationID
      guard coordinator.handleHandshakeTimeout(for: id, epoch: epoch) else { return }
      options.bridgeProvider?.didFallbackToWeb(destinationID: id, epoch: epoch)
    }

    func ackTimedOut(_ request: PendingNavigationRequest, on host: WebViewHost) {
      guard coordinator.shouldKeepPage(for: request) else {
        guard coordinator.handleNavigationAckTimeout(for: request),
          let url = lastURL(for: request.tab)
        else { return }
        load(url, kind: .tabSwitch, for: request.tab)
        return
      }
      // The page may hold unsaved text. Find out whether it is only busy, and then give it one more
      // timeout to answer.
      let wait = host.scheduleAck(nanoseconds: Self.busyPageLimit) { [weak self, weak host] in
        if let host { self?.giveUpNavigation(request, on: host) }
      }
      host.whenResponsive { [weak self, weak host] in
        guard let self, let host, host.isCurrentAck(wait) else { return }
        host.scheduleAck(nanoseconds: self.options.ackTimeoutNanoseconds) {
          [weak self, weak host] in
          if let host { self?.giveUpNavigation(request, on: host) }
        }
      }
    }

    /// Keeps the page that did not answer, and selects the tab it still shows.
    private func giveUpNavigation(_ request: PendingNavigationRequest, on host: WebViewHost) {
      guard let back = coordinator.giveUpNavigation(request) else { return }
      showActiveTab()
      if let payload = coordinator.navigatePayload(for: back) { host.dispatch(payload) }
      coordinator.noteRefusedNavigation()
      options.navigationProvider?.didRefuseNavigation(
        NavigationRefusal(
          url: lastURL(for: request.tab), destinationID: request.tab,
          reason: .unansweredTabChange, isUserTap: false))
    }

    private func lastURL(for destinationID: String) -> URL? {
      coordinator.lastCommittedURL(for: destinationID)
        ?? config.destination(id: destinationID).map { config.startURL(for: $0) }
    }

    private func frameInfo(of message: WKScriptMessage) -> BridgeFrameInfo {
      let origin = message.frameInfo.securityOrigin
      return BridgeFrameInfo(
        isMainFrame: message.frameInfo.isMainFrame,
        requestURL: message.frameInfo.request.url,
        securityOrigin: WebOrigin(scheme: origin.protocol, host: origin.host, port: origin.port)
      )
    }

    func receive(_ message: WKScriptMessage, on host: WebViewHost) {
      guard message.name == handlerName, let body = message.body as? [String: Any]
      else { return }
      accept(body, frame: frameInfo(of: message), on: host)
    }

    private func refuse(_ body: [String: Any], because reason: MessageRefusal, on host: WebViewHost)
    {
      let payload = coordinator.rejectedPayload(for: body, reason: reason, from: host.destinationID)
      if let payload { host.dispatchNotice(payload) }
    }

    private func accept(_ body: [String: Any], frame: BridgeFrameInfo, on host: WebViewHost) {
      guard let provider = options.bridgeProvider else { return }
      let id = host.destinationID
      if frame.isTrusted(by: config), BridgeProtocol.isTooLarge(body) {
        refuse(body, because: .tooLarge, on: host)
        return
      }
      let previousURL = host.web.url
      let previousID = coordinator.activeDestinationID
      let result = coordinator.receive(body, frame: frame, from: id)
      guard case .accepted(let delivery, let selection) = result else {
        if let reason = coordinator.refusal(of: body, result: result) {
          refuse(body, because: reason, on: host)
        }
        return
      }

      let validated: ValidatedBridgeMessage
      switch delivery {
      case .rejected:
        return
      case .haptic(let style, _):
        guard isOnScreen(host) else { return refuse(body, because: .hidden, on: host) }
        options.hapticProvider?.requestHaptic(style, destinationID: id)
        return
      case .sheet(let sheetID, let detents, _):
        guard isOnScreen(host) else { return refuse(body, because: .hidden, on: host) }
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
        // A page assumes that the app is active until it hears otherwise.
        if coordinator.lifecycleState != .active,
          let payload = coordinator.lifecyclePayload(for: host.destinationID)
        {
          host.dispatch(payload)
        }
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
      if frame == nil {
        // The keyboard may have belonged to a tab that the user just left.
        for tab in config.destinations where coordinator.isEditing(tab.id) {
          coordinator.setEditing(false, for: tab.id)
        }
      }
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
      // The user or a deep link may have loaded the tab while the app was away. A released tab that
      // was on its way back has nothing to recover, but it needs its page too.
      let isEmpty = !coordinator.isDocumentCurrent(for: active)
        && coordinator.provisionalTransition(for: active) == nil
      if isEmpty, recoveryToResume == active, let url = coordinator.recoveryURL(for: active) {
        adoptStoredDrafts()
        load(url, kind: .recovery, for: active)
      } else if isEmpty, lossToRecover == active {
        _ = recoverAutomatically(active)
      }
      recoveryToResume = nil
      lossToRecover = nil
      if let host = activeHost {
        publishGeometry(on: host)
        updateChrome(on: host)
      }
    }
  }

  // MARK: Requests and drafts

  extension ShellRuntime: RequestHost {
    func receiveRequest(
      _ message: WKScriptMessage, on host: WebViewHost,
      reply: @escaping @MainActor ([String: Any]) -> Void
    ) {
      let frame = frameInfo(of: message)
      guard frame.isTrusted(by: config) else {
        let error = ["code": ShellRequestError.Code.invalid.rawValue,
          "message": "Only the main frame of a trusted page can send requests."]
        return reply(["ok": false, "error": error])
      }
      host.requestFrame = frame
      isReceivingRequest = true
      defer { isReceivingRequest = false }
      center.receive(message.body, from: requestDocument(on: host), reply: reply)
    }

    private func requestDocument(on host: WebViewHost) -> RequestDocument? {
      guard let (session, id) = coordinator.presentDocument(for: host.destinationID),
        let frame = host.requestFrame
      else { return nil }
      // During a load the web view already names the next page.
      let isLoading = coordinator.provisionalTransition(for: id) != nil
      guard let url = (isLoading ? nil : host.web.url) ?? frame.requestURL else { return nil }
      return RequestDocument(
        epoch: session.epoch, url: url, destinationID: id, isShared: options.sharedWebView,
        isConnected: session.isActive && session.negotiatedVersion == .v2,
        isVisible: id == coordinator.activeDestinationID && coordinator.isDocumentCurrent(for: id),
        lifecycle: coordinator.lifecycleState)
    }

    func connect(epoch: String) -> RequestDocument? {
      guard !epoch.isEmpty, let host = hosts.values.first(where: { $0.documentEpoch == epoch }),
        let frame = host.requestFrame,
        let session = coordinator.presentDocument(for: host.destinationID)?.session,
        session.epoch == epoch, session.supportedVersions.contains(.v2)
      else { return nil }
      if !session.didCompleteHandshake {
        let handshake: [String: Any] = [
          "version": 2, "epoch": epoch, "type": "handshake", "supportedVersions": [2],
        ]
        if !host.isBehindRetry {
          accept(handshake, frame: frame, on: host)
        } else if case .message(let message)? = coordinator.connectHidden(
          handshake, epoch: epoch, frame: frame, for: host.destinationID)
        {
          options.bridgeProvider?.didReceiveValidatedMessage(message)
        }
      }
      guard let document = requestDocument(on: host), document.epoch == epoch, document.isConnected
      else { return nil }
      return document
    }

    func draftChanged(
      _ record: DraftRecord?, destinationID: String, key: String, coversPage: Bool, epoch: String?
    ) {
      if let epoch {
        if key.isEmpty { coordinator.adoptDraft(record?.text, for: destinationID) }
        // A save that waited for the storage to load says what was true when the page sent it. The
        // user may have typed since, so only the next save can cover the page.
        coordinator.pageDraftChanged(
          isRemoved: record == nil, for: destinationID,
          coversPage: coversPage && isReceivingRequest, epoch: epoch)
      } else if !key.isEmpty {
        if record == nil { coordinator.uncoverText(for: destinationID) }
      } else if let record {
        _ = coordinator.saveDraft(record.text, for: destinationID)
      } else {
        coordinator.clearDraft(for: destinationID)
      }
    }

    /// The storage may have loaded drafts since the last look.
    private func adoptStoredDrafts() {
      guard options.drafts != nil, !coordinator.isTornDown else { return }
      for destination in config.destinations {
        coordinator.adoptDraft(
          center.draft(destinationID: destination.id, key: "")?.text, for: destination.id)
      }
    }

    // MARK: For the host app

    var storedDrafts: [DraftRecord] { coordinator.isTornDown ? [] : center.records }

    func draft(for destinationID: String, key: String) -> DraftRecord? {
      coordinator.isTornDown ? nil : center.draft(destinationID: destinationID, key: key)
    }

    func saveDraft(_ text: String, for destinationID: String) -> ShellDraftSaveResult {
      guard !coordinator.isTornDown, config.acceptsDestination(destinationID) else {
        return coordinator.saveDraftResult(text, for: destinationID)
      }
      let result = center.saveFromHost(text, destinationID: destinationID, key: "")
      // The coordinator remembers the refusal for `recoveryState`.
      if result.failure == .oversize { coordinator.noteDraftRefused(for: destinationID) }
      return result
    }

    func clearDraft(for destinationID: String, key: String) {
      // A stored draft can name a tab that this version of the app no longer has.
      guard !coordinator.isTornDown else { return }
      center.removeFromHost(destinationID: destinationID, key: key)
    }

    func removeAllDrafts() async throws {
      for destination in config.destinations { coordinator.clearDraft(for: destination.id) }
      try await center.removeAll()
    }

    func recoveryState(for destinationID: String) -> ShellRecoveryState {
      adoptStoredDrafts()
      let state = coordinator.recoveryState(for: destinationID)
      // The coordinator knows the tab's own draft only. Pages usually save with a key.
      guard !state.hasInMemoryDraft, !coordinator.isTornDown,
        center.records.contains(where: { $0.destinationID == destinationID })
      else { return state }
      return state.with(hasInMemoryDraft: true)
    }

    /// Returns when no draft waits for the storage, or after `seconds`.
    func finishDraftWrites(seconds: Double) async { await center.drain(seconds: seconds) }
  }

  extension ShellRecoveryState {
    fileprivate func with(
      memoryState: ShellMemoryState? = nil, reason: ShellMemoryReason? = nil,
      hasInMemoryDraft: Bool? = nil
    ) -> ShellRecoveryState {
      ShellRecoveryState(
        destinationID: destinationID, memoryState: memoryState ?? self.memoryState,
        reason: reason ?? self.reason, canRecoverURL: canRecoverURL, recoveryURL: recoveryURL,
        hasInMemoryDraft: hasInMemoryDraft ?? self.hasInMemoryDraft)
    }
  }
#endif
