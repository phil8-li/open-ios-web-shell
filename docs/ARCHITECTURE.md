# Architecture

## Source of truth

Start in `Sources/WebShell/`, `Example/App/`, and `src/index.ts`:

- [WebOrigin.swift](../Sources/WebShell/WebOrigin.swift) — Canonical HTTPS (and debug-only loopback HTTP) origin parsing, non-loopback FQDN/TLD validation, raw authority credential/backslash rejection, and effective-port comparison.
- [ShellConfig.swift](../Sources/WebShell/ShellConfig.swift) — Trusted primary origin, optional `allowedOrigins` allowlist, and 1–5 destination configuration (`webOrigin`, `permits(_:)`, `Invalid: LocalizedError`).
- [NavigationPolicy.swift](../Sources/WebShell/NavigationPolicy.swift) — Platform-neutral navigation action, redirect chain, popup (`target="_blank"`), deep-link resolution, main-frame/subframe response, same-document fragment/back-forward detection, cancellation-error filtering, and retry-URL policy.
- [BridgeProtocol.swift](../Sources/WebShell/BridgeProtocol.swift) — Platform-neutral v1/v2 version negotiation, JSON-safe bootstrap script generation, `BridgeFrameInfo` validation, and `BridgeSession` (epoch, monotonic `seq`, duplicate handshake rejection, `"navigated"` ack, opt-in v2 `"chrome"` takeover confirmation, `"lifecycle"` payloads, timeout fallback, payload-free `BridgeDiagnostics`).
- [ShellCoordinator.swift](../Sources/WebShell/ShellCoordinator.swift) — Platform-neutral transition state machine (`begin`, `ready`, `commit`, `cancel`), provisional-vs-committed epoch isolation, single-step back gesture tracking, native-confirmed chrome takeover gating, recovery and mid-recovery interruption handling, `ShellDraftStore` (`saveWithResult`, 65,536 UTF-8 byte cap, 5-entry cap, empty-ID rejection), `ShellRecoveryState` (recoverable process vs. unrecoverable memory distinction), `ProvisionalNavigationTracker`, `ShellRect.keyboardOverlap`, `ShellViewport`, observer/view accounting, and deterministic replay harness (`ShellReplayEvent` / `ShellReplayReport`).
- [Providers.swift](../Sources/WebShell/Providers.swift) — Opt-in `ShellOptions`, `BridgeProvider`, `ThemeProvider` (`ShellTheme`), `NavigationProvider` (`NavigationContext`, `didRequestExternalURL`), `HapticProvider` (`HapticStyle`), and `SheetProvider` (`SheetDetent`).
- [WebShell.swift](../Sources/WebShell/WebShell.swift) — iOS-only `WebShellController` (`UITabBarController` subclass) returned by `makeWebShell(_:)` and `makeWebShell(_:options:)`, supporting per-tab (default) and opt-in shared `WKWebView` modes, provisional bootstrap scripts staged in `didStartProvisionalNavigation` (falling back to the allowed main-frame action URL when `WKWebView.url` is `nil`), single-consumption main-frame response cancellation, `WKUIDelegate` popup/dialog handling, token-tracked observer teardown, `openDeepLink(_:)`, host-managed draft storage (`saveDraft`/`saveDraftResult`/`draft`/`clearDraft`), `recoveryState(for:)`, and memory-warning eviction of clean inactive hosts (tabs where a keyboard has appeared are treated as potentially holding a draft).
- [src/index.ts](../src/index.ts) — Single-file TypeScript bridge validation, v1/v2 negotiation, capability and monotonic `seq` enforcement, handshake controller with timeout/web fallback, `"navigated"` acknowledgement, origin parity helpers, bounded warm tab state store (`setDetailed`, `peek`, `"json-entry"` default and `"utf8-draft"` parity mode), opt-in v2 `"chrome"` event, deterministic shell lifecycle controller with true per-tab committed session isolation (`saveDraftDetailed`, `getRecoveryState`, `evictCleanInactive`), replay engine, and injectable lifecycle test harness.

