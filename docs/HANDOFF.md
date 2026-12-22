# Open iOS Web Shell handoff

The Swift package (`WebShell`) supports lazy per-tab histories and opt-in shared-WebView mode (`ShellOptions`), canonical origin and optional `allowedOrigins` checks (`WebOrigin` + `ShellConfig`), platform-neutral `NavigationPolicy` (actions, redirects, popups, deep links, same-document/back-forward detection, response and retry policy), `BridgeProtocol`/`BridgeSession` (v1/v2 negotiation, `BridgeFrameInfo` validation, monotonic `seq`, duplicate handshake rejection, opt-in v2 `chrome` takeover confirmation, `lifecycle` payloads), platform-neutral `ShellCoordinator` (provisional-vs-committed transitions, single-step back gestures, recovery with mid-recovery interruption handling, deterministic replay), and `WebShellController` (`UITabBarController` subclass with `openDeepLink(_:)`, `teardown()`, observer/view counts, host-managed draft storage, and memory-warning eviction).

The TypeScript package (`@phil8-li/open-ios-web-shell`) ships as single-file `dist/index.js` + `dist/index.d.ts` with 25 runtime exports and 41 exported types (preserving all 18 original runtime exports and 27 original types), covering bridge validation, v1/v2 negotiation, capability/sequence enforcement, handshake controller with timeout web fallback, origin/URL parity helpers, bounded warm tab state store, opt-in v2 `chrome` events, `createShellLifecycleController`, `createLifecycleTestHarness`, and `replayShellEvents`.

The offline demo (`Example/App/Demo.swift` + `Example/web/`) provides a zero-account, self-contained 5-destination field workspace (`Home`, `Guide`, `Notes`, `Tasks`, `Settings`) with no external network dependencies. It restricts loopback HTTP (`127.0.0.1:8080`) and the demo bridge toggle strictly to `#if DEBUG`; Release falls back to the `https://example.org` placeholder with `allowLoopback: false` and the bridge disabled until replaced with a host-controlled HTTPS origin.

## Start here

Read [requirements](REQUIREMENTS.md), [architecture](ARCHITECTURE.md), [roadmap](ROADMAP.md), and [verification](TESTING.md).

A user writes a draft, switches across tabs, cancels a swipe-back gesture, backgrounds the app, returns, and retries after the web process ends. No stale message or superseded recovery may change the selected page, duplicate a commit, or silently lose a committed draft.

## Verification record

Environment: Linux x86_64, Node v24.23.0. Recorded before final branch merge:
- TypeScript branch (`feat/ts-bridge-lifecycle`, commit `18f5d20ac7f87cde169794137f4a25ef04a60662`): `npm run typecheck && npm test` passed — **40/40 Node tests** (including all 20 unmodified baseline tests). `git diff --exit-code -- dist` clean after rebuild. Artifacts: `dist/index.js` 61,229 B (was 29,921 B at `c1b394f`, 22,131 B at `bb5aa80`), `dist/index.d.ts` 21,754 B (was 10,678 B at `c1b394f`, 7,559 B at `bb5aa80`).
- Swift branch (`feat/swift-state-machine`, commit `a1affd1f09c908ec5f161ab4f2492bc3ba858e6e`): **65 XCTest methods** (23 original + 42 new: `ShellCoordinatorTests` 30, `StructuredBridgeTests` 13, `PolicyTests` 11, `ProtocolCompatibilityTests` 7, `WebOriginTests` 4). **Not compiled or executed on Linux.**

### Standalone stress suite (`stress.mjs`, seed `20261222`, against `18f5d20`)

- `shared` mode: 500 switches (5 destinations × 100) + draft edits (checked before each overwrite and after every recovery) + viewport rotations + 33 cancelled back gestures + background + termination + recovery — **0 duplicate commits, 0 stale-epoch hijacks, 0 lost committed drafts** (virtual page 3,699 ms, native 1,247 ms; 29.2 ms wall with `--expose-gc`).
- `per-tab` mode: 500 switches + 33 cancelled back gestures — **0 duplicate commits, 0 stale-epoch hijacks, 0 lost committed drafts** (virtual page 3,754 ms, native 1,301 ms; 11.7 ms wall with `--expose-gc`).
- Deterministic replays: 1,000 replay runs (42,750 events, asserting exact 6 transitions/run, `rejectedStaleEpoch >= 1`, and expected final selection) — **0 duplicate commits, 0 stale-epoch hijacks** (virtual page 24,532 ms, native 11,341 ms).
- WebContent recoveries: 50 recoveries (38 interrupted mid-recovery by tab switch, deep link with verified reconnect/selection, or background + second termination) — **0 duplicate commits, 0 stale-epoch hijacks, 0 lost committed drafts**.
- 5 post-warmup batches (3 warmup batches, 200 shared + 200 per-tab transitions per batch, `--expose-gc`):
  - RSS 75,244 → 75,244 KiB (**0.00%** growth, limit ≤ 10%), `heapUsed` 5,402 → 5,344 KiB (**-1.06%**), post-teardown `activeViewCount === 0`, `activeObserverCount === 0`.
  - Default GC (no `--expose-gc`): RSS 76,620 → 76,620 KiB (**0.00%** growth), `heapUsed` 7,420 → 7,110 KiB (**-4.17%**).

