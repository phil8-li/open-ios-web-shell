# Open iOS Web Shell handoff

The Swift package supports per-tab histories and opt-in shared-WebView mode (`ShellOptions`), unified canonical origin checks (`WebOrigin` + `ShellConfig.webOrigin`), platform-neutral `NavigationPolicy`, v1/v2 `BridgeProtocol`/`BridgeSession`, and opt-in `BridgeProvider`, `ThemeProvider`, and `NavigationProvider` protocols. The TypeScript package (`@phil8-li/open-ios-web-shell`) validates an iOS bridge, negotiates protocol v1/v2, enforces capabilities and monotonic `seq` numbers, provides `createTabGuard`, `isValidOrigin`, `"navigated"` acknowledgements, and `createHandshakeController` / `waitForBridgeHandshake` with timeout web fallback. The demo (`Example/App/Demo.swift`) does not inject a bridge and restricts loopback HTTP to `#if DEBUG`.

## Start here

Read [requirements](REQUIREMENTS.md), [architecture](ARCHITECTURE.md), and [roadmap](ROADMAP.md). Exercise `readNavigationEvent(message, epoch, acceptsTab, options)` and `createNavigationEventReader(epoch, acceptsTab, options)` before changing the implementation.

A student writes a draft, switches to a guide, returns, and retries after the web process ends. No stale message may change the selected page.

## Verification record

- **Branch / implementation commit:** `agent/open-ios-web-shell`, implementation commit `641f06aeb7d2ae9082fb86f81410f2010f20b651` (based on `9e48d6e`)
- **Environment:** Linux x86_64, Node `v24.23.0`, npm `11.21.3`
- **Verified locally (passed):**
  1. `npm run typecheck` (`tsc --noEmit`) — passed (0 errors).
  2. `npm test` (`npm run build && node --test test.mjs`) — passed (10/10 tests, up from 1/1).
  3. `npm pack --dry-run` — passed (5 files: `LICENSE`, `README.md`, `dist/index.d.ts`, `dist/index.js`, `package.json`).
  4. Isolated tarball install check in a clean `/tmp` consumer directory (`npm pack` -> `npm init -y` -> `npm install <tarball>` -> ESM runtime import of `@phil8-li/open-ios-web-shell` + `tsc --noEmit --strict` typecheck against shipped `dist/index.d.ts`) — passed.
  5. Tracked `dist/` matches fresh `npm run build` output.
- **Unverified / skipped locally (must be run on macOS / real iPhone):**
  1. **Swift compilation & `swift test` — not compiled locally:** Swift 6 toolchain is not installed on this Linux host. Updated Swift sources (`Sources/WebShell/*.swift`, `Example/App/Demo.swift`) and tests (`Tests/WebShellTests/*.swift`, 16 test methods across 3 test suites, up from 4 across 2) were audited for Swift 6 strict concurrency and must be compiled and run via `swift test` on macOS 15 / Swift 6 (or GitHub Actions `swift` job).
  2. **iOS Simulator demo build:** `cd Example && xcodegen generate && xcodebuild -project Demo.xcodeproj -scheme Demo -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build` requires macOS with Xcode 16+ and XcodeGen.
  3. **Live WebKit behavior:** `WKWebView` redirect callbacks, `webViewWebContentProcessDidTerminate` reload recovery, `sharedWebView` reparenting, `WKUserScript` injection, and `WKScriptMessageHandler` frame-origin verification.
  4. **Real-device iPhone checks:** IME composition, soft-keyboard inset delivery (`keyboardWillChangeFrameNotification`), and restored focus across tab switches and process termination.

## Next change

1. Run `swift test` and the `Example/` `xcodebuild` check on macOS 15 + Xcode 16 to verify all Swift 6 sources and unit tests compile and pass.
2. Execute manual iPhone verification for IME composition, keyboard insets, focus restoration, and `webViewWebContentProcessDidTerminate` recovery.

See [the roadmap](ROADMAP.md) and [verification steps](TESTING.md). Record the commit, operating system, exact command and any unverified case when handing work to the next maintainer. Pass only public, reproducible examples between projects.

## Related library

[Open Design System](https://github.com/phil8-li/open-design-system) — Optional theme tokens must not become a requirement for a web host.

### Swift integration

`WebOrigin` validates canonical HTTPS origins and compares scheme, host, and effective port (matching explicit default ports such as `:443`). `ShellConfig` exposes `webOrigin` and delegates `permits(_:)` to `WebOrigin.trusts(_:)`. Supply trusted configuration only, enable HTTP loopback solely inside `#if DEBUG`, and apply route restrictions via `NavigationProvider` only after `NavigationPolicy` approves the origin.