The offline demo (`Example/App/Demo.swift` + `Example/web/`) guards loopback HTTP under `#if DEBUG`, falls back to canonical HTTPS in Release, and serves 5 zero-account, zero-network offline destinations.

## Transition & lifecycle state diagrams

Both modes separate **provisional** (in-flight) navigation from **committed** document state. A provisional navigation carries its own `(transitionId, provisionalEpoch)`. `begin` never mutates or invalidates the committed epoch, `commit` promotes only a matching `(transitionId, epoch)` atomically (dropping duplicates and stale epochs), and `cancel` discards only provisional state while keeping the committed epoch, focus, and drafts intact.

### 1. Shared WKWebView mode (`sharedWebView: true`)

```mermaid
stateDiagram-v2
    [*] --> ColdStart
    ColdStart --> Provisional : begin(tab, t1, e1)
    Provisional --> Ready : ready(t1, e1)
    Provisional --> Committed : cancel(t1, e1) [restore committed script & epoch]
    Provisional --> ColdStart : fail / cancel (no prior commit)
    Ready --> Committed : commit(t1, e1) [promote e1; drop dup/stale]
    Ready --> Committed : cancel(t1, e1) [discard provisional only]

    state Committed {
        [*] --> HandshakePending
        HandshakePending --> NativeActive : handshake accepted (v1/v2)
        HandshakePending --> WebFallback : timeout / unsupported / aborted
        NativeActive --> ChromeConfirmed : v2 + "chrome" + chrome:confirmed
        ChromeConfirmed --> NativeActive : chrome:released / epoch rotate
        NativeActive --> BackGesture : beginBackGesture()
        ChromeConfirmed --> BackGesture : beginBackGesture()
        BackGesture --> BackGesture : reject concurrent back (<= 1 step)
        BackGesture --> Committed : cancelBackGesture() [keep focus & epoch]
        BackGesture --> NativeActive : commitBackGesture() [pop <= 1]
    }

    Committed --> PendingAck : native tab switch (navigate + seq)
    PendingAck --> Committed : navigated ack (matching tab & seq)
    PendingAck --> Provisional : ack timeout [load destination URL]
    Committed --> Committed : web navigate [sync tab, no echo]

    Committed --> Terminated : WebContentProcessDidTerminate\n[invalidate session, revoke chrome]
    Provisional --> Terminated : WebContentProcessDidTerminate\n[revoke chrome, clear provisional]
    PendingAck --> Terminated : WebContentProcessDidTerminate
    Terminated --> Recovering : beginRecovery(tR, eR)\n[restore lastCommittedURL + draft]
    Recovering --> Ready : ready(tR, eR)
    Recovering --> Provisional : interrupted by tab switch / deep link\n[supersede tR; reject late tR callbacks]
    Recovering --> Terminated : interrupted by 2nd termination\n[supersede tR; revoke chrome]
    Recovering --> BackgroundPaused : interrupted by background
    BackgroundPaused --> Recovering : foreground resume -> beginRecovery
```

ASCII summary (for plain-text viewers):

```text
[ColdStart] --begin(t1,e1)--> [Provisional] --ready--> [Ready] --commit--> [Committed (e1)]
                                    |                     |                      |  ^
                                    +---cancel------------+---(keep old e0)------+  |
                                                                                    |
  Inside [Committed]:                                                               |
    HandshakePending --handshake(v1/v2)--> NativeActive --chrome:confirmed(v2)--> ChromeConfirmed
           |                                    |  ^                                    |
     timeout/abort                              |  +----chrome:released / reload--------+
           v                                    |
      WebFallback (web chrome visible)          +--beginBackGesture--> [BackGesture]
                                                                         |--cancel--> keep focus/epoch
                                                                         +--commit--> pop <= 1 level

  Tab switch (shared mode):
    Committed --navigate(tab,seq)--> PendingAck --navigated(tab,seq)--> Committed (no reload)
                                         +--ack timeout--> begin(load URL) -> Provisional
    Web-initiated navigate(tab): sync native selected tab without re-emitting navigate (no echo).

  Termination & recovery:
    Any active state --WebContent terminated--> Terminated (session invalid, chrome = false)
      --beginRecovery(tR,eR)--> Recovering --ready/commit--> Committed (eR, draft preserved)
                                    |
                                    +--interrupted (switch / deep link / bg / 2nd terminate)
                                       -> tR superseded; late callbacks for tR/eR rejected.
```

