# Compatibility

This document defines version support across page libraries, native app builds, Apple operating systems, Node.js, and on-disk drafts during upgrades, downgrades, and rollbacks.

## Page and app version matrix

Protocol 2 is extended additively in 0.2.0. No existing 0.1.0 message shape, Swift enum case, or `.` package export changes.

| Web page | Native app | Result |
| --- | --- | --- |
| 0.1.0 (`@phil8-li/open-ios-web-shell`) | 0.1.0 (`WebShell` 0.1.0) | Works as shipped in 0.1.0. Protocol v1 or v2 handshake, one-way messages, memory-only host drafts. |
| 0.1.0 (`@phil8-li/open-ios-web-shell`) | 0.2.0 (`WebShell` 0.2.0) | Works without page changes. Negotiates v2, survives Back (`bfcache`) because the shell resumes the document's session, and ignores `rejected` notices (`readNavigationEvent` / `createNavigationEventReader` return `null` without consuming `seq`). |
| 0.2.0 (`@phil8-li/open-ios-web-shell/client`) | 0.1.0 (`WebShell` 0.1.0) | Connects in `native` mode using the legacy `handshake` message (`client.info` is `null`). `client.request()` rejects with `ShellRequestError("no-shell")`. `client.draft()` reports status `"unsaved"` and never throws on `update` / `flush`. |
| 0.2.0 (`@phil8-li/open-ios-web-shell/client`) | 0.2.0 (`WebShell` 0.2.0) | Full v2 protocol with `shell.hello`, correlated `request()` / `cancel`, `draft.load` / `draft.save` / `draft.remove`, `rejected` notices, and safe tab release when `coversPage: true`. |
| 0.1.0 or 0.2.0 | No native app (plain browser) | Falls back cleanly to `mode: "web"`. Web navigation controls stay visible. `client.request()` rejects with `"no-shell"` and drafts report `"unsaved"` with no uncaught error. |

Run `node compatibility.mjs --strict` (or `npm run test:compatibility`) to verify all five pairs against the recorded `300d5ea` (0.1.0) build and `fixtures/requests.json`.

## Operating system and toolchain support

| Platform / runtime | Minimum | Notes |
| --- | --- | --- |
| iOS (Swift package & `Example/Demo`) | iOS 16.0 | UIKit shell (`WebShellController`), `WKWebView.interactionState`, `WKScriptMessageHandlerWithReply`. Automated `performAccessibilityAudit` in `DemoUITests` requires iOS 17.0+. |
| macOS (`swift test` & live WebKit runtime tests) | macOS 15.0 | `ShellRuntime`, `WebViewHost`, `RequestCenter`, and `FileDraftStorage` compile and run on macOS with a real `WKWebView`. UIKit chrome (`WebShellController`) remains `#if os(iOS)`. |
| Swift | Swift 6.0 | Strict concurrency (`Sendable`, `@MainActor`) enforced across all public APIs. |
| Node.js (npm package & test scripts) | `>= 24.0.0` | `engines.node` is `>=24.0.0`. Tests are also checked on Node 22 and Node 26 for awareness; Node 24 is the supported floor. |
| Browser (for `./client`) | Safari 16+ / iOS 16+ WKWebView | Uses standard ES modules, `TextEncoder`, `AbortSignal`, `EventTarget`, and `Intl.Segmenter` (required by `textMetrics`; throws a clear error if absent). |

## Additive API guarantees

- Existing exports of `@phil8-li/open-ios-web-shell` stay at the exact 25 runtime exports and types from 0.1.0.
- The new page client lives at its own subpath export: `@phil8-li/open-ios-web-shell/client`.
- Existing Swift enums (`ValidatedBridgeMessage`, `BridgeRejectionReason`, `NavigationPolicy.Reason`, `ShellReplayEvent`, `ShellDraftSaveFailure`) add no new cases so exhaustive host `switch` statements keep compiling.
- New `ShellOptions` fields (`drafts`, `requestProvider`, `websiteDataStore`, `recoversAutomatically`, `texts`) are mutable `var` properties with defaults, not new `init` parameters.
- Without new options enabled, a 0.1.0 host sees existing defaults: non-persistent `WKWebsiteDataStore`, in-memory drafts only, manual Retry after crashes, and no request methods.

