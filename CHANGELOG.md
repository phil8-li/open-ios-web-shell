# Changelog

There are no tags and no npm releases. A version is a commit on `main`.

## 0.2.0

Text of a page survives Back, a released tab, a killed web process and, with file storage, a restart of the app. Pages can ask the app for something and get one answer. Apps and pages for 0.1.0 work without a change. [How to upgrade and go back](docs/MIGRATION.md)

### Added

- **A page client:** `@phil8-li/open-ios-web-shell/client` with `createShellClient`, `ShellRequestError` and `textMetrics`. It connects the page, sends requests and saves drafts. [Guide](docs/CLIENT.md)
- **Requests with one answer.** `RequestProvider` lets a page call methods of the app. A request can be cancelled and has 13 error codes. [Guide](docs/REQUESTS.md)
- **Drafts of pages.** `ShellDraftOptions`, `DraftPersistence` and `FileDraftStorage`. Each draft has a revision, so a late save becomes a conflict and overwrites nothing. A limit refuses text and never deletes it. [Guide](docs/DRAFTS.md)
- On `WebShellController`: `storedDrafts`, `draft(for:key:)`, `clearDraft(for:key:)`, `removeAllDrafts()` and `metrics`.
- **Released tabs return** with their history and scroll position. A tab whose draft has all its text can be released. [Rules](docs/WEBVIEWS.md)
- `NavigationProvider.didRefuseNavigation` with `NavigationRefusal` reports each refused load of a page.
- `ShellOptions`: `drafts`, `requestProvider`, `websiteDataStore`, `recoversAutomatically`, `texts`. `Destination.symbolName`, `ShellDeepLink.keepsPage`, `NavigationPolicy.subframe`, `TextMetrics`.
- Version 2 pages get a `rejected` message when the app did not act on one of their messages.
- The commands `test:smoke`, `test:regression`, `test:integration`, `test:performance`, `test:stress`, `test:soak` and `test:compatibility`. `stress.mjs` has `--self-test` and `--minutes`.
- Swift tests that run the shell with a real `WKWebView` on macOS, and simulator tests for the example app that have no result yet.
- `Example/serve.mjs`. The example saves its notes, shares text, and asks before it opens another site.
- Pages for the [API](docs/API.md), [limits and errors](docs/LIMITS.md), [examples](docs/EXAMPLES.md), [migration](docs/MIGRATION.md), [compatibility](docs/COMPATIBILITY.md), [performance](docs/PERFORMANCE.md) and [troubleshooting](docs/TROUBLESHOOTING.md). A test checks their samples, links and names.

### Changed

- **A version 2 `action` without `seq` that repeats the last `revision` and `id` is refused.** Send `seq`.
- A page message over 1,114,112 bytes is refused.
- A link with `download` keeps the page and is reported. It replaced the page before.
- A shared tab without a bridge returns to its last page, not to its first one.
- A page that connects while the app is not active is told so.
- The TypeScript model does what the Swift state machine does: loads can start while the app is inactive, the background ends only an unfinished recovery and Back, a new page clears focus and selection, and a process that ends during a load recovers to that address.
- `dist/index.js` is 0.5% larger with gzip.

### Fixed

- After Back, the app refused all messages of a page. It keeps its bridge now.
- A deep link to the open page reloaded it and lost typed text.
- A restored page with text could be released as if it were empty.
- A shared page with unsaved text was replaced when it did not answer a tab change in time.
- Retry after a killed web process lost the history and the scroll position. A scroll in the last 200 to 400 ms is still lost.
- `recoveryState` named the wrong tab in a shared web view, and an older draft hid that newer text was lost. `getRecoveryState` of the model has the same correction.
- A page that connected after the timeout stayed a web page for the app.
- Frames with `srcdoc`, `about:blank` and `blob:` did not load.
- The counter `staleEpochAccepts` of the model could not rise.

## 0.1.0

The first version: native tabs for a web app, one trusted origin, separate or shared web views, a bridge in versions 1 and 2, Retry, drafts of the app in memory, and TypeScript helpers with a model for tests.
