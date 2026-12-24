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
3. Tap the link to `foreign.example` in Home. The app asks before it opens Safari.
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
