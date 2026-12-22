# Contributing to Open iOS Web Shell

Read the [handoff](docs/HANDOFF.md) and [test plan](docs/TESTING.md). For a bug, [open an issue](https://github.com/phil8-li/open-ios-web-shell/issues) with a minimal public example, tool versions, steps, expected behavior and actual behavior. Discuss changes to the bridge or navigation contract before implementing them.

## Build and verify

Use Git, Node.js 24+ and npm. To submit changes, fork the repository and clone your fork instead of the upstream URL below. Create a topic branch.

```sh
git clone https://github.com/phil8-li/open-ios-web-shell.git
cd open-ios-web-shell
npm ci
npm run typecheck && npm test
npm pack --dry-run
```

`npm test` runs `npm run build` before the Node suite. Edit `src/index.ts`, not the generated `dist/` files. Include the rebuilt JavaScript and declarations in your change. For package changes, [install a local tarball in a separate consumer](site/setup.md) and verify the public import.

For native changes use macOS with Swift 6, Xcode 16+, an iOS Simulator runtime and XcodeGen. From the repository root:

```sh
swift test
cd Example
xcodegen generate
xcodebuild -project Demo.xcodeproj -scheme Demo -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

Run the [two-tab example](README.md#run-the-two-tab-example) for WebKit changes. Check keyboard composition, focus and process recovery on an iPhone separately. A browser preview or passing Node suite cannot verify them.

## Website changes

Edit the homepage and [entity facts](site/entity.json) together. Update `updated` for substantive changes. Run from the repository root with Node.js 24+:

```sh
node site/aeo-gen.mjs
node site/aeo-gen.mjs --check
node site/aeo-audit.mjs
node site/check.mjs --only static
```

Commit the generated guides, comparison, crawl files and homepage metadata. Check keyboard navigation, narrow screens, reduced motion and the page without JavaScript. To verify a deployment, run `node site/aeo-audit.mjs --live` or set `--base-url` to the full preview URL including its project subpath.

## Open a pull request

Use synthetic data, preserve license notices and add a regression test for changed behavior. Keep public APIs compatible and enforce trust in the native host. Update the relevant documentation and [handoff](docs/HANDOFF.md). In the pull request, link the issue, explain the behavior change, list commands and platforms tested, and identify unverified cases. Include before and after screenshots for visual changes.
