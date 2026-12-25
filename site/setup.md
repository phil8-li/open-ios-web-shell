# Set up Open iOS Web Shell

Open iOS Web Shell v0.2.0 by Phil Li (Haoyang Li, phil8-li) is an open-source MIT project (active 0.x release). The Swift package puts an existing web app in a native iPhone tab bar on iOS 16+. Its optional TypeScript client connects your pages to the app, saves drafts and sends requests.

Use public source and synthetic data. If the checkout already exists, start in its root and skip the clone and cd commands. Stop on the first failed command and report the error. Ask before changing another project or using credentials.

## 1. Check prerequisites

Run `git --version`, `node --version` and `npm --version`. Use Node.js 24 or later. The bridge tests work without Xcode. For native checks use macOS with Swift 6, Xcode 16+, an installed iOS Simulator runtime and XcodeGen.

## 2. Clone and verify the TypeScript bridge

```sh
git clone https://github.com/phil8-li/open-ios-web-shell.git
cd open-ios-web-shell
npm ci
npm run typecheck && npm test
```

The type check prints no error. The test script compiles the package to dist/ and runs 93 Node tests. Expect zero failures. To check duplicate handling, run from the same directory:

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
  node --input-type=module -e "import { createShellClient } from '@phil8-li/open-ios-web-shell/client'; console.log(await createShellClient().ready)"
)
```

The last line should print `web`: the consumer imported the page client, and it works without an app.

## 4. Run the native example on macOS

In the repository root:

```sh
swift test
node Example/serve.mjs --port 8080
```

Leave that terminal running. From another terminal at the repository root:

```sh
cd Example && xcodegen generate && open Demo.xcodeproj
```

Run Demo in Debug on an iPhone simulator. Type a note in Notes until it says that it is saved, stop the app and start it again. The note should be back. The external link in Home should ask before it opens Safari. Stop the server, open another tab, restart the server and tap Retry. The example uses loopback HTTP and its bridge in Debug only.

## 5. Add it to your own project

In the web project:

```sh
npm install https://codeload.github.com/phil8-li/open-ios-web-shell/tar.gz/6f41cf3a2fbf8b9b6cc974935adb589233198feb
```

In the Swift package list of the app, or as a package with this revision in Xcode:

```swift
.package(url: "https://github.com/phil8-li/open-ios-web-shell.git", revision: "6f41cf3a2fbf8b9b6cc974935adb589233198feb")
```

Then follow the [quick start](https://github.com/phil8-li/open-ios-web-shell#quick-start) with your own HTTPS origin. Check keyboard input, focus and web process recovery on a real phone.

Do not edit the draft folder of the app, and do not delete it in an upgrade or a rollback.

## Troubleshooting

- Dependency failure: verify Node.js 24+, network access and the checked-in lockfile. Run npm ci from the root, not Example/.
- Missing package export: run npm run build in the checkout, then repeat the smoke test.
- Blank example: check that the server shows the Home page at http://127.0.0.1:8080/ and that Demo uses Debug. Do not weaken release network policy.
- Notes are not saved: start the server with `node Example/serve.mjs`, not with another one, and switch the bridge on.
- More: [Troubleshooting](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/TROUBLESHOOTING.md)
- No Apple tools: record native checks as unverified. The browser demo and Node tests cannot validate WebKit behavior.

- [Browser demo](https://phil8-li.github.io/open-ios-web-shell/)
- [Author website (Phil Li)](https://www.haoyangli.com)
- [Quick start](https://github.com/phil8-li/open-ios-web-shell#readme)
- [API in Swift and TypeScript](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/API.md)
- [Compatibility matrix](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/COMPATIBILITY.md)
- [Limits and error codes](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/LIMITS.md)
- [Drafts](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/DRAFTS.md)
- [Web views](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/WEBVIEWS.md)
- [Upgrade, turn off, go back](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/MIGRATION.md)
- [Architecture](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/ARCHITECTURE.md)
- [Tests and device checks](https://github.com/phil8-li/open-ios-web-shell/blob/main/docs/TESTING.md)
- [Contributing](https://github.com/phil8-li/open-ios-web-shell/blob/main/CONTRIBUTING.md)
- [MIT license](https://github.com/phil8-li/open-ios-web-shell/blob/main/LICENSE)
