# Roadmap

For each milestone, links point to the implementation, tests, and remaining limitations. The list describes targets and verified scope rather than certifying unrun platform checks.

## P0 · Before integrating a change

Target: Reject invalid origins, unknown destinations, non-main-frame messages, old document epochs, non-finite insets, and missing capabilities. Test both redirects and final main-frame responses.

- **Implementation:**
  - Canonical origin unification with non-loopback FQDN/TLD checks, raw authority credential/backslash rejection, and optional `allowedOrigins`: [WebOrigin.swift](../Sources/WebShell/WebOrigin.swift), [ShellConfig.swift](../Sources/WebShell/ShellConfig.swift).
  - Platform-neutral navigation policy (actions, redirect chains, popups, deep links, main-frame/subframe responses, same-document/back-forward detection, error filtering, retry URL selection): [NavigationPolicy.swift](../Sources/WebShell/NavigationPolicy.swift), wired into [WebShell.swift](../Sources/WebShell/WebShell.swift); `#if DEBUG` loopback guard in [Demo.swift](../Example/App/Demo.swift).
  - Active `BridgeFrameInfo` validation (`.untrustedFrame` on non-main-frame / untrusted origin) and Darwin-guarded `CoreFoundation` JSON integer extraction: [BridgeProtocol.swift](../Sources/WebShell/BridgeProtocol.swift).
  - TypeScript capability enforcement (`Object.hasOwn`), strict `isValidOrigin` parity (control chars, backslashes, empty ports), `createTabGuard`, monotonic `seq`, and sanitized theme tokens: [src/index.ts](../src/index.ts).
- **Tests:**
  - Swift unit tests: [PolicyTests.swift](../Tests/WebShellTests/PolicyTests.swift), [WebOriginTests.swift](../Tests/WebShellTests/WebOriginTests.swift), [ProtocolCompatibilityTests.swift](../Tests/WebShellTests/ProtocolCompatibilityTests.swift).
  - TypeScript unit tests: [test.mjs](../test.mjs).
- **Remaining limitations:**
  - Swift compilation and `swift test` require macOS 15 + Swift 6 (see CI job `swift` in [.github/workflows/test.yml](../.github/workflows/test.yml)).

## P1 · Lifecycle resilience & deterministic recovery

Target: Isolate provisional vs. committed epochs, enforce single-step back gestures, gate chrome takeover on explicit native confirmation, recover cleanly from WebContent termination (including mid-recovery interruption), and track observers/views to zero on teardown.

- **Implementation:**
  - Platform-neutral state machine and deterministic replay harness (`ShellCoordinator`): [ShellCoordinator.swift](../Sources/WebShell/ShellCoordinator.swift), wired into `WebShellController` in [WebShell.swift](../Sources/WebShell/WebShell.swift).
  - Staged provisional bootstrap scripts in `WKWebView` (restoring committed script on cancelled navigation), `WKUIDelegate` popup/dialog handling, token-tracked observer bag (`teardown()` + `deinit`), lazy per-tab host instantiation, and memory-warning eviction of clean inactive hosts: [WebShell.swift](../Sources/WebShell/WebShell.swift).
  - TypeScript lifecycle controller, deterministic replay engine (`replayShellEvents`), injectable lifecycle test harness (`createLifecycleTestHarness`), reentrancy-safe `acceptBridge`, immediate getter unsupported-version fallback, safe `WarmTabStateStore.restore`, viewport batch coalescing, and fast UTF-8 length accounting: [src/index.ts](../src/index.ts).
  - Offline, zero-account, zero-network 5-destination field workspace example: [Example/web/](../Example/web/), [Demo.swift](../Example/App/Demo.swift).
  - Standalone stress harness and enhanced baseline benchmark: [stress.mjs](../stress.mjs), [bench.mjs](../bench.mjs).
- **Tests:**
  - 5 destinations × 100 switches, 1,000 deterministic replays, 50 recovery cycles with mid-recovery interruptions, observer/view cleanup, and 5-batch memory-growth checks in [test.mjs](../test.mjs), [stress.mjs](../stress.mjs), and [ShellCoordinatorTests.swift](../Tests/WebShellTests/ShellCoordinatorTests.swift).
- **Remaining limitations (hardware-only):**
  - **Unverified on real hardware:** IME composition, soft-keyboard inset delivery on iOS, VoiceOver focus/announcements, shared-`WKWebView` reparenting feel, real `WKWebView` WebContent process termination, Instruments Leaks/Allocations RSS profiling, and physical iPhone latency targets (hot-tab P95 `<= 150 ms`, offline cold-start P95 `<= 1.5 s`). See [TESTING.md](TESTING.md#physical-iphone-verification-protocol-hardware-only).

## P2 · Compatibility & opt-in capabilities

Target: Support opt-in v2 capabilities (`haptics`, `sheet`, `viewport`, `chrome`, `lifecycle`) without breaking existing v1 callers, exhaustive switches, or bridge-less browsers.

- **Implementation:**
  - Opt-in `ThemeProvider`, `NavigationProvider`, `HapticProvider`, `SheetProvider`, and `chrome` takeover confirmation: [Providers.swift](../Sources/WebShell/Providers.swift), [BridgeProtocol.swift](../Sources/WebShell/BridgeProtocol.swift), [src/index.ts](../src/index.ts).
  - Preserved `ValidatedBridgeMessage`, `BridgeRejectionReason`, `NavigationPolicy.Reason`, and all original TypeScript exports/types.
- **Tests:**
  - Five-way compatibility matrix (`Old Shell × New Page`, `New Shell × Old Page`, `New × New`, `Old × Old`, `Bridge-less Browser`) plus incompatible v3 fallback in [test.mjs](../test.mjs) and Swift XCTests.
- **Remaining limitations:**
  - End-to-end Swift-to-JS cross-process execution inside `WKWebView` across the compatibility pairings requires macOS Simulator and physical iPhone testing.

## Non-goals (app-owned boundary)

- Offline asset caching, custom URL-scheme interception, authentication, account storage, persistent draft databases, and native effect rate-limiting remain strictly owned by the embedding app.
- Do not add generic `eval`, arbitrary script execution, token/cookie access, or raw HTTP body bridge interfaces.
