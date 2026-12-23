# Verification

Run from the repository root with Node.js 24+. Swift tests run on macOS 15+ with Swift 6. iOS Simulator UI tests require macOS 15 with Xcode 16+ and XcodeGen. See [README.md](../README.md) for setup.

## The seven `test:` commands

| Command | Underlying run | What it proves |
| --- | --- | --- |
| `npm run test:smoke` | `npm run build && node --test client.test.mjs` | Fast check of the page client (`./client`), requests, draft editor, and `textMetrics`. |
| `npm run test:regression` | `npm test` (`npm run build && node --test test.mjs client.test.mjs`) | Full TypeScript regression suite: bridge validation, origin rules, lifecycle model, 200-case Swift parity table, mutated stale-epoch guard check, and client tests. |
| `npm run test:integration` | `swift test` | Swift unit tests plus live `WKWebView` runtime tests on macOS against a local loopback server. |
| `npm run test:performance` | `node bench.mjs` | Deterministic Node microbenchmarks comparing candidate `dist/index.js` against a baseline ref or file. |
| `npm run test:stress` | `npm run build && node --expose-gc stress.mjs` | Deterministic stress run with an external ledger for lost drafts and forged stale-epoch messages, 1,000 replays, 200 interrupted recoveries, and 5-batch RSS/heap bounds. Add `--self-test` to prove the suite fails when guards or draft writes are removed. |
| `npm run test:soak` | `npm run build && node --expose-gc stress.mjs --minutes 10` | Real-time 10-minute soak repeating both lifecycle modes and reporting actual duration and second-half memory slope (MB/min). |
| `npm run test:compatibility` | `npm run build && node compatibility.mjs` | Five-pair compatibility matrix across 0.1.0 (`300d5ea`), 0.2.0 (`./client`), and plain browsers, plus `fixtures/requests.json` replay. CI passes `--strict` so missing files fail instead of skipping. |

## Verification matrix by environment

Each column is separate. A pass in one column never proves another column.

| Area | Swift unit (`swift test`, pure logic) | Real WebKit on macOS (`WKWebView` + loopback) | iOS Simulator (`xcodebuild test` / `DemoUITests`) | Real iPhone & production-signed build |
| --- | --- | --- | --- | --- |
| Origin, subframe, deep-link, and popup policy | Verified | Verified | Compiled in CI; UI tests unverified locally (no Xcode here) | Unverified |
| Protocol v1/v2 framing, `seq`, epoch isolation, `rejected` notices | Verified | Verified | Unverified locally (`simulator` CI job is non-required until green 3 times) | Unverified |
| Document identity across Back (`bfcache`), late handshake, and text state | Verified | Verified | Unverified locally (`DemoUITests` not compiled on development Mac) | Unverified |
| Requests (`RequestProvider`), cancellation, timeouts, and 16-request limit | Verified | Verified | Unverified locally | Unverified |
| Draft revisions, conflicts, UTF-8 limits, and atomic `FileDraftStorage` | Verified | Verified | Unverified locally | Unverified |
| Tab release with `WKWebView.interactionState` and return with text/scroll/history | Coordinator logic only | Verified on macOS WebKit | Unverified locally | Unverified |
| Process termination (`SIGKILL`) and recovery | Coordinator logic only | Verified on macOS WebKit | Unverified locally | Unverified |
| `UITabBarController` appearance order, edge-swipe back, rotation, software keyboard | Not covered | Not covered (macOS window) | Targeted by `DemoUITests` on `macos-15` CI; not run locally | Unverified |
| Automated accessibility audit (`performAccessibilityAudit`, iOS 17+) | Not covered | Not covered | Targeted by `DemoUITests` on `macos-15` CI; not run locally | Unverified |
| Frame drops at 60 Hz and 120 Hz, real memory pressure, real suspension, CJK IME, VoiceOver speech, energy, App Store signing | Not covered | Not covered | Not covered | **Unverified** (requires physical iPhone) |

