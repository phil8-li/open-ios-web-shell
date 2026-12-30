# Changelog

There are no tags and no npm releases. A version is a commit on `main`.

## Unreleased

### Fixed

- A recovery load that returns HTTP 204 shows Retry, including when a tab selection or deep link returns to an evicted tab.
- A first HTTP 204 ends loading without showing Retry. A shared web view keeps the visible tab and its text when a deep link to another tab returns 204.
- The example server limits delayed responses and ends them on shutdown. The test server counts only successful sends.

## 0.2.1

Fixes in the Swift package, and tests that say more. The JavaScript of the npm package is the same as in 0.2.0, and no name changed.

### Fixed

- **On a busy device, Retry could lose the scroll position.** After the system ended the web process of a page, the new process can answer a question of the shell while it still waits for the shell's decision about the load. The shell took that answer as a sign that no load begins, and opened the address again, at the top of the page. It now asks a second question when the decision is out, and waits for that answer too. When WebKit really begins nothing, the shell still opens the address again after about two seconds.
- **On a busy device, a deep link to the open page just after Back could lose typed text, or leave the user on the page before.** WebKit asks the app before it goes back, and a busy web process asks late. The shell said no to that question for one second only. It now waits until the process has answered.
- **After Back to an address that the page made with `pushState`, the shell had the old address for half a second.** A deep link to the open page in that time could lose typed text, a tab change noted the wrong address, and the next tap on Back was ignored. The shell now knows that such a Back loads nothing, also after the page was loaded again at the same address. On a busy device, two slow taps on Back could also load the page again and lose its text. The second one now waits for the first.
- **Text that the user typed while the page behind Back was still loading could be lost,** when the user went on to another page and the tab was released. The shell now knows the new page as soon as it begins.
- **While a link was on its way, or for two seconds after a jump to `#part`, the shell could use an old address of the page.** Back within the page and a deep link to it could then lose typed text.
- **A deep link was lost when the page on screen reloaded itself in the same moment,** for example after an update of its service worker. A tab change that loads a page was lost too, and in a shared web view the tab bar then showed the new tab above the old page. The shell now refuses that reload, up to three times, and opens what the user asked for, also when that load had begun already. A page that goes to another address by itself still wins.
- **On a busy device, Back could win against a link that came after it.** This was so for a deep link to another page, and for one to another part of the page on screen. The last one now counts.
- **A second Retry while the first one was still loading replaced it.** It now does nothing. If the return of a released tab is interrupted, its saved history and scroll position are kept for the next try.
- **An epoch could name two pages** if the `makeEpoch` of the app gave the same name again after the end of a web process. The shell now remembers the last 64 names. The end of a load that was replaced no longer counts as the end of the page on screen.
- After the keyboard closed while its tab was hidden, the shell still took that tab for one where the user types. Unsaved text keeps its tab as before.
- In the example `adaptive-app`, a long note could jump to its start when the person scrolled just after it opened, or while the lines broke again. The person now goes first.

### Added

