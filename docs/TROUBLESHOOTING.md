# Troubleshooting

Each entry has a symptom, the cause and the repair. For an error code or a callback, use [Limits and errors](LIMITS.md).

## Mode stays `web` (bridge never connects)

**Symptom:** `client.ready` resolves to `"web"`, `client.mode` stays `"web"`, and web navigation controls stay visible inside the iOS app.

**Cause:**
1. `options.bridgeProvider` was not set on `ShellOptions` (bridge injection is opt-in).
2. The page URL does not match `ShellConfig.origin` (scheme, host, or port mismatch, or `allowLoopback: false` with `127.0.0.1`).
3. The page is served via a plain browser or a Release build where the demo bridge is disabled.
4. The page script started after `ShellOptions.handshakeTimeout` (default 3 s) or `ShellClientOptions.timeoutMs` (default 1.5 s).

**Repair:**
1. Set `options.bridgeProvider` on `ShellOptions` and confirm `ShellConfig.origin` matches the exact page origin (including `http://127.0.0.1:8080` and `allowLoopback: true` for local development).
2. If the script loads slowly over a network, keep `createShellClient()` active: a late `shell.hello` reply still transitions `mode` from `"web"` to `"native"` and calls `onMode("native")`.
3. In `Example/Demo`, confirm the **Bridge** switch is on and that you started `node Example/serve.mjs --port 8080` (not only static files without `/lib/`).

## Draft status is `conflict`

**Symptom:** `editor.flush()` returns `"conflict"` and `onStatus` receives `("conflict", { revision, current })`. Further `update()` calls pause saving.

**Cause:** The revision of the stored draft in the app is newer than the editor's `base` revision, and the stored text differs from what the editor sent. Common reasons:
1. The page called `editor.update()` without calling `await editor.load()` first while an older saved draft already existed on disk.
2. Another view, tab, or host call (`WebShellController.saveDraft`) updated or removed the same `(tab, key)` draft.
3. A draft was cleared (`draft.remove`), advancing its revision, and a late save arrived with the old `base`.

**Repair:**
1. Always call `await editor.load()` when mounting the editor and show any stored text to the user before editing (never send it automatically).
2. When `"conflict"` occurs, present `detail.current` to the user: call `await editor.load()` to adopt the stored draft, or `await editor.overwrite(editorText)` after the user chooses to replace it.

## Draft status is `refused`

**Symptom:** `editor.flush()` returns `"refused"`, `onStatus` receives `("refused", { limit, size, max })`, and the previous stored draft stays unchanged.

