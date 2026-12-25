# Working on Open iOS Web Shell

For coding agents and new contributors. Read this page first, then [Architecture](docs/ARCHITECTURE.md).

## Purpose

A Swift package puts a web app into native iPhone tabs. An npm package connects the pages to it. The promise is about text: what a page saved survives Back, a released tab, a killed web process and an app restart, and nothing is sent, doubled or lost without a sign.

## Map

| Path | What it is |
| --- | --- |
| `Sources/WebShell/` | The Swift package. [Each file](docs/ARCHITECTURE.md#files) |
| `src/client.ts` | The page client, entry `./client` |
| `src/index.ts` | The root entry: message checks, URL rules, the model for tests |
| `dist/` | Built from `src/` and committed. Never edit it. |
| `Tests/WebShellTests/` | Swift tests, also with a real web view |
| `test.mjs`, `client.test.mjs`, `test-docs.mjs` | Node tests of the model, the client and the documentation |
| `compatibility.mjs`, `stress.mjs` with `stress-seeds.mjs`, `bench.mjs` | Old and new versions, long runs, times |
| `fixtures/` | Cases that Swift and TypeScript both read |
| `Example/` | The example app, its pages and its server |
| `docs/` | One page for each subject. The [README](README.md#documentation) lists them. |
| `site/` | The project page. `aeo-gen.mjs` writes most of it from `entity.json`. |

## Commands

```sh
npm ci
npm run typecheck
npm test                      # builds dist/ first
npm run test:compatibility    # needs the full Git history
swift test                    # macOS with Swift 6
```

[All commands and what they prove](docs/TESTING.md) · [Site checks](CONTRIBUTING.md#change-the-project-page)

## Invariants

The list with 12 points is in [Architecture](docs/ARCHITECTURE.md#invariants). These are broken most easily:

- An epoch names one document. Never accept the epoch of another one, also not to repair Back.
- Only no text, or `covered`, allows a release. One edit ends `covered`.
- One answer for each request. A late result after `cancelled` is dropped.
- `disk` only after the storage confirmed that text. A refused or conflicting save changes nothing.
- No draft text, parameter or value in an error, a counter or a log.
- Swift decides. A check in TypeScript never makes a page trusted.

## Budgets

| What | Limit | Where it fails |
| --- | --- | --- |
| `dist/index.js` with gzip | 17,892 bytes | `client.test.mjs` |
| `dist/client.js` with gzip | 6,435 bytes. The target is 5,120. | `client.test.mjs` |
| Exports of the root entry | The 25 of 0.1.0 | `test.mjs` |
| Runtime dependencies | None | Review |
| The project page | 600,000 bytes | `site/check.mjs` |
| Each table in memory | [A stated limit](docs/LIMITS.md#limits) | Review |

## Must not change

- Exported names, their types, and enum cases that an app can use in a `switch`. Add a new type in place of a new case.
- Messages of versions 1 and 2. Add a message type or an optional field.
- The draft file format without a higher `version` and a reader for the old one.
- Defaults. A new behavior needs an option that is off.
- `BASE_COMMIT` in `compatibility.mjs`. It is the real 0.1.0.

## Add a feature

1. Name two real cases that need it. If a method of a `RequestProvider` is enough, write an example and stop.
2. Write a test that fails: `LiveShellTests` for WebKit, `ShellCoordinatorTests` or `DocumentTests` for a rule, `client.test.mjs` for the page.
3. Put the rule into `ShellCoordinator` or `RequestCenter`, not into a WebKit callback. If the TypeScript model has it too, change it and make the fixture again: `node fixtures/generate-model-events.mjs`.
4. Give each new table, timer and wait a limit, and stop it in `teardown()`.
5. Run `npm run build` and commit `dist/` with the source.
6. Update the page about the subject, the [API](docs/API.md), the [limits](docs/LIMITS.md) and the [changelog](CHANGELOG.md).

## Release

Follow [the steps in the handoff](docs/HANDOFF.md#release). Nothing is published to npm. The last step sets the commit in the install addresses: `node site/set-install-pin.mjs <commit id>`.

## Known traps

- `swift test` needs macOS. On another system say in your report that you skipped it. Do not call the Swift part tested.
- `test:compatibility` fails in a shallow clone. Run `git fetch --unshallow`.
- A new test changes a count on the project page: `node site/aeo-audit.mjs` names it.
- `test-docs.mjs` runs each `js` sample of the documentation, so a sample must be complete or use only the names that the test provides.
- `npm install` in a folder without `package.json` writes into a parent folder.
- [More traps in WebKit and Swift](docs/HANDOFF.md#things-that-break-easily)

Use synthetic data only. Do not write an email address, an account, a private address or a local path into code, tests or documentation. Say what you did not test.
