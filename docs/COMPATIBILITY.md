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
| 0.2.0, Node tests | Passed | Node 22.24.0, 24.24.0 and 26.8.2 on macOS 27.2.1 |
| 0.2.0, Swift tests, also with a real `WKWebView` | Passed, 220 of 220 | macOS 27.2.1, Swift 6.4.2, WebKit 22625.2.8. With a small replacement of XCTest, because `swift test` cannot start on that machine. |
| 0.2.0, the real XCTest | Not yet | The workflow `Test` runs it on `macos-15`, which has an older WebKit |
| `WebShellController` and the example app | Compiled and started | Xcode 16.4, simulator iPhone 17 Pro with iOS 26.2, an earlier commit of 0.2.0 |
| Example app, `DemoUITests`, first run | **2 of 6 passed** | The same simulator. Passed: text survives the Home button and a return, and a rotation with the keyboard open. |
| Example app, `DemoUITests`, now | Not run yet | The four failures led to corrections in the shell (an empty band above the page), in the example (small controls) and in the tests. Swipe back has not worked in a test yet, and the cause is not known. |
| An iPhone | **Not tested** | Keyboard, input methods, dictation, paste, VoiceOver, Dynamic Type, Reduce Motion, split view, swipe back, suspension, memory pressure, frame rate, energy, file protection, a signed release build |
| Safari, Firefox | Not tested | The page client without an app was tried in Chromium 153 |
| Mac Catalyst, iPad windows, visionOS | Not supported | |

A simulator is not an iPhone: it runs on the processor and memory of the Mac, and its touches come from a script. What each test command covers is in [Tests](TESTING.md).

## Promises for later versions

- The 25 exports of the root entry and their types stay.
- The enums of 0.1.0 that apps use in a `switch` get no new case: `ValidatedBridgeMessage`, `BridgeRejectionReason`, `NavigationPolicy.Reason`, `ShellReplayEvent`, `ShellDraftSaveFailure`.
- New options are off by default.
- A version of the package reads the draft files of all older versions.
