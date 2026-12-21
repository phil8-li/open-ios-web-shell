# Verification

Run from the repository root with Node 24+. Apple Swift/iOS builds require macOS with Swift 6, Xcode 16+, and XcodeGen. See [setup instructions](../README.md) for additional prerequisites.

## TypeScript & packaging checks (Linux / macOS)

```sh
npm ci
npm run typecheck
npm test
npm pack --dry-run
test -z "$(git status --porcelain -- dist)"
```

## Swift & iOS Simulator checks (macOS with Xcode 16+ and XcodeGen)

```sh
swift test
cd Example
xcodegen generate
xcodebuild -project Demo.xcodeproj -scheme Demo -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

## Acceptance scenario

A student writes a draft, switches to a guide, returns, and retries after the web process ends. No stale message may change the selected page.

Reject invalid origins, unknown destinations, old document epochs, non-finite insets, stale sequences, and missing capabilities. Test both redirects and final main-frame responses, plus all four combinations of old/new web (v1/v2) × old/new native (v1/v2).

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

## Throughput and bounded-state checks

```sh
npm run build
node bench.mjs
# In shallow source archives without the baseline git object, pass its built file instead:
node bench.mjs /absolute/path/to/previous/dist/index.js
```

The default baseline is `bb5aa80601fd36b09145cce7d9b02db56d05d87a` (before these changes). The script compares the same prebuilt 100,000 inputs per workload, checks consumer checksums, warms both versions for four pairs, then alternates order and reports median times over eleven pairs. Origin checks use unique paths at one canonical origin. Dispatch alternates v2 action and inset messages with three fixed capabilities (`snapshotCapabilities: true`, ignored by the old reader) and a 100-ID allowlist. Coalescing uses 1,000 bursts of 100 insets; the old reader consumes every sample and retains the last, the new reader validates every sample and returns one event per burst. Final process RSS includes both modules and fixtures, not WebKit or retained memory per event.

`npm test` also interleaves 100,000 messages across 100 independent logical destinations, writes 100,000 warm entries into two slots, and handles 10,000 switches with controller disposal and fallback. These are not 100 simultaneous native WebViews; `ShellConfig` still allows 1–5 destinations. `StructuredBridgeTests` covers Data decoding, strict numbers, escaped script metadata, bounded sheet requests, provider gating, viewport sequencing, batch emission and 10,000 replacement requests with stale timeouts or acks.

On iPhone, repeatedly reparent a shared view and rotate with a keyboard open. Check viewport CSS values, handshakes after Retry, stale timer cancellation, and no duplicate deliveries after closing/reopening the shell. Confirm haptics and sheets are absent until enabled, ignored on hidden pages, and only processed by the opted-in host. Use Instruments to check retained controllers, handler proxies and WebContent memory under sustained load. Simulated Node throughput does not establish iPhone latency or memory limits.
