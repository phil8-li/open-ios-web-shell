# Maintenance handoff

For the next maintainer. The rules for a change are in [AGENTS.md](../AGENTS.md), the design is in [Architecture](ARCHITECTURE.md).

## State of 0.2.0

- The Node tests and the Swift tests pass on a development machine. [What was tested where](COMPATIBILITY.md#what-was-tested)
- No version of this package was tested on an iPhone. Do the [list for a phone](TESTING.md#physical-iphone-verification-protocol-hardware-only) before you put it into a store app.
- Some speed and size targets are missed or open. [Which ones](PERFORMANCE.md#times)
- No runtime dependency. The only development dependency is TypeScript 5.9.3.

## Look at these first

1. **The first run of the workflow.** `swift test` now opens real pages on `macos-15`, where WebKit is older than on the development machine. A failure there can be a real difference between WebKit versions.
2. **The job `simulator`.** Its [last run](COMPATIBILITY.md#what-was-tested) passed 8 of 10 tests. The tests are written without Xcode, so read the log of each run. If the swipe test fails, its message and the lines with `SWIPE` say in which of five setups the swipe goes back. Remove `continue-on-error` when all tests are green.
3. **Times on a quiet machine:** the change to a tab in memory, the return to a released tab, and the draft files.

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
- **A page can commit that nobody waits for.** If the shell is restoring a tab at that moment, the restore must still end, or the tab has a page without a bridge.
- **`interactionState`** has no stable format. Keep it in memory, and fall back to the address when WebKit does not take it.
- **WebKit ends a released process late,** up to over 40 seconds here. A memory test that looks too early sees no change.
- **A text from WebKit is UTF-16.** Make it UTF-8 once, before you compare or measure it. Compare drafts by their bytes: `==` treats two spellings of one letter as equal.
- **A callback of the app can save a draft again** while the shell still handles the last one. Look at the book again after each callback.
- **Two languages, one rule.** The TypeScript model must follow the Swift state machine. `fixtures/model-events.json` finds a difference.
- **Three test counts.** A new test changes `facts` in `site/entity.json` and two numbers on the home page. `site/aeo-audit.mjs` says so.

## Known gaps

- An editor without `tab` in a shared page reports `conflict` on its first save after a tab change. Pass `tab`.
- Text of up to one second is not saved yet when a process ends.
- WebKit sends an older form again if the user goes back to its answer and it is no longer in memory. A redirect after the form avoids this.
- A position that the user scrolled to just before the web process ended is lost.

Planned work is in the [roadmap](ROADMAP.md).
