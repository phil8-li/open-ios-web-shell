#if os(iOS)
  import Foundation
  import UIKit
  import WebKit

  @MainActor
  public func makeWebShell(_ config: ShellConfig) -> UITabBarController {
    makeWebShell(config, options: ShellOptions())
  }

  /// Returns a `WebShellController`. Cast to it for deep links, drafts and explicit teardown.
  @MainActor
  public func makeWebShell(_ config: ShellConfig, options: ShellOptions) -> UITabBarController {
    WebShellController(config: config, options: options)
  }

  @MainActor
  public final class WebShellController: UITabBarController {
    private nonisolated let runtime: ShellRuntime

    init(config: ShellConfig, options: ShellOptions) {
      let runtime = ShellRuntime(config: config, options: options)
      self.runtime = runtime
      super.init(nibName: nil, bundle: nil)
      runtime.controller = self
      if let theme = options.themeProvider?.currentTheme() {
        overrideUserInterfaceStyle = theme.colorScheme.uiInterfaceStyle
        if let accentHex = theme.accentHex, let accent = UIColor(webshellHex: accentHex) {
          tabBar.tintColor = accent
        }
      }
      viewControllers = config.destinations.enumerated().map { index, tab in
        let page = WebPage(runtime: runtime, destination: tab)
        page.title = tab.title
        let nav = UINavigationController(rootViewController: page)
        nav.tabBarItem = UITabBarItem(
          title: tab.title,
          image: UIImage(systemName: "globe"),
          tag: index
        )
        return nav
      }
    }

    public required init?(coder: NSCoder) { fatalError("Use programmatic initialization") }

    deinit {
      // Swift 6 deinitializers are nonisolated. Capture only the Sendable, main-actor runtime.
      Task { @MainActor [runtime] in runtime.teardown() }
    }

    /// Selects the matching tab and opens a trusted URL there. Returns `false`, changing
    /// nothing, if the URL is untrusted, matches no destination or the host refuses it.
    @discardableResult
    public func openDeepLink(_ url: URL) -> Bool { runtime.openDeepLink(url) }

    /// Stops every load and timer and releases web views and observers. The shell stays blank
    /// afterwards. Calling it again does nothing.
    public func teardown() { runtime.teardown() }

    public var activeObserverCount: Int { runtime.activeObserverCount }
    public var activeViewCount: Int { runtime.activeViewCount }
    public var chromeTakeoverConfirmed: Bool { runtime.coordinator.chromeTakeoverConfirmed }

    /// Keeps a draft in memory across web process restarts. Returns `false` if the
    /// destination is unknown, the shell is torn down, or the text is over 64 KiB (UTF-8).
    @discardableResult
    public func saveDraft(_ text: String, for destinationID: String) -> Bool {
      runtime.coordinator.saveDraft(text, for: destinationID)
    }

    /// Host-identifiable draft save outcome reporting UTF-8 byte count, failure reason,
    /// eviction, and whether a previous draft was preserved on failure.
    @discardableResult
    public func saveDraftResult(_ text: String, for destinationID: String) -> ShellDraftSaveResult {
      runtime.coordinator.saveDraftResult(text, for: destinationID)
    }

    public func draft(for destinationID: String) -> String? {
      runtime.coordinator.drafts.draft(for: destinationID)
    }

    public func clearDraft(for destinationID: String) {
      runtime.coordinator.clearDraft(for: destinationID)
    }

    /// Reports whether a destination is healthy, in a recoverable WebContent process state,
    /// or in an unrecoverable memory state (e.g. teardown, unsaved edits lost, or draft limit).
    public func recoveryState(for destinationID: String) -> ShellRecoveryState {
      runtime.coordinator.recoveryState(for: destinationID)
    }

    public override func didReceiveMemoryWarning() {
      super.didReceiveMemoryWarning()
      runtime.evictCleanInactive(keeping: 1)
    }
  }

  /// Owns the coordinator, web views and observers, and carries out the coordinator's answers.
  @MainActor
  private final class ShellRuntime {
    let config: ShellConfig
    let options: ShellOptions
    let storage = WKWebsiteDataStore.nonPersistent()
    var coordinator: ShellCoordinator
    weak var controller: WebShellController?
    private var hosts: [String: WebViewHost] = [:]
    private let observers = ObserverBag()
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
      installObservers()
    }

    /// `nil` when the host supplied no bridge or an unusable handler name.
    var handlerName: String? {
      guard let name = options.bridgeProvider?.handlerName, !name.isEmpty else { return nil }
      return name
    }

    var activeObserverCount: Int { observers.count }
    var activeViewCount: Int { hosts.count }

    private var activeHost: WebViewHost? {
      hosts[coordinator.slotKey(for: coordinator.activeDestinationID)]
    }

    private func installObservers() {
      observers.addKeyboard(UIResponder.keyboardWillChangeFrameNotification) { [weak self] frame in
        self?.keyboardChanged(to: frame)
      }
      observers.addKeyboard(UIResponder.keyboardWillHideNotification) { [weak self] _ in
        self?.keyboardChanged(to: nil)
      }
      observers.add(UIResponder.keyboardWillShowNotification) { [weak self] in
        self?.keyboardWillShow()
      }
      observers.add(UIApplication.didBecomeActiveNotification) { [weak self] in
        self?.lifecycleChanged(to: .active)
      }
      observers.add(UIApplication.willResignActiveNotification) { [weak self] in
        self?.lifecycleChanged(to: .inactive)
      }
      observers.add(UIApplication.didEnterBackgroundNotification) { [weak self] in
        self?.lifecycleChanged(to: .background)
      }
      observers.add(UIApplication.willEnterForegroundNotification) { [weak self] in
        self?.lifecycleChanged(to: .inactive)
      }
      coordinator.setActiveObserverCount(observers.count)
    }

    func teardown() {
      guard !coordinator.isTornDown else { return }
      observers.removeAll()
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
      observers.observeCanGoBack(of: created.web, key: key) { [weak created] in
        created?.page?.updateBackButton()
      }
      coordinator.noteViewCreated(for: destinationID)
      coordinator.setActiveObserverCount(observers.count)
      return created
    }

    func evictCleanInactive(keeping limit: Int) {
      for id in coordinator.evictCleanInactive(keeping: limit) {
        let key = coordinator.slotKey(for: id)
        observers.stopObservingCanGoBack(key: key)
        hosts.removeValue(forKey: key)?.teardown()
      }
      coordinator.setActiveObserverCount(observers.count)
    }

    private func stopLoading(_ destinationID: String) {
      hosts[coordinator.slotKey(for: destinationID)]?.stopLoading()
    }

    // MARK: Tabs

    func pageWillAppear(_ page: WebPage) {
      guard !coordinator.isTornDown else { return }
      noteActiveURL()
      let id = page.destination.id
      guard let selection = coordinator.selectDestination(id) else { return }
      page.attach(host(for: id))
      carryOut(selection)
      page.updateBackButton()
      if let limit = options.maxActiveWebViews { evictCleanInactive(keeping: limit) }
    }

    private func carryOut(_ selection: ShellSelection) {
      for id in selection.interrupted { stopLoading(id) }
      let id = selection.destinationID
      let host = self.host(for: id)
      switch selection.action {
      case .stay:
        host.page?.showRetry()
      case .show:
        host.page?.showWeb()
      case .load(let url, let kind):
        load(url, kind: kind, for: id)
      case .postNavigate(let request):
        guard let payload = coordinator.navigatePayload(for: request) else { return }
        host.page?.showWeb()
        host.dispatch(payload)
        host.scheduleAckTimeout(for: request, nanoseconds: options.ackTimeoutNanoseconds)
      }
    }

    private func showActiveTab() {
      let id = coordinator.activeDestinationID
      guard let controller, let index = config.destinations.firstIndex(where: { $0.id == id }),
        controller.selectedIndex != index
      else { return }
      controller.selectedIndex = index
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
        host.page?.showWeb()
        host.web.load(URLRequest(url: url))
      }
      // The load has begun, so the page appearing now does not begin another.
      showActiveTab()
      return true
    }

    func goBack(from page: WebPage) {
      guard page.destination.id == coordinator.activeDestinationID, let host = activeHost,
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
      host.page?.showWeb()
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
      host.page?.showWeb()
      if let url = coordinator.lastCommittedURL(for: id) {
        options.navigationProvider?.didCommitNavigation(
          NavigationContext(destinationID: id, url: url, isMainFrame: true))
      }
      // Going back in a shared web view can return to a page that belongs to another tab.
      if id != transition?.destinationID { showActiveTab() }
      host.page?.updateBackButton()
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
      host.page?.showRetry()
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
        host.page?.showRetry()
      }
      host.page?.updateBackButton()
    }

    func fail(_ transition: ShellTransition, on host: WebViewHost) {
      guard coordinator.fail(transitionID: transition.id, epoch: transition.epoch) == .applied
      else { return }
      host.loseDocument()
      host.page?.showRetry()
    }

    func documentFailed(on host: WebViewHost) {
      guard coordinator.provisionalTransition(for: host.destinationID) == nil else { return }
      coordinator.invalidateDocument(for: host.destinationID)
      host.loseDocument()
      host.page?.showRetry()
    }

    func contentProcessTerminated(on host: WebViewHost) {
      let id = host.destinationID
      coordinator.noteCurrentURL(host.web.url, for: id)
      coordinator.handleWebContentProcessTerminated(for: id)
      host.loseDocument()
      host.page?.showRetry()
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
        guard host.page?.viewIfLoaded?.window != nil else { return }
        options.hapticProvider?.requestHaptic(style, destinationID: id)
        return
      case .sheet(let sheetID, let detents, _):
        guard host.page?.viewIfLoaded?.window != nil else { return }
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
      guard let page = host.page, let view = page.viewIfLoaded, let window = view.window
      else { return }
      var overlap = 0.0
      if let keyboardFrame {
        let local = host.web.convert(keyboardFrame, from: window.screen.coordinateSpace)
        overlap = ShellRect(host.web.bounds).keyboardOverlap(ShellRect(local))
      }
      let inset = view.safeAreaInsets
      let viewport = ShellViewport(
        width: Double(view.bounds.width), height: Double(view.bounds.height),
        safeArea: BridgeInsets(
          top: Double(inset.top), right: Double(inset.right),
          bottom: Double(inset.bottom), left: Double(inset.left)),
        keyboard: overlap)
      if let payload = coordinator.viewportPayload(for: page.destination.id, viewport: viewport) {
        host.dispatch(payload)
      }
      if let payload = coordinator.insetsPayload(for: page.destination.id, bottom: overlap) {
        host.dispatch(payload)
      }
    }

    /// Confirms the takeover only while the native tab bar and Back button are on screen.
    func updateChrome(on host: WebViewHost) {
      guard let controller, let page = host.page, page.viewIfLoaded?.window != nil else { return }
      let isShown = !controller.tabBar.isHidden
        && page.navigationController?.isNavigationBarHidden == false
      let payload = coordinator.chromePayload(
        for: page.destination.id, status: isShown ? .confirmed : .released)
      if let payload { host.dispatch(payload) }
    }

    // MARK: Device events

    func pageDidLayout(_ page: WebPage) {
      guard let host = activeHost, host.page === page else { return }
      publishGeometry(on: host)
      updateChrome(on: host)
    }

    /// A hardware keyboard may cover nothing, so this is separate from the overlap.
    private func keyboardWillShow() {
      guard activeHost?.page?.viewIfLoaded?.window != nil else { return }
      coordinator.setEditing(true, for: coordinator.activeDestinationID)
    }

    private func keyboardChanged(to frame: CGRect?) {
      keyboardFrame = frame
      if frame == nil { coordinator.setEditing(false, for: coordinator.activeDestinationID) }
      if let host = activeHost { publishGeometry(on: host) }
    }

    private func lifecycleChanged(to state: ShellLifecycleState) {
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

  /// Every observer the shell installs, so one call removes them all.
  @MainActor
  private final class ObserverBag {
    private var tokens: [any NSObjectProtocol] = []
    private var backObservations: [String: NSKeyValueObservation] = [:]

    var count: Int { tokens.count + backObservations.count }

    func add(_ name: Notification.Name, handler: @escaping @MainActor @Sendable () -> Void) {
      let token = NotificationCenter.default.addObserver(
        forName: name, object: nil, queue: .main
      ) { _ in
        MainActor.assumeIsolated { handler() }
      }
      tokens.append(token)
    }

    func addKeyboard(
      _ name: Notification.Name, handler: @escaping @MainActor @Sendable (CGRect?) -> Void
    ) {
      // Read the main-actor constant here. The notification itself is not Sendable, so only
      // the frame crosses into the isolated closure.
      let frameKey = UIResponder.keyboardFrameEndUserInfoKey
      let token = NotificationCenter.default.addObserver(
        forName: name, object: nil, queue: .main
      ) { notification in
        let frame = (notification.userInfo?[frameKey] as? NSValue)?.cgRectValue
        MainActor.assumeIsolated { handler(frame) }
      }
      tokens.append(token)
    }

    /// WebKit changes `canGoBack` on the main thread.
    func observeCanGoBack(
      of web: WKWebView, key: String, handler: @escaping @MainActor @Sendable () -> Void
    ) {
      backObservations[key] = web.observe(\.canGoBack, options: [.new]) { _, _ in
        MainActor.assumeIsolated { handler() }
      }
    }

    func stopObservingCanGoBack(key: String) {
      backObservations.removeValue(forKey: key)?.invalidate()
    }

    func removeAll() {
      for token in tokens { NotificationCenter.default.removeObserver(token) }
      tokens.removeAll()
      for observation in backObservations.values { observation.invalidate() }
      backObservations.removeAll()
    }
  }

  @MainActor
  private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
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

  /// Answers a JavaScript dialog exactly once, even if UIKit drops the alert unanswered.
  /// WebKit raises an exception if a dialog's completion handler is never called.
  private final class DialogGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
      self.continuation = continuation
    }

    func finish(_ answer: Bool) {
      lock.lock()
      let pending = continuation
      continuation = nil
      lock.unlock()
      pending?.resume(returning: answer)
    }

    deinit { finish(false) }
  }

  /// One web view and its WebKit callbacks. It reports what happened; the runtime decides.
  @MainActor
  private final class WebViewHost: NSObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    weak var page: WebPage?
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
    private weak var dialogGate: DialogGate?
    private weak var dialog: UIAlertController?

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
      if let hex = runtime.options.themeProvider?.currentTheme().backgroundHex,
        let color = UIColor(webshellHex: hex)
      {
        web.backgroundColor = color
        web.scrollView.backgroundColor = color
        web.underPageBackgroundColor = color
      }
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
      page = nil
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
      page?.updateBackButton()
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
      guard let runtime, let page, frame.isMainFrame, let url = frame.request.url,
        runtime.config.permits(url), runtime.coordinator.canCauseVisibleEffects(destinationID),
        page.viewIfLoaded?.window != nil, page.presentedViewController == nil, dialogGate == nil
      else { return false }
      let alert = UIAlertController(
        title: url.host(), message: String(message.prefix(2000)), preferredStyle: .alert)
      return await withCheckedContinuation { continuation in
        let gate = DialogGate(continuation)
        if offersCancel {
          alert.addAction(
            UIAlertAction(title: "Cancel", style: .cancel) { _ in gate.finish(false) })
        }
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in gate.finish(true) })
        dialogGate = gate
        dialog = alert
        page.present(alert, animated: true)
      }
    }

    private func cancelDialog() {
      dialogGate?.finish(false)
      dialogGate = nil
      dialog?.dismiss(animated: false)
      dialog = nil
    }
  }

  @MainActor
  private final class WebPage: UIViewController {
    let destination: Destination
    private let runtime: ShellRuntime
    private weak var host: WebViewHost?
    private let retry = UIButton(type: .system)

    init(runtime: ShellRuntime, destination: Destination) {
      self.runtime = runtime
      self.destination = destination
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use programmatic initialization") }

    override func viewDidLoad() {
      super.viewDidLoad()
      applyTheme()
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        title: "Back", style: .plain, target: self, action: #selector(back))
      navigationItem.leftBarButtonItem?.isEnabled = false

      retry.setTitle("Page unavailable. Retry", for: .normal)
      retry.addTarget(self, action: #selector(retryLoad), for: .touchUpInside)
      retry.translatesAutoresizingMaskIntoConstraints = false
      retry.isHidden = true
      view.addSubview(retry)
      let area = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        retry.centerXAnchor.constraint(equalTo: area.centerXAnchor),
        retry.centerYAnchor.constraint(equalTo: area.centerYAnchor),
        retry.leadingAnchor.constraint(greaterThanOrEqualTo: area.leadingAnchor, constant: 16),
        retry.trailingAnchor.constraint(lessThanOrEqualTo: area.trailingAnchor, constant: -16),
      ])
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      // An interactive transition can still be cancelled. Moving a shared web view early would
      // drop its keyboard focus and select a tab the user never reached.
      guard let transition = transitionCoordinator, transition.isInteractive else {
        runtime.pageWillAppear(self)
        return
      }
      transition.animate(alongsideTransition: nil) { [weak self] context in
        guard let self, !context.isCancelled else { return }
        self.runtime.pageWillAppear(self)
      }
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      runtime.pageDidLayout(self)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      runtime.pageDidLayout(self)
    }

    private func applyTheme() {
      view.backgroundColor = .systemBackground
      guard let theme = runtime.options.themeProvider?.currentTheme() else { return }
      overrideUserInterfaceStyle = theme.colorScheme.uiInterfaceStyle
      if let bgHex = theme.backgroundHex, let bg = UIColor(webshellHex: bgHex) {
        view.backgroundColor = bg
      }
      if let accentHex = theme.accentHex, let accent = UIColor(webshellHex: accentHex) {
        view.tintColor = accent
        retry.tintColor = accent
      }
    }

    /// Takes over the web view. UIKit removes the previous page's constraints as it moves.
    func attach(_ host: WebViewHost) {
      self.host = host
      host.page = self
      let web = host.web
      guard web.superview !== view else { return }
      web.translatesAutoresizingMaskIntoConstraints = false
      view.insertSubview(web, belowSubview: retry)
      let area = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        web.topAnchor.constraint(equalTo: area.topAnchor),
        web.bottomAnchor.constraint(equalTo: area.bottomAnchor),
        web.leadingAnchor.constraint(equalTo: area.leadingAnchor),
        web.trailingAnchor.constraint(equalTo: area.trailingAnchor),
      ])
    }

    func showWeb() {
      retry.isHidden = true
      host?.web.isHidden = false
    }

    func showRetry() {
      host?.web.isHidden = true
      retry.isHidden = false
      updateBackButton()
    }

    func updateBackButton() {
      navigationItem.leftBarButtonItem?.isEnabled = host?.web.canGoBack ?? false
    }

    @objc private func back() { runtime.goBack(from: self) }

    @objc private func retryLoad() { runtime.recover(destination.id) }
  }

  private extension ShellRect {
    init(_ rect: CGRect) {
      self.init(
        x: Double(rect.origin.x), y: Double(rect.origin.y),
        width: Double(rect.width), height: Double(rect.height))
    }
  }

  private extension ShellTheme.ColorScheme {
    var uiInterfaceStyle: UIUserInterfaceStyle {
      switch self {
      case .system: return .unspecified
      case .light: return .light
      case .dark: return .dark
      }
    }
  }

  private extension UIColor {
    convenience init?(webshellHex raw: String) {
      var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if hex.hasPrefix("#") { hex.removeFirst() }
      guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
        return nil
      }
      if hex.count == 6 {
        let r = CGFloat((value & 0xFF0000) >> 16) / 255.0
        let g = CGFloat((value & 0x00FF00) >> 8) / 255.0
        let b = CGFloat(value & 0x0000FF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: 1.0)
      } else {
        let r = CGFloat((value & 0xFF000000) >> 24) / 255.0
        let g = CGFloat((value & 0x00FF0000) >> 16) / 255.0
        let b = CGFloat((value & 0x0000FF00) >> 8) / 255.0
        let a = CGFloat(value & 0x000000FF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: a)
      }
    }
  }
#endif