### 2. Per-Tab WKWebView mode (`sharedWebView: false`, default)

Each configured destination (1–5) has an independent slot lazily instantiated on first visit, with its own `WKWebView`, back/forward stack, `BridgeSession`, and `lastCommittedURL`. All tabs share one `WKWebsiteDataStore.nonPersistent()` store.

```mermaid
stateDiagram-v2
    [*] --> Unloaded : lazy slot (0 active views)
    Unloaded --> Provisional : tab selected -> create host + begin(t1, e1)
    Provisional --> Ready : ready(t1, e1)
    Provisional --> ActiveCommitted : cancel(t1, e1) [prior commit preserved]
    Ready --> ActiveCommitted : commit(t1, e1)

    ActiveCommitted --> InactiveCommitted : user selects another tab\n[gate UI-affecting msgs]
    InactiveCommitted --> ActiveCommitted : user returns to tab\n[preserve history & draft]
    InactiveCommitted --> Evicted : memory warning (clean inactive slot)
    Evicted --> Provisional : tab selected again -> reload lastCommittedURL

    ActiveCommitted --> BackGesture : beginBackGesture()
    BackGesture --> ActiveCommitted : cancelBackGesture() / commitBackGesture() (<= 1)

    ActiveCommitted --> Terminated : WebContentProcessDidTerminate\n[invalidate slot session, revoke chrome]
    InactiveCommitted --> Terminated : WebContentProcessDidTerminate
    Terminated --> Recovering : beginRecovery(tR, eR)
    Recovering --> Ready : ready(tR, eR)
    Recovering --> InactiveCommitted : user switches away\n[tR superseded; late callback rejected]
    Recovering --> Terminated : 2nd termination [tR superseded]
```

ASCII summary (per-tab mode):

```text
[Unloaded] --select tab--> [Provisional] --ready--> [Ready] --commit--> [ActiveCommitted]
                                 |                     |                    |        ^
                                 +-------cancel--------+--(keep old e0)-----+        |
                                                                          select    return
                                                                           other     to tab
                                                                            tab      |
                                                                             v       |
                                                                        [InactiveCommitted]
                                                                             |
                                                             memory warning  | (clean only)
                                                                             v
                                                                         [Evicted] --select--> reload

  Visibility gating:
    Inactive/background tabs cannot hijack active navigation or dispatch UI-affecting
    messages (navigate, menu, action, haptic, sheet).

  Termination & recovery:
    Active/Inactive --terminated--> Terminated (session invalid, chrome = false)
      --beginRecovery(tR,eR)--> Recovering --ready/commit--> ActiveCommitted
      --interrupted (tab switch / deep link / bg / 2nd termination)--> supersede tR
```

## Native-confirmed chrome takeover

Web controls (such as a bottom web tab bar) remain visible by default across plain browsers, protocol v1, handshake timeout, fallback, and termination. A web page may hide its own navigation controls **only** when all of the following hold on the active committed epoch:

1. Negotiated protocol version is `v2`.
2. The `chrome` capability was negotiated and granted.
3. Native explicitly sent `{ type: "chrome", status: "confirmed", version: 2, epoch, seq }` after handshake completion.