### Benchmark (`bench.mjs`, seed `20261222`, warmup 4, 11 alternating pairs, against `18f5d20`)

Measured Node medians and P95 on one Linux machine, not universal guarantees or iOS runtime measurements.

Compared against pinned `bb5aa80`:

| Workload | Inputs | Median (before → after) | Speedup | P95 (after) | After, inputs/s |
| --- | ---: | ---: | ---: | ---: | ---: |
| `originChecks` | 100,000 | 169.171 → 12.378 ms | 13.67× | 15.301 ms | 8,078,968 |
| `dispatch` | 100,000 | 7.893 → 4.532 ms | 1.74× | 5.175 ms | 22,067,407 |
| `coalesce` (insets) | 100,000 | 6.579 → 4.860 ms | 1.35× | 5.138 ms | 20,574,523 |

Compared against previous `main` (`c1b394f`):

| Workload | Inputs | Median (before → after) | Speedup | P95 (after) | After, inputs/s |
| --- | ---: | ---: | ---: | ---: | ---: |
| `originChecks` | 100,000 | 10.970 → 10.939 ms | 1.00× | 13.967 ms | 9,141,854 |
| `dispatch` | 100,000 | 5.090 → 4.489 ms | 1.13× | 11.056 ms | 22,277,525 |
| `coalesce` (insets) | 100,000 | 5.362 → 4.889 ms | 1.10× | 5.048 ms | 20,452,742 |
| `warmStoreSet` | 50,000 | 83.129 → 5.227 ms | 15.90× | 5.634 ms | 9,566,192 |
| `coalesceViewport`* | 100,000 | 5.451 → 6.666 ms | 0.82× | 7.082 ms | 15,002,400 |
| `deepLinkResolve` | 10,000 | candidate-only: 86.066 ms | — | 93.830 ms | 116,190 |
| `lifecycleTrans` | 5,000 | candidate-only: 6.749 ms | — | 8.130 ms | 740,880 tx/s |

\*`c1b394f` ignored `coalesceViewport` and returned 100-item arrays; `18f5d20` validates all 100 items and coalesces each burst to 1 event.
Virtual lifecycle split for `lifecycleTrans` (5,000 transitions): `pageContent(begin -> ready)` = 52,674 ms (10.53 ms/tx), `nativeTransition(ready -> commit)` = 17,467 ms (3.49 ms/tx).

### Unverified on Linux (required before release)

- **macOS 15 + Swift 6 / Xcode 16 CI:** `swift test` (65 XCTest methods) and `cd Example && xcodegen generate && xcodebuild -project Demo.xcodeproj -scheme Demo -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build` (Swift 6 strict concurrency for `Sources/WebShell/*` and `Example/App/Demo.swift`).
- **Post-merge `site/aeo-audit.mjs`:** After merging all three branches together, re-run `node site/aeo-gen.mjs --check && node site/aeo-audit.mjs && node site/check.mjs` so the audit verifies `40 Node tests` and `65 XCTest methods` directly against the merged `test.mjs` and `Tests/WebShellTests/`.
- **WebKit simulator & physical iPhone checks (hardware-only):**
  - Confirm provisional bootstrap scripts added in `didStartProvisionalNavigation` reach the page before commit.
  - Note: pages restored from WebKit's back/forward cache retain their prior epoch and fall back to web mode; verify desired UX.
  - Keyboard/IME composition, `--webshell-keyboard` overlap, and shared-view reparenting without dropping first responder or cancelled swipe-back gestures.
  - VoiceOver focus and navigation announcements (including hidden web tab bar when `chrome` is confirmed vs. visible on v1/fallback).
  - Real `webViewWebContentProcessDidTerminate` recovery and memory-warning eviction.
  - Instruments Leaks/Allocations RSS profiling, plus physical iPhone latency targets (hot-tab switch P95 ≤ 150 ms, offline cold-start P95 ≤ 1.5 s, real WebContent RSS).

## Next change

1. Merge the three feature branches (`feat/swift-state-machine`, `feat/ts-bridge-lifecycle`, `feat/example-stress-bench`) and run the full post-merge checks (`npm run typecheck && npm test`, `npm run bench`, `npm run stress`, `node site/aeo-gen.mjs --check && node site/aeo-audit.mjs && node site/check.mjs`).
2. Run `swift test` and the `Example/` `xcodebuild` check on macOS 15 + Xcode 16.
3. Execute the [physical iPhone verification protocol](TESTING.md#physical-iphone-verification-protocol-hardware-only) and record device model, iOS version, commit SHA, and measured values here.

## Browser simulator and Pages

The [landing page](https://phil8-li.github.io/open-ios-web-shell/) runs the built web module against synthetic iOS peers. Run `node site/serve.mjs` after `npm run build` for a project-subpath preview. `node site/stage.mjs <empty-directory>` uses the same allowlist as GitHub Pages. Site assets do not belong in the npm package `files` list.