Never extrapolate Node virtual-clock numbers or macOS WebKit timings to an iPhone.

## TypeScript and packaging checks (Linux / macOS)

```sh
npm ci
npm run typecheck
npm test
node --expose-gc stress.mjs
node stress.mjs --self-test
node compatibility.mjs --strict
npm pack --dry-run
test -z "$(git status --porcelain -- dist)"
```

## Site checks (Linux / macOS)

```sh
node site/aeo-gen.mjs --check
node site/aeo-audit.mjs
node site/check.mjs
```

## Running the offline example locally

Use `Example/serve.mjs` so `/lib/client.js` and `/lib/index.js` are mapped from `dist/` on `127.0.0.1`:

```sh
npm run build
node Example/serve.mjs --port 8080
```

`python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web` still works; without `/lib/client.js`, `notes.html` falls back to the page-memory behavior in `shell-demo.js`.

## Swift and iOS Simulator checks (macOS 15 + Xcode 16 + XcodeGen)

```sh
swift test
cd Example
xcodegen generate
xcodebuild -project Demo.xcodeproj -scheme Demo -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

To run `DemoUITests` against an installed iPhone Simulator, start `node Example/serve.mjs --port 8080` in one terminal and run `xcodebuild test -project Demo.xcodeproj -scheme Demo -destination "platform=iOS Simulator,name=iPhone 16" -retry-tests-on-failure CODE_SIGNING_ALLOWED=NO` from `Example/`.

Note: `Example/DemoUITests/DemoUITests.swift` was authored without Xcode or an iOS Simulator on the development machine. It has not been compiled locally; the `simulator` job in `.github/workflows/test.yml` compiles and executes it on `macos-15` with `continue-on-error: true`.

## Distribution check

Pack the tarball to an isolated directory outside this checkout, install the `.tgz` archive into a clean project, and verify both `@phil8-li/open-ios-web-shell` and `@phil8-li/open-ios-web-shell/client`:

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
  import { createShellClient, ShellRequestError, textMetrics } from "@phil8-li/open-ios-web-shell/client"
  const acceptsTab = createTabGuard(["home", "guide"])
  assert.equal(isValidOrigin("https://example.org:443/guide", "https://example.org"), true)
  assert.deepEqual(
    readNavigationEvent({ version: 1, epoch: "e1", type: "navigate", tab: "guide" }, "e1", acceptsTab, { capabilities: ["navigation"] }),
    { type: "navigate", tab: "guide" },
  )
  assert.equal(textMetrics("hello").utf8Bytes, 5)
  const client = createShellClient({ bridge: () => undefined, target: new EventTarget(), timeoutMs: 10 })
  assert.equal(await client.ready, "web")
  await assert.rejects(() => client.request("echo", {}), (e) => e instanceof ShellRequestError && e.code === "no-shell")
  client.dispose()
'
rm -rf "$tmp"
```

## Physical iPhone verification protocol (hardware-only)

Execute these checks on a real iPhone running iOS 16+ and record exact device model, iOS version, commit SHA, and pass/fail in [HANDOFF.md](HANDOFF.md).

> **Serving `Example/web` to a physical iPhone:** On a physical iPhone, `127.0.0.1` is the phone itself. Serve `Example/web` (with `/lib/` mapped to `dist/`) from an app-controlled HTTPS origin reachable from the phone, with `allowLoopback: false`, and point `Demo.swift` at that origin before enabling the bridge.

### 1. Keyboard and IME composition

1. Launch `Demo` in both **Per-Tab** and **Shared** modes against your HTTPS origin.
2. Enable a CJK/Japanese/Korean IME (for example Pinyin or Romaji) and focus the `Notes` draft `<textarea>`.
3. Begin an uncommitted composition (marked text visible).
4. Verify `--webshell-keyboard` matches the keyboard overlap above the `WKWebView` bounds (including with the QuickType bar toggled and after rotating portrait <-> landscape).
5. Start and cancel an edge-swipe back gesture; confirm the first responder stays attached and marked IME text is not discarded or duplicated.
6. Confirm the textarea stays scrollable above the keyboard using `max(--webshell-bottom, --webshell-keyboard)`.

