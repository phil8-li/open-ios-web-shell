#if os(iOS)
  import Foundation
  import UIKit
  import WebKit

  @MainActor
  public func makeWebShell(_ config: ShellConfig) -> UITabBarController {
    makeWebShell(config, options: ShellOptions())
  }

  @MainActor
  public func makeWebShell(_ config: ShellConfig, options: ShellOptions) -> UITabBarController {
    let storage = WKWebsiteDataStore.nonPersistent()
    let hostCount = options.sharedWebView ? 1 : config.destinations.count
    let hosts = (0..<hostCount).map { _ in
      WebViewHost(config: config, storage: storage, options: options)
    }
    let shell = ShellController(hosts: hosts)
    if let theme = options.themeProvider?.currentTheme() {
      shell.overrideUserInterfaceStyle = theme.colorScheme.uiInterfaceStyle
      if let accentHex = theme.accentHex, let accent = UIColor(webshellHex: accentHex) {
        shell.tabBar.tintColor = accent
      }
    }
    shell.viewControllers = config.destinations.enumerated().map { index, tab in
      let host = hosts[options.sharedWebView ? 0 : index]
      let page = WebPage(
        config: config,
        destination: tab,
        host: host,
        options: options,
        isSharedWebView: options.sharedWebView
      )
      page.title = tab.title
      let nav = UINavigationController(rootViewController: page)
      nav.tabBarItem = UITabBarItem(
        title: tab.title,
        image: UIImage(systemName: "globe"),
        tag: index
      )
      return nav
    }
    return shell
  }

  /// The shell owns the hosts, not individual pages (one host can serve many pages).
  @MainActor
  private final class ShellController: UITabBarController {
    private nonisolated let hosts: [WebViewHost]

    init(hosts: [WebViewHost]) {
      self.hosts = hosts
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use programmatic initialization") }

    deinit {
      // Swift 6 deinitializers are nonisolated. Capture only Sendable, main-actor hosts.
      Task { @MainActor [hosts] in
        for host in hosts { host.teardown() }
      }
    }
  }

  private struct Viewport: Equatable {
    let size: CGSize
    let safeArea: BridgeInsets
    let keyboard: Double
  }

  @MainActor
  private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WebPage?

    override init() {
      super.init()
    }

    func userContentController(
      _ userContentController: WKUserContentController,
      didReceive message: WKScriptMessage
    ) {
      target?.userContentController(userContentController, didReceive: message)
    }
  }

  @MainActor
  private final class WebViewHost {
    let web: WKWebView
    let proxy: WeakScriptMessageProxy
    private var handlerName: String?
    var session: BridgeSession
    var lastViewport: Viewport?
    var keyboardHeight: Double = 0
    private(set) var handshakeGeneration = TimeoutGeneration()
    private(set) var ackGeneration = TimeoutGeneration()
    var lastCommittedURL: URL?
    var handshakeTask: Task<Void, Never>?
    var navigationAckTask: Task<Void, Never>?
    var activeTabID: String?
    var preparedNavigationURL: URL?

    init(config: ShellConfig, storage: WKWebsiteDataStore, options: ShellOptions) {
      let settings = WKWebViewConfiguration()
      settings.websiteDataStore = storage
      let proxy = WeakScriptMessageProxy()
      if let provider = options.bridgeProvider {
        self.session = BridgeSession(
          supportedVersions: provider.supportedVersions,
          capabilities: options.enabledCapabilities
        )
        let name = provider.handlerName
        handlerName = name
        settings.userContentController.add(proxy, name: name)
      } else {
        self.session = BridgeSession()
      }
      self.proxy = proxy
      self.web = WKWebView(frame: .zero, configuration: settings)
      _ = config
    }

    func cancelHandshake() {
      handshakeGeneration.advance()
      handshakeTask?.cancel()
      handshakeTask = nil
    }

    func cancelAck() {
      ackGeneration.advance()
      navigationAckTask?.cancel()
      navigationAckTask = nil
    }

    func cancelTimers() {
      cancelHandshake()
      cancelAck()
      lastViewport = nil
    }

    func teardown() {
      invalidateSession()
      proxy.target = nil
      web.navigationDelegate = nil
      if let handlerName {
        web.configuration.userContentController.removeScriptMessageHandler(forName: handlerName)
        self.handlerName = nil
      }
    }

    // Retry reuses the registered proxy; only teardown deregisters it.
    func invalidateSession() {
      cancelTimers()
      preparedNavigationURL = nil
      session.invalidate()
      web.configuration.userContentController.removeAllUserScripts()
    }

    func prepareForMainFrameNavigation(provider: (any BridgeProvider)?, targetURL: URL? = nil) {
      cancelTimers()
      preparedNavigationURL = targetURL
      guard let provider, let handlerName else {
        session.invalidate()
        return
      }
      let epoch = provider.makeEpoch()
      session.beginDocumentLoad(epoch: epoch)
      let scriptSource = BridgeProtocol.makeBootstrapScript(
        handshake: session.currentHandshake,
        handlerName: handlerName
      )
      let controller = web.configuration.userContentController
      controller.removeAllUserScripts()
      controller.addUserScript(
        WKUserScript(
          source: scriptSource,
          injectionTime: .atDocumentStart,
          forMainFrameOnly: true
        )
      )
    }

    func consumePreparedNavigation(for url: URL) -> Bool {
      guard let prepared = preparedNavigationURL else { return false }
      preparedNavigationURL = nil
      return prepared == url
    }
  }

  @MainActor
  private final class WebPage: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {
    let config: ShellConfig
    let destination: Destination
    let start: URL
    let host: WebViewHost
    let options: ShellOptions
    let isSharedWebView: Bool
    let retry = UIButton(type: .system)
    private var hasLoadedInitially = false

    var web: WKWebView { host.web }

    init(
      config: ShellConfig,
      destination: Destination,
      host: WebViewHost,
      options: ShellOptions,
      isSharedWebView: Bool
    ) {
      self.config = config
      self.destination = destination
      self.start = URL(string: destination.path, relativeTo: config.origin)!.absoluteURL
      self.host = host
      self.options = options
      self.isSharedWebView = isSharedWebView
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

      if options.bridgeProvider != nil {
        NotificationCenter.default.addObserver(
          self,
          selector: #selector(handleKeyboardNotification(_:)),
          name: UIResponder.keyboardWillChangeFrameNotification,
          object: nil
        )
        NotificationCenter.default.addObserver(
          self,
          selector: #selector(handleKeyboardNotification(_:)),
          name: UIResponder.keyboardWillHideNotification,
          object: nil
        )
      }

      if !isSharedWebView {
        attachWebView()
        loadStart()
      }
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      guard isSharedWebView else {
        updateBackButton()
        return
      }
      attachWebView()
      let previousTab = host.activeTabID
      host.activeTabID = destination.id
      if previousTab == nil {
        loadStart()
      } else if previousTab != destination.id {
        host.cancelAck()
        if options.bridgeProvider != nil,
          let request = host.session.beginNavigationRequest(to: destination.id, config: config),
          let payload = host.session.makeNavigatePayload(for: request)
        {
          retry.isHidden = true
          web.isHidden = false
          dispatchNativeEventToWeb(payload)
          scheduleNavigationAckTimeout(for: request)
        } else {
          host.session.cancelPendingNavigation()
          loadURL(start)
        }
      }
      updateBackButton()
    }

    private func applyTheme() {
      view.backgroundColor = .systemBackground
      guard let theme = options.themeProvider?.currentTheme() else { return }
      overrideUserInterfaceStyle = theme.colorScheme.uiInterfaceStyle
      if let bgHex = theme.backgroundHex, let bg = UIColor(webshellHex: bgHex) {
        view.backgroundColor = bg
      }
      if let accentHex = theme.accentHex, let accent = UIColor(webshellHex: accentHex) {
        view.tintColor = accent
        retry.tintColor = accent
      }
    }

    private func attachWebView() {
      web.navigationDelegate = self
      web.allowsBackForwardNavigationGestures = true
      host.proxy.target = self
      if web.superview !== view {
        web.removeFromSuperview()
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
    }

    private func updateBackButton() {
      navigationItem.leftBarButtonItem?.isEnabled = web.canGoBack
    }

    @objc private func back() {
      if web.canGoBack { web.goBack() }
    }

    private func loadStart() {
      hasLoadedInitially = true
      loadURL(start)
    }

    private func loadURL(_ url: URL) {
      retry.isHidden = true
      web.isHidden = false
      host.prepareForMainFrameNavigation(provider: options.bridgeProvider, targetURL: url)
      web.load(URLRequest(url: url))
    }

    @objc private func retryLoad() {
      retry.isHidden = true
      web.isHidden = false
      let target = NavigationPolicy.retryURL(
        currentURL: web.url,
        lastCommittedURL: host.lastCommittedURL,
        startURL: start,
        config: config
      )
      host.prepareForMainFrameNavigation(provider: options.bridgeProvider, targetURL: target)
      if hasLoadedInitially, let current = web.url, current == target, web.reload() != nil {
        return
      }
      hasLoadedInitially = true
      web.load(URLRequest(url: target))
    }

    private func failed() {
      host.invalidateSession()
      web.isHidden = true
      retry.isHidden = false
      updateBackButton()
    }

    private func scheduleHandshakeTimeout() {
      host.cancelHandshake()
      let generation = host.handshakeGeneration.value
      guard let provider = options.bridgeProvider else { return }
      let expectedEpoch = host.session.epoch
      guard !expectedEpoch.isEmpty, !host.session.didCompleteHandshake else { return }
      let timeoutSeconds = options.handshakeTimeout
      let nanos = UInt64(min(max(0, timeoutSeconds), 3600) * 1_000_000_000)
      host.handshakeTask = Task { @MainActor [weak self] in
        if nanos > 0 {
          try? await Task.sleep(nanoseconds: nanos)
        }
        guard !Task.isCancelled, let self,
          self.host.handshakeGeneration.value == generation,
          self.host.session.epoch == expectedEpoch else { return }
        if !self.host.session.didCompleteHandshake {
          self.host.session.handleHandshakeTimeout()
          provider.didFallbackToWeb(destinationID: self.destination.id, epoch: expectedEpoch)
        }
      }
    }

    private func scheduleNavigationAckTimeout(for request: PendingNavigationRequest) {
      host.cancelAck()
      let generation = host.ackGeneration.value
      let timeoutSeconds = options.handshakeTimeout
      let nanos = UInt64(min(max(0, timeoutSeconds), 3600) * 1_000_000_000)
      host.navigationAckTask = Task { @MainActor [weak self] in
        if nanos > 0 {
          try? await Task.sleep(nanoseconds: nanos)
        }
        guard !Task.isCancelled, let self, self.host.ackGeneration.value == generation else { return }
        guard !self.isSharedWebView || self.host.activeTabID == self.destination.id else { return }
        if self.host.session.handleNavigationAckTimeout(for: request) {
          self.loadURL(self.start)
        }
      }
    }

    private func dispatchNativeEventToWeb(_ payload: [String: Any]) {
      guard let safeJSON = BridgeProtocol.jsonString(for: payload) else { return }
      let script =
        "window.dispatchEvent(new CustomEvent('webshell:message', { detail: \(safeJSON) }));"
      web.evaluateJavaScript(script, completionHandler: nil)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      publishViewport()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      publishViewport()
    }

    private func publishViewport() {
      guard isViewLoaded, view.window != nil, host.proxy.target === self,
        host.session.negotiatedVersion == .v2 else { return }
      let inset = view.safeAreaInsets
      let metrics = Viewport(
        size: view.bounds.size,
        safeArea: BridgeInsets(
          top: Double(inset.top), right: Double(inset.right),
          bottom: Double(inset.bottom), left: Double(inset.left)),
        keyboard: host.keyboardHeight
      )
      guard host.lastViewport != metrics,
        let payload = host.session.makeViewportPayload(
          width: Double(metrics.size.width), height: Double(metrics.size.height),
          safeArea: metrics.safeArea, keyboard: metrics.keyboard)
      else { return }
      host.lastViewport = metrics
      dispatchNativeEventToWeb(payload)
    }

    @objc private func handleKeyboardNotification(_ notification: Notification) {
      guard isViewLoaded, view.window != nil, host.proxy.target === self else { return }
      if isSharedWebView, host.activeTabID != destination.id { return }
      guard options.bridgeProvider != nil else { return }
      let bottomInset: Double
      if notification.name == UIResponder.keyboardWillHideNotification {
        bottomInset = 0
      } else if let endFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey]
        as? NSValue)?.cgRectValue
      {
        guard let window = view.window else { return }
        let converted = view.convert(endFrame, from: window.screen.coordinateSpace)
        let intersection = view.bounds.intersection(converted)
        bottomInset = intersection.isNull ? 0 : Double(max(0, intersection.height))
      } else {
        return
      }
      host.keyboardHeight = bottomInset
      publishViewport()
      guard let payload = host.session.makeInsetsPayload(
        top: 0,
        right: 0,
        bottom: min(1000, bottomInset),
        left: 0
      ) else { return }
      dispatchNativeEventToWeb(payload)
    }

    func userContentController(
      _ userContentController: WKUserContentController,
      didReceive message: WKScriptMessage
    ) {
      guard let provider = options.bridgeProvider else { return }
      guard message.frameInfo.isMainFrame,
        let senderURL = message.frameInfo.request.url,
        config.permits(senderURL),
        let body = message.body as? [String: Any]
      else { return }

      let validated: ValidatedBridgeMessage
      switch host.session.receiveDelivery(body, config: config) {
      case .rejected: return
      case .haptic(let style, _):
        guard viewIfLoaded?.window != nil, host.proxy.target === self else { return }
        options.hapticProvider?.requestHaptic(style, destinationID: destination.id)
        return
      case .sheet(let id, let detents, _):
        guard viewIfLoaded?.window != nil, host.proxy.target === self else { return }
        options.sheetProvider?.requestSheet(id: id, detents: detents, destinationID: destination.id)
        return
      case .message(let message): validated = message
      }
      provider.didReceiveValidatedMessage(validated)
      switch validated {
      case .handshake:
        host.cancelHandshake()
        publishViewport()
      case .navigate(let targetTab, _):
        if let index = config.destinations.firstIndex(where: { $0.id == targetTab }) {
          tabBarController?.selectedIndex = index
        }
      case .navigated(let ackTab, _):
        host.cancelAck()
        options.navigationProvider?.didAcknowledgeNavigation(
          destinationID: ackTab,
          epoch: host.session.epoch
        )
      case .menu, .action:
        break
      }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      let isMainFrame = action.targetFrame?.isMainFrame ?? true
      let decision = NavigationPolicy.action(
        url: action.request.url,
        targetFrameIsNil: action.targetFrame == nil,
        isMainFrame: isMainFrame,
        destinationID: destination.id,
        config: config,
        provider: options.navigationProvider
      )
      guard decision.isAllowed else { return .cancel }
      if isMainFrame, options.bridgeProvider != nil, let targetURL = action.request.url {
        if !host.consumePreparedNavigation(for: targetURL) {
          let isSameDoc = NavigationPolicy.isSameDocumentNavigation(
            from: webView.url,
            to: targetURL,
            isReload: action.navigationType == .reload,
            hasActiveSession: host.session.isActive
          )
          if !isSameDoc {
            host.prepareForMainFrameNavigation(provider: options.bridgeProvider)
          }
        }
      }
      return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async
      -> WKNavigationResponsePolicy
    {
      let statusCode = (response.response as? HTTPURLResponse)?.statusCode
      let decision = NavigationPolicy.response(
        url: response.response.url,
        statusCode: statusCode,
        canShowMIME: response.canShowMIMEType,
        isMainFrame: response.isForMainFrame,
        config: config
      )
      guard decision.isAllowed else {
        if NavigationPolicy.shouldPresentFailure(
          for: decision,
          isMainFrame: response.isForMainFrame
        ) {
          failed()
        }
        return .cancel
      }
      return .allow
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
      host.preparedNavigationURL = nil
      if let current = webView.url, config.permits(current) {
        host.lastCommittedURL = current
        options.navigationProvider?.didCommitNavigation(
          NavigationContext(destinationID: destination.id, url: current, isMainFrame: true)
        )
      }
      updateBackButton()
      scheduleHandshakeTimeout()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      updateBackButton()
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      if !NavigationPolicy.isIgnorableNavigationError(error) { failed() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      if !NavigationPolicy.isIgnorableNavigationError(error) { failed() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      failed()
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
