# Open iOS Web Shell handoff

The Swift package (`WebShell`) supports lazy per-tab histories and opt-in shared-WebView mode (`ShellOptions`), canonical origin and optional `allowedOrigins` checks (`WebOrigin` + `ShellConfig`), platform-neutral `NavigationPolicy` (actions, redirects, popups, deep links, same-document/back-forward detection, response and retry policy), `BridgeProtocol`/`BridgeSession` (v1/v2 negotiation, `BridgeFrameInfo` validation, monotonic `seq`, duplicate handshake rejection, opt-in v2 `chrome` takeover confirmation, `lifecycle` payloads), platform-neutral `ShellCoordinator` (provisional-vs-committed transitions, hidden-tab/background gating for `navigate`/`menu`/`action`/`haptic`/`sheet`, single-step back gestures, recovery with mid-recovery interruption handling, `ShellDraftStore.saveWithResult` / `saveDraftResult` with 65,536 UTF-8 byte cap and empty-destination rejection, `ShellRecoveryState` distinguishing recoverable WebContent process failures from unrecoverable memory states, `ProvisionalNavigationTracker`, deterministic replay), and `WebShellController` (`UITabBarController` subclass with `openDeepLink(_:)`, `teardown()`, observer/view counts, host-managed draft storage, `saveDraftResult(_:for:)`, `recoveryState(for:)`, action-URL fallback when `WKWebView.url` is `nil` at provisional start, single-consumption main-frame response cancellation, and memory-warning eviction).

The TypeScript package (`@phil8-li/open-ios-web-shell`) ships as single-file `dist/index.js` + `dist/index.d.ts` with 25 runtime exports and 48 exported types (preserving all 18 original runtime exports and 27 original types), covering bridge validation, v1/v2 negotiation, capability/sequence enforcement, handshake controller with timeout web fallback, origin/URL parity helpers, bounded warm tab state store (`setDetailed`, `peek`, `"json-entry"` default and `"utf8-draft"` 65,536 UTF-8 byte parity mode), opt-in v2 `chrome` events, `createShellLifecycleController` (with independent per-tab committed session/epoch/chrome/reader/focus preservation, `saveDraftDetailed`, `getRecoveryState`, `evictCleanInactive`), `createLifecycleTestHarness`, and `replayShellEvents`.

The offline demo (`Example/App/Demo.swift` + `Example/web/`) provides a zero-account, self-contained 5-destination field workspace (`Home`, `Guide`, `Notes`, `Tasks`, `Settings`) with no external network dependencies and a memory-only 65,536 UTF-8 byte / 5-tab draft store matching the library contract. It restricts loopback HTTP (`127.0.0.1:8080`) and the demo bridge toggle strictly to `#if DEBUG`; Release falls back to the `https://example.org` placeholder with `allowLoopback: false` and the bridge disabled until replaced with a host-controlled HTTPS origin.

## Start here

Read [requirements](REQUIREMENTS.md), [architecture](ARCHITECTURE.md), [roadmap](ROADMAP.md), and [verification](TESTING.md).

A user writes a draft, switches across tabs, cancels a swipe-back gesture, backgrounds the app, returns, and retries after the web process ends. No stale message or superseded recovery may change the selected page, duplicate a commit, or silently lose a committed draft.

## Verification record

### Hardening branch (`feat/hardening-20261223`, atop baseline `076b03829c825e73698f958af20572981ae0f4f7`)

Hardening fixes verified on Linux x86_64 (Node `v24.23.0`, npm `11.21.3`, Google Chrome `159.0.8154.112`):

