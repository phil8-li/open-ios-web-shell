# Open iOS Web Shell

Host one trusted web origin in a native iPhone tab bar. Each tab keeps its own history. All tabs share one ephemeral website data store. The shell checks navigation actions and final responses, blocks popup and off-origin navigation, and offers a retry to the configured start page on load failure.

## Run the two-tab example

1. Run `swift test` with Swift 6 from this directory to verify the URL policy.
2. On macOS with Xcode 16+ and XcodeGen installed, run `python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web`.
3. In another terminal, run `cd Example && xcodegen generate && open Demo.xcodeproj`. Run Demo on an iPhone simulator. Exercise tab switching, same-origin links, back navigation and the blocked external link. Stop the server, relaunch, then restart the server and tap Retry.

## Embed

Add this directory as a Swift package and link WebShell. Pass a ShellConfig to makeWebShell on the main actor, as in Example/App/Demo.swift. Use a canonical HTTPS origin without a trailing slash and one to five Destination values. Paths start with one slash. A URL with a different explicit port is rejected.

Only the simulator demo opts into loopback HTTP. Never ship that opt-in or the example transport settings. This navigation policy does not filter subresource requests or implement authentication. Use a trusted site with its own CSP. There is no native message bridge, persistence, signing identity or privileged action handler included.
