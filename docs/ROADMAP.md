# Roadmap

For each milestone, links point to the implementation, tests, and remaining limitations. The list describes targets and verified scope rather than certifying unrun platform checks.

## P0 · Before integrating a change

Target: Reject invalid origins, unknown destinations, old document epochs, non-finite insets and missing capabilities. Test both redirects and final main-frame responses.

- **Implementation:**
  - Canonical origin unification (`WebOrigin` + `ShellConfig.webOrigin` + `ShellConfig.Invalid: LocalizedError`): [WebOrigin.swift](../Sources/WebShell/WebOrigin.swift), [ShellConfig.swift](../Sources/WebShell/ShellConfig.swift).
  - Platform-neutral navigation policy (actions, redirect chains, main-frame/subframe responses, error domain/WebKit 102 filtering, retry URL selection): [NavigationPolicy.swift](../Sources/WebShell/NavigationPolicy.swift), wired into [WebShell.swift](../Sources/WebShell/WebShell.swift); `#if DEBUG` loopback guard in [Demo.swift](../Example/App/Demo.swift).
  - TypeScript capability enforcement, `createTabGuard`, monotonic `seq` + `createNavigationEventReader`, and `isValidOrigin` parity helper: [src/index.ts](../src/index.ts).
- **Tests:**
  - Swift unit tests (redirect chains, final 2xx/3xx/4xx/5xx responses, `:443`, subframes, ignorable errors, retry URL): [PolicyTests.swift](../Tests/WebShellTests/PolicyTests.swift), [WebOriginTests.swift](../Tests/WebShellTests/WebOriginTests.swift).
  - TypeScript unit tests (all event types, invalid origins, unknown tabs, old epochs, non-finite/NaN/out-of-range insets, missing capabilities, stale sequences, malformed payloads): [test.mjs](../test.mjs).
- **Remaining limitations:**
  - Swift compilation and `swift test` cannot run on Linux without a Swift toolchain; live `WKWebView` redirect/response callbacks and `xcodebuild` require macOS 15 + Xcode 16 (see CI job `swift` in [.github/workflows/test.yml](../.github/workflows/test.yml)).

## P1 · Before enabling by default

Target: Add an opt-in shared WebView mode. Require navigation acknowledgement and Web fallback on handshake timeout. Test IME composition, keyboard insets and restored focus on a real phone.

- **Implementation:**
  - Opt-in `ShellOptions` (`sharedWebView`, `handshakeTimeout`, optional `bridgeProvider`, `themeProvider`, `navigationProvider`) and `makeWebShell(_:options:)` overload: [Providers.swift](../Sources/WebShell/Providers.swift), [WebShell.swift](../Sources/WebShell/WebShell.swift).
  - Document-epoch rotation, `"navigated"` acknowledgement tracking, and handshake timeout web fallback in Swift & TypeScript: [BridgeProtocol.swift](../Sources/WebShell/BridgeProtocol.swift), [src/index.ts](../src/index.ts).
- **Tests:**
  - TypeScript tests for `createHandshakeController`, `waitForBridgeHandshake` (connect, async attach, timeout, pre-abort, dispose, throwing `onFallback`, missing bridge, unsupported version), and the full acceptance scenario (`draft -> switch tab -> return -> process termination -> retry` without stale messages changing the page): [test.mjs](../test.mjs).
  - Swift `BridgeSession` tests for epoch rotation/invalidation on failure, required pending `"navigated"` ack + timeout fallback, monotonic v2 outbound insets/navigate sequences, and handshake timeout fallback: [ProtocolCompatibilityTests.swift](../Tests/WebShellTests/ProtocolCompatibilityTests.swift).
- **Remaining limitations:**
  - **Unverified on real hardware:** IME composition, soft-keyboard inset delivery on iOS, focus restoration across tab switches, shared-`WKWebView` reparenting behavior, and `WKWebView` WebContent process termination require manual testing on a physical iPhone (and Xcode Simulator for builds).

## P2 · Follow-up work

Target: Add opt-in native theme and navigation providers. Verify four combinations of old/new web and native clients.

- **Implementation:**
  - Opt-in `ThemeProvider` (`ShellTheme`) and `NavigationProvider` (`NavigationContext`) protocols in Swift (never required for web hosts, never able to weaken origin trust): [Providers.swift](../Sources/WebShell/Providers.swift), [NavigationPolicy.swift](../Sources/WebShell/NavigationPolicy.swift), [WebShell.swift](../Sources/WebShell/WebShell.swift).
  - Protocol v1/v2 version negotiation (`BridgeProtocol.negotiate`, `negotiateProtocolVersion`, `negotiateIOSBridge`) and optional `"theme"` event: [BridgeProtocol.swift](../Sources/WebShell/BridgeProtocol.swift), [src/index.ts](../src/index.ts).
- **Tests:**
  - Four-way compatibility matrix (`old web v1 / new web v1+v2` × `old native v1 / new native v1+v2`) plus incompatible v3 fallback in both [test.mjs](../test.mjs) and [ProtocolCompatibilityTests.swift](../Tests/WebShellTests/ProtocolCompatibilityTests.swift).
  - `NavigationProvider` origin-trust invariant tests in [PolicyTests.swift](../Tests/WebShellTests/PolicyTests.swift).
- **Remaining limitations:**
  - End-to-end Swift-to-JS cross-process execution inside `WKWebView` across the 4 client/host combinations requires macOS/iOS simulator or device testing.

## Structured v2 and burst handling

- Implemented: generation-bound timers, separate Retry and teardown lifetimes, script newline escaping, direct Data decoding, cached origin and capability checks, bounded tab snapshots, payload-free diagnostics, batch coalescing and host-gated v2 haptics, sheets and viewport metrics.
- Preserve the existing 1–5 native destination policy. The 100-destination [stress suite](../test.mjs) exercises independent web readers, not hundreds of native views.
- Before device rollout, run [Swift tests](../Tests/WebShellTests/StructuredBridgeTests.swift), the simulator build and [device checks](TESTING.md) including long-running memory profiles. Do not infer on-device performance from [Node measurements](../bench.mjs).
- Offline assets, network interception, persistent storage and effect policy remain app-owned. Do not install a global URL handler or relax origin checks for caching.
