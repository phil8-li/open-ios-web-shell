# Compatibility

What works together, and what was tested. To move between versions, read [Migration](MIGRATION.md).

## Page and app

| Page | App | Result |
| --- | --- | --- |
| 0.1.0 | 0.1.0 | As before |
| 0.1.0 | 0.2.0 | Works without a change, and keeps its bridge after Back. No drafts, no requests. |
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
| 0.2.0, Swift tests, also with a real `WKWebView` | Passed | macOS 27.2.1, Swift 6.4.2, WebKit 22625.2.8. With a small replacement of XCTest, because `swift test` cannot start on that machine. |
| 0.2.0, the real XCTest | Not yet | The workflow `Test` runs it on `macos-15`, which has an older WebKit |
| `WebShellController` with UIKit | Compiled only | Type check for iOS on macOS. The web view tests use the runtime below it. |
| Example app, `DemoUITests` | Not run | Job `simulator` of the workflow. It may fail without failing the workflow. |
| An iPhone | **Not tested** | Keyboard, input methods, VoiceOver, swipe back, suspension, memory pressure, frame rate, energy, file protection, a signed release build |
| Safari, Firefox | Not tested | The page client without an app was tried in Chromium 153 |
| Mac Catalyst, iPad windows, visionOS | Not supported | |

What each test command covers is in [Tests](TESTING.md).

## Promises for later versions

- The 25 exports of the root entry and their types stay.
- The enums of 0.1.0 that apps use in a `switch` get no new case: `ValidatedBridgeMessage`, `BridgeRejectionReason`, `NavigationPolicy.Reason`, `ShellReplayEvent`, `ShellDraftSaveFailure`.
- New options are off by default.
- A version of the package reads the draft files of all older versions.
