#if os(iOS)
  import UIKit
  import WebKit

  @MainActor
  public func makeWebShell(_ config: ShellConfig) -> UITabBarController {
    let shell = UITabBarController()
    let storage = WKWebsiteDataStore.nonPersistent()
    shell.viewControllers = config.destinations.map { tab in
      let page = WebPage(config: config, tab: tab, storage: storage)
      page.title = tab.title
      let nav = UINavigationController(rootViewController: page)
      nav.tabBarItem = UITabBarItem(title: tab.title, image: UIImage(systemName: "globe"), tag: 0)
      return nav
    }
    return shell
  }

  @MainActor
  private final class WebPage: UIViewController, WKNavigationDelegate {
    let config: ShellConfig
    let start: URL
    let web: WKWebView
    let retry = UIButton(type: .system)

    init(config: ShellConfig, tab: Destination, storage: WKWebsiteDataStore) {
      self.config = config
      self.start = URL(string: tab.path, relativeTo: config.origin)!.absoluteURL
      let settings = WKWebViewConfiguration()
      settings.websiteDataStore = storage
      self.web = WKWebView(frame: .zero, configuration: settings)
      super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use programmatic initialization") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      web.navigationDelegate = self
      web.allowsBackForwardNavigationGestures = true
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        title: "Back", style: .plain, target: self, action: #selector(back))
      web.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(web)
      retry.setTitle("Page unavailable. Retry", for: .normal)
      retry.addTarget(self, action: #selector(loadStart), for: .touchUpInside)
      retry.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(retry)
      let area = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        web.topAnchor.constraint(equalTo: area.topAnchor),
        web.bottomAnchor.constraint(equalTo: area.bottomAnchor),
        web.leadingAnchor.constraint(equalTo: area.leadingAnchor),
        web.trailingAnchor.constraint(equalTo: area.trailingAnchor),
        retry.centerXAnchor.constraint(equalTo: area.centerXAnchor),
        retry.centerYAnchor.constraint(equalTo: area.centerYAnchor),
      ])
      loadStart()
    }
    @objc private func back() { if web.canGoBack { web.goBack() } }
    @objc private func loadStart() {
      retry.isHidden = true
      web.isHidden = false
      web.load(URLRequest(url: start))
    }
    private func failed() {
      web.isHidden = true
      retry.isHidden = false
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      guard action.targetFrame != nil, let url = action.request.url, config.permits(url) else {
        return .cancel
      }
      return .allow
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async
      -> WKNavigationResponsePolicy
    {
      guard let url = response.response.url, config.permits(url), response.canShowMIMEType,
        ((response.response as? HTTPURLResponse)?.statusCode ?? 500) < 400
      else {
        if response.isForMainFrame { failed() }
        return .cancel
      }
      return .allow
    }
    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      if (error as NSError).code != NSURLErrorCancelled { failed() }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      if (error as NSError).code != NSURLErrorCancelled { failed() }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }
  }
#endif
