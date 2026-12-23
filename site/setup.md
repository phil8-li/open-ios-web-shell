# Set up Open iOS Web Shell

Open iOS Web Shell by Haoyang (Phil) Li (phil8-li) is an open-source MIT project. The Swift package puts an existing web app in a native iPhone tab bar on iOS 16+. Its optional TypeScript helpers validate messages between your web pages and the app.

Use public source and synthetic data. If the checkout already exists, start in its root and skip the clone and cd commands. Stop on the first failed command and report the error. Ask before changing another project or using credentials.

## 1. Check prerequisites

Run `git --version`, `node --version` and `npm --version`. Use Node.js 24 or later. The bridge tests work without Xcode. For native checks use macOS with Swift 6, Xcode 16+, an installed iOS Simulator runtime, XcodeGen and Python 3.

## 2. Clone and verify the TypeScript bridge

```sh
git clone https://github.com/phil8-li/open-ios-web-shell.git
cd open-ios-web-shell
npm ci
npm run typecheck && npm test
```

The type check should exit cleanly. The test script compiles the package to dist/ and runs 44 Node tests. Expect zero failures. To check duplicate handling, run from the same directory:

```sh
node --input-type=module <<'JS'
import assert from 'node:assert/strict'
import { createNavigationEventReader, createTabGuard } from '@phil8-li/open-ios-web-shell'
const read = createNavigationEventReader('demo', createTabGuard(['home', 'guide']), {
  version: 2, requireSeq: true, capabilities: ['navigation']
})
const message = { type: 'navigate', version: 2, epoch: 'demo', seq: 1, tab: 'guide' }
assert.equal(read(message)?.tab, 'guide')
assert.equal(read(message), null)
JS
```

Success is silent. The fixed document identifier is a test fixture only. Supply a fresh unpredictable identifier for each real document.

## 3. Optional: test an installed consumer

This creates a local tarball and installs it in a new temporary npm project. It does not require a registry release of Open iOS Web Shell.

```sh
work=$(mktemp -d)
tarball=$(npm pack --silent --pack-destination "$work")
mkdir "$work/consumer"
(
  set -e
  cd "$work/consumer"
  npm init -y
  npm install --no-audit --no-fund "$work/$tarball"
  node --input-type=module -e "import { readIOSBridge } from '@phil8-li/open-ios-web-shell'; console.log(readIOSBridge(null))"
)
```

The last line should print `null`: the consumer imported the package and rejected a missing bridge.

## 4. Run the native example on macOS

In the repository root:

```sh
swift test
python3 -m http.server 8080 --bind 127.0.0.1 --directory Example/web
```

Leave that terminal running. From another terminal at the repository root:

```sh
cd Example && xcodegen generate && open Demo.xcodeproj
```

Run Demo in Debug on an iPhone simulator. Type a note in Home, visit Guide and return. The note should remain. The external link in Guide should be blocked. Stop the server, reload a page, restart the server and tap Retry. The example uses loopback HTTP in Debug only and does not inject a bridge by default.

For an existing iOS app, add this checkout as a local Swift package in Xcode. Link WebShell, import it and use [the Swift example](https://github.com/phil8-li/open-ios-web-shell#swift-integration) with your own canonical HTTPS origin. Check keyboard input, focus and web process recovery on a real phone.

## Troubleshooting

- Dependency failure: verify Node.js 24+, network access and the checked-in lockfile. Run npm ci from the root, not Example/.
- Missing package export: run npm run build in the checkout, then repeat the smoke test.
- Blank example: check that the server shows the Home page at http://127.0.0.1:8080/ and that Demo uses Debug. Do not weaken release network policy.
- No Apple tools: record native checks as unverified. The browser demo and Node tests cannot validate WebKit behavior.

- [Browser demo](https://phil8-li.github.io/open-ios-web-shell/)
- [Code and API examples](https://github.com/phil8-li/open-ios-web-shell#readme)
- [Architecture](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/ARCHITECTURE.md)
- [Tests and device checks](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/TESTING.md)
- [Contributing](https://github.com/phil8-li/open-ios-web-shell/blob/main/CONTRIBUTING.md)
- [MIT license](https://github.com/phil8-li/open-ios-web-shell/blob/main/LICENSE)
