# Maintenance handoff

For the next maintainer. The rules for a change are in [AGENTS.md](../AGENTS.md), the design is in [Architecture](ARCHITECTURE.md).

## State of 0.2.1

- The Node tests and the Swift tests pass on a development machine. [What was tested where](COMPATIBILITY.md#what-was-tested)
- No version of this package was tested on an iPhone. Do the [list for a phone](TESTING.md#physical-iphone-verification-protocol-hardware-only) before you put it into a store app.
- Some speed and size targets are missed or open. [Which ones](PERFORMANCE.md#times)
- No runtime dependency. The only development dependency is TypeScript 5.9.3.

## Look at these first

1. **The job `swift`.** It opens real pages on `macos-15`, where WebKit is older than on the development machine. It has found real differences between the two. A failure there can be one more.
2. **The job `simulator`.** It runs on iOS 18 and on the newest iOS of the build server, and it must pass. [Results](COMPATIBILITY.md#what-was-tested). Each test runs once. The summary of the job lists the first result of each test and why one was skipped, from `.github/report-ui-tests.mjs`. Apple's accessibility audit can stop on a slow machine because it had no time. The test then fails: start the job again, and look for `AUDIT` in the log. `testAFullSwipeGoesBack` is skipped only if the same swipe does nothing in a plain `WKWebView`. If it fails, its message and the lines with `SWIPE` say in which of five setups the swipe goes back.
3. **The job `adaptive-app`.** `ComparisonTests` prints what WebKit does alone, what the shell does, and what the app does with the same steps. `testTheFailedPathInTwoApps` is the path that once left the wrong page on screen, without chance.
4. **Times on a quiet machine:** the change to a tab in memory, the return to a released tab, and the draft files.

## Release

There are no tags and no npm releases. A version is a commit on `main`.

1. Set the version in `package.json` and `package-lock.json`, describe it in the [changelog](../CHANGELOG.md), and set `updated` in `site/entity.json` to the date of the text.
2. Run the checks of [CONTRIBUTING.md](../CONTRIBUTING.md), also `npm run test:compatibility` and `npm run test:soak`.
3. `package-lock.json` must name `registry.npmjs.org` only, and `dist/` must be what the source builds.
4. Merge into `main`. Never squash the merge with the next step.
5. Set the install addresses to the merge commit: `node site/set-install-pin.mjs <commit id>`. Commit that alone. A commit cannot contain its own id.
6. Wait for the workflows `Test` and `Pages`. Then install the address from the README in an empty folder and do the [quick start](../README.md#quick-start).

## Things that break easily

- **The order of WebKit's callbacks is not documented.** `LiveShellTests` holds what was seen. Add a test there before you change `WebViewHost`.
- **The address of a page without a process** is `nil`. Retry then reloads the history item, not an address.
- **WebKit never answers `callAsyncJavaScript` in a page that is just leaving,** and sometimes also not the next call. The shell does not use it. The tests ask only a page that has loaded, see `TestStage.ready`.
- **WebKit lets the process of a page sleep when nobody sees its window.** On macOS an answer of the server then waited for more than 45 seconds, until a script ran in the page. `TestStage.until` runs one each second while a page loads.
- **WebKit can take a request and begin nothing.** It reports nothing then, and `isLoading` and `web.url` can stay at a load that it dropped. Never wait for `isLoading` alone. `whenNothingBegins` in `WebViewHost` waits for two answers of the web process, with half a second between the first answer and the second question. One is not enough: a process asks `decidePolicyFor` about its load, answers, and begins the load only when it gets the decision. That method is `async`, so its decision goes out after the code that handles the first answer. The shell first waited for no answer, then for one, and CI on macOS 15 showed each time that a slow new process lost its scroll position. `repeatedLoads` counts each such second request.
- **Back begins some milliseconds after `goBack()`, and seconds after it on a busy device.** A `reload()` in between loads the wrong page, and a `stopLoading()` before WebKit asks for its policy does nothing. `WebViewHost.stay` and `load` hold what works. A fixed time was too short: `whenBackIsDecided` waits for an answer of the web process, which comes after the question about Back, then half a second for the decision, and a minute at most. `testADeepLinkJustAfterBackKeepsThePageOnABusyDevice` stops the process to watch this.
- **Back within one document has no callback at all.** `goBack()` can return a navigation for it, but WebKit asks nothing, and `currentItem` changes some milliseconds later. A second `goBack()` before that goes to the same entry, and then WebKit loads the page again. `WebViewHost.isInDocument` knows such an entry from the notes in `entries`. WebKit keeps the entries of a page together when it loads the page again at the same address, so `noteEntries` moves their notes too, and a released tab takes them along. An entry that gets another address, from a redirect or `location.replace`, is another page. `testBackWithinAPageKeepsItsTextAndItsAddress` watches seven ways to get there.
- **A page behind Back can be a new one.** WebKit drops pages from its memory without a word. Only the report `new` of the shell's own script says so, before the load ends. `ShellRuntime.noteHistory` then gives the entry its new page. Do not wait for `didFinish`: the user can type and leave before it.
- **A jump to `#part` can be over before `decidePolicyFor` gets its turn,** because that method is `async`. `web.url` is the target then. `WebViewHost.isFinishedJump` knows this, or the page seems to be leaving for two seconds. A jump can also end a link that has not begun, and WebKit does not report that.
- **`web.url` is wrong while a page loads, and the current entry of WebKit's history is wrong only during Back and Forward.** So `WebViewHost.documentURL` takes the entry, and the address from before only while Back or Forward is on its way. `ShellCoordinator.noteCurrentURL` is for hosts that pass `web.url`, and does nothing during a load. The shell itself uses `noteShownURL`. `testALinkThatIsOnItsWayLeavesTheAddressRight` watches this.
- **`location.reload()` stops the load of the shell first,** with the error -999, and only then WebKit asks about the reload. `WebViewHost.stoppedLoad` remembers that load until the next question, the next request of the user, or an answer of the web process that comes after the question. A busy app can be seconds late, so a fixed time is too short here too. `window.stop()` looks the same.
- **WebKit drops entries of its history without a word,** when a page calls `location.replace` or the user goes back and then somewhere else. `documentsInHistory` compares the entries themselves.
- **WebKit 18 and macOS 15 are different.** A reply with a wrong encoding is not an error there, so the tests cut the connection. `URL(string: "about:srcdoc#part")` has `%23` in its text.
- **A page can commit that nobody waits for.** If the shell is restoring a tab at that moment, the restore must still end, or the tab has a page without a bridge.
- **WebKit removes scripts and adds others in separate messages.** A page that commits between them has no bridge, and Back shows it again later. So `WebViewHost.stage` never removes scripts while a load can commit. The old ones go when the page is quiet. `testScriptsAreNeverRemovedWhileALoadCanCommit` watches this.
- **`didFinish` does not always come.** WebKit can commit Back and then end that load with the error -999, or say nothing more. What must happen at the end of a load belongs in `WebViewHost.loadEnded`. `testAPageIsLookedAtHoweverItsLoadEnds` watches this.
- **`interactionState`** has no stable format. Keep it in memory, and fall back to the address when WebKit does not take it.
- **WebKit ends a released process late,** up to over 40 seconds here. A memory test that looks too early sees no change.
- **A text from WebKit is UTF-16.** Make it UTF-8 once, before you compare or measure it. Compare drafts by their bytes: `==` treats two spellings of one letter as equal.
- **A callback of the app can save a draft again** while the shell still handles the last one. Look at the book again after each callback.
- **A scroll can come before the first look at the size.** A `ResizeObserver` calls after the first frame, and the CI machine scrolled before that. `examples/adaptive-app/web/place.js` starts with the size that is there, and never moves the text of a person who scrolls or types.
- **Two languages, one rule.** The TypeScript model must follow the Swift state machine. `fixtures/model-events.json` finds a difference.
- **Three test counts.** A new test changes `facts` in `site/entity.json` and two numbers on the home page. `site/aeo-audit.mjs` says so.

## Known gaps

- An editor without `tab` in a shared page reports `conflict` on its first save after a tab change. Pass `tab`.
- Text of up to one second is not saved yet when a process ends.
- WebKit sends an older form again if the user goes back to its answer and it is no longer in memory. A redirect after the form avoids this.
- A position that the user scrolled to just before the web process ended is lost.
- A page that called `history.pushState` and has unsaved text can lose its connection to the app, when a load that the shell had replaced commits right after it and the user goes back. The text stays on screen, and its save waits. Not seen outside a test that makes the case on purpose.
- In a shared web view, a page that reloads itself more than three times while another tab loads ends below the name of that other tab.
- Back in the same moment as a jump or `pushState` goes one page too far, because WebKit does not know the new entry yet. When the user then goes forward, WebKit can load the page again, and text without a draft is gone. Version 0.2.0 does the same.
- Back within a page does not stop a link that is on its way. The page of the link opens, and Back from there goes to the entry that the user chose.
- With the entries `/x`, `/x#part` and again `/x`, WebKit only scrolls the last page when the user goes back, and its list of entries is wrong after that. The shell then has an old address until the next page.
- The page client's `clear()` removes the draft that is there when the app hears of it. A text that another page saved in that moment goes too. If the answer is lost and the user types on, the next save replaces that text without a question.

Planned work is in the [roadmap](ROADMAP.md).
