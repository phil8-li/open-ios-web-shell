# Open iOS Web Shell

> Open iOS Web Shell v0.2.1 by Phil Li (Haoyang Li, phil8-li) is an open-source MIT project (active 0.x release). The Swift package puts an existing web app in a native iPhone tab bar on iOS 16+. Its optional TypeScript client connects your pages to the app, saves drafts and sends requests.

v0.2.1 · 1–5 native tabs · 2 protocol versions (v1 and v2) · 93 Node tests · 258 XCTest methods

## Who is it for?

Choose Open iOS Web Shell when you own a web app on one origin and want native iPhone tabs without rewriting its screens. Build your own WKWebView container if your app needs a custom navigation stack or several trusted origins. Open a browser tab for an outside site that needs no native controls.

## Try the browser demo

[Open the simulator](https://phil8-li.github.io/open-ios-web-shell/#demo). It runs the shipped TypeScript bridge. The phone, process termination and native effects are simulations, not UIKit or WKWebView.

1. Edit the field journal draft, switch to Guide and return. Block a foreign redirect. The selected page should stay on the trusted origin.
2. Simulate web process termination and tap Retry. The demo restores the permitted URL and the draft from page memory. A real app must manage its own storage.
3. Switch the web and native versions. With a v1 peer, both sides use v1. Withhold a handshake reply to see the fallback to ordinary web navigation.
4. Send a stale epoch or replay a sequence. Watch the reader counters for rejected messages. Try an inset burst to see the reader combine updates.

The footer lets you compare per-tab and shared views, vary the keyboard inset and preview a haptic request. The accent swatch applies to the whole page.

## How the native shell works

### Keep separate histories

Each tab has its own WKWebView by default. A note can stay open in one tab while you read a guide in another. All tabs share a nonpersistent website data store.

### Check navigation

Swift checks the scheme, host and effective port against one trusted origin. A route provider can narrow the policy. It cannot authorize a different origin.

### Handle late messages

Give each document a fresh identifier (epoch). Check the tab, capabilities and sequence number before changing views. Ignore a reply from a previous document.

### Recover after a failed load

The native shell offers Retry and keeps the history of the tab. In a shared view, if the page does not answer a tab change, the shell loads the address of the tab, unless the page holds unsaved text.

### Keep drafts

A page can save text in the app, in memory or in files. Each draft has a revision, so a late save cannot replace newer text. A stored draft is never sent by itself.

### Ask the app

A page can call the methods that your app lists, and gets one value or one error code for each request.

## Compatibility and limitations

- **Version & maturity:** `v0.2.1` (active 0.x release; protocol versions 1 & 2 and the 25 root exports remain stable, new options default to off).
- **Platforms:** iOS 16+ with Swift 6 for `WebShellController` (core Swift code also compiles on macOS 13+ for `swift test`); Node.js 24+ for development and TypeScript tests.
- **What was tested (see docs/COMPATIBILITY.md; commits `7658c09` and `c7a6cbf`):** 93 Node tests (plus 100/100 stress seeds), 258 Swift XCTest methods (including real `WKWebView`), and 12/12 iOS 18 simulator UI tests (first run) pass. Physical iPhone hardware (VoiceOver, Dynamic Type, memory pressure, iOS 26 swipe-back), standalone Safari/Firefox, Mac Catalyst, multi-window iPad, and visionOS are not verified or not supported.
- **Boundaries:** One trusted HTTPS origin per shell; does not filter subresources (use CSP); auth, accounts, request authorization, and draft encryption belong to the host app; up to 1 s of unsaved text can be lost on process kill.

## Get started

Add the SwiftPM package product `WebShell` to your iOS app:

```swift
.package(url: "https://github.com/phil8-li/open-ios-web-shell.git", revision: "ab40b5c9cfab1a96342ecdeb57351d53f68658a5")
```

Install the optional TypeScript client from GitHub (not published to the npm registry):

```sh
npm install https://codeload.github.com/phil8-li/open-ios-web-shell/tar.gz/ab40b5c9cfab1a96342ecdeb57351d53f68658a5
```

Or clone and run the TypeScript checks from source with Git, Node.js 24+ and npm:

```sh
git clone https://github.com/phil8-li/open-ios-web-shell.git
cd open-ios-web-shell
npm ci
npm run typecheck && npm test
```

The Swift package is named WebShell. Use Swift 6 and Xcode 16+ on macOS for the iOS example. The TypeScript package is @phil8-li/open-ios-web-shell (`v0.2.1`). JavaScript checks never establish native trust.

- [Step-by-step setup](https://phil8-li.github.io/open-ios-web-shell/setup.md)
- [Compare approaches and read the FAQ](https://phil8-li.github.io/open-ios-web-shell/compare/index.md)
- [Agent index](https://phil8-li.github.io/open-ios-web-shell/llms.txt)

## Contribute

[Report a bug or suggest a change](https://github.com/phil8-li/open-ios-web-shell/issues) with a short example and steps to reproduce. For a patch, include tests and note what you checked on a device.

- [Browser demo](https://phil8-li.github.io/open-ios-web-shell/)
- [Author website (Phil Li)](https://www.haoyangli.com)
- [Quick start](https://github.com/phil8-li/open-ios-web-shell#readme)
- [API in Swift and TypeScript](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/API.md)
- [Compatibility matrix](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/COMPATIBILITY.md)
- [Limits and error codes](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/LIMITS.md)
- [Drafts](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/DRAFTS.md)
- [Web views](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/WEBVIEWS.md)
- [Upgrade, turn off, go back](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/MIGRATION.md)
- [Architecture](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/ARCHITECTURE.md)
- [Tests and device checks](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/TESTING.md)
- [Contributing](https://github.com/phil8-li/open-ios-web-shell/blob/main/CONTRIBUTING.md)
- [MIT license](https://github.com/phil8-li/open-ios-web-shell/blob/main/LICENSE)
