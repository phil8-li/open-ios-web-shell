# Examples

The shortest start is in the [README](../README.md#quick-start). More code is where its subject is: [a chat editor](CLIENT.md#five-minute-start), [a share sheet](REQUESTS.md#your-own-method-a-share-sheet), [sign-out](DRAFTS.md#one-folder-for-each-account), [links to other sites](WEBVIEWS.md#links-that-the-shell-does-not-open).

## The example app

`Example/` has an app with five tabs and its web pages. It needs no account and no other server. You need macOS, Xcode 16 or newer, XcodeGen and Node.js 24.

In the first terminal, from the root of the repository:

```sh
npm ci
npm run build
node Example/serve.mjs --port 8080
```

In a second terminal:

```sh
cd Example && xcodegen generate && open Demo.xcodeproj
```

Run `Demo` on an iPhone simulator and try this:

1. Write in Notes until it says "Saved on this iPhone". Stop the app and start it again. The text is back.
2. Open Guide from a link and go back. Haptics and sheets of the page still work.
3. Tap "Blocked external link" in Home. The app asks before it opens Safari.
4. Stop the server and open another tab. Tap Retry after you start the server again.
5. Change between "Per-Tab" and "Shared" at the top, and switch the bridge off. The web tab bar appears when the app does not control it.

On a real iPhone, `127.0.0.1` is the phone. Serve `Example/web` from your own HTTPS origin and set it in `Example/App/Demo.swift`. The release build of the example has no bridge until you do that.

`python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web` also serves the pages, but without the page client. Notes then stay in page memory.

## Without the client

The root entry has the parts of the connection. Use them if you cannot use the client. This sample plays the part of the app itself, so you can run it with Node.js:

```js
import {
  createHandshakeController,
  createNavigationEventReader,
  createTabGuard,
} from "@phil8-li/open-ios-web-shell"

const sent = []
const bridge = { // the app puts this object in the page as window.__webShellBridge
  platform: "ios",
  version: 2,
  supportedVersions: [1, 2],
  epoch: "document-1",
  capabilities: ["navigation", "chrome"],
  postMessage: (message) => sent.push(message),
}

const connection = createHandshakeController({ timeoutMs: 1500 })
const result = await connection.start(bridge)
console.log(result.mode, result.version)

const read = createNavigationEventReader(result.epoch, createTabGuard(["home", "guide"]), {
  version: result.version,
  capabilities: result.capabilities,
  requireSeq: true,
  structured: true,
})
let showWebTabBar = true // hide it only after the app says "confirmed"

function onMessage(message) { // window.addEventListener("webshell:message", (event) => onMessage(event.detail))
  const event = read(message)
  if (event?.type === "chrome") showWebTabBar = event.status !== "confirmed"
  if (event?.type === "navigate") {
    console.log("show", event.tab) // draw the tab first, then answer
    connection.acknowledgeNavigation(event.tab, event.seq)
  }
}

const from = { version: 2, epoch: "document-1" }
onMessage({ ...from, type: "chrome", status: "confirmed", seq: 1 })
onMessage({ ...from, type: "navigate", tab: "guide", seq: 2 })
onMessage({ ...from, type: "navigate", tab: "home", seq: 2 }) // the same number again: ignored
console.log(showWebTabBar, sent.map((message) => message.type).join(", "))
connection.dispose()
```

```text
native 2
show guide
false handshake, navigated
```

## The URL rules in a page

```js
import {
  classifyPopupIntent,
  isSameDocumentNavigation,
  resolveDeepLink,
  resolveRetryUrl,
} from "@phil8-li/open-ios-web-shell"

const origin = "https://example.org"
const tabs = [{ id: "home", path: "/" }, { id: "guide", path: "/guide" }]

console.log(resolveDeepLink("https://example.org/guide/back?step=2#top", origin, tabs)?.destinationId)
console.log(resolveDeepLink("https://example.org/guides", origin, tabs)?.destinationId) // not below /guide
console.log(resolveDeepLink("https://foreign.example/guide", origin, tabs))
console.log(classifyPopupIntent("https://foreign.example", origin))
console.log(isSameDocumentNavigation("https://example.org/guide#a", "https://example.org/guide#b", { hasActiveSession: true }))
console.log(resolveRetryUrl(null, "https://example.org/guide", "https://example.org/", origin))
```

```text
guide
home
null
{ action: 'blocked', reason: 'untrusted-origin' }
true
https://example.org/guide
```

## Custom WKWebView host without UIKit

`WebShellController` needs UIKit. If you build another container, for example a Mac window with one page, use the [parts without UIKit](API.md#swift-parts-without-uikit). This host shows one page, checks each load, and connects the page. It has no tabs, no requests, no drafts and no history: the shell does all of that for you, and you would have to build it.

```swift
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
```

Make one for each web view, and keep both in your app:

```swift
let host = try MinimalHost(origin: "https://example.org")
let web = WKWebView()
host.start(in: web)
// Later, before the web view goes away:
host.close(web)
```

The page connects with the [root entry](#without-the-client). The page client needs an app that answers requests, so it works as a web page here. `MinimalHostSampleTests` runs this code with a real page.

## Test a page without a phone

The model plays a tab change, a killed web process and a recovery. The clock moves only when you move it.

```js
import { replayShellEvents } from "@phil8-li/open-ios-web-shell"

const report = replayShellEvents({
  origin: "https://example.org",
  mode: "per-tab",
  destinations: [{ id: "home", path: "/" }, { id: "guide", path: "/guide" }],
  peer: "v2",
  capabilities: ["navigation", "chrome"],
}, [
  { type: "draft", tab: "home", draft: "Ridge trail" },
  { type: "begin", tab: "guide" },
  { type: "advance", ms: 8 },
  { type: "ready" },
  { type: "commit" },
  { type: "connect" },
  { type: "terminate" },
  { type: "recover" },
  { type: "ready" },
  { type: "commit" },
])
console.log(report.finalState.activeTab, report.finalState.url)
console.log(report.duplicateCommits, report.staleEpochAccepts, report.pageContentMs)
```

```text
guide https://example.org/guide
0 0 8
```

With `createLifecycleTestHarness` you hold the same model, clock and app in your hands, one step at a time.

## A store in page memory

For scroll positions or text that may end with the page:

```js
import { createWarmTabStateStore } from "@phil8-li/open-ios-web-shell"

const store = createWarmTabStateStore({ maxTabs: 2 })
store.set("home", { draft: "Notes", scrollY: 480 })
store.set("guide", { draft: "" })
store.set("tasks", { draft: "Pack" }) // the third tab: "home" goes
console.log(store.get("home"), store.size)

const again = createWarmTabStateStore()
console.log(again.restore(store.snapshot()), again.get("tasks"))
console.log(store.setDetailed("tasks", { draft: "x".repeat(70_000) }).reason, store.get("tasks").draft)
```

```text
undefined 2
2 { draft: 'Pack' }
oversize Pack
```
