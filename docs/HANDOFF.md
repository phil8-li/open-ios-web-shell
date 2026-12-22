# Open iOS Web Shell handoff

The Swift package (`WebShell`) supports lazy per-tab histories and opt-in shared-WebView mode (`ShellOptions`), canonical origin and optional `allowedOrigins` checks (`WebOrigin` + `ShellConfig`), platform-neutral `NavigationPolicy` (actions, redirects, popups, deep links, same-document/back-forward detection, response and retry policy), `BridgeProtocol`/`BridgeSession` (v1/v2 negotiation, `BridgeFrameInfo` validation, monotonic `seq`, duplicate handshake rejection, opt-in v2 `chrome` takeover confirmation, `lifecycle` payloads), platform-neutral `ShellCoordinator` (provisional-vs-committed transitions, single-step back gestures, recovery with mid-recovery interruption handling, deterministic replay), and `WebShellController` (`UITabBarController` subclass with `openDeepLink(_:)`, `teardown()`, observer/view counts, host-managed draft storage, and memory-warning eviction).

The TypeScript package (`@phil8-li/open-ios-web-shell`) ships as single-file `dist/index.js` + `dist/index.d.ts` with 25 runtime exports and 41 exported types (preserving all 18 original runtime exports and 27 original types), covering bridge validation, v1/v2 negotiation, capability/sequence enforcement, handshake controller with timeout web fallback, origin/URL parity helpers, bounded warm tab state store, opt-in v2 `chrome` events, `createShellLifecycleController`, `createLifecycleTestHarness`, and `replayShellEvents`.

The offline demo (`Example/App/Demo.swift` + `Example/web/`) provides a zero-account, self-contained 5-destination field workspace (`Home`, `Guide`, `Notes`, `Tasks`, `Settings`) with no external network dependencies. It restricts loopback HTTP (`127.0.0.1:8080`) and the demo bridge toggle strictly to `#if DEBUG`; Release falls back to the `https://example.org` placeholder with `allowLoopback: false` and the bridge disabled until replaced with a host-controlled HTTPS origin.

## Start here

Read [requirements](REQUIREMENTS.md), [architecture](ARCHITECTURE.md), [roadmap](ROADMAP.md), and [verification](TESTING.md).

A user writes a draft, switches across tabs, cancels a swipe-back gesture, backgrounds the app, returns, and retries after the web process ends. No stale message or superseded recovery may change the selected page, duplicate a commit, or silently lose a committed draft.

## Verification record

Merged feature branches (`feat/swift-state-machine`, `feat/ts-bridge-lifecycle`, `feat/example-stress-bench`) into `main` at `e53594800860517f22816ed71de2988795c0948d` (atop baseline `c1b394f512e11e956de3d35b12b994674be2b897` / reference `451118a9457f5c19cbebb26d0a2bc79da07e5929`):

- **Linux x86_64 (Node `v24.23.0`, npm `11.21.3`):**
  - `npm run typecheck && npm test`: **40/40 Node tests passed** (including all 20 unmodified baseline tests). `git diff --exit-code -- dist` clean after rebuild.
  - Packaging: `npm pack --dry-run` + isolated clean-directory tarball install of `@phil8-li/open-ios-web-shell` (`29.2 kB` `.tgz`, `108.7 kB` unpacked, 25 runtime exports, v1 minimal consumer + v2 chrome takeover + error handling verified). Artifacts: `dist/index.js` 61,229 B (was 29,921 B at `c1b394f`, 22,131 B at `bb5aa80`), `dist/index.d.ts` 21,754 B (was 10,678 B at `c1b394f`, 7,559 B at `bb5aa80`).
  - Site & AEO: `node site/aeo-gen.mjs --check`, `node site/aeo-audit.mjs`, `node site/check.mjs`, and `node site/stage.mjs` all passed against merged `40`/`65` counts (418,422 / 600,000 B site budget).
- **GitHub Actions `macos-15` (Xcode 16.4, iPhoneSimulator 18.5 SDK, Swift 6.0, run `51093780703` on `e535948`):**
  - `swift test`: **65/65 XCTest methods passed** in `1.810 s` with 0 failures and 0 Swift compiler warnings (`ShellCoordinatorTests` 30, `StructuredBridgeTests` 13, `PolicyTests` 11, `ProtocolCompatibilityTests` 7, `WebOriginTests` 4).
  - `cd Example && xcodegen generate && xcodebuild -project Demo.xcodeproj -scheme Demo -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`: **BUILD SUCCEEDED** (arm64 + x86_64, `-swift-version 6`, 0 Swift compiler warnings).

### Standalone stress suite (`stress.mjs`, seed `20261222`, merged `main` `e535948`)

