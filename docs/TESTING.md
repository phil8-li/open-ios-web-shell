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