- **Confirmed defects fixed:**
  1. **Swift hidden-tab/background `"action"` bypass (`Sources/WebShell/ShellCoordinator.swift`):** gated `"action"` under `canCauseVisibleEffects(destinationID)` alongside `navigate`/`menu`/`haptic`/`sheet`, with regression coverage in `ShellCoordinatorTests` (`testHiddenAndBackgroundActionMessagesAreIgnoredWithoutConsumingSequence` + visibility tests).
  2. **Draft store UTF-8 byte parity, host-identifiable failure signaling, and recoverable vs. unrecoverable state (`Sources/WebShell/ShellCoordinator.swift`, `Sources/WebShell/WebShell.swift`, `src/index.ts`, `Example/web/shell-demo.js`):**
     - Preserved strictly memory-only storage (never written to disk) and 100% backwards-compatible `Bool` `saveDraft` / `set` APIs.
     - Added `byteAccounting: "utf8-draft"` on `createWarmTabStateStore` (default `"json-entry"` unchanged for backwards compatibility) and wired `createShellLifecycleController` + `Example/web/shell-demo.js` to enforce exact 65,536 UTF-8 bytes matching Swift `ShellDraftStore` (verified 3-byte CJK boundary: `21,845` CJK + 1 ASCII = 65,536 bytes passes; `+1` byte = 65,537 and `21,846` CJK = 65,538 fail and preserve previous draft; 6th entry evicts oldest).
     - Rejected empty destination IDs in Swift `ShellDraftStore`.
     - Added host-identifiable structured save results (`ShellDraftSaveResult` / `saveWithResult` / `saveDraftResult` in Swift; `WarmTabSaveResult` / `setDetailed` / `saveDraftDetailed` in TS) and `ShellRecoveryState` (`recoveryState(for:)` / `getRecoveryState`) distinguishing recoverable WebContent process failures from unrecoverable memory states (teardown/disposal, unsaved WebContent edits lost on termination, draft capacity rejection/eviction).
  3. **`WebShell.swift` provisional URL, response double-cancel, and weak navigation retirement (`Sources/WebShell/WebShell.swift`, `Sources/WebShell/ShellCoordinator.swift`):** extracted platform-neutral `ProvisionalNavigationTracker` backed by weakly-keyed monotonic navigation tokens (`NSMapTable.weakToStrongObjects`) plus a weak `NSHashTable<WKNavigation>.weakObjects()` retirement set retained across `loseDocument()` and arbitrary load counts (`>64`); falls back to the allowed non-same-document main-frame action URL when `WKWebView.url` is `nil` at `didStartProvisionalNavigation`, compacts retired tokens into a monotonic watermark without dropping live tombstones, and consumes/retires `started` once on disallowed main-frame responses so WebKit's subsequent error-102 callback never double-cancels or inflates `metrics.rejectedStaleCallbacks`.
  4. **TypeScript `"per-tab"` mode session isolation, hidden-load non-takeover, strict hidden/shared frame gating, shared per-destination recovery URLs, and `exactOptionalPropertyTypes` compatibility (`src/index.ts`):** `createShellLifecycleController` now maintains per-destination committed slots and per-slot `committedTransitionId` in `"per-tab"` mode, preserving each warm tab's epoch, handshake, protocol version, `chrome` confirmation, sequence watermark, focus, selection, and back stack across switches (matching Swift `ShellCoordinator.mode == .perTab`). Selecting another tab demotes other pending per-tab loads (`activates = false`) so hidden loads commit in their own slot without hijacking `activeTab` or falsely incrementing `duplicateCommits` (mirroring Swift `interruptLoads` / `testAHiddenLoadCannotTakeOverTheSelection`). Hidden per-tab frames cannot mutate global `lifecycle` or cause visible effects without consuming sequence watermarks (only slot-local `chrome: released` is permitted), and `"shared"` mode rejects all mismatched `frame.tab` messages without touching the active reader. `getRecoveryState(tab)` resolves each destination's own recovery URL in `"shared"` mode (and scopes unsaved-edit loss to the active tab that terminated), and `WarmTabStoreOptions` / `ShellFrameInfo` preserve `| undefined` on optional properties for strict `exactOptionalPropertyTypes` callers.
