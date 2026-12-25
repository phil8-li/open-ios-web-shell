# Architecture

How the parts fit together, who owns what, and what must always be true. Names are explained in the [API](API.md).

## Data flow

```text
 page in WKWebView                            app
 ─────────────────                            ───────────────────────────────────────────────
 ./client  ── request ─────────────────────►  WebViewHost ─► ShellRuntime ─► RequestCenter
           ◄─ one answer ───────────────────                                   ├─► RequestProvider (your code)
                                                                               └─► DraftBook ─► DraftWriter ─► DraftPersistence
 ./client  ── navigated, action, haptic ───►  WebViewHost ─► ShellRuntime ─► ShellCoordinator ─► providers (your code)
           ◄─ navigate, viewport, chrome …──
 shell's script ── new, back, edited ──────►  WebViewHost ─► ShellRuntime ─► ShellCoordinator
 (own content world)

 WebShellController (UITabBarController) ◄── ShellStage ── ShellRuntime
```

1. A tab appears. `WebShellController` tells `ShellRuntime`, which asks `ShellCoordinator` what to do: show, load, or stay.
2. A load begins with a new epoch. `WebViewHost` puts the bridge and the shell's script into the new page before the page's own scripts.
3. WebKit commits the page. Until then the old page and its session stay valid, so a cancelled load changes nothing.
4. The shell's script says which document is on screen. The page connects with `shell.hello` or, for version 1 and older pages, with `handshake`.
5. From then on each message is checked: trusted main frame, then document, version, capability, number, visibility.

## Files

| File in `Sources/WebShell` | Job |
| --- | --- |
| `WebOrigin`, `ShellConfig`, `NavigationPolicy` | What may load. No state, no WebKit. |
| `BridgeProtocol` | Versions, the start script, and `BridgeSession`: the state of one document |
| `ShellCoordinator` | The state machine: tabs, loads, Back, text state, release. A value type without callbacks. |
| `ShellRuntime` | Owns the web views and carries out what the coordinator says. Timers, recovery, release and return. |
| `WebViewHost` | One `WKWebView` with its delegates and message handlers |
| `DocumentScripts` | The shell's own script. Page code cannot see or call it. |
| `WebShell` | `WebShellController`: tab bar, Retry, dialogs, keyboard. The only file with UIKit. |
| `RequestTypes`, `RequestCenter` | Requests: checks, one answer, cancellation |
| `DraftPersistence`, `DraftBook`, `DraftWriter`, `FileDraftStorage` | Drafts: the contract, revisions and limits in memory, one write at a time for each draft, files |
| `Providers`, `TextMetrics` | The protocols and options of the app; sizes of a text |

| File in `src` | Job |
| --- | --- |
| `client.ts` | The page client: connect, requests, drafts. Imports `index.ts`. |
| `index.ts` | Message checks, handshake, URL rules, and the model of the coordinator for tests |

`tsc` writes both to `dist/`, which is committed, because an install from GitHub has no build step.

## Who owns what

| Thing | Owner |
| --- | --- |
| Which page may load, sign-in, accounts, permissions | The app |
| Text on screen | The page, until a save has an answer |
| Text after `memory` | The app process |
| Text after `disk` | The storage that the app chose, and its folder for each account |
| When a draft is sent or deleted | The user, through the page or the app. Never the shell. |
| Web views, their processes and history | The shell |
| The epoch | `BridgeProvider.makeEpoch()`, or a random UUID |

## Life of a page

```mermaid
stateDiagram-v2
    [*] --> Empty
    Empty --> Loading : the tab appears
    Loading --> OnScreen : commit
    Loading --> OnScreen : cancel, the old page stays
    Loading --> Retry : failure, no old page
    OnScreen --> Loading : link, deep link, reload
    OnScreen --> Suspended : another page in the same tab
    Suspended --> OnScreen : Back, same epoch and session
    OnScreen --> Hidden : another tab
    Hidden --> OnScreen : same page
    Hidden --> Released : over the tab limit or memory warning, no unsaved text
    Released --> Loading : the tab appears, with its history
    OnScreen --> Retry : WebKit ended the process
    Hidden --> Retry : WebKit ended the process
    OnScreen --> Retry : a link failed, the page stays behind Retry and can save
    Retry --> OnScreen : deep link to that page
    Retry --> Loading : tap, or recoversAutomatically
```

With `sharedWebView` there is one page. A tab change sends `navigate` and waits for `navigated`. Without an answer, the shell [loads the tab's address or keeps the page](WEBVIEWS.md#a-page-that-does-not-answer).

**Text state.** For each tab the coordinator knows one of four states: no text, `edited`, `saved` (a draft has it, but the page may hold more) and `covered` (the page said that the draft is all). An edit always leads to `edited`. Only no text and `covered` allow a release, for the page on screen and for each page behind Back.

## Invariants

Each one has tests. Do not change one without a reason that you write down.

1. An epoch names one document. A session accepts messages of its own document only. Only a document that the same web view suspended can resume its session. One that the shell forgot gets a new session under its own epoch, and connects again.
2. A page that may hold unsaved text is never released, reloaded or replaced by the shell. Only a link, Back or a deep link to another address does that.
3. Every message that asks for an answer gets one answer. After `cancelled` or `closed`, a late result of the app is dropped. A draft request that arrived gets its true result, also from the page behind Retry.
4. `disk` appears only after the storage confirmed that text. `memory` appears only while the app holds it.
5. A refused or conflicting save changes nothing, and no limit removes another draft.
6. A revision of a draft is never used twice while the shell lives.
7. A file that the shell could not read stays: after a failed `load` the storage is not written, and a page cannot change a stored draft that is over the limits.
8. The shell never sends a stored draft and never repeats a request.
9. No error, notice, counter or log contains the text of a draft, parameters or values.
10. Each table has a limit. `teardown()` leaves no web view, timer or observer. No tab waits for ever for a load that WebKit did not begin.
11. The trusted-origin rule runs before any code of the app, and frame data comes from WebKit, never from the message.
12. A new option is off by default. Exported names, enum cases and messages of older versions stay.

## Why it is like this

| Decision | Instead of | Because |
| --- | --- | --- |
| A page from Back gets its old session | A new epoch | Pages that exist today keep working without new code |
| Release a tab and load it again with its history | Move it to an empty page | In a trial the empty pages kept 280 MB in 5 processes, a release kept 77 MB in 1 |
| New message types in version 2 | A version 3 | An old page would treat an app with only version 3 as unknown |
| A save names the revision that it replaces | The last save wins | A late save of old text replaced newer text |
| One file for each draft | A database, or one file for all | At most 1,000 small records, and one save writes one record |
| `F_BARRIERFSYNC` | `F_FULLFSYNC` | It keeps the order on the disk and took 1.9 ms in place of 5.2 ms in a trial. A power cut can lose the newest save. |
| UIKit behind `ShellStage` | One class | The tests run the real runtime with a real web view on macOS |
| `didRefuseNavigation` | More calls of `didRequestExternalURL` | Apps open a browser there, so a redirect without a tap would leave the app |

## Security

- The app is the trusted side. Checks in TypeScript help the page and protect nothing.
- A page gets no general way to run code, read cookies or open files. It can send only the messages of the [bridge](API.md#capabilities) and call the methods that your `RequestProvider` lists.
- Pages of all `allowedOrigins` can use the bridge. Frames inside a page cannot.
- The policy covers pages and frames, not images, scripts and requests inside a page. Use a content security policy.
- Loopback HTTP needs `allowLoopback: true`. Keep it inside `#if DEBUG`.
- Theme values from the app are checked before the root entry gives them to a page.