- `shared` mode: 500 switches (5 destinations × 100) + draft edits (checked before each overwrite and after every recovery) + viewport rotations + 33 cancelled back gestures + background + termination + recovery — **0 duplicate commits, 0 stale-epoch hijacks, 0 lost committed drafts** (virtual page 3,699 ms, native 1,247 ms).
- `per-tab` mode: 500 switches + 33 cancelled back gestures — **0 duplicate commits, 0 stale-epoch hijacks, 0 lost committed drafts** (virtual page 3,754 ms, native 1,301 ms).
- Deterministic replays: 1,000 replay runs (42,750 events, asserting exact 6 transitions/run, `rejectedStaleEpoch >= 1`, and expected final selection) — **0 duplicate commits, 0 stale-epoch hijacks** (virtual page 24,532 ms, native 11,341 ms; 61.1 ms wall).
- WebContent recoveries: 50 recoveries (38 interrupted mid-recovery by tab switch, deep link with verified reconnect/selection, or background + second termination) — **0 duplicate commits, 0 stale-epoch hijacks, 0 lost committed drafts** (1.5 ms wall).
- 5 post-warmup batches (3 warmup batches, 200 shared + 200 per-tab transitions per batch, `--expose-gc`):
  - RSS 78,632 → 78,632 KiB (**0.00%** growth, limit ≤ 10%), `heapUsed` 5,427 → 5,339 KiB (**-1.62%**), post-teardown `activeViewCount === 0`, `activeObserverCount === 0`.

### Benchmark (`bench.mjs`, seed `20261222`, warmup 4, 11 alternating pairs, merged `main` `e535948`)

Measured Node medians and P95 on one Linux machine, not universal guarantees or iOS runtime measurements.

Compared against pinned `bb5aa80`:

| Workload | Inputs | Median (before → after) | Speedup | P95 (after) | After, inputs/s |
| --- | ---: | ---: | ---: | ---: | ---: |
| `originChecks` | 100,000 | 168.627 → 12.627 ms | 13.35× | 14.322 ms | 7,919,506 |
| `dispatch` | 100,000 | 7.404 → 4.430 ms | 1.67× | 4.868 ms | 22,574,077 |
| `coalesce` (insets) | 100,000 | 6.430 → 4.999 ms | 1.29× | 5.167 ms | 20,004,081 |

Compared against previous `main` (`c1b394f`):

| Workload | Inputs | Median (before → after) | Speedup | P95 (after) | After, inputs/s |
| --- | ---: | ---: | ---: | ---: | ---: |
| `originChecks` (single) | 100,000 | 12.986 → 12.827 ms | 1.01× | 15.801 ms | 7,796,098 |
| `dispatch` | 100,000 | 4.698 → 4.517 ms | 1.04× | 6.074 ms | 22,139,622 |
| `coalesce` (insets) | 100,000 | 5.198 → 5.008 ms | 1.04× | 6.531 ms | 19,967,652 |
| `warmStoreSet` | 50,000 | 90.971 → 5.303 ms | 17.15× | 7.105 ms | 9,428,305 |
| `coalesceViewport`* | 100,000 | 5.373 → 6.717 ms | 0.80× | 7.199 ms | 14,888,332 |
| `deepLinkResolve` | 10,000 | candidate-only: 85.065 ms | — | 87.422 ms | 117,557 |
| `lifecycleTrans` | 5,000 | candidate-only: 6.868 ms | — | 7.882 ms | 727,996 tx/s |

\*`c1b394f` ignored `coalesceViewport` and returned 100-item arrays; candidate validates all 100 items and coalesces each burst to 1 event.
Virtual lifecycle split for `lifecycleTrans` (5,000 transitions): `pageContent(begin -> ready)` = 52,674 ms (10.53 ms/tx), `nativeTransition(ready -> commit)` = 17,467 ms (3.49 ms/tx).

### Unverified on hardware (required before release)

- **Physical iPhone & live WebKit checks (hardware-only):**
  - Confirm provisional bootstrap scripts added in `didStartProvisionalNavigation` reach the page before commit.
  - Note: pages restored from WebKit's back/forward cache retain their prior epoch and fall back to web mode; verify desired UX.
  - Verify the 0.5 s fallback settlement for same-document back steps and ensure cancelled swipe-back gestures never drop focus or IME composition.
  - Keyboard/IME composition, `--webshell-keyboard` overlap, and shared-view reparenting without dropping first responder.
  - VoiceOver focus and navigation announcements (including hidden web tab bar when `chrome` is confirmed vs. visible on v1/fallback).
  - Real `webViewWebContentProcessDidTerminate` recovery and memory-warning eviction.
  - Instruments Leaks/Allocations RSS profiling, plus physical iPhone latency targets (hot-tab switch P95 ≤ 150 ms, offline cold-start P95 ≤ 1.5 s, real WebContent RSS).

## Next change

1. Execute the [physical iPhone verification protocol](TESTING.md#physical-iphone-verification-protocol-hardware-only) on a real device and record device model, iOS version, commit SHA, and measured latency/memory values here.
2. Validate WebKit back/forward cache (bfcache) and `didStartProvisionalNavigation` bootstrap script delivery order on iOS Simulator / physical iPhone.

## Browser simulator and Pages

The [landing page](https://phil8-li.github.io/open-ios-web-shell/) runs the built web module against synthetic iOS peers. Run `node site/serve.mjs` after `npm run build` for a project-subpath preview. `node site/stage.mjs <empty-directory>` uses the same allowlist as GitHub Pages. Site assets do not belong in the npm package `files` list.
