# Tests

What each command runs and proves. Results of the last version are in [Compatibility](COMPATIBILITY.md#what-was-tested). Run everything from the root of the repository with Node.js 24 or newer. The Swift commands need macOS and Swift 6.

## Commands

| Command | Runs | Proves |
| --- | --- | --- |
| `npm run test:smoke` | `client.test.mjs` | The page client: connecting, requests, drafts, `textMetrics` |
| `npm run test:regression` | `npm test`: `test.mjs`, `client.test.mjs`, `test-docs.mjs` | Message checks, URL rules, the model, 200 event lists that give the same result in Swift, the page client, and this documentation |
| `npm run test:integration` | `swift test` | The state machine, requests, drafts, files, and the runtime with real pages in a real `WKWebView` on macOS |
| `npm run test:compatibility` | `compatibility.mjs --strict` | [Five pairs](COMPATIBILITY.md#page-and-app) of old and new page and app. It needs the full Git history. |
| `npm run test:performance` | `bench.mjs` | Times of the TypeScript part next to an older commit. It passes or fails nothing. |
| `npm run test:stress` | `stress.mjs` | [Walks with 100 seeds](#walks-with-100-seeds) through the model, the page client and a long text. Then 1,000 replays, interrupted recoveries, and a limit for memory growth. |
| `npm run test:soak` | `stress.mjs --minutes 10` | The same for ten real minutes |

`node stress.mjs --self-test` puts 23 faults into the built files, one after the other, and passes only if the stress test sees each of them.

```sh
npm ci
npm run typecheck
npm test
npm run test:compatibility
node stress.mjs --self-test
npm run test:stress
npm pack --dry-run
test -z "$(git status --porcelain -- dist)"
```

The last line is silent when `dist/` in Git is what the source builds.

## Walks with 100 seeds

Each seed makes three walks: 200 steps through the model, 200 through the page client with an app that answers late, twice or never, and 50 through a long text that a person scrolls. The walk keeps its own books and compares them after each step. It does not trust the counters of the library.

| What happens at random | What must hold |
| --- | --- |
| A callback or a message of a page that is gone, half an identity, a sequence that came twice, another frame or site | It is refused, and nothing changes |
| A load or Back that the person takes back | The page, its tab, its text and its history are as before |
| The web process ends: before a load is ready, after that, before the connection, during Back, in the background, and again during Retry | The address and each draft come back. The dead page can do nothing. |
| A lost answer, a text of another page, a page that is hidden, left and shown again | One save at a time. `disk` means exactly this text. A text of another page is never replaced without a question. |
| The keyboard, a rotation, another text size, and a person who scrolls or types at that moment | Only the size changes. The person goes first. |
| A second session on the same address | No draft, callback, listener or timer of the first one |

The result names the number of seeds that passed on their first run, and the shortest one that failed with its last steps. Run it again with the command it prints, for example `node stress.mjs --seed 20261230 --seeds 1`. `--seeds` and `--steps` make the walks longer.

These walks run the TypeScript, not WebKit. The Swift tests have the same subjects with real pages.

## Which file tests what

| File in `Tests/WebShellTests` | Subject |
| --- | --- |
| `PolicyTests`, `WebOriginTests` | What may load |
| `ProtocolCompatibilityTests`, `StructuredBridgeTests` | Versions and messages |
| `ShellCoordinatorTests`, `DocumentTests`, `ModelEventsTests` | The state machine, also on random events and next to TypeScript |
| `RequestCenterTests`, `DraftBookTests`, `DraftStorageTests`, `TextMetricsTests` | Requests and drafts, with storage that throws, hangs or answers late |
| `LiveShellTests`, `PageClientTests` | Real pages in a real web view, also with the shipped `dist/client.js` |
| `MinimalHostSampleTests` | The [host with one page](EXAMPLES.md#custom-wkwebview-host-without-uikit) from the examples, with public names only |

Files in `fixtures/` are read by both languages. After a change of the state machine, make the event lists again with `node fixtures/generate-model-events.mjs`, and examine the difference.

`examples/adaptive-app` has tests of its own, in the job `adaptive-app`. They do what a person does in a whole app, and they do the same steps in WebKit alone, in the shell without its bridge, and in the app, so a failure says which of the three did it. A failure prints the seed and each step. [Its commands](../examples/adaptive-app/README.md#run-it)

## What a test here cannot prove

| Subject | Where it is tested |
| --- | --- |
| Tab bar, place of the page between the bars, Back, swipe back, a swipe that is let go too early, rotation, what the page hears of the keyboard, a restart of the app, automatic accessibility audit, controls of at least 44 points | `Example/DemoUITests` in the job `simulator`. [Results](COMPATIBILITY.md#what-was-tested). It runs on iOS 18 and on the newest iOS of the build server. |
| Software keyboard, input methods, dictation, paste, VoiceOver, Dynamic Type, Reduce Motion, split view, real suspension and memory pressure, frame rate, energy, a signed build | Only on a phone, with the list below |

Times from Node.js or from WebKit on macOS say nothing about a phone.

To run the simulator tests yourself, start `node Example/serve.mjs --port 8080`, and in a second terminal:

```sh
cd Example
xcodegen generate
xcodebuild test -project Demo.xcodeproj -scheme Demo -destination "platform=iOS Simulator,name=iPhone 16" CODE_SIGNING_ALLOWED=NO
```

Each test runs once there, so a failure stays a failure. The job lists the first result of each test, and why one was skipped, in its summary.

To check only that the example compiles, use `build` with `-destination "generic/platform=iOS Simulator"` in place of `test`.

## The packed archive

The archive must work in an empty project outside this folder:

```sh
tmp="$(mktemp -d)"
tarball="$(npm pack --silent --pack-destination "$tmp" | tail -n 1)"
mkdir "$tmp/consumer"
(
  cd "$tmp/consumer"
  npm init -y
  npm install "$tmp/$tarball"
  node --input-type=module -e '
    import { createTabGuard } from "@phil8-li/open-ios-web-shell"
    import { createShellClient, textMetrics } from "@phil8-li/open-ios-web-shell/client"
    const client = createShellClient()
    console.log(createTabGuard(["home"])("home"), textMetrics("hello").utf8Bytes, await client.ready)
  '
)
rm -rf "$tmp"
```

It prints `true 5 web`.

The site has [its own checks](../CONTRIBUTING.md#change-the-project-page).

## Physical iPhone verification protocol (hardware-only)

Execute these checks on a real iPhone running iOS 16+ and record exact device model, iOS version, commit SHA, and pass/fail in [Compatibility](COMPATIBILITY.md#what-was-tested).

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
5. Tap **Blocked external link** on `Home` and confirm the page does not leave the app silently and the host prompts **"Open in Safari?"**.

### 4. Low-memory tab release and WebContent termination recovery

1. Type notes in `Notes` (with `coversPage: true` and confirmed **Saved on this iPhone**) and scroll down a long page.
2. Visit `Guide`, `Tasks`, `Settings`, and `Home`, then background the app and open memory-heavy apps so iOS applies real memory pressure.
3. Return to `Demo` and select `Notes`: confirm that if `Notes` was released to free memory, it returns with its saved text, route, scroll position, and Back history intact.
4. If `webViewWebContentProcessDidTerminate` fires, confirm the bridge session is invalidated, native chrome takeover is revoked, Retry reloads the current history entry (preserving route and scroll), and the saved draft reloads into `Notes`.
5. **If memory pressure or process termination did not occur during your session, record the check as `unobserved` in [Compatibility](COMPATIBILITY.md#what-was-tested) — never mark it passed without observing the event.**

### 5. VoiceOver focus and navigation announcements

1. Enable VoiceOver (Settings -> Accessibility -> VoiceOver).
2. Swipe through all 5 native tab bar items; confirm each announces title and selected state.
3. With v2 `chrome` takeover confirmed, confirm the hidden web tab bar (`hidden`) is not reachable via VoiceOver swipe.
4. With the bridge toggle off (plain web mode), confirm the web tab bar is reachable and `aria-current="page"` announces the current destination.
5. Open a native sheet (`Note info sheet`) and dismiss it with **Done**; confirm VoiceOver focus returns predictably to the page.
6. Stop the HTTPS server and reload; confirm the Retry button is focusable, announces cleanly, and restores content after restarting the server.

### 6. Text size, motion, dictation, paste and split view

1. Set the largest text size (Settings -> Accessibility -> Display & Text Size -> Larger Text). In each tab confirm that the page text grows, that no text is cut, and that Retry wraps onto more lines. The labels of the tab bar do not grow; hold one and confirm that iOS shows it large.
2. Turn on Reduce Motion (Settings -> Accessibility -> Motion). Change tabs, go back with the button and with a swipe, and open a sheet. Confirm that each ends on the right page.
3. Focus the `Notes` editor, dictate two sentences, and stop. Confirm that the text is there once, and that the status reaches **Saved on this iPhone**.
4. Copy a long text in another app and paste it into `Notes`. Confirm that all of it is there and saved, or that the status says how many bytes are too many.
5. Run `Demo` on an iPad in Split View and change the width. The package does not support iPad windows, so record only what happens to the text and to the size that the page receives.

### 7. Instruments leak, observer, and RSS profiling

1. Profile a Release-configured build (with your HTTPS origin, `allowLoopback: false`) using Xcode Instruments **Leaks**, **Allocations**, and **Core Animation** templates on a physical iPhone (60 Hz and 120 Hz ProMotion hardware).
2. Perform 50+ rapid tab switches across all 5 destinations (both per-tab and shared modes), plus 10 rotations with keyboard open and 5 sheet presentations.
3. Verify zero leaked `WebShellController`, `WKWebView`, message handler proxies, or observers after teardown (`activeObserverCount == 0`, `activeViewCount == 0`).
4. Record measured hot-tab switch P95, bridge round-trip P95, dropped-frame percentage at 60 Hz and 120 Hz, and steady-state WebContent + app RSS in [Compatibility](COMPATIBILITY.md#what-was-tested).
