# Compare Open iOS Web Shell with other iPhone web views

Choose Open iOS Web Shell when you own a web app on one origin and want native iPhone tabs without rewriting its screens.

Build your own WKWebView container if your app needs a custom navigation stack or several trusted origins. Open a browser tab for an outside site that needs no native controls.

## Side by side

| Decision | Open iOS Web Shell | Custom WKWebView | Browser tab |
| --- | --- | --- | --- |
| Tab history | Separate by default, shared view optional | You choose how many views to manage | The browser manages history |
| Navigation policy | One trusted origin, optional route restrictions | You implement delegate checks | The browser handles links |
| Native messages | Optional versioned bridge with validation helpers | You define and validate the protocol | No app-owned WebKit handler |
| Failed loads | Retry in the shell | You build the error screen | Browser reload controls |
| Unfinished text | Drafts in memory or files, if the page saves them | You build the storage | The page uses browser storage |
| What you ship | A Swift app and your web pages | A Swift or Objective-C app and your web pages | A web address |

## Frequently asked questions

### Do I need a JavaScript bridge?

No. The five-tab example loads ordinary web pages. Supply a BridgeProvider when you need messages between the app and the page.

### Should I share one web view?

Start with separate views for independent back stacks. Share one if your web router can handle tab changes and restore state. Test focus, drafts and memory use on an iPhone before deciding.

### Can a TypeScript check make a page trusted?

No. Swift enforces navigation policy. The host must verify the frame and origin before acting on messages. Authentication and subresource policy are separate responsibilities.

### What happens to an unfinished note?

A tab keeps an open page in memory. If iOS ends its process, text that the page did not save is lost. With the page client, the app keeps the draft in memory or in files, and the page gets it back. Use one folder for each account, and remove the drafts on sign-out.

### Does the browser demo run iOS?

No. It illustrates tab and message behavior. Use the Xcode example for UIKit and WKWebView, then check keyboard input and process recovery on a real iPhone.

### How do I install Open iOS Web Shell in Xcode and a web project?

Open iOS Web Shell v0.2.1 is installed from GitHub rather than the npm registry and has zero runtime dependencies. Add the WebShell SwiftPM product with a pinned revision in Package.swift, and install the optional TypeScript client from the matching pinned codeload.github.com tarball URL.

### Which iOS, Swift, and Node.js versions are supported?

WebShellController targets iOS 16+ with Swift 6, and core Swift code also compiles on macOS 13+ so XCTest runs without UIKit. Development and Node tests require Node.js 24+ (also tested on 22 and 26). Mac Catalyst, multi-window iPad scenes, and visionOS are not supported.

### How are website data, cookies, and draft files stored?

All tabs share a nonpersistent WKWebsiteDataStore by default unless you supply a custom websiteDataStore. File drafts via FileDraftStorage default to 65,536 UTF-8 bytes per entry and 1,048,576 bytes across 100 entries; the package relies on iOS file protection and does not add separate encryption.

### How does draft revision conflict protection work?

Each saved draft carries a monotonic revision number so a stale save cannot overwrite newer text. The page client reports disk status only after storage confirms the write, and stored drafts are never auto-submitted without user action.

### What happens when iOS terminates a WebKit process?

Hidden tabs with no unsaved text or with covered drafts can be released and restored with up to 512 KiB of history. When a web process ends or a load fails, the shell shows Retry (or auto-recovers up to 3 times in 60 seconds when configured) and notifies the app through didLosePage.

[Comparison page](https://phil8-li.github.io/open-ios-web-shell/compare/) · [Home](https://phil8-li.github.io/open-ios-web-shell/) · [Setup](https://phil8-li.github.io/open-ios-web-shell/setup.md) · [Agent index](https://phil8-li.github.io/open-ios-web-shell/llms.txt) · [Source](https://github.com/phil8-li/open-ios-web-shell)
