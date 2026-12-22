# Open iOS Web Shell

Wrap a web app in a native iPhone tab bar with Swift and WKWebView. Open iOS Web Shell is an open-source MIT project by [Haoyang (Phil) Li](https://github.com/phil8-li).

[Try the browser demo](https://phil8-li.github.io/open-ios-web-shell/) · [Setup guide](https://phil8-li.github.io/open-ios-web-shell/setup.md) · [Compare options](https://phil8-li.github.io/open-ios-web-shell/compare/) · [llms.txt](https://phil8-li.github.io/open-ios-web-shell/llms.txt)

[![Tests](https://github.com/phil8-li/open-ios-web-shell/actions/workflows/test.yml/badge.svg)](https://github.com/phil8-li/open-ios-web-shell/actions/workflows/test.yml) · [MIT License](LICENSE)

## Who is it for?

For iOS and web developers who control one HTTPS origin and want native tabs around existing pages. Use a browser for unrelated external sites. The browser demo illustrates the flow; it does not run UIKit or WKWebView.

- Give 1–5 tabs separate histories or opt into a shared web view. Tabs share an ephemeral (`WKWebsiteDataStore.nonPersistent()`) website data store.
- Enforce same-origin navigation in Swift, offer Retry after failed loads and fall back to the selected URL when navigation goes unacknowledged.
- Optionally negotiate bridge v1/v2 and validate tab IDs, document epochs, capabilities and sequence numbers in TypeScript.

## Get started from GitHub

Use Git and Node.js 24+ with npm to build and test the TypeScript package. The native example needs Swift 6 and targets iOS 16+.

```sh
git clone https://github.com/phil8-li/open-ios-web-shell.git
cd open-ios-web-shell
npm ci
npm run typecheck && npm test
```

`npm test` builds `dist/` before running the Node tests. To use the package in another project, follow the [local package and Xcode setup](https://phil8-li.github.io/open-ios-web-shell/setup.md).

## Run the two-tab example

1. Run `swift test` with Swift 6 from this directory to verify the URL, navigation, and protocol policies.
2. On macOS with Xcode 16+ and XcodeGen installed, serve `Example/web` locally over loopback HTTP (`python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web` or any static HTTP server bound to `127.0.0.1:8080`).
3. In another terminal, run `cd Example && xcodegen generate && open Demo.xcodeproj`. Run Demo on an iPhone simulator. Exercise tab switching, same-origin links, back navigation, and the blocked external link. Stop the server, reload, then restart the server and tap Retry.

`Example/App/Demo.swift` enables loopback HTTP only under `#if DEBUG`; Release builds fall back to a canonical HTTPS origin.

## Swift integration

### Minimal embed (per-tab WebViews)

```swift
import WebShell

let config = try ShellConfig(
    origin: "https://example.org",
    destinations: [
        .init(id: "home", title: "Home", path: "/"),
        .init(id: "help", title: "Help", path: "/help")
    ]
)
let tabs = makeWebShell(config)
```

### Opt-in `ShellOptions` and providers

```swift
var options = ShellOptions(
    sharedWebView: true,
    handshakeTimeout: 3.0,
    bridgeProvider: myBridgeProvider,       // opt-in app-owned script injection & epoch factory
    themeProvider: myThemeProvider,         // opt-in native theme tokens (never required)
    navigationProvider: myNavProvider       // opt-in hook run ONLY after origin trust passes
)
// Optional. The bridge provider must also advertise "haptics" and/or "sheet".
options.hapticProvider = myHapticProvider
options.sheetProvider = mySheetProvider
let tabs = makeWebShell(config, options: options)
```

- **`ShellConfig` inputs:** a canonical HTTPS origin without trailing slash, credentials, query, fragment, or explicit default port (`:443`), plus 1–5 `Destination` values with unique non-empty IDs, non-empty titles, and single-slash same-origin paths. Pass `allowLoopback: true` only in `#if DEBUG` builds for `http://localhost`, `http://127.0.0.1`, or `http://[::1]`.
- **`ShellConfig.permits(_:)` & `WebOrigin`:** unified canonical origin checks comparing scheme, host, and effective port (so explicit default ports like `https://example.org:443/path` match `https://example.org`). Access the parsed origin via `config.webOrigin`.
- **`NavigationPolicy`:** platform-neutral policy for navigation actions (`action(...)`, `redirectChain(...)`), main-frame and subframe responses (`response(...)`, `shouldPresentFailure(...)`), ignorable cancellation errors (`isIgnorableNavigationError(...)`), same-document fragment jumps (`isSameDocumentNavigation(...)`), and retry target selection (`retryURL(...)`).
- **`BridgeProtocol` & `BridgeSession`:** platform-neutral protocol v1/v2 negotiation, safely JSON-escaped bootstrap script generation, document epoch rotation and invalidation on failure/process death, monotonic inbound/outbound sequence enforcement (including v2 keyboard insets), required `"navigated"` acknowledgement tracking with timeout fallback to loading the selected tab URL, and handshake timeout fallback.

### Structured v2 capabilities

Add only the names you support to `BridgeProvider.capabilities`. `ShellOptions` filters out haptics and sheets without corresponding providers. WebKit still checks the main frame and trusted origin before dispatch. Use a **fresh, unpredictable epoch per document** even though timers also carry independent generation tokens. Retry retains the registered handler; disposing the shell removes it.

| Capability | Direction and contract |
| --- | --- |
| `haptics` | Web → `@MainActor HapticProvider.requestHaptic(_:destinationID:)`; `type: "haptic"` with `style` light, medium, heavy, selection, success, warning or error. |
| `sheet` | Web → `@MainActor SheetProvider.requestSheet(id:detents:destinationID:)`; `type: "sheet"` with a nonempty opaque ID (≤256 UTF-16 units) and one or two distinct detents (`medium`, `large`). Allowlist IDs in the host; never interpret them as URLs. |
| `viewport` | Native → web after handshake, on layout and keyboard changes. `width`, `height`, and `keyboard` overlap are in native points (0–16384); `top`, `right`, `bottom`, `left` are safe-area insets (0–1000). Keyboard and safe area can overlap. Legacy `insets` stays separate. |

The app handles UI presentation, accessibility, rate limits and policy. The package never triggers device effects itself. `BridgeSession.receiveDelivery(_:config:)` accepts WebKit dictionaries; `receiveJSONData(_:config:)` takes JSON bytes directly. Both return `BridgeDelivery`; the older `receiveDictionary` and `ValidatedBridgeMessage` remain unchanged for existing exhaustive switches. `makeInsetsBatch(_:coalesce:)` can emit just the last valid sample using one outbound sequence number.

## TypeScript integration (`@phil8-li/open-ios-web-shell`)

```ts
import {
  createHandshakeController,
  createNavigationEventReader,
  createTabGuard,
  isValidOrigin,
  waitForBridgeHandshake,
} from "@phil8-li/open-ios-web-shell"

const acceptsTab = createTabGuard(["home", "guide"])

// Advisory origin check matching Swift WebOrigin/ShellConfig (never establishes native trust)
const sameOrigin = isValidOrigin("https://example.org:443/guide", "https://example.org")

const controller = createHandshakeController({ timeoutMs: 1500 })
const result = await controller.start((globalThis as Record<string, unknown>).__webShellBridge)

if (result.mode === "native") {
  const readEvent = createNavigationEventReader(result.epoch, acceptsTab, {
    version: result.version,
    capabilities: result.capabilities,
    requireSeq: result.version >= 2,
  })
  const event = readEvent(incomingMessage)
  if (event?.type === "navigate") {
    controller.acknowledgeNavigation(event.tab, event.seq)
  }
} else {
  // result.mode === "web" — fall back to plain web navigation (result.reason explains why)
}
```

### Public TypeScript exports

- **Bridge & version negotiation:** `readIOSBridge(value, options?)`, `negotiateIOSBridge(value, options?)`, `negotiateProtocolVersion(peer, local?)`, `SUPPORTED_PROTOCOL_VERSIONS`.
- **Event validation & ordering:** `currentMessage(value, epoch, options?)`, `readNavigationEvent(value, epoch, acceptsTab, options?)`, `createNavigationEventReader(epoch, acceptsTab, options?)`, `createTabGuard(ids)`, `EVENT_CAPABILITY`.
- **Handshake & acknowledgement:** `createHandshakeController(options?)`, `waitForBridgeHandshake(source, options?)`, and `"navigated"` acknowledgement events.
- **Origin parity helper:** `isValidOrigin(url, trustedOrigin, options?)`.

### Reading bursts and requesting native effects

```ts
import { createNavigationEventReader, createTabGuard, postNativeRequest,
  readNavigationBatch, syncViewportCSS, type HandshakeResult } from "@phil8-li/open-ios-web-shell"

function forDocument(result: HandshakeResult) {
  if (result.mode !== "native") return
  const read = createNavigationEventReader(result.epoch, createTabGuard(["home", "guide"]), {
    version: result.version, capabilities: result.capabilities,
    requireSeq: result.version === 2, structured: true, snapshotCapabilities: true,
  })
  let seq = 0 // use one counter for web-originated commands in this document
  return {
    receive(burst: unknown[]) {
      const events = readNavigationBatch(burst, read, { coalesceInsets: true })
      for (const event of events) {
        if (event.type === "viewport") syncViewportCSS(document.documentElement.style, event)
      }
      return events // route other events normally, including navigation acknowledgements
    },
    select: () => postNativeRequest(result, { type: "haptic", style: "selection", seq: ++seq }),
    open: () => postNativeRequest(result, { type: "sheet", id: "settings", detents: ["medium", "large"], seq: ++seq }),
    stats: read.stats,
  }
}
```

Structured messages require v2, a granted capability and a nonnegative safe `seq`. The reader additionally requires `structured: true`; ordinary readers preserve their old event union. `postNativeRequest` reports whether it posted the request. Only the host knows whether it acted. For navigation acks, echo the native sequence as before. CSS sync writes `--webshell-{width,height,top,right,bottom,left,keyboard}` as pixel values, not browser `env()` values. Use a device-width viewport at initial scale 1 for point-to-pixel parity.

Use a single reader across bursts. Mutable capability arrays and replacements remain live by default. For fixed grants, `snapshotCapabilities: true` builds a `Set` at creation or `reset(epoch, options)`; reset with new options to revoke grants. The reader validates **every** input before replacing adjacent accepted insets. A different accepted event breaks a run. `reader.stats()` and Swift `session.stats()` return counter snapshots (`accepted`, `droppedStaleEpoch`, `droppedStaleSeq`, `droppedMissingCap`, `droppedUnknownTab`, `coalescedInsets`) without payloads. Counters span document resets. Some rejections are unclassified. For repeated URL checks, `createOriginMatcher(trustedOrigin, options)` compiles one policy. JavaScript validation never grants native trust.

### Warm shared tabs

```ts
import { createWarmTabStateStore } from "@phil8-li/open-ios-web-shell"
const tabs = createWarmTabStateStore({ maxTabs: 5, maxEntryBytes: 65536 })
tabs.set("home", { draft: "Notes", scrollY: 480 })
const snapshot = tabs.snapshot() // app may save this outside the WebContent process
const restored = createWarmTabStateStore()
restored.restore(snapshot)
const home = restored.get("home")
```

This is an in-memory LRU, not a persistence engine. `set` returns false for invalid or oversized `[tab, state]` JSON (UTF-8), preserving the previous entry. `get` refreshes recency and returns a copy. `restore` validates at most the last `maxTabs` entries of a snapshot. Defaults above; limits must be positive safe integers. Persist only app-approved drafts, scope by account and origin, and `clear()` on sign-out. Never store credentials or bridge epochs here.

See [testing](docs/TESTING.md) for reproducible baseline benchmarks, stress workloads and device checks.

## Inputs, outputs, errors, and recovery

| Surface | Inputs | Outputs | Errors / Rejections | Caller recovery |
| --- | --- | --- | --- | --- |
| `ShellConfig.init` | Canonical origin string, 1–5 `Destination`s, `allowLoopback` | Validated `ShellConfig` (`origin`, `webOrigin`, `destinations`) | Throws `ShellConfig.Invalid.origin` or `.destinations` (conforms to `LocalizedError`) | Catch error, display fallback UI or fix config; never use `try!` in production. |
| `NavigationPolicy` | URL / redirect hops / HTTP status / MIME / `isMainFrame` | `.allow` or `.cancel(Reason)` (`missingURL`, `missingTargetFrame`, `untrustedOrigin`, `unsupportedMIME`, `httpStatus(Int)`, `providerDenied`) | Cancelled actions leave current page intact; cancelled main-frame responses trigger Retry UI; subframe cancellations do not hide the main page. | Ignore `NSURLErrorDomain`/`NSURLErrorCancelled` and `WebKitErrorDomain`/`102`; tap Retry to reload `currentURL` -> `lastCommittedURL` -> `startURL`. |
| `readIOSBridge` / `negotiateIOSBridge` | Unknown bridge object + optional `supportedVersions` / `requiredCapabilities` | Validated bridge (and negotiated version `1 \| 2`) or `null` | Returns `null` on wrong platform, empty epoch, non-string/missing capability, missing `postMessage`, or unsupported version | Fall back to plain web navigation without native chrome assumptions. |
| `readNavigationEvent` / `createNavigationEventReader` | Unknown message, active `epoch`, `acceptsTab`, optional `{ capabilities, version, requireSeq }` | Typed `NavigationEvent<T>` or `null` | Returns `null` on stale epoch, mismatched version, unknown tab, missing capability, non-finite/out-of-range insets (`[0, 1000]`), invalid `action`/`theme`/`seq`, or stale/duplicate `seq` (without advancing `lastSeq`) | Drop rejected messages safely; call `reader.reset(nextEpoch)` after document reload or process termination. |
| `createHandshakeController` / `waitForBridgeHandshake` | Bridge value or getter, `timeoutMs`, `supportedVersions`, `signal` | `Promise<HandshakeResult>` (`mode: "native"` or `mode: "web"`) | Falls back deterministically with `reason`: `"timeout"`, `"missing-bridge"`, `"unsupported-version"`, or `"aborted"` (even if `signal` is pre-aborted, `dispose()` is called while pending, or `onFallback` throws) | Continue in plain web mode when `mode === "web"`; call `dispose()` on unmount (blocks subsequent acks and resolves any pending promise). |

## Security boundary

Only debug builds may opt into loopback HTTP; never ship `allowLoopback: true` or permissive ATS settings. The navigation policy does not filter subresource requests or implement authentication. Use a trusted origin with its own CSP. The app owns its trusted origin, message injection, account storage, and routing; JavaScript checks are advisory and never establish native trust.

## License

Released under the [MIT License](LICENSE).

## Maintainer handoff

See [Contributing](CONTRIBUTING.md) for build, site and pull request checks. Read the [handoff](docs/HANDOFF.md), [requirements](docs/REQUIREMENTS.md), [roadmap](docs/ROADMAP.md), [architecture](docs/ARCHITECTURE.md), and [test guide](docs/TESTING.md).