**Cause:** The draft is over one of the [draft limits](LIMITS.md#drafts), and `limit` names it. The limits count UTF-8 bytes: most Chinese, Japanese and Korean characters take 3, and an emoji takes 4 or more.

**Repair:**
1. Show the exact gap to the user (for example, `"Not saved: ${detail.size - detail.max} bytes too long"`) and keep the editor text intact without truncating it.
2. Use `textMetrics(text).utf8Bytes` to show a live byte counter if your editor allows large notes.
3. If your app legitimately needs larger drafts, raise `ShellDraftOptions(limits: DraftLimits(entryBytes: ..., totalBytes: ..., entries: ...))`.
4. For `"entries"` or `"total-bytes"`, call `await editor.clear()` on sent or obsolete drafts, or `clearDraft(for:key:)` from the host.

## Tapping a link does nothing

**Symptom:** The user taps an external URL, a `mailto:`/`tel:` link, a `download` link, a link of your own site with `target="_blank"`, or a link that redirects outside the trusted origin, and the web view stays on the current page.

**Cause:** `NavigationPolicy` blocks untrusted origins, external schemes, downloads, and disallowed HTTP statuses on the main frame so untrusted content never inherits the native bridge. It also opens no second window, so a link of your own site that asks for one is refused with `newWindow`. Without a `NavigationProvider.didRefuseNavigation(_:)` handler, the refusal is silent to the user.

**Repair:**
1. Implement `NavigationProvider.didRefuseNavigation(_ refusal: NavigationRefusal)` and attach the provider to `options.navigationProvider`.
2. Inspect `refusal.reason` and `refusal.isUserTap`: for `.untrustedOrigin`, `.externalScheme`, or `.download` with `isUserTap == true`, ask the user before calling `UIApplication.shared.open(url)` (as `Example/App/Demo.swift` does with `"Open in Safari?"`). Never auto-open external URLs when `isUserTap == false` (background redirects).
3. For `.newWindow`, remove `target="_blank"` from links of your own site, or set `options.allowSameOriginPopupsInPlace = true`.
4. For trusted embedded HTML (`<iframe srcdoc>` or same-origin `blob:`), verify you are on 0.2.0, where `NavigationPolicy.subframe` allows `about:srcdoc`, `about:blank`, and same-origin `blob:`.

## Tab reloads unexpectedly (or loses typed text)

**Symptom:** Returning to a tab reloads the page from scratch instead of showing the warm view, or typed text disappears after a memory warning or deep link.

**Cause:**
1. The page did not use `@phil8-li/open-ios-web-shell/client` with `draft(..., { coversPage: true })` and `options.drafts`, or a deep link targeted a different URL than the current document.
2. Under memory pressure (`maxActiveWebViews` or `didReceiveMemoryWarning`), clean tabs are released and restored via `WKWebView.interactionState` (up to 512 KiB). If the snapshot exceeded 512 KiB, the tab returns by URL only, so only confirmed drafts saved via `client.draft()` return.
3. `options.websiteDataStore` was left at its default (`WKWebsiteDataStore.nonPersistent()`), so `localStorage` and cookies do not persist across shell rebuilds.

**Repair:**
1. Wire `options.drafts = ShellDraftOptions(storage: FileDraftStorage(directory: ...))` on the host and `client.draft(key, { coversPage: true })` on the page, and load the draft on page start.
2. Implement `NavigationProvider.didLosePage(_:)` and tell the user when `reason` is `.unsavedWebContentLost`. With `recoversAutomatically`, nothing else shows that text is gone.
3. Only pass `coversPage: true` when that draft covers all unsaved input on the page; otherwise keep `coversPage: false` so the shell never releases a tab holding other unsaved input.
4. If your web app relies on persistent cookies or `localStorage`, provide a persistent store via `options.websiteDataStore`.

## An empty band above or below the page

**Symptom:** The page starts about 44 points below the title bar, or has too much space at the bottom.

**Cause:** Version 0.1.0 sent the safe area of the whole screen in `viewport`, although the web view already lies inside it. A page that adds `--webshell-top` and `--webshell-bottom` as padding then has the space twice.

**Repair:** [Update the app](MIGRATION.md#what-is-different-without-any-new-option). The page needs no change.

## Retry button appears

**Symptom:** The web view hides and a native **Retry** button appears on screen.

**Cause:**
1. The main-frame load failed (local server stopped, offline network, TLS error, or HTTP error response).
2. WebKit terminated the `WebContent` process (`webViewWebContentProcessDidTerminate`), typically due to iOS memory pressure or a renderer crash.
3. `options.recoversAutomatically` is `false` (the default), or automatic recovery hit its circuit breaker (3 kills within 60 seconds for the same tab).

**Repair:**
1. Check that the origin server is reachable (`node Example/serve.mjs --port 8080` for local development) and tap **Retry**.
2. Retry reloads the current history entry when available, preserving route and scroll position; any confirmed draft reloads through `editor.load()`.
3. To reload automatically after occasional WebContent kills without making the user tap Retry, set `options.recoversAutomatically = true` on `ShellOptions`.

## Page stays stuck on the old tab (shared WebView mode)

**Symptom:** In shared-WebView mode (`options.sharedWebView = true`), tapping another native tab pauses and then jumps back to the previous tab, and the host receives `didRefuseNavigation` with reason `.unansweredTabChange`.

**Cause:** The page holds unsaved text (not marked `covered`) and did not acknowledge the native `navigate` message with `navigated` before `navigationAckTimeout`. Because replacing a live page with unsaved text would destroy user input, the shell refuses the replacement and restores the native tab selection to match the page on screen.

**Repair:**
1. Register `onNavigate` in `createShellClient({ tabs: [...], onNavigate: async (tab) => { ... } })` and ensure the callback renders the requested tab and resolves promptly without throwing.
2. Confirm that `tabs` passed to `createShellClient` includes every destination ID configured in `ShellConfig.destinations`.
3. If the page runs heavy synchronous JavaScript on tab change, move that work off the main turn or mark the editor's draft with `coversPage: true` so the shell knows the text is safely backed up.
4. If the page does not support in-document tab switching, use the default per-tab mode (`sharedWebView = false`).

## A request fails

**Symptom:** `client.request(method, params)` rejects with a `ShellRequestError`.

**Repair:** look up `error.code` in [Error codes](LIMITS.md#error-codes). It says for each code whether your method may have run, and what the app and the page should do.

## A page does nothing in the app after Back

This was a defect of 0.1.0: the app refused each message of the page. [Update the app](MIGRATION.md#upgrade); the page needs no change.

## `npm install` puts the package in another folder

npm looks for the nearest parent folder with a `package.json` or a `node_modules` folder. Run `npm init -y` in your folder first.

## `swift test` stops with "Killed: 9"

The Mac does not allow programs that were built on it, for example because of a company policy. This is not a failure of the package. Run the tests on another Mac, or let the `Test` workflow of your fork run them.
