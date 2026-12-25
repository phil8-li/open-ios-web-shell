# Compatibility

What works together, and what was tested. To move between versions, read [Migration](MIGRATION.md).

## Page and app

| Page | App | Result |
| --- | --- | --- |
| 0.1.0 | 0.1.0 | As before |
| 0.1.0 | 0.2.0 | Works, and keeps its bridge after Back. No drafts, no requests. Three things are refused that 0.1.0 accepted: an `action` without `seq` that repeats the last one, a message over 1,114,112 bytes, and a link with `download`. [What else is different](MIGRATION.md#what-is-different-without-any-new-option) |
| 0.2.0 client | 0.1.0 | `mode` is `native`, `info` is `null`. Navigation works. `request` rejects with `no-shell`, and a draft says `unsaved`. |
| 0.2.0 client | 0.2.0 | Everything |
| Any | A browser | `mode` is `web`. The page keeps its own tab bar. `request` rejects with `no-shell`, and a draft says `unsaved`. |

`npm run test:compatibility` runs all five with the real build of 0.1.0 (commit `300d5ea`). It uses models of the app, not WebKit, and needs the full Git history.

## Protocol

The page and the app take the highest version that both know. 0.2.0 adds message types to version 2 and changes none.

| App | Page | Version | Tab bar of the page |
| --- | --- | --- | --- |
| 1 | 1 and 2 | 1 | Visible |
| 1 and 2 | 1 | 1 | Visible |
| 1 and 2 | 1 and 2 | 2 | Visible until the app sends `chrome` with `confirmed` |
| Another one only | 1 and 2 | None | Visible. The page works as a web page. |

## Requirements

| | Needs | Note |
| --- | --- | --- |
| App | iOS 16, Swift 6 | `WebShellController` is for iOS. The rest also compiles for macOS 13, so that the tests can run there. |
| Page | ES modules, `EventTarget`, `AbortController`, `TextEncoder` | `textMetrics` also needs `Intl.Segmenter`, and throws an error without it |
| Development | Node.js 24, npm | `package.json` asks for 24. The tests also passed on 22 and 26. |
| Example app | macOS, Xcode 16, XcodeGen | |

## What was tested

Each column stands for itself. A pass in one does not prove another.

| | Result | Where |
| --- | --- | --- |
| 0.2.1, Node tests and 100-seed walks | Passed, 93 of 93; 100 of 100 seeds (45,000 steps), 23 of 23 self-test faults, 5 of 5 compatibility pairs | Node 24.23.0 on Linux (`x64`) and GitHub `ubuntu-latest` (`7658c09`), plus 10-minute soak (28.75M switches, 0 errors) |
| 0.2.1, `swift test` with real `WKWebView` | Passed, 258 of 258 | Commit `7658c09` on `macos-15` (run `51817644448`), including 76 `LiveShellTests` and `MinimalHostSampleTests` |
| 0.2.1, `adaptive-app` (`Examples`) | Passed, 36 of 36 Swift + 17 of 17 Node + iOS Simulator build | Commit `7658c09` on `macos-15` (run `51817644407`), including `ComparisonTests` (bare `WKWebView` vs shell vs app) and `testTheFailedPathInTwoApps` |
| 0.2.1, `DemoUITests` in a simulator, iOS 18 | Passed on first run, 12 of 12, 0 retries, 0 skipped | Commit `c7a6cbf` on `macos-15` (run `51810325014`), single-run without `-retry-tests-on-failure` |
| 0.2.1, `DemoUITests` in a simulator, newest iOS (26) | Passed on first run, 11 of 12, 0 retries, 1 skipped | Commit `7658c09` on `macos-15` (run `51817644448`), single-run; `testACancelledSwipeKeepsThePageAndItsText` and `testThePageHearsOfTheKeyboard` passed; `testAFullSwipeGoesBack` skipped (see below) |
| 0.2.0, Node tests | Passed | Node 22.24.0, 24.24.0 and 26.8.2 on macOS 27.2.1 |
| 0.2.0, Swift tests, also with a real `WKWebView` | Passed, 239 of 239 | macOS 27.2.1, Swift 6.4.2, WebKit 22625.2.8. With a small replacement of XCTest, because `swift test` cannot start on that machine. |
| 0.2.0, the real XCTest, `swift test` | Passed, 239 of 239 | Commit `60d1ab3`, the last one before the merge, on `macos-15`, with Xcode 16.4 and an older WebKit |
| `WebShellController` with the example app, `DemoUITests` in a simulator, iOS 18.6 | Passed, 10 of 10 | Commit `60d1ab3`, Xcode 16.4, iPhone 16 Pro, on `macos-15`. Five tabs, the page starts right below the title bar, Back with the button and with a swipe, a short swipe that stays, Retry without a server, the accessibility audit, and the text of a note after a tab change, the Home button, a rotation with the keyboard open, and a restart of the app. The audit passed only when it was tried again: on the slow build machine, Apple's audit had not finished in time. It reported no problem. |
| The same with iOS 26.2 | Passed, 9 of 10, one skipped | Same commit, iPhone 17 Pro. The skipped one is the swipe, see the next row. |
| Swipe back with iOS 26 | **Not proven** | The simulator with iOS 26.2 cancels the swipe of the test script in a plain `WKWebView` without this package too, so it says nothing about the shell. The test is skipped there, and only there. Check it on a phone. The Back button works. |
| An iPhone | **Not tested** | Keyboard, input methods, dictation, paste, VoiceOver, Dynamic Type, Reduce Motion, split view, swipe back, suspension, memory pressure, frame rate, energy, file protection, a signed release build |
| Safari, Firefox | Not tested | The page client without an app was tried in Chromium 153 |
| Mac Catalyst, iPad windows, visionOS | Not supported | |

A simulator is not an iPhone: it runs on the processor and memory of the Mac, and its touches come from a script. What each test command covers is in [Tests](TESTING.md).

## Promises for later versions

- The 25 exports of the root entry and their types stay.
- The enums of 0.1.0 that apps use in a `switch` get no new case: `ValidatedBridgeMessage`, `BridgeRejectionReason`, `NavigationPolicy.Reason`, `ShellReplayEvent`, `ShellDraftSaveFailure`.
- New options are off by default.
- A version of the package reads the draft files of all older versions.