- **Linux x86_64 checks (PASS):**
  - `npm run typecheck && npm test`: **45/45 Node tests passed** (0 failed). `git status --porcelain -- dist` clean after rebuild (`dist/index.js` 76,461 B, `dist/index.d.ts` 23,509 B; exact 25 runtime exports and 48 exported types preserved; zero script/cookie/token/body patterns).
  - Standalone stress (`node --expose-gc stress.mjs`, seed `20261222`):
    - `shared`: 1,000 switches + 100 background round-trips (`36.1 ms` wall, virtual page `7,453 ms`, native `2,548 ms`, 0 dup commits / 0 stale accepts / 0 lost drafts).
    - `per-tab`: 1,000 switches + 100 background round-trips + 25 warm epoch-preserved switches (`21.8 ms` wall, virtual page `7,610 ms`, native `2,466 ms`, 0 dup commits / 0 stale accepts / 0 lost drafts).
    - Deterministic replays: 1,000 replays (42,750 events, `70.7 ms` wall, 0 dup commits / 0 stale accepts).
    - Recoveries: 200 recoveries (100 per strategy, 150 interrupted, `7.0 ms` wall, 0 dup commits / 0 stale accepts / 0 lost drafts).
    - Separate 5-batch memory accounting (3 warmup + 5 measured batches, `--expose-gc`):
      - `shared`: RSS `79,880 → 80,392 KiB` (**+0.64%** growth, limit ≤ 10%), `heapUsed` `5,524 → 5,486 KiB` (**-0.68%**), peak RSS `80,392 KiB`, peak heap `5,573 KiB`, post-teardown `views=0, observers=0`.
      - `per-tab`: RSS `80,392 → 80,392 KiB` (**0.00%** growth, limit ≤ 10%), `heapUsed` `5,449 → 5,450 KiB` (**+0.02%**), peak RSS `80,392 KiB`, peak heap `5,451 KiB`, post-teardown `views=0, observers=0`.
  - Paired Node challenge benchmark (`warmup=2, rounds=5`, 1,000 switches + 100 recoveries + 100 bg round-trips/round, `--expose-gc`, `n=5,000` switches / `n=500` recoveries per strategy):
    - `per-tab` hot switch: `p50 0.0103 → 0.0017 ms` (6.1×), `p95 0.0260 → 0.0026 ms` (10.0×), `p99 0.1890 → 0.0051 ms`, warm epochs preserved `0/1000 → 1000/1000` per round.
    - `shared` switch: `p50 0.0143 → 0.0101 ms`, `p95 0.0353 → 0.0195 ms`, `p99 0.2231 → 0.0415 ms`.
    - Recovery (`n=500`): `shared p95 0.1591 → 0.0501 ms`, `per-tab p95 0.1112 → 0.0436 ms`.
  - Real headless Chrome (`Chrome/159.0.8154.112` via CDP serving `Example/web/`, `warmup=2, rounds=20`, `n=100` per metric — Linux Chrome, not iOS WKWebView):
    - Shared hot-switch to interactive (`n=100`): `p50 14.1 ms`, `p95 15.7 ms`, `p99 18.4 ms`, `max 18.8 ms` (baseline `076b038`: `p50 14.0 ms`, `p95 15.4 ms`, `p99 16.4 ms`).
    - Per-tab multi-target hot-switch (`n=100`, 5 tabs preserving per-tab epochs): `p50 16.9 ms`, `p95 55.3 ms`, `p99 120.2 ms`, `max 196.8 ms` (baseline `076b038`: `p50 16.7 ms`, `p95 53.2 ms`, `p99 127.3 ms`).
    - Local page recovery (`n=100`): `p50 25.8 ms`, `p95 40.5 ms`, `p99 52.3 ms`, `max 61.1 ms` (baseline `076b038`: `p50 25.5 ms`, `p95 35.4 ms`, `p99 54.4 ms`).
    - CJK 65,536 UTF-8 byte boundary verified in live DOM (`65,536 / 65,536` saved; `65,538` rejected preserving previous draft), bridge-less fallback verified, 0 page exceptions.
  - Paired `bench.mjs` vs `076b038` (`warmup=4, samples=11`): `originChecks` 15.589 → 14.905 ms (1.05×), `coalesce` 5.127 → 5.262 ms (0.97×), `warmStoreSet` 5.047 → 4.903 ms (1.03×; p95 6.669 → 6.009 ms), `coalesceViewport` 7.246 → 7.227 ms (1.00×), `deepLinkResolve` 90.196 → 89.241 ms (1.01×), `lifecycleTrans` 7.943 ms med / 14.656 ms p95 (`629,481` tx/s); paired vs `bb5aa80`: `originChecks` 15.18×, `dispatch` 1.71×, `coalesce` 1.35×.
  - Site & AEO: `node site/aeo-gen.mjs --check`, `node site/aeo-audit.mjs`, `node site/check.mjs` all passed against updated `45`/`70` counts.
  - Clean-directory tarball install: verified isolated consumer import of `@phil8-li/open-ios-web-shell` covering v1 minimal bridge, v2 `chrome` takeover, per-tab session preservation, hidden-load non-takeover, shared per-destination `getRecoveryState`, CJK 65,536 UTF-8 byte boundary, and strict `tsc --noEmit --strict --exactOptionalPropertyTypes`.
- **macOS / Swift 6 / Xcode iOS Simulator (`PENDING — Machine B required`):**
  - Swift/Xcode toolchains are absent on Linux. Run on macOS 15 + Swift 6 + Xcode 16+ + XcodeGen:
    1. `swift --version && swift test` (expect **70/70 XCTest methods** pass with 0 warnings)
    2. `cd Example && xcodegen generate && xcodebuild -project Demo.xcodeproj -scheme Demo -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build` (expect `BUILD SUCCEEDED`, 0 Swift 6 warnings)
    3. Manual Simulator walkthrough: `python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web` + run `Demo` in Debug on iPhone Simulator (verify per-tab & shared modes, CJK 65,536 UTF-8 byte boundary, hidden-tab gating, blocked `https://foreign.example`, Retry after server stop/restart).

### Previous merged `main` baseline (`e535948` / `076b038`)

- **GitHub Actions `macos-15` (Xcode 16.4, iPhoneSimulator 18.5 SDK, Swift 6.0, run `51093780703` on `e535948`):**
  - `swift test`: **65/65 XCTest methods passed** in `1.810 s` with 0 failures and 0 Swift compiler warnings.
  - `xcodebuild` (`Demo` scheme, iOS Simulator): **BUILD SUCCEEDED** (arm64 + x86_64, `-swift-version 6`, 0 Swift compiler warnings).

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