## Behavioral fixes in 0.2.0

A few 0.1.0 defects change default behavior when upgrading to 0.2.0:

- Deep links to the currently open URL no longer reload a page that holds unsaved text (`ShellDeepLink.keepsPage`).
- Restored `bfcache` pages keep their document session and text state instead of silently losing their bridge or being evicted as clean.
- Repeating a v2 `action` message without `seq` that matches the previous `revision` and `id` is now rejected as stale. Add monotonic `seq` to intentional v2 action repeats.
- Subframe policy (`NavigationPolicy.subframe`) allows `about:srcdoc`, `about:blank`, and same-origin `blob:` frames.
- Main-frame navigations refused by policy report to `NavigationProvider.didRefuseNavigation(_:)` instead of failing silently. Links with `download` are refused and reported rather than replacing the page.
- TypeScript lifecycle model (`createShellLifecycleController`) parity with Swift `ShellCoordinator`:
  - `beginTransition` and `routeDeepLink` now start loads while `lifecycle` is `"inactive"` or `"background"` (0.1.0 returned `null` and `false`), while `beginRecovery` continues to return `null` in `"background"`.
  - Entering `"background"` now discards only unfinished `"recovery"` and `"back"` transitions instead of cancelling every pending load.
  - Non-same-document `commitTransition` (including recovery) now clears `focus` and `selection`, and forgets text of the old document, so a freshly committed or recovered unedited document is not treated as holding unsaved edits.
  - `getRecoveryState(tab).reason` is now `"unsaved-webcontent-lost"` also when an older draft exists but the user typed after it (`hasInMemoryDraft` is then `true`). The reason stays until that tab has a page again.
  - Terminating a process during a provisional load now records that pending target URL for `getRecoveryState().recoveryUrl` and `beginRecovery()` so Retry returns to the requested page rather than the previous committed page.

## Upgrade, downgrade, and rollback for drafts

### Upgrading from 0.1.0 to 0.2.0

1. Update the Swift package and npm package to 0.2.0. Existing 0.1.0 host and page code continues to compile and run.
2. Opt in to persistent drafts by setting `options.drafts = ShellDraftOptions(storage: FileDraftStorage(directory: ...))` on the host, and switch editors to `@phil8-li/open-ios-web-shell/client`.
3. Each draft is stored as one file (`<sha256(destinationID + U+0000 + key)>.draft`) with a JSON header (`format: "webshell-draft"`, `version: 1`, `bytes`, `sha256`) followed by a line feed and the JSON `DraftRecord`. Writes use a temporary file, `F_BARRIERFSYNC`, and atomic rename.

### Turning features off without downgrading

- Remove `options.drafts` or `options.requestProvider` from `ShellOptions`.
- On the next `shell.hello`, pages receive `limits.draftBytes: 0` or an empty `methods` array and degrade cleanly (`draft` status `"unsaved"`, `request` error `"unsupported"`). Existing draft files on disk are not deleted.

### Downgrading from 0.2.0 to 0.1.0 (rollback)

- **On-disk files are preserved.** 0.1.0 does not read or delete the draft directory. Nothing is erased during a rollback.
- **Limitation while on 0.1.0:** calling `WebShellController.clearDraft(for:)` in 0.1.0 only clears 0.1.0's in-memory store; it does not remove files written earlier by 0.2.0's `FileDraftStorage`.
- **Re-upgrading to 0.2.0:** when the app moves forward to 0.2.0 again, `FileDraftStorage.load()` finds the preserved files and restores them (subject to any `expiresAfter` option).
- **Forward format safety:** if a future release writes a draft file with `version > 1`, 0.2.0 counts it in `DraftArchive.newerFormat` and leaves the file untouched. Damaged files that fail checksum verification are renamed to `*.damaged` (keeping the newest 16) rather than deleted silently.
- **Never clear user draft data as an upgrade or rollback step.**
