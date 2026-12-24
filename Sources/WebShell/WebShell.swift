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
    private nonisolated let observers: ObserverBag
    private var pages: [String: WebPage] = [:]
    private weak var questionGate: DialogGate?
    private weak var question: UIAlertController?

    init(config: ShellConfig, options: ShellOptions) {
      let runtime = ShellRuntime(config: config, options: options)
      self.runtime = runtime
      observers = ObserverBag()
      super.init(nibName: nil, bundle: nil)
      runtime.stage = self
      installObservers()
      if let theme = options.themeProvider?.currentTheme() {
        overrideUserInterfaceStyle = theme.colorScheme.uiInterfaceStyle
        if let accentHex = theme.accentHex, let accent = UIColor(webshellHex: accentHex) {
          tabBar.tintColor = accent
        }
      }
      viewControllers = config.destinations.enumerated().map { index, tab in
        let page = WebPage(runtime: runtime, destination: tab)
        page.title = tab.title
        pages[tab.id] = page
        let nav = UINavigationController(rootViewController: page)
        nav.tabBarItem = UITabBarItem(
          title: tab.title,
          image: tab.symbolName.flatMap { UIImage(systemName: $0) } ?? UIImage(systemName: "globe"),
          tag: index
        )
        return nav
      }
    }

    public required init?(coder: NSCoder) { fatalError("Use programmatic initialization") }

    deinit {
      // Swift 6 deinitializers are nonisolated. Capture only Sendable, main-actor objects.
      Task { @MainActor [runtime, observers] in
        observers.removeAll()
        runtime.teardown()
      }
    }

    /// Selects the matching tab and opens a trusted URL there. Returns `false`, changing
    /// nothing, if the URL is untrusted, matches no destination or the host refuses it.
    @discardableResult
    public func openDeepLink(_ url: URL) -> Bool { runtime.openDeepLink(url) }

    /// Stops every load and timer and releases web views and observers. The shell stays blank
    /// afterwards. Calling it again does nothing.
    public func teardown() {
      observers.removeAll()
      runtime.stageObserverCount = 0
      runtime.teardown()
    }

    public var activeObserverCount: Int { runtime.activeObserverCount }
    public var activeViewCount: Int { runtime.activeViewCount }
    public var chromeTakeoverConfirmed: Bool { runtime.coordinator.chromeTakeoverConfirmed }

    /// Keeps a draft across web process restarts, and across app restarts with
    /// `ShellOptions.drafts.storage`. Returns `false` if the destination is unknown, the shell is
    /// torn down, or the text is over the limit (64 KiB of UTF-8 by default).
    @discardableResult
    public func saveDraft(_ text: String, for destinationID: String) -> Bool {
      runtime.saveDraft(text, for: destinationID).saved
    }

    /// Host-identifiable draft save outcome reporting UTF-8 byte count, failure reason,
    /// eviction, and whether a previous draft was preserved on failure.
    @discardableResult
    public func saveDraftResult(_ text: String, for destinationID: String) -> ShellDraftSaveResult {
      runtime.saveDraft(text, for: destinationID)
    }

    public func draft(for destinationID: String) -> String? {
      runtime.draft(for: destinationID, key: "")?.text
    }

    public func clearDraft(for destinationID: String) {
      runtime.clearDraft(for: destinationID, key: "")
    }

    /// Every draft the app holds, newest first, for example to list unsent messages.
    public var storedDrafts: [DraftRecord] { runtime.storedDrafts }

    /// The draft that a page saved under `key`. The empty key is the tab's own draft.
    public func draft(for destinationID: String, key: String) -> DraftRecord? {
      runtime.draft(for: destinationID, key: key)
    }

    public func clearDraft(for destinationID: String, key: String) {
      runtime.clearDraft(for: destinationID, key: key)
    }

    /// Deletes every draft in memory and in the storage. Call it when the user signs out. If it
    /// throws, the memory is empty but the storage may still hold files.
    public func removeAllDrafts() async throws { try await runtime.removeAllDrafts() }

    public var metrics: ShellMetrics { runtime.coordinator.metrics }

    /// Reports whether a destination is healthy, in a recoverable WebContent process state,
    /// or in an unrecoverable memory state (e.g. teardown, unsaved edits lost, or draft limit).
    public func recoveryState(for destinationID: String) -> ShellRecoveryState {
      runtime.recoveryState(for: destinationID)
    }

    public override func didReceiveMemoryWarning() {
      super.didReceiveMemoryWarning()
      runtime.evictCleanInactive(keeping: 1)
    }
  }

  extension WebShellController {
    private func installObservers() {
      observers.addKeyboard(UIResponder.keyboardWillChangeFrameNotification) { [weak runtime] in
        runtime?.keyboardChanged(to: $0)
      }
      observers.addKeyboard(UIResponder.keyboardWillHideNotification) { [weak runtime] _ in
        runtime?.keyboardChanged(to: nil)
      }
      observers.add(UIResponder.keyboardWillShowNotification) { [weak runtime] in
        runtime?.keyboardWillShow()
      }
      observers.add(UIApplication.didBecomeActiveNotification) { [weak runtime] in
        runtime?.lifecycleChanged(to: .active)
      }
      observers.add(UIApplication.willResignActiveNotification) { [weak runtime] in
        runtime?.lifecycleChanged(to: .inactive)
      }
      observers.add(UIApplication.didEnterBackgroundNotification) { [weak runtime] in
        runtime?.lifecycleChanged(to: .background)
        if let runtime, runtime.options.drafts?.storage != nil { finishDraftWrites(of: runtime) }
      }
      observers.add(UIApplication.willEnterForegroundNotification) { [weak runtime] in
        runtime?.lifecycleChanged(to: .inactive)
      }
      runtime.stageObserverCount = observers.count
    }
  }

  /// Asks the system for time to finish the draft files, because it may suspend the app at once.
  @MainActor
  private func finishDraftWrites(of runtime: ShellRuntime) {
    let time = BackgroundTime(name: "Save drafts")
    Task { @MainActor in
      await runtime.finishDraftWrites(seconds: 5)
      time.end()
    }
  }

  /// A background task of the app, ended once by its owner or by the system.
  @MainActor
  private final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
      task = UIApplication.shared.beginBackgroundTask(withName: name) { self.end() }
    }

    func end() {
      guard task != .invalid else { return }
      UIApplication.shared.endBackgroundTask(task)
      task = .invalid
    }
  }

  extension WebShellController: ShellStage {
    func attach(_ web: WKWebView, to destinationID: String) { pages[destinationID]?.attach(web) }

    func showWeb(_ destinationID: String) { pages[destinationID]?.showWeb() }

    func showRetry(_ destinationID: String) { pages[destinationID]?.showRetry() }

    func setCanGoBack(_ canGoBack: Bool, for destinationID: String) {
      pages[destinationID]?.setCanGoBack(canGoBack)
    }

    func selectTab(_ destinationID: String) {
      guard let index = runtime.config.destinations.firstIndex(where: { $0.id == destinationID }),
        selectedIndex != index
      else { return }
      selectedIndex = index
    }

    func isOnScreen(_ destinationID: String) -> Bool {
      pages[destinationID]?.viewIfLoaded?.window != nil
    }

    var showsNativeControls: Bool {
      guard let page = pages[runtime.coordinator.activeDestinationID] else { return false }
      return !tabBar.isHidden && page.navigationController?.isNavigationBarHidden == false
    }

    func viewport(
      for destinationID: String, web: WKWebView, keyboard: CGRect?
    ) -> ShellViewport? {
      // Without a size the layout is still to come, and `tabDidLayout` follows it.
      guard let view = pages[destinationID]?.viewIfLoaded, let window = view.window,
        web.superview === view, !web.bounds.isEmpty
      else { return nil }
      var overlap = 0.0
      if let keyboard {
        let local = web.convert(keyboard, from: window.screen.coordinateSpace)
        overlap = ShellRect(web.bounds).keyboardOverlap(ShellRect(local))
      }
      let inset = view.safeAreaInsets
      let safeArea = BridgeInsets(
        top: Double(inset.top), right: Double(inset.right),
        bottom: Double(inset.bottom), left: Double(inset.left))
      return ShellViewport(
        width: Double(web.bounds.width), height: Double(web.bounds.height),
        safeArea: ShellRect(web.frame).coveredInsets(
          in: ShellRect(view.bounds), safeArea: safeArea),
        keyboard: overlap)
    }

    func ask(
      _ message: String, title: String?, offersCancel: Bool, for destinationID: String
    ) async -> Bool {
      guard let page = pages[destinationID], page.presentedViewController == nil,
        questionGate == nil
      else { return false }
      let texts = runtime.options.texts
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      return await withCheckedContinuation { continuation in
        let gate = DialogGate(continuation)
        if offersCancel {
          alert.addAction(
            UIAlertAction(title: texts.cancel, style: .cancel) { _ in gate.finish(false) })
        }
        alert.addAction(UIAlertAction(title: texts.ok, style: .default) { _ in gate.finish(true) })
        questionGate = gate
        question = alert
        page.present(alert, animated: true)
      }
    }

    func cancelQuestion() {
      questionGate?.finish(false)
      questionGate = nil
      question?.dismiss(animated: false)
      question = nil
    }

    func style(_ web: WKWebView) {
      guard let hex = runtime.options.themeProvider?.currentTheme().backgroundHex,
        let color = UIColor(webshellHex: hex)
      else { return }
      web.backgroundColor = color
      web.scrollView.backgroundColor = color
      web.underPageBackgroundColor = color
    }
  }

  /// Every notification the shell listens to, so one call removes them all.
  @MainActor
  private final class ObserverBag {
    private var tokens: [any NSObjectProtocol] = []

    var count: Int { tokens.count }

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

    func removeAll() {
      for token in tokens { NotificationCenter.default.removeObserver(token) }
      tokens.removeAll()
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

  @MainActor
  private final class WebPage: UIViewController {
    let destination: Destination
    private let runtime: ShellRuntime
    private weak var web: WKWebView?
    /// The configuration wraps the text and follows the user's text size.
    private let retry = UIButton(configuration: .plain())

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
        title: runtime.options.texts.back, style: .plain, target: self, action: #selector(back))
      navigationItem.leftBarButtonItem?.isEnabled = false

      retry.configuration?.title = runtime.options.texts.retry
      retry.configuration?.titleAlignment = .center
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
        retry.topAnchor.constraint(greaterThanOrEqualTo: area.topAnchor),
        retry.bottomAnchor.constraint(lessThanOrEqualTo: area.bottomAnchor),
        retry.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      // An interactive transition can still be cancelled. Moving a shared web view early would
      // drop its keyboard focus and select a tab the user never reached.
      guard let transition = transitionCoordinator, transition.isInteractive else {
        runtime.tabWillAppear(destination.id)
        return
      }
      transition.animate(alongsideTransition: nil) { [weak self] context in
        guard let self, !context.isCancelled else { return }
        self.runtime.tabWillAppear(self.destination.id)
      }
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      runtime.tabDidLayout(destination.id)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      runtime.tabDidLayout(destination.id)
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
    func attach(_ web: WKWebView) {
      self.web = web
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
      web?.isHidden = false
    }

    func showRetry() {
      let isNew = retry.isHidden
      web?.isHidden = true
      retry.isHidden = false
      setCanGoBack(web?.canGoBack ?? false)
      // VoiceOver would otherwise stay on an element of the hidden page.
      if isNew, viewIfLoaded?.window != nil {
        UIAccessibility.post(notification: .screenChanged, argument: retry)
      }
    }

    func setCanGoBack(_ canGoBack: Bool) {
      navigationItem.leftBarButtonItem?.isEnabled = canGoBack
    }

    @objc private func back() { runtime.goBack(from: destination.id) }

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
