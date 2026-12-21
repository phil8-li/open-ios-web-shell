# Verification

Run from the repository root with Node 24. Use a virtual environment for Python. Apple builds require Xcode and XcodeGen. See [setup instructions](../README.md) for additional prerequisites.

```sh
npm ci
npm run typecheck
npm test
swift test
cd Example
xcodegen generate
xcodebuild -project Demo.xcodeproj -scheme Demo -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

## Acceptance scenario

A student writes a draft, switches to a guide, returns, and retries after the web process ends. No stale message may change the selected page.

Reject invalid origins, unknown destinations, old document epochs, non-finite insets and missing capabilities. Test both redirects and final main-frame responses.

## Distribution check

Run `npm pack --dry-run`, inspect the file list, then install the actual archive outside this checkout. Check `readNavigationEvent(message, epoch, acceptsTab)` through the public export. Verify the example without parent dependencies. Record skips separately from successful checks. For repositories with tracked dist output compare a fresh build to the checked-in files.