- [A host with one page for your own `WKWebView`](docs/EXAMPLES.md#custom-wkwebview-host-without-uikit), without UIKit. A test runs it.
- `npm run test:stress` walks through the model, the page client and a long text with 100 seeds, and prints the shortest one that failed. `--seeds`, `--steps` and `--seed` choose the walks. [What must hold](docs/TESTING.md#walks-with-100-seeds)
- The example `adaptive-app` does the same steps in WebKit alone, in the shell and in the app, and prints each step of a failure.

### Changed

- The simulator tests run once. Until now a test that failed was tried again, and the job was green if that passed.

## 0.2.0

Text of a page survives Back, a released tab, a killed web process and, with file storage, a restart of the app. Pages can ask the app for something and get one answer. Code for 0.1.0 compiles without a change, and its pages work, with three exceptions: a repeated `action` without `seq`, a message over 1,114,112 bytes and a link with `download` are refused now. [How to upgrade and go back](docs/MIGRATION.md)

### Added

- **A page client:** `@phil8-li/open-ios-web-shell/client` with `createShellClient`, `ShellRequestError` and `textMetrics`. It connects the page, sends requests and saves drafts. [Guide](docs/CLIENT.md)
- **Requests with one answer.** `RequestProvider` lets a page call methods of the app. A request can be cancelled and has 13 error codes. [Guide](docs/REQUESTS.md)
- **Drafts of pages.** `ShellDraftOptions`, `DraftPersistence` and `FileDraftStorage`. Each draft has a revision, so a late save becomes a conflict and overwrites nothing. A limit refuses text and never deletes it. [Guide](docs/DRAFTS.md)
- On `WebShellController`: `storedDrafts`, `draft(for:key:)`, `clearDraft(for:key:)`, `removeAllDrafts()` and `metrics`.
- **Released tabs return** with their history and scroll position. A tab whose draft has all its text can be released. [Rules](docs/WEBVIEWS.md)
- `draft.load` says in `stored` whether the text is on the disk or only in memory.
- `NavigationProvider.didRefuseNavigation` with `NavigationRefusal` reports each refused load of a page, also a link of your own site that asks for a new window.
- `NavigationProvider.didLosePage` says that the system ended the process of a page, and if text was lost with it. It comes before the page loads again.
- `ShellOptions`: `drafts`, `requestProvider`, `websiteDataStore`, `recoversAutomatically`, `texts`. `Destination.symbolName`, `ShellDeepLink.keepsPage`, `NavigationPolicy.subframe`, `TextMetrics`.
- Version 2 pages get a `rejected` message when the app did not act on one of their messages.
- The commands `test:smoke`, `test:regression`, `test:integration`, `test:performance`, `test:stress`, `test:soak` and `test:compatibility`. `stress.mjs` has `--self-test` and `--minutes`.
- Swift tests that run the shell with a real `WKWebView` on macOS, and [simulator tests](docs/COMPATIBILITY.md#what-was-tested) for the example app.
- `Example/serve.mjs`. The example saves its notes, shares text, asks before it opens another site, and has a symbol for each tab. Its controls are at least 44 points high, and its text follows the text size of the user.
- Pages for the [API](docs/API.md), [limits and errors](docs/LIMITS.md), [examples](docs/EXAMPLES.md), [migration](docs/MIGRATION.md), [compatibility](docs/COMPATIBILITY.md), [performance](docs/PERFORMANCE.md) and [troubleshooting](docs/TROUBLESHOOTING.md). A test checks their samples, links and names.

### Changed

- **A version 2 `action` without `seq` that repeats the last `revision` and `id` is refused.** Send `seq`.
- A page message over 1,114,112 bytes is refused.
- A link with `download` keeps the page and is reported. It replaced the page before.
- **The `viewport` message counts only what covers the web view.** `width` and `height` are the size of the web view, and `top`, `right`, `bottom` and `left` are the part of the safe area inside it. The web view lies between the title bar and the tab bar, so these four are 0. In 0.1.0 a page that used them as padding had an empty band of 44 points at the top.
- A tab stays in memory while a page behind Back holds text that no draft has. Text sent with a form (POST) does not count.
- `requests` and `drafts` are capability names of the shell now. The page sees them only if the app has the provider.
- A shared tab without a bridge returns to its last page, not to its first one.
- A page that connects while the app is not active is told so.
- The TypeScript model does what the Swift state machine does: loads can start while the app is inactive, the background ends only an unfinished recovery and Back, a new page clears focus and selection, and a process that ends during a load recovers to that address.
- `dist/index.js` is 0.3% larger with gzip.

### Fixed

- After Back, the app refused all messages of a page. It keeps its bridge now.
- In a shared web view, Back wrote the address of the page to the tab that the user left.
- Text in a frame of the page did not keep its tab in memory.
- A deep link to the open page reloaded it and lost typed text.
- A deep link right after Back returned `true` and could leave the user on the page before.
- When a link failed, the app refused the drafts of the page behind Retry, so text that was typed just before the link was lost.
- A load that WebKit dropped without a report, for example after `window.stop()`, left the tab waiting for ever.
- In quick navigations, a page could rarely start without its bridge and stay so. The shell keeps scripts in place while a load can commit, and loads a page that still has none, or the one of another load, again, once. Such a page never takes the session or the text of the other one. `metrics` counts both in `missingScripts` and `scriptRepairs`.
- A draft over the message limit ended with `failed` and was sent again. It is `refused` with `limit: "entry-bytes"` now, like each draft that is too long.
- A restored page with text could be released as if it were empty.
- A shared page with unsaved text was replaced when it did not answer a tab change in time.
- Retry after a killed web process lost the history and the scroll position. A scroll in the last 200 to 400 ms is still lost.
- `recoveryState` named the wrong tab in a shared web view, and an older draft hid that newer text was lost. `getRecoveryState` of the model has the same correction.
- A page that connected after the timeout stayed a web page for the app.
- Frames with `srcdoc`, `about:blank` and `blob:` did not load.
- The counter `staleEpochAccepts` of the model could not rise.

## 0.1.0

The first version: native tabs for a web app, one trusted origin, separate or shared web views, a bridge in versions 1 and 2, Retry, drafts of the app in memory, and TypeScript helpers with a model for tests.
