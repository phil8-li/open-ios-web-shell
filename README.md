# Open iOS Web Shell

Wrap a web app in a native iPhone tab bar with Swift and WKWebView. Open iOS Web Shell is an open-source MIT project by [Haoyang (Phil) Li](https://github.com/phil8-li).

[Try the browser demo](https://phil8-li.github.io/open-ios-web-shell/) · [Setup guide](https://phil8-li.github.io/open-ios-web-shell/setup.md) · [Compare options](https://phil8-li.github.io/open-ios-web-shell/compare/) · [llms.txt](https://phil8-li.github.io/open-ios-web-shell/llms.txt)

[![Tests](https://github.com/phil8-li/open-ios-web-shell/actions/workflows/test.yml/badge.svg)](https://github.com/phil8-li/open-ios-web-shell/actions/workflows/test.yml) · [MIT License](LICENSE)

## Who is it for?

For iOS and web developers who control one HTTPS origin (plus optional explicit allowlisted origins) and want native tabs around existing pages. Use a browser for unrelated external sites. The browser demo illustrates the flow; it does not run UIKit or WKWebView.

- Give 1–5 tabs separate histories (default, lazily instantiated) or opt into a shared `WKWebView`. Tabs share an ephemeral (`WKWebsiteDataStore.nonPersistent()`) website data store.
- Enforce same-origin navigation, redirect chains, popup routing, and deep-link resolution in Swift, offer Retry after failed loads, and fall back to loading the selected URL when navigation goes unacknowledged.
- Isolate provisional vs. committed document epochs so cancelled back gestures or blocked redirects never corrupt the active session, enforce single-step back gestures, and recover cleanly from `WebContent` process termination (including mid-recovery interruptions).
- Optionally negotiate bridge v1/v2 with explicit native-confirmed `chrome` takeover, validate tab IDs, frames, document epochs, capabilities, and sequence numbers in Swift and TypeScript, and replay lifecycles deterministically.

## Get started from GitHub

Use Git and Node.js 24+ with npm to build and test the TypeScript package. The native example needs Swift 6 and targets iOS 16+.

```sh
git clone https://github.com/phil8-li/open-ios-web-shell.git
cd open-ios-web-shell
npm ci
npm run typecheck && npm test
```

`npm test` builds `dist/` before running the Node tests. For benchmarks and the standalone endurance/memory stress suite (excluded from short CI `npm test`), run:

```sh
npm run bench
npm run stress
```

To use the package in another project, follow the [local package and Xcode setup](https://phil8-li.github.io/open-ios-web-shell/setup.md).

<a id="run-the-two-tab-example"></a>
## Run the offline 5-destination example

`Example/` contains a zero-account, self-contained 5-destination field workspace (`Home`, `Guide`, `Notes`, `Tasks`, `Settings`) with no external network dependencies (`Example/web/shell-demo.js` and `Example/App/Demo.swift`). In Xcode Simulator it runs over local loopback (`127.0.0.1:8080`, requiring no internet access). On a physical iPhone, `127.0.0.1` refers to the phone itself rather than your Mac — serve `Example/web` over an app-controlled HTTPS origin reachable from the phone with `allowLoopback: false`.

1. Run `swift test` with Swift 6 from this directory to verify the URL, navigation, protocol, and coordinator policies.
2. On macOS with Xcode 16+ and XcodeGen installed, serve `Example/web` locally over loopback HTTP:
   ```sh
   python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web
   ```
3. In another terminal, run `cd Example && xcodegen generate && open Demo.xcodeproj`. Run `Demo` in Debug on an iPhone simulator.
4. Exercise:
   - Per-tab vs. shared `WKWebView` mode toggle and opt-in bridge/haptic/sheet providers in `Demo`.
   - Draft editors (preserved in page memory during normal tab switching; **page-only drafts cannot survive a real WebContent process termination** unless persisted by the host), same-origin links, `#fragment` jumps, and deep-link preview links.
   - Blocked external link (`https://foreign.example`) and `target="_blank"` popups.
   - Native sheet & haptic buttons, `--webshell-keyboard` safe-area padding, and the web tab bar visibility indicator (hidden **only** when native confirms v2 `chrome` takeover).
   - Simulated stale-epoch / duplicate-sequence / recovery controls, plus real Retry by stopping and restarting the local server.

`Example/App/Demo.swift` enables loopback HTTP and the demo bridge toggle only under `#if DEBUG`; Release builds fall back to the `https://example.org` placeholder with `allowLoopback: false` and the demo bridge disabled (never enable a bridge on an origin you do not control).

## Compatibility matrix

All five pairings degrade safely without hiding usable navigation controls:

| Pairing | Negotiated version | Web controls (tab bar) | Structured v2 (`haptics`, `sheet`, `viewport`, `chrome`) | Navigation behavior |
| --- | --- | --- | --- | --- |
| **Old Shell (v1) × New Page (v1+v2)** | `v1` | **Visible** (no v2 `chrome` confirm) | Disabled / ignored | v1 bridge navigation or URL load; no `seq` required |
| **New Shell (v1+v2) × Old Page (v1)** | `v1` | **Visible** (old page never requests/handles `chrome`) | Disabled | Shell adapts to v1; v2-only payloads withheld |
| **New Shell (v1+v2) × New Page (v1+v2)** | `v2` | **Visible until native sends `chrome: "confirmed"`**; reappears on release/fallback/termination | Enabled per negotiated capability & provider | v2 monotonic `seq`, `navigated` ack, viewport/lifecycle/chrome |
| **Old Shell (v1) × Old Page (v1)** | `v1` | **Visible** | Disabled | Existing v1 contract unchanged |
| **Bridge-less Browser (no host)** | None (`mode: "web"`) | **Visible** | Disabled | Standard web links; handshake resolves `{ mode: "web", reason }` |

Incompatible peers (e.g. a hypothetical v3-only host) fall back immediately to `{ mode: "web", reason: "unsupported-version" }`.

## Swift integration

### Minimal embed (per-tab WebViews)

```swift
import WebShell

let config = try ShellConfig(
    origin: "https://example.org",
    destinations: [
        .init(id: "home", title: "Home", path: "/"),
        .init(id: "guide", title: "Guide", path: "/guide.html"),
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
// Optional lifecycle and popup controls (all defaulted):
options.navigationAckTimeout = 3.0
options.maxActiveWebViews = 5
options.allowSameOriginPopupsInPlace = false
let tabs = makeWebShell(config, options: options)
```

- **`ShellConfig` inputs:** a canonical HTTPS origin without trailing slash, credentials, query, fragment, or explicit default port (`:443`), plus optional `allowedOrigins` and 1–5 `Destination` values with unique non-empty IDs, non-empty titles, and single-slash same-origin paths. Pass `allowLoopback: true` only in `#if DEBUG` builds for `http://localhost`, `http://127.0.0.1`, or `http://[::1]`.
- **`ShellConfig.permits(_:)` & `WebOrigin`:** unified canonical origin checks comparing scheme, host, and effective port (so explicit default ports like `https://example.org:443/path` match `https://example.org`), rejecting raw authority credentials, backslashes, percent escapes inside authorities, and non-FQDN non-loopback hosts. Access the parsed origin via `config.webOrigin`, check origins with `permits(_: WebOrigin)`, and compute destination URLs with `startURL(for:)`. Pages on `allowedOrigins` can also use the bridge, so list only origins you control.
- **`NavigationPolicy`:** platform-neutral policy for navigation actions (`action(...)`, `redirectChain(...)`), popups (`popup(...)` returning `PopupDecision`), deep links (`deepLinkDestination(for:config:)`), main-frame and subframe responses (`response(...)`, `shouldPresentFailure(...)`), ignorable cancellation errors (`isIgnorableNavigationError(...)`), same-document fragment/back-forward navigation (`isSameDocumentNavigation(...)`), and retry target selection (`retryURL(...)`).
- **`BridgeProtocol` & `BridgeSession`:** platform-neutral protocol v1/v2 negotiation, safely JSON-escaped bootstrap script generation, `BridgeFrameInfo` validation (`receiveDelivery(_:frame:config:)` / `receiveJSONData(_:frame:config:)` rejecting non-main-frame / untrusted-origin messages as `.untrustedFrame`), duplicate handshake rejection, document epoch rotation and invalidation, monotonic inbound/outbound sequence enforcement, required `"navigated"` acknowledgement tracking, opt-in `"chrome"` takeover confirmation (`makeChromeConfirmationPayload(status:)`), and `"lifecycle"` payloads (`makeLifecyclePayload(state:)`).
- **`ShellCoordinator`:** platform-neutral state machine with provisional-vs-committed `begin`/`ready`/`commit`/`cancel` transitions, single-step back gestures, hidden-tab/background gating for `navigate`/`menu`/`action`/`haptic`/`sheet`, shared-mode echo-loop suppression, recovery with mid-recovery interruption handling, structured `saveDraftResult(_:for:)` and `recoveryState(for:)` distinguishing recoverable WebContent process failures from unrecoverable memory states, observer/view accounting, and deterministic replay (`ShellReplayEvent` / `ShellReplayReport`).
- **`WebShellController`:** `UITabBarController` subclass returned by `makeWebShell(_:)` / `makeWebShell(_:options:)` exposing `openDeepLink(_:)`, `teardown()`, `activeObserverCount`, `activeViewCount`, `chromeTakeoverConfirmed`, `saveDraft(_:for:)`, `saveDraftResult(_:for:)`, `draft(for:)`, `clearDraft(for:)`, and `recoveryState(for:)`, with staged provisional bootstrap scripts (in `didStartProvisionalNavigation`, using the allowed main-frame action URL when `WKWebView.url` is `nil`), single-consumption response cancellation, `WKUIDelegate` popup/dialog handling, token-tracked observer cleanup, lazy per-tab host creation, and memory-warning eviction of clean inactive hosts.

### Structured v2 capabilities

Add only the names you support to `BridgeProvider.capabilities`. `ShellOptions` filters out `haptics` and `sheet` without corresponding providers. WebKit verifies the main frame and trusted origin before dispatch. Use a **fresh, unpredictable epoch per document** even though timers also carry independent generation tokens. Retry retains the registered handler; `teardown()` / `deinit` removes it.

| Capability | Direction and contract |
| --- | --- |
| `haptics` | Web → `@MainActor HapticProvider.requestHaptic(_:destinationID:)`; `type: "haptic"` with `style` `light`, `medium`, `heavy`, `selection`, `success`, `warning`, or `error`. |
| `sheet` | Web → `@MainActor SheetProvider.requestSheet(id:detents:destinationID:)`; `type: "sheet"` with a non-empty opaque ID (≤ 256 UTF-16 units) and one or two distinct detents (`medium`, `large`). Allowlist IDs in the host; never interpret them as URLs. |
| `viewport` | Native → web after handshake, on layout and keyboard changes. `width`, `height`, and `keyboard` overlap against web view bounds are in native points (`0–16384`); `top`, `right`, `bottom`, `left` are safe-area insets (`0–1000`). `ShellViewport.effectiveBottomInset` computes `max(bottom, keyboard)`. When v2 + `viewport` is negotiated, native sends `viewport` only; legacy `insets` (`bottom` = keyboard overlap clamped to `0–1000`) is sent only when `viewport` is unavailable. |
| `chrome` | Native → web (opt-in v2 only). `{ type: "chrome", status: "confirmed" \| "released", seq }`. Web controls hide **only** after `confirmed` on the active committed epoch and reappear immediately on `released`, reload/epoch rotation, fallback, timeout, or process termination. |
| `lifecycle` | Native → web. `{ type: "lifecycle", state: "active" \| "inactive" \| "background", seq }`. |

The app handles UI presentation, accessibility, rate limits, and policy. The package never triggers device effects itself. `ValidatedBridgeMessage`, `BridgeRejectionReason`, and `NavigationPolicy.Reason` remain source-compatible for existing exhaustive switches. `makeInsetsBatch(_:coalesce:)` emits the last valid sample using one outbound sequence number.

## TypeScript integration (`@phil8-li/open-ios-web-shell`)

### Handshake, structured reader, and chrome takeover

```ts
import {
  createHandshakeController,
  createNavigationEventReader,
  createTabGuard,
  readNavigationBatch,
  syncViewportCSS,
} from "@phil8-li/open-ios-web-shell"

const acceptsTab = createTabGuard(["home", "guide", "notes", "tasks", "settings"])
const controller = createHandshakeController({ timeoutMs: 1500 })
const result = await controller.start((globalThis as Record<string, unknown>).__webShellBridge)

let hideWebTabBar = false // ALWAYS starts false; never hide before native confirms

if (result.mode === "native") {
  const read = createNavigationEventReader(result.epoch, acceptsTab, {
    version: result.version,
    capabilities: result.capabilities,
    requireSeq: result.version >= 2,
    structured: true,
    snapshotCapabilities: true,
  })

  function handleBurst(burst: unknown[]) {
    const events = readNavigationBatch(burst, read, {
      coalesceInsets: true,
      coalesceViewport: true,
    })
    for (const event of events) {
      if (event.type === "chrome") hideWebTabBar = event.status === "confirmed"
      if (event.type === "viewport") syncViewportCSS(document.documentElement.style, event)
      if (event.type === "navigate") {
        // Render/route to the destination BEFORE sending the "navigated" acknowledgement.
        routeToTab(event.tab)
        controller.acknowledgeNavigation(event.tab, event.seq)
      }
    }
  }

  window.addEventListener("webshell:message", (e) => {
    handleBurst([(e as CustomEvent).detail])
  })
}
```

### Deep-link, same-document, popup, and retry helpers

```ts
import {
  classifyPopupIntent,
  isSameDocumentNavigation,
  resolveDeepLink,
  resolveRetryUrl,
} from "@phil8-li/open-ios-web-shell"

const destinations = [
  { id: "home", path: "/" },
  { id: "guide", path: "/guide" },
]

// Matches longest segment boundary ("/guides" falls back to "/"); null if untrusted origin.
const match = resolveDeepLink("https://example.org/guide/back?step=2#top", "https://example.org", destinations)

// Fragment jumps stay in-document; removing a fragment is same-doc only on back/forward.
const sameDoc = isSameDocumentNavigation("https://example.org/guide#a", "https://example.org/guide", {
  isReload: false,
  hasActiveSession: true,
  isBackForward: true,
})

const popup = classifyPopupIntent("https://foreign.example", "https://example.org")
// -> { action: "blocked", reason: "untrusted-origin" }

const retry = resolveRetryUrl(null, "https://example.org/guide", "https://example.org/", "https://example.org")
```

### Deterministic lifecycle controller, replay, and test harness

```ts
import {
  createLifecycleTestHarness,
  replayShellEvents,
} from "@phil8-li/open-ios-web-shell"

const config = {
  origin: "https://example.org",
  mode: "shared" as const,
  destinations: [
    { id: "home", path: "/" },
    { id: "guide", path: "/guide" },
  ],
  peer: "v2" as const,
  capabilities: ["navigation", "chrome", "viewport", "lifecycle"],
}

// Injectable virtual clock + synthetic peer ("v2" | "v1" | "none")
const harness = createLifecycleTestHarness(config)
harness.send({ type: "chrome", status: "confirmed" })
const pending = harness.controller.beginTransition("guide")!
harness.clock.advance(8) // page content time (begin -> ready)
harness.controller.markReady(pending.transitionId, pending.epoch)
harness.clock.advance(2) // native transition time (ready -> commit)
harness.controller.commitTransition(pending.transitionId, pending.epoch)
harness.connect()
harness.controller.dispose() // activeObserverCount === 0, activeViewCount === 0

// Pure deterministic replay (no dynamic timestamps)
const report = replayShellEvents(config, [
  { type: "begin", tab: "guide" },
  { type: "advance", ms: 8 },
  { type: "ready" },
  { type: "advance", ms: 2 },
  { type: "commit" },
  { type: "connect" },
  { type: "terminate" },
  { type: "recover" },
  { type: "ready" },
  { type: "commit" },
  { type: "dispose" },
])
```

### Warm shared tabs

```ts
import { createWarmTabStateStore } from "@phil8-li/open-ios-web-shell"

const tabs = createWarmTabStateStore({ maxTabs: 5, maxEntryBytes: 65536 })
tabs.set("home", { draft: "Notes", scrollY: 480 })
const snapshot = tabs.snapshot() // app may save this outside the WebContent process
const restored = createWarmTabStateStore()
restored.restore(snapshot)
```

This is a bounded in-memory LRU, not a persistence engine. `set` returns `false` for invalid or oversized entries (default `"json-entry"` counts UTF-8 JSON bytes of `[tab, state]`; opt-in `byteAccounting: "utf8-draft"` counts raw UTF-8 draft bytes to match Swift `ShellDraftStore` and `createShellLifecycleController.saveDraft`), preserving the previous entry. Use `setDetailed` (and `controller.saveDraftDetailed`) for host-identifiable failure reasons (`"oversize"`, `"invalid-tab"`, `"invalid-state"`, `"unknown-destination"`, `"disposed"`), exact byte counts, `evictedKey`, and `preservedPrevious`. `restore` validates snapshot entries before mutating state, keeps up to the last `maxTabs` valid entries, and preserves existing drafts if a non-empty snapshot contains zero valid entries. Persist only app-approved drafts, scope by account and origin, and `clear()` on sign-out. Never store credentials or bridge epochs here.

### Public TypeScript exports (25 runtime exports)

- **Bridge & version negotiation:** `readIOSBridge`, `negotiateIOSBridge`, `negotiateProtocolVersion`, `SUPPORTED_PROTOCOL_VERSIONS`.
- **Event validation, batching & effects:** `currentMessage`, `readNavigationEvent`, `createNavigationEventReader`, `readNavigationBatch`, `createTabGuard`, `postNativeRequest`, `syncViewportCSS`, `EVENT_CAPABILITY`, `STRUCTURED_CAPABILITY`.
- **Handshake & acknowledgement:** `createHandshakeController`, `waitForBridgeHandshake`.
- **Origin & URL parity helpers:** `isValidOrigin`, `createOriginMatcher`, `resolveDeepLink`, `isSameDocumentNavigation`, `classifyPopupIntent`, `resolveRetryUrl`.
- **Warm state & deterministic lifecycle:** `createWarmTabStateStore`, `createShellLifecycleController`, `createLifecycleTestHarness`, `replayShellEvents`.

All 18 original runtime exports and 27 original types remain intact and backward-compatible. Structured messages require v2, a granted capability, a nonnegative safe `seq`, and `structured: true`; ordinary readers preserve their original `NavigationEvent<T>` union. Accepted `version` is pre-normalized into a bitmask at reader creation, so call `reader.reset(nextEpoch, nextOptions)` to apply a version change even when mutable capability arrays remain live. `reader.stats()` retains its exact 6-key `BridgeDiagnostics` snapshot (`accepted`, `droppedStaleEpoch`, `droppedStaleSeq`, `droppedMissingCap`, `droppedUnknownTab`, `coalescedInsets`) without payloads.

## Migration and rollback

All new capabilities and shared-WebView mode are **strictly opt-in**:

- **Enabling incrementally:**
  1. Start on default per-tab mode (`sharedWebView: false`) with v1 or no bridge.
  2. Opt into `BridgeProvider` with `capabilities: ["navigation", "viewport"]` and wire `syncViewportCSS`.
  3. Add `"chrome"` only after your web UI defaults to showing its own navigation controls and hides them solely on `chrome: "confirmed"` (and restores them on `released` / fallback / termination).
  4. Enable `sharedWebView: true` only after your web router handles `navigate` events and emits `navigated` acknowledgements.
- **Rolling back safely:**
  - **Disable chrome takeover:** remove `"chrome"` from `BridgeProvider.capabilities` (or omit sending `makeChromeConfirmationPayload(status: .confirmed)`). Web pages immediately keep their own controls visible with zero web redeploy.
  - **Disable structured effects:** omit `hapticProvider` / `sheetProvider` or remove `"haptics"` / `"sheet"` from `BridgeProvider.capabilities`.
  - **Pin to protocol v1:** return `[.v1]` from `BridgeProvider.supportedVersions` (Swift) or pass `supportedVersions: [1]` (TypeScript).
  - **Revert to per-tab mode:** set `sharedWebView: false` in `ShellOptions` (or call `makeWebShell(config)`).

## Inputs, outputs, errors, and recovery

| Surface | Inputs | Outputs | Errors / Rejections | Caller recovery |
| --- | --- | --- | --- | --- |
| `ShellConfig.init` | Canonical origin string, optional `allowedOrigins`, 1–5 `Destination`s, `allowLoopback` | Validated `ShellConfig` (`origin`, `webOrigin`, `destinations`) | Throws `ShellConfig.Invalid.origin` or `.destinations` (conforms to `LocalizedError`) | Catch error, display fallback UI or fix config; never use `try!` in production. |
| `NavigationPolicy` | URL / redirect hops / popup / deep link / HTTP status / MIME / `isMainFrame` | `.allow` or `.cancel(Reason)` (or resolved deep link / popup decision) | Cancelled actions leave the current page intact. Cancelled main-frame responses leave an existing committed page and session intact; when the tab has no surviving committed page yet (e.g. initial load), Retry UI is shown. Network failures (offline/DNS) also show Retry UI. Subframe cancellations do not hide the main page. | Ignore `NSURLErrorDomain`/`NSURLErrorCancelled` and `WebKitErrorDomain`/`102`; tap Retry to reload `currentURL` → `lastCommittedURL` → `startURL`. |
| `readIOSBridge` / `negotiateIOSBridge` | Unknown bridge object + optional `supportedVersions` / `requiredCapabilities` | Validated bridge (and negotiated version `1 \| 2`) or `null` | Returns `null` on wrong platform, empty epoch, non-string/missing capability, missing `postMessage`, or unsupported version. | Fall back to plain web navigation without native chrome assumptions. |
| `readNavigationEvent` / `createNavigationEventReader` | Unknown message, active `epoch`, `acceptsTab`, optional `{ capabilities, version, requireSeq, structured }` | Typed `NavigationEvent<T>` (or `BridgeEvent<T>`) or `null` | Returns `null` on stale epoch, mismatched version, unknown tab, missing capability, unsafe theme tokens, non-finite/out-of-range insets, or stale/duplicate `seq` (without advancing `lastSeq`). | Drop rejected messages safely; call `reader.reset(nextEpoch)` after document reload or process termination. |
| `createHandshakeController` / `waitForBridgeHandshake` | Bridge value or getter, `timeoutMs`, `supportedVersions`, `signal` | `Promise<HandshakeResult>` (`mode: "native"` or `mode: "web"`) | Falls back deterministically with `reason`: `"timeout"`, `"missing-bridge"`, `"unsupported-version"`, or `"aborted"` (safe across reentrant `dispose()`/`fallback()` inside `postMessage`). | Continue in plain web mode when `mode === "web"`; call `dispose()` on unmount. |
| `createShellLifecycleController` | `ShellConfig` (`origin`, `mode`, `destinations`, optional `clock`) | Controller with `begin`/`ready`/`commit`/`cancel`, back gestures, recovery, metrics | Rejects duplicate commits, stale epochs, non-main-frame messages, concurrent back gestures, and late callbacks from superseded recoveries. | Keep committed epoch/drafts intact; re-run `beginRecovery()` on termination; call `dispose()` on unmount. |

## Security boundary

Only debug builds may opt into loopback HTTP; never ship `allowLoopback: true` or permissive ATS settings. The navigation policy does not filter subresource requests or implement authentication. Use trusted origins with their own CSP. Neither Swift nor TypeScript exposes generic `eval`, `Function`, arbitrary script, token, cookie, or raw-body bridge interfaces. The app owns its trusted origin, message injection, account storage, persistent drafts, permissions, and device operations; JavaScript checks are advisory and never establish native trust.

## License

Released under the [MIT License](LICENSE).

## Maintainer handoff

See [Contributing](CONTRIBUTING.md) for build, site, and pull request checks. Read the [handoff](docs/HANDOFF.md), [requirements](docs/REQUIREMENTS.md), [roadmap](docs/ROADMAP.md), [architecture](docs/ARCHITECTURE.md), and [test guide](docs/TESTING.md).
