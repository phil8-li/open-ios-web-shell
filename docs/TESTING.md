# Verification

Run from the repository root with Node.js 24+. Apple Swift/iOS builds require macOS 15 with Swift 6, Xcode 16+, and XcodeGen. See [setup instructions](../README.md) for prerequisites.

## Linux / CI vs. macOS / hardware verification matrix

| Check | Linux CI | macOS 15 + Xcode 16 | Physical iPhone |
| --- | :---: | :---: | :---: |
| `npm run typecheck`, `npm test`, `npm pack --dry-run` | Yes | Yes | N/A |
| `npm run bench` & `npm run stress` (Node virtual clock / RSS) | Yes | Yes | N/A |
| `site/check.mjs`, `site/aeo-gen.mjs --check`, `site/aeo-audit.mjs` | Yes | Yes | N/A |
| `swift test` (policy, origin, bridge, `ShellCoordinator`) | No (no Swift toolchain here) | Yes | N/A |
| `xcodegen generate` + `xcodebuild` (iOS Simulator) | No | Yes | N/A |
| Real `WKWebView` / IME composition / VoiceOver / WebContent RSS / hot-tab latency | **No** | Partial (no real thermal/memory/IME hardware) | **Required** |

Never extrapolate Node simulated latencies or RSS to iPhone `WKWebView` performance or memory budgets.

## TypeScript & packaging checks (Linux / macOS)

```sh
npm ci
npm run typecheck
npm test
npm pack --dry-run
test -z "$(git status --porcelain -- dist)"
```

## Benchmarks & standalone stress suite (Linux / macOS)

`stress.mjs` is intentionally separate from the short CI `npm test` script so developers can run heavier deterministic endurance and memory-growth checks on demand.

```sh
npm run build
npm run bench
# Compare against a specific git ref or built file (default baseline: bb5aa80):
node bench.mjs --baseline c1b394f
node bench.mjs --baseline /absolute/path/to/previous/dist/index.js
# Run against an alternate candidate build (default: ./dist/index.js):
node bench.mjs --candidate /absolute/path/to/candidate/dist/index.js

# Standalone stress & 5-batch memory/observer benchmark (fixed seed 20261222):
npm run stress
```

- **`bench.mjs`** preserves the original 100,000-input workloads (`originChecks`, `dispatch`, `coalesce`) and adds workloads covering the new lifecycle/store/batch paths. It uses fixed seed `20261222`, alternating independent runs, configurable warmup and sample counts, checksum parity assertions, median and P95 timings (note: with the default 11 samples, `ceil(0.95 * 11) - 1` equals the sample maximum), post-sample snapshot peak RSS and heap used (not continuous allocator watermarks), `dist/index.js` and `dist/index.d.ts` artifact sizes, and separate **native transition time** (`ready -> commit`) vs. **page content time** (`begin -> ready`).
- **`stress.mjs`** uses fixed seed `20261222`, warmup, and 5 post-warmup measurement batches:
  1. 5 destinations × 100 switches with draft edits (verified before each overwrite and after every recovery), viewport rotation, cancelled back gestures, backgrounding, WebContent termination, and recovery (both `shared` and `per-tab` modes).
  2. 1,000 deterministic event replays (asserting exact transition counts, final selection, `rejectedStaleEpoch >= 1`, and zero duplicate commits / stale-epoch accepts).
  3. 50 WebContent recoveries including mid-recovery interruptions (tab switch, deep link, background, second termination) — asserts **0 duplicate commits**, **0 stale-epoch hijacks**, and **0 lost committed drafts**.
  4. 5 post-warmup batches recording RSS, `heapUsed`, `activeViewCount`, and `activeObserverCount` — asserts batch-5 steady RSS growth `<= 10%` vs. batch 1 by default; when run with `node --expose-gc stress.mjs`, `heapUsed` growth `<= 10%` is also asserted (plus post-teardown `activeObserverCount === 0` and `activeViewCount === 0`).
  5. Reports native transition ms vs. page content ms separately (virtual clock / Node runtime) and explicitly marks iOS hardware targets (hot-tab P95 `<= 150 ms`, offline cold-start P95 `<= 1.5 s`, real WebContent RSS) as **unverified on Linux**.