Takeover immediately reverts to `false` (restoring web controls) on `chrome: "released"`, `invalidate()`, epoch rotation / new document load, handshake timeout, fallback, or WebContent process termination.

## Parity rules (Swift and TypeScript)

- **`isSameDocumentNavigation`:** When `!isReload && hasActiveSession` and scheme, host, effective port, path, and query match (case-insensitive scheme/host, normalized default ports): `#a -> #b` and `no-frag -> #b` return `true`; `#a -> no-frag` returns `true` only when `isBackForward == true` (so a plain link to the base page still loads); identical URL + fragment returns `false`.
- **Deep links:** Must pass the trusted origin allowlist (`webOrigin` or `allowedOrigins`). Rejects paths containing `..`, `.`, `//`, `%2F`, `%5C`, or control characters before matching. Matches the longest destination path on a segment boundary (e.g. `/guide` matches `/guide`, `/guide/`, `/guide/x`, not `/guides`). Falls back to a configured root `/` destination if present, otherwise returns `nil` / `null`.
- **Keyboard and viewport:** v2 `viewport` carries `keyboard` overlap against web view bounds (`0...16384`) and safe-area `top/right/bottom/left` (`0...1000`); `ShellViewport.effectiveBottomInset` exposes `max(safeArea.bottom, keyboard)`. When v2 + `viewport` is negotiated, native sends `viewport` only. Legacy `insets` (`bottom` = keyboard overlap clamped to `0...1000`) is sent only when `viewport` is unavailable, avoiding double safe-area padding on existing v1 pages.
- **Origin authority hygiene:** Both Swift `WebOrigin` and TypeScript `isValidOrigin` reject raw authority credentials (`@`), backslashes (`\`), raw percent escapes (`%`) inside authorities (encoded path/query/hash remain valid), ASCII control characters, spaces, and empty ports.

## Security boundary

- **Host ownership:** The native app owns its trusted origin(s), message handler registration, bootstrap script injection, authentication, account storage, persistent drafts, permissions, and device operations (haptics, sheets, alerts).
- **Zero generic bridge surface:** Neither Swift nor TypeScript exposes generic `eval`, `Function`, arbitrary script execution, auth-token/cookie access, authorization headers, or raw request/response body APIs. Structured v2 requests are strictly allowlisted opaque messages (`haptic`, `sheet`, `viewport`, `chrome`).
- **Fail-closed frame and origin validation:** JavaScript checks are advisory and never establish native trust. Native `NavigationPolicy` always runs before any opt-in `NavigationProvider`. Inbound `WKScriptMessage` deliveries validate `isMainFrame`, request URL, and security origin (`BridgeFrameInfo`); non-main-frame and untrusted-origin messages are rejected as `.untrustedFrame`.
- **Loopback restriction:** HTTP loopback (`localhost`, `127.0.0.1`, `[::1]`) requires explicit `allowLoopback: true` and must stay confined to `#if DEBUG` builds.
- **Observer and view lifetime:** NotificationCenter observers (keyboard, `UIApplication` lifecycle) and KVO (`canGoBack`) are token-tracked and removed deterministically on `teardown()` and `deinit`. `WKUIDelegate` returns `nil` from `createWebViewWith` so unmanaged `WKWebView` instances cannot accumulate.
- **Persistence:** `createWarmTabStateStore` is a bounded in-memory LRU (default `maxTabs: 5`, `maxEntryBytes: 65536`), never a persistence engine. Apps persisting snapshots must store only approved drafts, scope them to account and origin, clear on sign-out, and never store credentials or bridge epochs.

## Composition

[Open Design System](https://github.com/phil8-li/open-design-system) — Optional theme tokens must not become a requirement for a web host. Theme token values are validated to reject control characters and unsafe CSS constructs (`;`, `{`, `}`, `url(`, `expression(`).

Treat the exported contract as the integration point. Keep optional adapters separate from the core. A breaking change needs a migration example and a way to read existing data.
