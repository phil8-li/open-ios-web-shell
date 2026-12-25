# API

Every public name, by language. The guides show how to use them: [page client](CLIENT.md), [requests](REQUESTS.md), [drafts](DRAFTS.md), [web views](WEBVIEWS.md). Numbers and error codes are in [Limits](LIMITS.md).

- [Swift: the shell](#swift-the-shell) · [requests and drafts](#swift-requests-and-drafts) · [providers](#swift-providers) · [parts without UIKit](#swift-parts-without-uikit)
- [TypeScript: `./client`](#typescript-client) · [the root entry](#typescript-the-root-entry) · [the model for tests](#typescript-the-model-for-tests)

## Swift: the shell

`import WebShell`. iOS 16 or newer. The parts that do not need UIKit also compile for macOS 13.

| Name | What it does |
| --- | --- |
| `ShellConfig(origin:destinations:allowLoopback:allowedOrigins:)` | Checks and keeps the trusted origin and the tabs. Throws `ShellConfig.Invalid.origin` or `.destinations`, with a text for the developer. |
| `Destination(id:title:path:symbolName:)` | One tab. `symbolName` is an SF Symbol; without it the tab shows a globe. |
| `makeWebShell(_:)`, `makeWebShell(_:options:)` | Makes the tab bar controller. Cast it to `WebShellController`. |
| `WebShellController` | The controller. Its members are below. |
| `ShellOptions` | All options. They are below. |

**The origin** is `https://` and a host, with a port if it is not 443. A path, a query, a login or a final slash is an error. `allowLoopback` also accepts `http://127.0.0.1`, `http://localhost` and `http://[::1]`; use it only in debug builds. Pages of `allowedOrigins` can use the bridge too, so list only origins that you control. `ShellConfig` also has `webOrigin`, `permits(_:)`, `startURL(for:)`, `acceptsDestination(_:)` and `destination(id:)`.

### `WebShellController`

| Member | What it does |
| --- | --- |
| `openDeepLink(_:)` | Selects the tab for the URL and opens it. `false` means that nothing changed: the URL is not trusted, matches no tab, or the app refused it. A page with unsaved text at exactly this address stays as it is. |
| `teardown()` | Stops all loads and timers and releases the web views. A second call does nothing. |
| `saveDraft(_:for:)`, `saveDraftResult(_:for:)` | Saves the app's own draft of a tab. `ShellDraftSaveResult` has `saved`, `failure` (`ShellDraftSaveFailure`), `byteCount`, `maxEntryBytes` and `preservedPreviousDraft`. |
| `storedDrafts` | Every draft, newest first |
| `draft(for:)`, `draft(for:key:)` | The text of the tab's own draft, or the `DraftRecord` that a page saved |
| `clearDraft(for:)`, `clearDraft(for:key:)` | Removes a draft, also one of a tab that no longer exists |
| `removeAllDrafts()` | `async throws`. For sign-out. Also works after `teardown()`. |
| `recoveryState(for:)` | A `ShellRecoveryState`: is the tab healthy, can it load again, and did the user lose text? `hasInMemoryDraft` is `true` for any draft of the tab. |
| `metrics` | [`ShellMetrics`](WEBVIEWS.md#metrics): counters without addresses or text |
| `chromeTakeoverConfirmed`, `activeViewCount`, `activeObserverCount` | For tests and diagnosis |

### `ShellOptions`

| Option | Default | What it does |
| --- | --- | --- |
| `bridgeProvider` | `nil` | Turns the bridge on. The page client, drafts and requests need it. |
| `drafts` | `nil` | `ShellDraftOptions`: pages can save drafts |
| `requestProvider` | `nil` | Your methods for `client.request` |
| `navigationProvider` | `nil` | Allows or refuses a load, and hears of refused links and lost pages |
| `hapticProvider`, `sheetProvider`, `themeProvider` | `nil` | See [providers](#swift-providers) |
| `sharedWebView` | `false` | One web view draws all tabs. The page must answer each tab change. |
| `maxActiveWebViews` | `nil` | [Tab limit](WEBVIEWS.md#choose-a-tab-limit). `nil` keeps each opened tab. |
| `recoversAutomatically` | `false` | Loads the visible page again after WebKit ended its process |
| `websiteDataStore` | `nil` | Your store for cookies and local storage. `nil` keeps them in memory. |
| `handshakeTimeout` | 3 s | How long the shell waits for the page before it treats it as a plain web page |
| `navigationAckTimeout` | `handshakeTimeout` | How long a shared page may take to answer a tab change |
| `allowSameOriginPopupsInPlace` | `false` | Opens `target="_blank"` links of your origin in the same tab. With `false` they do nothing, and `didRefuseNavigation` hears `newWindow`. |
| `texts` | English | `ShellTexts`: `back`, `retry`, `ok`, `cancel` |

## Swift: requests and drafts

| Name | What it is |
| --- | --- |
| `RequestProvider` | Your code: `methods`, `backgroundMethods` (default: none) and `respond(to:)` |
| `ShellRequest` | `id`, `method`, `destinationID`, `url`, `params` (JSON data) and `decode(_:)` |
| `ShellRequestError(_:_:)` | Throw it to choose the `code` (`ShellRequestError.Code`) and the `message` that the page gets |
| `ShellDraftOptions(storage:limits:expiresAfter:storageFailed:)` | Turns drafts on. Without `storage` they stay in memory. |
| `DraftLimits(entryBytes:totalBytes:entries:)` | [Sizes](LIMITS.md#drafts) in UTF-8 bytes. A value outside the range moves to the nearest limit. |
| `DraftPersistence` | A storage of your own: `load`, `save`, `remove`, `removeAll`. [Rules](DRAFTS.md#your-own-storage) |
| `FileDraftStorage(directory:protection:excludedFromBackup:)` | The storage that writes files |
| `DraftRecord` | `destinationID`, `key`, `text`, `revision`, `savedAt` |
| `DraftArchive` | What `load` returns: `records`, `damaged`, `newerFormat` |
| `DraftStorageFailure` | `operation` (`DraftStorageFailure.Operation`: `load`, `save`, `remove`), `destinationID`, `key`, `message`. Never the text. |
| `TextMetrics(_:)` | [Four sizes of one text](DRAFTS.md#four-sizes-of-one-text) |

## Swift: providers

Each one is a protocol. All methods except those of `ThemeProvider`, `HapticProvider`, `SheetProvider` and `RequestProvider` have a default.

| Protocol | Members |
| --- | --- |
| `BridgeProvider` | `handlerName`, `supportedVersions`, `capabilities` (default `["navigation"]`), `makeEpoch()`, `didReceiveValidatedMessage(_:)`, `didFallbackToWeb(destinationID:epoch:)` |
| `NavigationProvider` | `shouldAllowNavigation(_:)`, `didCommitNavigation(_:)`, `didAcknowledgeNavigation(destinationID:epoch:)`, `didRequestExternalURL(_:destinationID:)`, `didRefuseNavigation(_:)`, [`didLosePage(_:)`](WEBVIEWS.md#after-the-system-ends-a-web-process) |
| `ThemeProvider` | `currentTheme()` returns a `ShellTheme`. The shell uses `colorScheme` (`ShellTheme.ColorScheme`: `system`, `light`, `dark`), `accentHex` for the tab bar and `backgroundHex` for the web view. It does not use `tokens`. |
| `HapticProvider` | `requestHaptic(_:destinationID:)` with a `HapticStyle` |
| `SheetProvider` | `requestSheet(id:detents:destinationID:)` with one or two `SheetDetent`. Look the id up in your own list. |

`NavigationContext` has `destinationID`, `url` and `isMainFrame`. `NavigationRefusal` has `url`, `destinationID`, `reason` ([`NavigationRefusal.Reason`](LIMITS.md#failures-that-the-app-hears)) and `isUserTap`. The trusted-origin rule always runs first, so `shouldAllowNavigation` can only refuse more.

### Capabilities

Add a name to `BridgeProvider.capabilities` when both sides support it. Drafts and requests need no capability: the shell adds `drafts` and `requests` when the app has them.

| Name | Direction | Message |
| --- | --- | --- |
| `navigation` | Both | `navigate` with `tab`; the other side answers `navigated` |
| `menu`, `action` | Page to app | `menu`; `action` with `revision` and `id`. They arrive in `didReceiveValidatedMessage`. |
| `haptics` | Page to app, version 2 | `haptic` with `style`: `light`, `medium`, `heavy`, `selection`, `success`, `warning`, `error`. Needs a `hapticProvider`. |
| `sheet` | Page to app, version 2 | `sheet` with `id` and `detents`: `medium`, `large`. Needs a `sheetProvider`. |
| `viewport` | App to page, version 2 | `width` and `height` of the web view, the height that the `keyboard` covers, and the part of the safe area inside the web view: `top`, `right`, `bottom`, `left`. In points. `WebShellController` puts the web view between the bars, so these four are 0. |
| `insets` | App to page | `bottom` is the height that the keyboard covers. Sent only when `viewport` is not possible. |
| `lifecycle` | App to page | `state`: `active`, `inactive`, `background` |
| `theme` | App to page | The root entry can read it. This shell does not send it. |
| `chrome` | App to page, version 2 | `status`: `confirmed`, `released`. Hide your web tab bar only after `confirmed`, and show it again after `released` or when the page works without the app. |

Messages of a hidden tab or an inactive app do nothing. A version 2 page [hears of each refusal](WEBVIEWS.md#messages-that-the-app-did-not-act-on). Number your messages with `seq`.

## Swift: parts without UIKit

Most apps never use these. They are public so that you can test your rules without a web view, or build another container. [A small host with one page](EXAMPLES.md#custom-wkwebview-host-without-uikit)

| Name | What it is |
| --- | --- |
| `WebOrigin` | A checked origin. `trusts(_:)` compares scheme, host and port. |
| `NavigationPolicy` | The rules for links (`action`), frames (`subframe`), redirects (`redirectChain`), responses (`response`), new windows (`popup`) and deep links (`deepLinkDestination`). They answer with a `NavigationPolicy.Decision` and its `Reason`, or a `PopupDecision`. Also `shouldPresentFailure`, `isIgnorableNavigationError`, `isSameDocumentNavigation` and `retryURL`. |
| `BridgeProtocol`, `BridgeProtocolVersion`, `BridgeHandshake` | Version negotiation and the start script |
| `BridgeSession` | The bridge of one document: epoch, version, capabilities, sequence, open tab change |
| `ValidatedBridgeMessage`, `BridgeMessageOutcome`, `BridgeDelivery`, `BridgeRejectionReason` | What a message was, or why it was refused |
| `BridgeFrameInfo` | Where a message came from. Build it from WebKit's `frameInfo`, never from the message. |
| `BridgeDiagnostics`, `BridgeInsets`, `BridgeChromeStatus`, `PendingNavigationRequest` | Values of a session |
| `ShellCoordinator` | The state machine: which document, tab and gesture is current |
| `ShellMode`, `ShellTransition`, `ShellTransitionKind`, `ShellCallbackOutcome` | A load and what a callback did |
| `ShellSelection`, `ShellSelectionAction`, `ShellSelectionSource`, `ShellDeepLink`, `ShellBackGesture`, `ShellMessageResult` | Answers of the coordinator |
| `ShellRect`, `ShellViewport`, `ShellLifecycleState` | Values that go to the page |
| `ShellMemoryState`, `ShellMemoryReason` | Parts of `ShellRecoveryState` |
| `ShellDraftStore` | The small memory store inside `ShellCoordinator`: one text for each tab. Pages and `WebShellController` use the drafts of `ShellDraftOptions`. |
| `ShellReplayEvent`, `ShellReplayMessage`, `ShellReplayReport` | Replay a list of events in a test |

## TypeScript: client

`import { … } from "@phil8-li/open-ios-web-shell/client"`. Three functions and classes, and their types.

| Name | What it does |
| --- | --- |
| `createShellClient(options?)` | Connects the page. Options (`ShellClientOptions`): `tabs`, `onNavigate`, `onEvent`, `onMode`, `onRejected`, `timeoutMs` (1,500), `requestTimeoutMs` (30,000), and `bridge` and `target` for tests |
| `ShellRequestError` | An error with a `code` ([`ShellErrorCode`](LIMITS.md#error-codes)) and a `message` |
| `textMetrics(text)` | A `TextMetrics`: `utf8Bytes`, `utf16Units`, `codePoints`, `graphemes` |

`ShellClient`: `ready`, `mode` (`ShellMode`), `info` (`ShellInfo`), `request(method, params?, options?)`, `draft(key?, options?)`, `dispose()`. `RequestOptions`: `signal`, `timeoutMs`. `RejectedMessage`: `of`, `reason`, `ref`.

`DraftEditor`: `key`, `status` ([`DraftStatus`](CLIENT.md#draft-statuses)), `load()`, `update(text)`, `flush()`, `overwrite(text)`, `clear()`. `DraftOptions`: `tab`, `coversPage`, `delayMs` (250), `onStatus`. `DraftDetail`: `revision`, `current`, `limit`, `size`, `max`, `error`. `StoredDraft`: `text`, `revision`, `savedAt`, `stored`.

## TypeScript: the root entry

`import { … } from "@phil8-li/open-ios-web-shell"`. The parts under the client, unchanged since 0.1.0. Use them if you write your own connection. [Examples](EXAMPLES.md#without-the-client)

| Name | What it does |
| --- | --- |
| `readIOSBridge`, `negotiateIOSBridge`, `negotiateProtocolVersion`, `SUPPORTED_PROTOCOL_VERSIONS` | Check the object that the app put in the page. `null` means: no usable app. Types: `IOSBridge`, `ReadBridgeOptions`, `NegotiatedBridge`, `BridgeProtocolVersion`. |
| `createHandshakeController`, `waitForBridgeHandshake` | Connect, or fall back to the web after `timeoutMs`. The result has `mode: "native"`, or `mode: "web"` with a `reason`: `timeout`, `missing-bridge`, `unsupported-version`, `aborted`. Types: `HandshakeController`, `HandshakeControllerOptions`, `WaitForBridgeHandshakeOptions`, `HandshakeResult`, `HandshakeState`, `HandshakeFallbackReason`. |
| `createTabGuard` | Accepts only your tab ids |
| `createNavigationEventReader`, `readNavigationEvent`, `readNavigationBatch`, `currentMessage` | Check messages of the app. `null` means: ignore it. A reader also refuses a number that it saw before; call `reset` for a new document. Types: `NavigationEventReader`, `BatchReader`, `NavigationEventReaderOptions`, `ReadNavigationEventOptions`, `CurrentMessageOptions`, `BatchOptions`, `NavigationEvent`, `BridgeEvent`, `BridgeDiagnostics`, `ThemeColorScheme`. |
| `postNativeRequest`, `EVENT_CAPABILITY`, `STRUCTURED_CAPABILITY` | Send a haptic or a sheet message. Types: `NativeRequest`, `HapticStyle`, `SheetDetent`. |
| `syncViewportCSS` | Writes a `ViewportEvent` to the CSS variables `--webshell-width`, `-height`, `-top`, `-right`, `-bottom`, `-left` and `-keyboard`. A `ChromeEvent` says who shows the tab bar. |
| `isValidOrigin`, `createOriginMatcher`, `resolveDeepLink`, `isSameDocumentNavigation`, `classifyPopupIntent`, `resolveRetryUrl` | The URL rules of the app, for a page that wants to know them early. Types: `OriginValidationOptions`, `ShellOriginOptions`, `ShellDestination`, `PopupIntent`. |
| `createWarmTabStateStore` | A small store in page memory: at most `maxTabs` drafts, the oldest goes first. It ends with the page. For text that must survive, use `client.draft`. Types: `WarmTabState`, `WarmTabSnapshot`, `WarmTabStoreOptions`, `WarmTabByteAccounting`, `WarmTabSaveResult`, `WarmTabSaveFailureReason`. |

## TypeScript: the model for tests

A copy of the app's state machine, without WebKit. Use it to test how your page behaves. It is not the app, and its times are not real.

| Name | What it does |
| --- | --- |
| `createShellLifecycleController` | The model: loads, tab changes, Back, a killed process, drafts. Types: `ShellConfig`, `ShellLifecycleController`, `ShellState`, `ShellTransition`, `ShellFrameInfo`, `ShellViewport`, `ShellLifecycle`, `LifecycleClock`, `ShellRecoveryState`, `ShellMemoryState`, `ShellMemoryReason`. |
| `createLifecycleTestHarness` | The model with a clock that you move, and an app of version 1, version 2 or none. Type: `LifecycleTestOptions`. |
| `replayShellEvents` | Runs a list of `ShellReplayEvent` and returns the counters and the last state |
