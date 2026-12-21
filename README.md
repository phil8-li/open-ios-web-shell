# Open iOS Web Shell

Wrap a web app in a native iPhone tab bar with Swift and WKWebView. Includes per-tab history, same-origin navigation, and retry controls.

[![Tests](https://github.com/phil8-li/open-ios-web-shell/actions/workflows/test.yml/badge.svg)](https://github.com/phil8-li/open-ios-web-shell/actions/workflows/test.yml) · [MIT License](LICENSE)

Requires iOS 16+ and Swift 6. Tabs share an ephemeral website data store. Each keeps its own navigation history.

## Run the two-tab example

1. Run `swift test` with Swift 6 from this directory to verify the URL policy.
2. On macOS with Xcode 16+ and XcodeGen installed, run `python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web`.
3. In another terminal, run `cd Example && xcodegen generate && open Demo.xcodeproj`. Run Demo on an iPhone simulator. Exercise tab switching, same-origin links, back navigation and the blocked external link. Stop the server, relaunch, then restart the server and tap Retry.

## Embed

```swift
import WebShell

let config = try ShellConfig(
    origin: "https://example.org",
    destinations: [
        .init(id: "home", title: "Home", path: "/"),
        .init(id: "help", title: "Help", path: "/help")
    ]
)
let tabs = makeWebShell(config)
```

Add this directory as a Swift package and link WebShell. Pass a ShellConfig to makeWebShell on the main actor, as in [Demo.swift](Example/App/Demo.swift). Use a canonical HTTPS origin without a trailing slash and one to five Destination values. Paths start with one slash. A URL with a different explicit port is rejected.

Only the simulator demo opts into loopback HTTP. Never ship that opt-in or the example transport settings. This navigation policy does not filter subresource requests or implement authentication. Use a trusted site with its own CSP. There is no native message bridge, persistence, signing identity or privileged action handler included.

## License

Released under the [MIT License](LICENSE).

## Maintainer handoff

The Swift package supports separate tab histories. The optional TypeScript entry validates a supplied iOS bridge, document epoch, tab IDs, menu actions, lifecycle and insets. The demo does not inject a bridge.

Read the [handoff](docs/HANDOFF.md), [requirements](docs/REQUIREMENTS.md) and [test guide](docs/TESTING.md).

### Swift integration

WebOrigin validates canonical HTTPS origins and compares scheme, host and effective port. Supply trusted configuration only. Enable HTTP loopback solely for debug builds. Apply route restrictions separately.