### 2. Draft persistence across crash and app restart

1. Open `Notes`, type a unique note, and wait until the status line reads **Saved on this iPhone**.
2. Swipe the app away from the iOS App Switcher (full app termination) and relaunch `Demo`.
3. Open `Notes` and confirm the saved draft is restored into the editor without sending anything automatically.
4. Type text longer than the configured byte limit (for example > 65,536 UTF-8 bytes or a smaller test limit) and confirm the status reads **Not saved: N bytes too long**, the editor text is not truncated, and the previously saved draft stays intact on disk.
5. Tap **Share note** and confirm the native iOS share sheet presents and resolves cleanly after sharing or cancelling.

### 3. Back navigation and bfcache

1. On `Home`, type a short note or open `Notes`, then follow a same-origin link to `Guide`.
2. Navigate back with the edge-swipe gesture or native Back button.
3. Confirm the restored page keeps its typed text and scroll position AND that bridge calls (haptic, sheet, draft save, or `Share note`) still work immediately without reloading.
4. Start a left-edge swipe back, drag partway, and release to cancel; confirm the current page, scroll position, and focused text input stay intact.
5. Tap `https://foreign.example` and confirm the page does not leave the app silently and the host prompts **"Open in Safari?"**.

### 4. Low-memory tab release and WebContent termination recovery

1. Type notes in `Notes` (with `coversPage: true` and confirmed **Saved on this iPhone**) and scroll down a long page.
2. Visit `Guide`, `Tasks`, `Settings`, and `Home`, then background the app and open memory-heavy apps so iOS applies real memory pressure.
3. Return to `Demo` and select `Notes`: confirm that if `Notes` was released to free memory, it returns with its saved text, route, scroll position, and Back history intact.
4. If `webViewWebContentProcessDidTerminate` fires, confirm the bridge session is invalidated, native chrome takeover is revoked, Retry reloads the current history entry (preserving route and scroll), and the saved draft reloads into `Notes`.
5. **If memory pressure or process termination did not occur during your session, record the check as `unobserved` in [HANDOFF.md](HANDOFF.md) — never mark it passed without observing the event.**

### 5. VoiceOver focus and navigation announcements

1. Enable VoiceOver (Settings -> Accessibility -> VoiceOver).
2. Swipe through all 5 native tab bar items; confirm each announces title and selected state.
3. With v2 `chrome` takeover confirmed, confirm the hidden web tab bar (`hidden`) is not reachable via VoiceOver swipe.
4. With the bridge toggle off (plain web mode), confirm the web tab bar is reachable and `aria-current="page"` announces the current destination.
5. Open a native sheet (`Note info sheet`) and dismiss it with **Done**; confirm VoiceOver focus returns predictably to the page.
6. Stop the HTTPS server and reload; confirm the Retry button is focusable, announces cleanly, and restores content after restarting the server.

### 6. Instruments leak, observer, and RSS profiling

1. Profile a Release-configured build (with your HTTPS origin, `allowLoopback: false`) using Xcode Instruments **Leaks**, **Allocations**, and **Core Animation** templates on a physical iPhone (60 Hz and 120 Hz ProMotion hardware).
2. Perform 50+ rapid tab switches across all 5 destinations (both per-tab and shared modes), plus 10 rotations with keyboard open and 5 sheet presentations.
3. Verify zero leaked `WebShellController`, `WKWebView`, message handler proxies, or observers after teardown (`activeObserverCount == 0`, `activeViewCount == 0`).
4. Record measured hot-tab switch P95, bridge round-trip P95, dropped-frame percentage at 60 Hz and 120 Hz, and steady-state WebContent + app RSS in [HANDOFF.md](HANDOFF.md).
