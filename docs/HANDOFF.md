# Open iOS Web Shell handoff

The Swift package supports per-tab histories and opt-in shared-WebView mode (`ShellOptions`), unified canonical origin checks (`WebOrigin` + `ShellConfig.webOrigin`), platform-neutral `NavigationPolicy`, v1/v2 `BridgeProtocol`/`BridgeSession`, and opt-in `BridgeProvider`, `ThemeProvider`, and `NavigationProvider` protocols. The TypeScript package (`@phil8-li/open-ios-web-shell`) validates an iOS bridge, negotiates protocol v1/v2, enforces capabilities and monotonic `seq` numbers, provides `createTabGuard`, `isValidOrigin`, `"navigated"` acknowledgements, and `createHandshakeController` / `waitForBridgeHandshake` with timeout web fallback. The demo (`Example/App/Demo.swift`) does not inject a bridge and restricts loopback HTTP to `#if DEBUG`.

## Start here

Read [requirements](REQUIREMENTS.md), [architecture](ARCHITECTURE.md), and [roadmap](ROADMAP.md). Exercise `readNavigationEvent(message, epoch, acceptsTab, options)` and `createNavigationEventReader(epoch, acceptsTab, options)` before changing the implementation.

A student writes a draft, switches to a guide, returns, and retries after the web process ends. No stale message may change the selected page.

## Verification record

Implementation commits `21b29fa` (TypeScript, generated package and benchmark) and `eb65654` (Swift) on baseline `bb5aa80`. Linux x86_64, Node v24.23.0, npm 11.21.3.

- `npm run build && npm run typecheck && npm test`: 18/18 Node tests passed (previously 10). `git diff --exit-code dist/` after rebuild, `npm pack --dry-run`, offline isolated tarball installation and import of all 18 runtime exports, and a strict TypeScript declaration check all passed.
- `node bench.mjs /absolute/path/to/previous/dist/index.js` with the baseline file matching `bb5aa80`; see [methodology](TESTING.md). Measured medians, not universal performance guarantees:

| 100,000 inputs | Before | After | Speedup | After, inputs/s |
| --- | ---: | ---: | ---: | ---: |
| Canonical origin checks | 167.451 ms | 13.941 ms | 12.01× | 7,172,938 |
| Mixed actions/insets | 7.165 ms | 4.718 ms | 1.52× | 21,197,354 |
| Coalesced inset bursts | 6.534 ms | 5.104 ms | 1.28× | 19,592,246 |

Final Node RSS including both versions and all fixtures: 172,392 KiB. Only origin checks crossed 10×; these measurements do not quantify Swift or device performance.

- **Unverified here:** Swift 6 and Xcode are not installed. There are 23 XCTest methods (previously 16); run `swift test` and the [simulator build](TESTING.md) on macOS. Test keyboard, IME, native effect gating, view disposal, and WebContent restart on an iPhone. A long-running Instruments memory profile is still required.

## Next change

1. Run `swift test` and the `Example/` `xcodebuild` check on macOS 15 + Xcode 16 to verify all Swift 6 sources and unit tests compile and pass.
2. Execute manual iPhone verification for IME composition, keyboard insets, focus restoration, and `webViewWebContentProcessDidTerminate` recovery.

See [the roadmap](ROADMAP.md) and [verification steps](TESTING.md). Record the commit, operating system, exact command and any unverified case when handing work to the next maintainer. Pass only public, reproducible examples between projects.

## Related library

[Open Design System](https://github.com/phil8-li/open-design-system) — Optional theme tokens must not become a requirement for a web host.

### Swift integration

`WebOrigin` validates canonical HTTPS origins and compares scheme, host, and effective port (matching explicit default ports such as `:443`). `ShellConfig` exposes `webOrigin` and delegates `permits(_:)` to `WebOrigin.trusts(_:)`. Supply trusted configuration only, enable HTTP loopback solely inside `#if DEBUG`, and apply route restrictions via `NavigationProvider` only after `NavigationPolicy` approves the origin.
