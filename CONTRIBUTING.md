# Contributing to Open iOS Web Shell

## Report a bug

[Open an issue](https://github.com/phil8-li/open-ios-web-shell/issues) with the shortest page and app code that shows it, your versions of iOS and Xcode, whether the web view is shared, the steps, and what you expected. Leave out private text, addresses and keys. Discuss a change of the bridge or of a draft file before you write it.

## Build and test

You need Git, Node.js 24 or newer and npm. Use your own fork in the first line if you want to send a change.

```sh
git clone https://github.com/phil8-li/open-ios-web-shell.git
cd open-ios-web-shell
npm ci
npm run typecheck && npm test
```

Then, also from the root:

```sh
npm run test:compatibility
npm pack --dry-run
```

On a Mac with Swift 6, run `swift test`. With Xcode 16 and XcodeGen, also [build the example](docs/TESTING.md#what-a-test-here-cannot-prove) and [try it](docs/EXAMPLES.md#the-example-app). If you cannot run these, say so in the pull request.

## Change the code

Follow [Add a feature](AGENTS.md#add-a-feature), and keep what [must not change](AGENTS.md#must-not-change). Edit `src/`, never `dist/`, and commit both.

## Change the documentation

Each subject has one page; the [README](README.md#documentation) names them. `npm test` runs the JavaScript samples and checks links, commands and public names. Give a source for each number, and say on which machine it was measured.

## Change the project page

Facts and the comparison are in [entity.json](site/entity.json), the templates in [aeo-gen.mjs](site/aeo-gen.mjs). Only the home page is written by hand, outside of its marked JSON-LD part. The design rules are in [DESIGN.md](DESIGN.md). Set `updated` to the day of the change. Then run, with Node.js 24:

```sh
npm run build
node site/aeo-gen.mjs
node site/aeo-gen.mjs --check
node site/aeo-audit.mjs
node site/check.mjs
```

To look at it, run `node site/serve.mjs`. While it runs, `node site/aeo-audit.mjs --base-url http://127.0.0.1:8080/open-ios-web-shell/` in another terminal compares what the server sends. Check a narrow screen, the keyboard, reduced motion, and the page without JavaScript. After a deployment, run `node site/aeo-audit.mjs --live`.

## Send a pull request

Make a branch with one subject and open a pull request against `main`. Say what a person notices, and list the commands that you ran with their results. Say what you did not test. For a change of speed, give the numbers before and after, the input and the machine. Add pictures for a change that people see.
