# Troubleshooting

Each entry lists the symptom you see, its root cause, and the concrete repair.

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

**Cause:** The stored draft revision on the host is newer than the editor's `base` revision, and the stored text differs from what the editor sent. Common reasons:
1. The page called `editor.update()` without calling `await editor.load()` first while an older saved draft already existed on disk.
2. Another view, tab, or host call (`WebShellController.saveDraft`) updated or removed the same `(tab, key)` draft.
3. A draft was cleared (`draft.remove`), advancing its revision, and a late save arrived with the old `base`.

**Repair:**
1. Always call `await editor.load()` when mounting the editor and show any stored text to the user before editing (never send it automatically).
2. When `"conflict"` occurs, present `detail.current` to the user: call `await editor.load()` to adopt the stored draft, or `await editor.overwrite(editorText)` after the user chooses to replace it.

## Draft status is `refused`

**Symptom:** `editor.flush()` returns `"refused"`, `onStatus` receives `("refused", { limit, size, max })`, and the previous stored draft stays unchanged.

**Cause:** The draft exceeds one of `DraftLimits`:
- `limit: "entry-bytes"` — the UTF-8 byte length of the text exceeds `entryBytes` (default 65,536 bytes; CJK characters take 3 UTF-8 bytes and emoji take 4).
- `limit: "total-bytes"` — all stored drafts combined would exceed `totalBytes` (default 1 MiB).
- `limit: "entries"` — creating a new key would exceed `entries` (default 100).

**Repair:**
1. Show the exact gap to the user (for example, `"Not saved: ${detail.size - detail.max} bytes too long"`) and keep the editor text intact without truncating it.
2. Use `textMetrics(text).utf8Bytes` to show a live byte counter if your editor allows large notes.
3. If your app legitimately needs larger drafts, raise `ShellDraftOptions(limits: DraftLimits(entryBytes: ..., totalBytes: ..., entries: ...))` (up to 1 MiB per entry, 16 MiB total, 1,000 entries).
4. For `"entries"` or `"total-bytes"`, call `await editor.clear()` on sent or obsolete drafts, or `clearDraft(for:key:)` from the host.

## Tapping a link does nothing

**Symptom:** The user taps an external URL, a `mailto:`/`tel:` link, a `download` link, or a link that redirects outside the trusted origin, and the web view stays on the current page.

**Cause:** `NavigationPolicy` blocks untrusted origins, external schemes, downloads, and disallowed HTTP statuses on the main frame so untrusted content never inherits the native bridge. Without a `NavigationProvider.didRefuseNavigation(_:)` handler, the refusal is silent to the user.

**Repair:**
1. Implement `NavigationProvider.didRefuseNavigation(_ refusal: NavigationRefusal)` and attach the provider to `options.navigationProvider`.
2. Inspect `refusal.reason` and `refusal.isUserTap`: for `.untrustedOrigin`, `.externalScheme`, or `.download` with `isUserTap == true`, ask the user before calling `UIApplication.shared.open(url)` (as `Example/App/Demo.swift` does with `"Open in Safari?"`). Never auto-open external URLs when `isUserTap == false` (background redirects).
3. For trusted embedded HTML (`<iframe srcdoc>` or same-origin `blob:`), verify you are on 0.2.0, where `NavigationPolicy.subframe` allows `about:srcdoc`, `about:blank`, and same-origin `blob:`.

## Tab reloads unexpectedly (or loses typed text)

**Symptom:** Returning to a tab reloads the page from scratch instead of showing the warm view, or typed text disappears after a memory warning or deep link.

**Cause:**
1. The page did not use `@phil8-li/open-ios-web-shell/client` with `draft(..., { coversPage: true })` and `options.drafts`, or a deep link targeted a different URL than the current document.
2. Under memory pressure (`maxActiveWebViews` or `didReceiveMemoryWarning`), clean tabs are released and restored via `WKWebView.interactionState` (up to 512 KiB). If the snapshot exceeded 512 KiB, the tab returns by URL only, so only confirmed drafts saved via `client.draft()` return.
3. `options.websiteDataStore` was left at its default (`WKWebsiteDataStore.nonPersistent()`), so `localStorage` and cookies do not persist across shell rebuilds.

**Repair:**
1. Wire `options.drafts = ShellDraftOptions(storage: FileDraftStorage(directory: ...))` on the host and `client.draft(key, { coversPage: true })` on the page, and load the draft on page start.
2. Only pass `coversPage: true` when that draft covers all unsaved input on the page; otherwise keep `coversPage: false` so the shell never releases a tab holding other unsaved input.
3. If your web app relies on persistent cookies or `localStorage`, provide a persistent store via `options.websiteDataStore`.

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

## Requests fail with `inactive`, `busy`, `too-large`, or `stale-document`

**Symptom:** `client.request(method, params)` rejects with a `ShellRequestError`.

**Cause and repair:**
- `inactive`: the app is not active or the tab is hidden, and `method` is not listed in `RequestProvider.backgroundMethods`. Retry when the tab is active, or add safe non-UI methods to `backgroundMethods`.
- `busy`: 16 requests are already open for this document. Wait for an existing request to finish or abort stale ones with `AbortSignal`.
- `too-large`: the serialized JSON request exceeds 1,114,112 UTF-8 bytes. Reduce payload size or pass a reference instead of large binary data.
- `stale-document`: the document epoch is no longer active (after navigation or termination). Do not replay the request from a retired document; let the active document connect via `shell.hello`.
- `left-page`: the user navigated away before the app finished responding. Do not retry automatically.
