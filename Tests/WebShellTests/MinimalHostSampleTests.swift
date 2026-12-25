#if canImport(WebKit)
  // DOC:MINIMAL_HOST:START
  import Foundation
  import WebKit
  import WebShell

  /// A single page that connects with a handshake message. No tabs, requests or history.
  /// Keep the web view in the app, not here: its message handler retains this object.
  @MainActor
  final class MinimalHost: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private(set) var shell: ShellCoordinator
    private var navigation: WKNavigation?
    private let page: Destination

    init(origin: String, allowLoopback: Bool = false) throws {
      let page = Destination(id: "home", title: "Home", path: "/")
      self.page = page
      let config = try ShellConfig(
        origin: origin, destinations: [page], allowLoopback: allowLoopback)
      shell = ShellCoordinator(config: config, capabilities: [])
      super.init()
    }

    /// Use a fresh web view for each host.
    func start(in web: WKWebView) {
      let url = shell.config.startURL(for: page)
      guard navigation == nil,
        let load = shell.begin(
          destinationID: page.id, url: url, kind: .initial, epoch: UUID().uuidString),
        let handshake = shell.handshake(for: load)
      else { return }
      let scripts = web.configuration.userContentController
      scripts.add(self, name: "webShell")
      scripts.addUserScript(WKUserScript(
        source: BridgeProtocol.makeBootstrapScript(handshake: handshake, handlerName: "webShell"),
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
      web.navigationDelegate = self
      navigation = web.load(URLRequest(url: url))
      if navigation == nil { close(web) }
    }

    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      guard action.targetFrame?.isMainFrame == true,
        let load = shell.provisionalTransition(for: page.id), action.request.url == load.url,
        NavigationPolicy.action(
          url: action.request.url, targetFrameIsNil: action.targetFrame == nil,
          config: shell.config).isAllowed
      else { return .cancel }
      return .allow
    }

    func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse) async
      -> WKNavigationResponsePolicy
    {
      guard response.isForMainFrame, let load = shell.provisionalTransition(for: page.id),
        response.response.url == load.url,
        NavigationPolicy.response(
          url: response.response.url, statusCode: (response.response as? HTTPURLResponse)?.statusCode,
          canShowMIME: response.canShowMIMEType, isMainFrame: true, config: shell.config).isAllowed,
        shell.markReady(transitionID: load.id, epoch: load.epoch) == .applied
      else { return .cancel }
      return .allow
    }

    func webView(_ web: WKWebView, didCommit navigation: WKNavigation!) {
      guard let navigation, navigation === self.navigation,
        let load = shell.provisionalTransition(for: page.id), web.url == load.url,
        shell.commit(transitionID: load.id, epoch: load.epoch, url: web.url) == .applied
      else { return close(web) }
    }

    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      guard let body = message.body as? [String: Any] else { return }
      let frame = message.frameInfo
      let origin = frame.securityOrigin
      let info = BridgeFrameInfo(
        isMainFrame: frame.isMainFrame, requestURL: frame.request.url,
        securityOrigin: WebOrigin(scheme: origin.protocol, host: origin.host, port: origin.port))
      _ = shell.receive(body, frame: info, from: page.id)
    }

    func webView(
      _ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) { close(web) }

    func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      close(web)
    }

    func webViewWebContentProcessDidTerminate(_ web: WKWebView) { close(web) }

    func close(_ web: WKWebView) {
      web.navigationDelegate = nil
      web.stopLoading()
      web.configuration.userContentController.removeScriptMessageHandler(forName: "webShell")
      web.configuration.userContentController.removeAllUserScripts()
      shell.teardown()
    }
  }
  // DOC:MINIMAL_HOST:END

  import XCTest
  #if os(macOS)
    import AppKit
  #endif

  final class MinimalHostSampleTests: XCTestCase {
    @MainActor
    func testMinimalHostAcceptsOnlyItsOwnPageHandshake() {
      #if os(macOS)
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
      #endif
      let done = expectation(description: "handshake from the page")
      Task { @MainActor in
        defer { done.fulfill() }
        do {
          let server = try LoopbackServer { _ in
            .init(body: """
              <!doctype html><script>
              const bridge = window.__webShellBridge;
              const hello = { type: 'handshake', version: 2, supportedVersions: [2] };
              bridge.postMessage({ ...hello, epoch: 'previous' });
              bridge.postMessage({ ...hello, epoch: bridge.epoch });
              </script>
              """)
          }
          defer { server.stop() }
          let base = try await server.start()
          let app = try MinimalHost(origin: base, allowLoopback: true)
          let settings = WKWebViewConfiguration()
          settings.websiteDataStore = .nonPersistent()
          let web = WKWebView(frame: .zero, configuration: settings)
          app.start(in: web)
          let deadline = Date().addingTimeInterval(20)
          var wake = Date().addingTimeInterval(1)
          while app.shell.session(for: "home")?.didCompleteHandshake != true && Date() < deadline {
            // The test view is off screen. WebKit may put its process to sleep during the load.
            if web.isLoading, Date() > wake {
              self.wake(web)
              wake = Date().addingTimeInterval(1)
            }
            try await Task.sleep(nanoseconds: 10_000_000)
          }
          let session = app.shell.session(for: "home")
          XCTAssertEqual(session?.negotiatedVersion, .v2)
          XCTAssertEqual(session?.stats().droppedStaleEpoch, 1)
          XCTAssertEqual(app.shell.metrics.committedTransitions, 1)
          app.close(web)
          XCTAssertTrue(app.shell.isTornDown)
          XCTAssertNil(web.navigationDelegate)
        } catch {
          XCTFail("\(error)")
        }
      }
      waitForExpectations(timeout: 30)
    }

    @MainActor
    private func wake(_ web: WKWebView) {
      web.evaluateJavaScript("0", completionHandler: nil)
    }
  }
#endif
