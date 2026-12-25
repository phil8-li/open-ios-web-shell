# Page client (`@phil8-li/open-ios-web-shell/client`)

The `./client` entry connects a web page to the app, sends requests with a cancel and a time limit, and saves drafts with conflict checks. It does nothing at import, has no dependencies, and also works in a browser and in an app of 0.1.0. All names are in the [API](API.md#typescript-client).

## Five-minute start

One call connects the page. In this sample, `editor` is your text field, `form` its form, and `send` and `showStatus` are your functions.

```js
import { createShellClient, ShellRequestError } from "@phil8-li/open-ios-web-shell/client"

const client = createShellClient()
const draft = client.draft("chat-42", {
  coversPage: true,
  onStatus: (status, detail) => showStatus(status, detail),
})

editor.oninput = () => draft.update(editor.value)

form.onsubmit = async (event) => {
  event.preventDefault()
  await send(editor.value)
  await draft.clear()
}

// Load any saved draft on open. Show it to the user; never send it automatically.
try {
  const stored = await draft.load()
  if (stored && !editor.value) editor.value = stored.text
} catch (error) {
  if (!(error instanceof ShellRequestError && (error.code === "no-shell" || error.code === "unsupported"))) {
    throw error
  }
}
```

Set `coversPage: true` only when the user cannot type anywhere else on the page. When `coversPage` is true and the newest text is saved, the app can release the hidden tab to free memory and restore it when the user returns.

### Calling app methods

Use `client.request(method, params, options)` to call methods exposed by `RequestProvider` on the host app. Requests are never retried automatically.

```js
import { createShellClient, ShellRequestError } from "@phil8-li/open-ios-web-shell/client"

const client = createShellClient()
const controller = new AbortController()

try {
  const result = await client.request(
    "share",
    { text: "Summary" },
    { signal: controller.signal, timeoutMs: 300_000 }, // the user needs time
  )
  showShared(result)
} catch (error) {
  if (!(error instanceof ShellRequestError && error.code === "cancelled")) showError(error)
}
```

### Measuring text limits

The draft limits count UTF-8 bytes, not `string.length`. `textMetrics` gives [all four sizes](DRAFTS.md#four-sizes-of-one-text):

```js
import { textMetrics } from "@phil8-li/open-ios-web-shell/client"

const { utf8Bytes, graphemes } = textMetrics(editor.value)
```

`textMetrics` uses `TextEncoder` and lazily creates one `Intl.Segmenter` (`granularity: "grapheme"`). If the runtime lacks `Intl.Segmenter`, it throws an error rather than guessing.

## Draft statuses

Pass `onStatus(status, detail)` to `client.draft(key, options)` to show the user where the text is.

| Status | Meaning | Suggested text for the user |
| --- | --- | --- |
| `idle` | No unsaved text is pending (initial state, after `clear()`, or after `load()` clears a conflict). | *(hide status)* |
| `waiting` | New text was typed; saving starts after `delayMs` (default 250 ms) or at most 1 s after the first edit. | `Saving soon...` |
| `saving` | A `draft.save` request is in flight. At most one save runs at a time per editor. | `Saving draft...` |
| `memory` | The app holds this exact text in memory (survives a page reload or web process kill, not an app exit). Check `detail.error` if disk storage failed. | `Saved in app (not on disk)` |
| `disk` | The app confirmed this exact text is written to persistent storage. | `Draft saved` |
| `unsaved` | No app bridge, a 0.1.0 app, drafts disabled (`draftBytes: 0`), or the page/client ended. | `Not saved in app` |
| `conflict` | Another page or the host app changed this draft first. Saving stops until `overwrite(text)` or `load()`. `detail.current` holds the stored draft or `null` if removed. | `Draft changed elsewhere. Keep yours or load the saved copy.` |
| `refused` | The draft exceeded a limit (`detail.limit`: `entry-bytes`, `total-bytes`, or `entries`). The text stays in the page and nothing stored was deleted. | For `entry-bytes` / `total-bytes`: `Draft is too large to save (${detail.size} / ${detail.max} bytes). Shorten it to save.` For `entries`: `Too many saved drafts (${detail.size} / ${detail.max}). Remove one to save this.` |
| `failed` | A transient save or remove error occurred (`detail.error`). The client retries once after 2 s, then on the next `update()`, `flush()`, `clear()`, or reconnect. | `Could not save draft. Will retry.` |

Notes on draft behavior:

- `update(text)` never copies or encodes the text on each keystroke. It saves immediately when `document.visibilityState` is `"hidden"` or on `pagehide`.
- `flush()` and `overwrite(text)` always resolve to a final `DraftStatus` and never reject.
- `load()` resolves with `{ text, revision, savedAt, stored }`. `stored` is `"disk"` or `"memory"`, so you can say "kept on this device" only when it is true. `detail.current` of a conflict has the same fields.
- `load()` rejects with `ShellRequestError` when the app is unreachable or drafts are disabled, so your UI can distinguish "nothing stored" (`null`) from "cannot reach storage". If unsaved local text differs from the loaded draft, status becomes `conflict` so the stored draft is never silently overwritten.
- `clear()` stops pending timers, waits for any in-flight save, and sends `draft.remove`. On a transient error (`busy`, `timeout`, `failed`), status becomes `failed` with `detail.error` and the remove stays pending for retry; on a slow start, the remove is sent after a late `shell.hello`.
- Calling `client.draft(key, options)` again with the same `(tab, key)` returns the same `DraftEditor`. Passing different options throws a `TypeError`.

## Shared web view with `onNavigate`

In a shared web view (`sharedWebView: true`), pass the allowed `tabs` and an `onNavigate` handler. The client waits for `onNavigate` to finish before posting the `navigated` acknowledgement with the same `seq`.

```ts
import { createShellClient } from "@phil8-li/open-ios-web-shell/client"

const tabs = ["home", "notes", "settings"] as const
type Tab = (typeof tabs)[number]

const client = createShellClient<Tab>({
  tabs,
  async onNavigate(tab) {
    await renderTab(tab)
  },
  onEvent(event) {
    if (event.type === "lifecycle") handleLifecycle(event.state)
  },
  onRejected(message) {
    showNotice(`Action "${message.of}" was rejected (${message.reason}).`)
  },
})

// In a shared web view, pass `tab` explicitly so each tab owns its draft and revision history.
const notesDraft = client.draft("main", { tab: "notes" })
```

- Always pass `tab` to `client.draft(key, { tab })` in a shared web view. If `tab` is omitted, the client flushes pending edits before acknowledging `navigate` and binds edits to the last navigated tab; however, before the first `navigate` event arrives, only an explicit `tab` names the owning tab unambiguously. An editor without `tab` also has one revision for all tabs: after a tab change its first save reports `conflict` if you do not call `load()` first.
- If a newer `navigate` event arrives before an older `onNavigate` promise resolves, the client skips acknowledging the older one.
- If `onNavigate` is omitted or throws, the client does not acknowledge; the host app handles the timeout.
- Exceptions thrown inside `onNavigate`, `onEvent`, `onMode`, `onRejected`, or `onStatus` are rethrown in a microtask so they never stop the client.

## Running in a plain browser or a 0.1.0 app

The same page code works everywhere:

- **Plain browser (no `__webShellBridge`):** `client.mode` is `"web"` immediately, `client.info` is `null`, and `await client.ready` resolves to `"web"`. No event listeners are attached. `client.request()` rejects with `no-shell`, `draft.load()` rejects with `no-shell`, `draft.flush()` resolves to `"unsaved"`, and `draft.clear()` resolves cleanly.
- **0.1.0 host app (bridge has `postMessage`, no `request`):** the client posts the v1/v2 `handshake` message, sets `client.mode` to `"native"` and `client.info` to `null`, handles navigation and structured events as before, rejects `client.request()` with `no-shell`, and reports draft status `"unsaved"`.
- **Slow host startup:** if `shell.hello` does not answer within `timeoutMs` (default 1,500 ms), `client.mode` becomes `"web"` and `client.ready` resolves to `"web"`. If `shell.hello` answers `ok` later, `client.mode` switches to `"native"`, `onMode("native")` fires, and editors save pending text. `client.ready` stays resolved to `"web"`.
- **Back:** the client listens to `pagehide` and `pageshow` (never `unload`). On `pagehide`, editors flush pending text without cancelling open requests. On `pageshow` with `event.persisted === true`, the client sends `shell.hello` again and editors save their newest text.

Call `client.dispose()` when tearing down a single-page app shell. It removes all registered listeners, rejects open requests with `closed`, and cancels pending draft timers.

## Moving from `createHandshakeController`

The root entry `@phil8-li/open-ios-web-shell` keeps `createHandshakeController`, `waitForBridgeHandshake`, and `createNavigationEventReader` unchanged for existing code. To adopt the `./client` entry:

1. Replace `createHandshakeController` + `window.addEventListener("webshell:message", ...)` + `createNavigationEventReader` with one `createShellClient({ tabs, onNavigate, onEvent, onMode, onRejected })` call.
2. Replace `controller.acknowledgeNavigation(tab, seq)` with returning (or resolving a Promise) from `onNavigate(tab)`.
3. Replace `controller.promise` with `client.ready` and `client.mode`.
4. Use `client.request(method, params)` for host calls that return a reply, and `client.draft(key, options)` for autosaved text.

## Errors

`client.request()` and `draft.load()` reject with a `ShellRequestError` that has a `code` and a `message`. [Every code, and what to do](LIMITS.md#error-codes). `ready`, `update`, `flush`, `overwrite` and `clear` do not reject.