## Site & AEO checks (Linux / macOS)

```sh
node site/aeo-gen.mjs --check
node site/aeo-audit.mjs
node site/check.mjs
```

## Swift & iOS Simulator checks (macOS with Xcode 16+ and XcodeGen)

```sh
swift test
cd Example
xcodegen generate
xcodebuild -project Demo.xcodeproj -scheme Demo -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

To run the offline 5-destination example on an iPhone Simulator:

```sh
python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web
```

In a second terminal, open `Example/Demo.xcodeproj` and run the `Demo` scheme in Debug. Verify all five tabs (`Home`, `Guide`, `Notes`, `Tasks`, `Settings`), same-origin links, `#fragment` links, blocked `https://foreign.example`, `target="_blank"` popups, keyboard inset CSS, web tab bar visibility (hidden only after native v2 `chrome` confirmation), and Retry after stopping and restarting the local server.

## Acceptance scenario

A user writes a draft, switches across tabs (e.g. Home to Guide), cancels a swipe-back gesture, backgrounds the app, returns, and recovers after the web process ends. No stale message or superseded recovery may change the selected page, duplicate a commit, or silently lose a committed draft.

Verify:
- Invalid origins, raw authority credentials, backslashes, control characters, unknown destinations, non-main-frame messages, old document epochs, non-finite insets, stale/duplicate sequences, and missing capabilities are all rejected.
- Both redirect chains and final main-frame/subframe responses are checked.
- All five compatibility pairings: **Old Shell × New Page**, **New Shell × Old Page**, **New × New**, **Old × Old**, and **Bridge-less Browser**.

## Distribution check

Pack the tarball to an isolated directory outside this checkout, install the actual `.tgz` archive into a clean consumer project with no parent dependencies, and import `@phil8-li/open-ios-web-shell` by package name:

```sh
tmp="$(mktemp -d)"
tarball="$(npm pack --silent --pack-destination "$tmp" | tail -n 1)"
mkdir -p "$tmp/consumer"
cd "$tmp/consumer"
npm init -y
npm install "$tmp/$tarball"
node --input-type=module -e '
  import assert from "node:assert/strict"
  import { createTabGuard, isValidOrigin, readNavigationEvent } from "@phil8-li/open-ios-web-shell"
  const acceptsTab = createTabGuard(["home", "guide"])
  assert.equal(isValidOrigin("https://example.org:443/guide", "https://example.org"), true)
  assert.deepEqual(
    readNavigationEvent(
      { version: 1, epoch: "e1", type: "navigate", tab: "guide" },
      "e1",
      acceptsTab,
      { capabilities: ["navigation"] },
    ),
    { type: "navigate", tab: "guide" },
  )
'
rm -rf "$tmp"
```

Record skipped or platform-unavailable checks separately from successful checks in [HANDOFF.md](HANDOFF.md). Compare a fresh `npm run build` against the tracked `dist/` files before committing.

## Physical iPhone verification protocol (hardware-only)

Execute these checks on a real iPhone running iOS 16+ (record exact device model, iOS version, build SHA, and pass/fail in [HANDOFF.md](HANDOFF.md)).

> **Serving `Example/web` to a physical iPhone:** `Example/web` has no external network dependencies and runs on local loopback (`http://127.0.0.1:8080`) in the macOS Simulator (no internet needed). On a physical iPhone, `127.0.0.1` refers to the phone itself, not your Mac. To test on a physical device, serve `Example/web` from an app-controlled HTTPS origin reachable from the phone (with `allowLoopback: false`), and point `Demo.swift` at that origin before enabling the bridge.

### 1. Keyboard & IME composition

