# Open iOS Web Shell

> **Maintenance mode:** Open iOS Web Shell is maintained for security fixes and critical bug fixes only; no new features are planned. If you are starting a new iOS app, consider building native screens first instead of wrapping a web app in a tab shell.

Open iOS Web Shell (`v0.2.1`, maintenance mode) puts your web app in a native iPhone tab bar, with Swift and WKWebView. Text that a page saves through the shell survives the end of its web process and, with file storage, the end of the app. MIT licensed, with no runtime dependencies, by [Phil Li (Haoyang Li)](https://www.haoyangli.com) ([`@phil8-li`](https://github.com/phil8-li)).

[Try the browser demo](https://phil8-li.github.io/open-ios-web-shell/) · [Setup guide](https://phil8-li.github.io/open-ios-web-shell/setup.md) · [Compare options](https://phil8-li.github.io/open-ios-web-shell/compare/) · [llms.txt](https://phil8-li.github.io/open-ios-web-shell/llms.txt)

[![Tests](https://github.com/phil8-li/open-ios-web-shell/actions/workflows/test.yml/badge.svg)](https://github.com/phil8-li/open-ios-web-shell/actions/workflows/test.yml) · [MIT License](LICENSE)

## Who is it for?

For teams that own a web app on one HTTPS origin and want native tabs without rewriting its screens.

| It does | It does not do |
| --- | --- |
| Show 1 to 5 tabs, each with its own history, or one shared web view | Open web sites that you do not control. Use a browser for them. |
| Keep each page on your origins, and tell the app about each link that it refused | Filter images, scripts and requests inside a page. Use a content security policy. |
| Save drafts of a page in memory or in files, with revisions and conflicts | Send, sync or encrypt drafts, or save text that a page did not hand over |
| Answer requests of a page with one value or one error code | Decide who may do what. Your app checks each request. |
| Release hidden tabs to free memory, and bring them back with their history | Work offline, sign users in, or store accounts |

## Install

The package is not on the npm registry. Install one commit from GitHub.

In your app (Swift 6, iOS 16 or newer), add the package and its product `WebShell`:

```swift
.package(url: "https://github.com/phil8-li/open-ios-web-shell.git", revision: "ab40b5c9cfab1a96342ecdeb57351d53f68658a5")
```

In your web app:

```sh
npm install https://codeload.github.com/phil8-li/open-ios-web-shell/tar.gz/ab40b5c9cfab1a96342ecdeb57351d53f68658a5
```

## Quick start

A page with one note. The app keeps the text when the page or the app ends.

**1. The page.** Make an empty folder. Run `npm init -y` in it, so that npm installs there and not in a parent folder, and then the `npm install` line above. Save this as `index.html`:

```html
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Note</title>
<label for="note">Note</label>
<textarea id="note" rows="8"></textarea>
<p id="status" role="status"></p>
<script type="module">
  import { createShellClient, ShellRequestError } from "/node_modules/@phil8-li/open-ios-web-shell/dist/client.js"

  const note = document.getElementById("note")
  const draft = createShellClient().draft("note", {
    coversPage: true, // the user can type nowhere else on this page
    onStatus: (status) => { document.getElementById("status").textContent = status },
  })
  note.oninput = () => draft.update(note.value)
  try {
    const stored = await draft.load() // show it, never send it by itself
    if (stored && !note.value) note.value = stored.text
  } catch (error) {
    if (!(error instanceof ShellRequestError)) throw error // for example "no-shell" in a browser
  }
</script>
</html>
```

Serve the folder with `python3 -m http.server 8080 --bind 127.0.0.1`. In a browser without the app, the status stays blank until you type. It then changes from `waiting` to `unsaved`.

**2. The app.** Make an iOS app in Xcode, add the package, and replace the file that has `@main`:

```swift
import SwiftUI
import WebShell

struct Bridge: BridgeProvider {}

@MainActor func makeShell() throws -> UITabBarController {
  let config = try ShellConfig(
    origin: "http://127.0.0.1:8080",
    destinations: [Destination(id: "note", title: "Note", path: "/", symbolName: "square.and.pencil")],
    allowLoopback: true)  // for a debug build. A release needs your HTTPS origin.
  var options = ShellOptions(bridgeProvider: Bridge())
  options.drafts = ShellDraftOptions(
    storage: FileDraftStorage(directory: .applicationSupportDirectory.appending(path: "drafts")))
  return makeWebShell(config, options: options)
}

struct Shell: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> UITabBarController {
    do { return try makeShell() } catch { fatalError(error.localizedDescription) }
  }
  func updateUIViewController(_ shell: UITabBarController, context: Context) {}
  static func dismantleUIViewController(_ shell: UITabBarController, coordinator: ()) {
    (shell as? WebShellController)?.teardown()
  }
}

@main struct NoteApp: App {
  var body: some Scene { WindowGroup { Shell().ignoresSafeArea() } }
}
```

In the Info tab of the target, add `App Transport Security Settings` with `Allow Local Networking` set to `YES`. Run it in a simulator and type. The status under the note ends with `disk`. Stop the app and start it again: the text is back.

The [example app](docs/EXAMPLES.md#the-example-app) shows five tabs, both web view modes, a share sheet and links to other sites. The [adaptive app](examples/adaptive-app/README.md) keeps long notes through kills, lost connections and rotations, and saves each one once.

## The main ideas

- **Tab.** One `Destination` with an id, a title and a path. Each tab has its own web view, made on the first visit. With `sharedWebView`, one page draws all tabs.
- **Document.** Each loaded page gets a new identifier, its *epoch*. A message of an older page is refused. A page that Back brings back from memory keeps its own.
- **Bridge.** Off by default. With a `BridgeProvider`, the page and the app agree on version 1 or 2 and on a list of capabilities. Without an app, the same page works as a web page.
- **Request.** `client.request("share", …)` runs your [`RequestProvider`](docs/REQUESTS.md) and gets one answer.
- **Draft.** `client.draft("chat-42")` saves [text with a revision](docs/DRAFTS.md). Its status says where the text is: in the page, in the app's memory, or on the disk.
- **Release and return.** A hidden tab may go when the user typed nothing, or when the page says that its draft has all the text. This also counts for the pages behind Back. [The rules](docs/WEBVIEWS.md#when-a-hidden-tab-may-be-released)

The app is the trusted side. Checks in the page help you find mistakes. They do not protect the app.

## Limits

- Text of the last second can be lost when a process ends. The client saves 250 ms after a change and at most 1 s after the first one.
- One draft has at most 65,536 bytes of UTF-8 unless you raise the limit. [All limits and errors](docs/LIMITS.md)
- Most tests use WebKit on macOS, and a few run in an iPhone simulator. Swipe back works in the simulator with iOS 18.6. With iOS 26.2 the simulator cancels the test's swipe in any web view, so it is not proven there; the Back button works. Nothing was tested on an iPhone: not the keyboard, VoiceOver, Dynamic Type, suspension or memory pressure. [What was tested where](docs/COMPATIBILITY.md#what-was-tested)
- Website data stays in memory unless you give a store with `websiteDataStore`.

## Documentation

| Page | Read it to |
| --- | --- |
| [Examples](docs/EXAMPLES.md) | Run the example app and copy working code |
| [Page client](docs/CLIENT.md) · [Requests](docs/REQUESTS.md) · [Drafts](docs/DRAFTS.md) · [Web views](docs/WEBVIEWS.md) | Use one part in depth |
| [API](docs/API.md) | Look up a name in Swift or TypeScript |
| [Limits](docs/LIMITS.md) · [Troubleshooting](docs/TROUBLESHOOTING.md) | Handle an error, or find a cause |
| [Compatibility](docs/COMPATIBILITY.md) · [Migration](docs/MIGRATION.md) · [Changelog](CHANGELOG.md) | Upgrade, turn a part off, or go back |
| [Performance](docs/PERFORMANCE.md) | See numbers and measure your own |
| [Architecture](docs/ARCHITECTURE.md) · [Tests](docs/TESTING.md) · [Handoff](docs/HANDOFF.md) · [Requirements](docs/REQUIREMENTS.md) · [Roadmap](docs/ROADMAP.md) | Change the project |

## Work on it

You need Git and Node.js 24 or newer. The Swift tests need macOS and Swift 6.

```sh
git clone https://github.com/phil8-li/open-ios-web-shell.git
cd open-ios-web-shell
npm ci
npm run typecheck && npm test
```

[Contributing](CONTRIBUTING.md) has the other checks. Coding agents start with [AGENTS.md](AGENTS.md).