1. Launch `Demo` in both **per-tab** and **shared-WebView** modes against `Example/web` served from your app-controlled HTTPS origin.
2. Enable a CJK/Japanese/Korean IME (e.g. Pinyin or Romaji) and focus the `Home` draft `<textarea>`.
3. Begin an uncommitted composition (marked text visible).
4. Verify `--webshell-keyboard` matches the keyboard overlap above the `WKWebView` bounds (including with QuickType bar toggled and after rotating portrait ↔ landscape).
5. In shared-WebView mode, start and cancel a transition (or swipe-back gesture) — confirm the first responder stays attached and marked IME text is not prematurely discarded or duplicated.
6. Confirm the textarea stays scrollable above the keyboard using `max(--webshell-bottom, --webshell-keyboard)`.

### 2. VoiceOver focus & navigation announcements

1. Enable VoiceOver (Settings → Accessibility → VoiceOver).
2. Swipe through all 5 native tab bar items; confirm each announces title and selected state.
3. With v2 `chrome` takeover confirmed, confirm the hidden web tab bar (`hidden`) is NOT reachable via VoiceOver rotor/swipe (no duplicate tab bar).
4. With v1 / bridge-less mode, confirm the web tab bar IS reachable and `aria-current="page"` announces the current destination.
5. Trigger a native sheet and dismiss it; confirm VoiceOver focus returns predictably to the triggering web page.
6. Trigger a failed load (stop local server) and reload; confirm the `Page unavailable. Retry` button is focusable and announces cleanly, and that after restarting and tapping Retry the web content becomes reachable again.

### 3. Low-memory & WebContent termination recovery

1. Type distinct drafts on `Home` and `Notes`. (Note: **page-only JavaScript in-memory drafts cannot survive a real `WebContent` process termination**; only drafts saved outside the `WebContent` process — e.g. via `WebShellController.saveDraft(_:for:)` or app-owned storage — survive a real crash.)
2. Switch to `Guide`, `Tasks`, and `Settings`, then background the app and exercise natural device memory pressure (for example, opening memory-heavy apps in the foreground before returning to `Demo`). Note that iOS does not expose a guaranteed deterministic tool to inject a memory warning or kill an individual `WebContent` process on a physical iPhone (Simulator's *Debug → Simulate Memory Warning* and terminating `com.apple.WebKit.WebContent` apply to the macOS Simulator only; record Simulator runs separately from physical-device runs).
3. If `didReceiveMemoryWarning()` fires in per-tab mode, confirm clean inactive tabs can evict and reload cleanly when revisited, while the active tab and its draft remain intact.
4. If `webViewWebContentProcessDidTerminate` fires, confirm the bridge session is invalidated, native chrome takeover is revoked (web controls reappear), and no stale pre-crash message mutates the selected tab.
5. Tap Retry; confirm a fresh epoch is negotiated, the last committed URL reloads, and interrupting recovery by tapping another tab mid-load prevents the superseded tab's recovery callback from hijacking the active tab.
6. **If memory pressure does not trigger a warning or `webViewWebContentProcessDidTerminate` during your device session, record the check as `unobserved` in [HANDOFF.md](HANDOFF.md) — never mark it passed without observing the callback.**

### 4. Instruments leak, observer & RSS profiling

1. Profile a Release-configured build (with your HTTPS test origin, `allowLoopback: false`) using Xcode Instruments **Leaks** and **Allocations** templates on a physical iPhone.
2. Perform 50+ rapid tab switches across all 5 destinations (both per-tab and shared modes), plus 10 rotations with keyboard open and 5 sheet presentations.
3. Capture baseline after warmup (batch 1) and steady-state snapshots across 5 batches of 20 switches each.
4. Verify:
   - Zero leaked `WebShellController`, `WKWebView`, `WKUserContentController` message handler proxies, or `NotificationCenter` / KVO observers after presenting and dismissing the shell (`activeObserverCount == 0`, `activeViewCount == 0`).
   - Only 1 `WKWebView` exists in shared mode; at most 5 (lazily created, evicted on memory warning) in per-tab mode; zero extra `WKWebView`s created by `target="_blank"` popups.
   - Real WebContent + app RSS stabilizes without monotonic unbounded growth across batches.
   - Measure real hot-tab switch P95 (target `<= 150 ms`) and offline cold-start P95 (target `<= 1.5 s`) on device — report measured values rather than assuming pass from Node numbers.
