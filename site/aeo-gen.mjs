// Run from any directory. --check compares bytes without touching the checkout.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'
import entity from './entity.json' with { type: 'json' }
import pkg from '../package.json' with { type: 'json' }
import { installPin } from './set-install-pin.mjs'

export const site = import.meta.dirname
const { name, version, author, authorAlternate, authorUrl, authorSameAs, owner, url, updated, ogImageAlt, summary, facts, comparison } = entity
if (version !== pkg.version) throw new Error(`Version mismatch: entity.json (${version}) !== package.json (${pkg.version})`)
export const repo = pkg.repository.url.replace(/^git\+|\.git$/g, '')
export const commands = [`git clone ${repo}.git`, `cd ${repo.split('/').at(-1)}`, ...entity.verify]
const pin = installPin()
const tarballUrl = `https://codeload.github.com/${owner}/${repo.split('/').at(-1)}/tar.gz/${pin}`
const spdxLicense = 'https://opensource.org/licenses/MIT'
const license = `${repo}/blob/main/LICENSE`
const comparisonUrl = `${url}compare/`
const image = `${url}og.jpg`
const imageAlt = ogImageAlt
const intro = `${name} v${version} by ${author} (${authorAlternate}, ${owner}) is an open-source ${pkg.license} project (active 0.x release). ${summary}`
const counts = `v${version} · ${facts.tabs} native tabs · ${facts.versions.length} protocol versions (${facts.versions.map(n => `v${n}`).join(' and ')}) · ${facts.nodeTests} Node tests · ${facts.swiftTests} XCTest methods`
const setup = '```sh\n' + commands.join('\n') + '\n```'
const swiftInstall = '```swift\n' + `.package(url: "${repo}.git", revision: "${pin}")` + '\n```'
const npmInstall = '```sh\n' + `npm install ${tarballUrl}` + '\n```'
const links = `- [Browser demo](${url})
- [Author website (${author})](${authorUrl})
- [Quick start](${repo}#readme)
- [API in Swift and TypeScript](${repo}/blob/main/docs/API.md)
- [Compatibility matrix](${repo}/blob/main/docs/COMPATIBILITY.md)
- [Limits and error codes](${repo}/blob/main/docs/LIMITS.md)
- [Drafts](${repo}/blob/main/docs/DRAFTS.md)
- [Web views](${repo}/blob/main/docs/WEBVIEWS.md)
- [Upgrade, turn off, go back](${repo}/blob/main/docs/MIGRATION.md)
- [Architecture](${repo}/blob/main/docs/ARCHITECTURE.md)
- [Tests and device checks](${repo}/blob/main/docs/TESTING.md)
- [Contributing](${repo}/blob/main/CONTRIBUTING.md)
- [${pkg.license} license](${license})`
const guides = `- [Step-by-step setup](${url}setup.md)
- [Compare approaches and read the FAQ](${comparisonUrl}index.md)`
const index = `# ${name}

> ${intro}

${counts}

## Who is it for?

${comparison.fit} ${comparison.alternative}

## Try the browser demo

[Open the simulation](${url}#demo). The page side runs the shipped TypeScript client. The app side, the page restart and the tab bar are simulations, not UIKit or WKWebView.

1. Edit the field journal draft and restart the page. The page loses its text, and the simulated app gives the saved draft back.
2. Switch between Draft, Guide and Notes. The page changes and the tab bar stays in place.
3. Try a foreign link. The origin check of the package refuses it, and the page stays on the trusted origin.
4. Send a late message. It carries the identifier of the page before the restart, so the client ignores it.

## How the native shell works

${entity.features.map(([title, body]) => `### ${title}\n\n${body}`).join('\n\n')}

## Compatibility and limitations

- **Version & maturity:** \`v${version}\` (active 0.x release; protocol versions 1 & 2 and the 25 root exports remain stable, new options default to off).
- **Platforms:** iOS 16+ with Swift 6 for \`WebShellController\` (core Swift code also compiles on macOS 13+ for \`swift test\`); Node.js 24+ for development and TypeScript tests.
- **What was tested (see docs/COMPATIBILITY.md; commits \`7658c09\` and \`c7a6cbf\`):** ${facts.nodeTests} Node tests (plus 100/100 stress seeds), ${facts.swiftTests} Swift XCTest methods (including real \`WKWebView\`), and 12/12 iOS 18 simulator UI tests (first run) pass. Physical iPhone hardware (VoiceOver, Dynamic Type, memory pressure, iOS 26 swipe-back), standalone Safari/Firefox, Mac Catalyst, multi-window iPad, and visionOS are not verified or not supported.
- **Boundaries:** One trusted HTTPS origin per shell (does not open outside websites you do not control); does not filter subresources (use CSP); auth, accounts, request authorization, offline support, draft sync, and draft encryption belong to the host app; up to 1 s of unsaved text can be lost on process kill; one draft defaults to 65,536 bytes.

## Get started

Add the SwiftPM package product \`WebShell\` to your iOS app:

${swiftInstall}

Install the optional TypeScript client from GitHub (not published to the npm registry):

${npmInstall}

Or clone and run the TypeScript checks from source with Git, Node.js 24+ and npm:

${setup}

The Swift package is named WebShell. Use Swift 6 and Xcode 16+ on macOS for the iOS example. The TypeScript package is ${pkg.name} (\`v${version}\`). JavaScript checks never establish native trust.

${guides}
- [Agent index](${url}llms.txt)

## Contribute

[Report a bug or suggest a change](${repo}/issues) with a short example and steps to reproduce. For a patch, include tests and note what you checked on a device.

${links}
`
const llms = `# ${name}

> ${intro}

## Start here

${guides}
- [Homepage in Markdown](${url}index.md)
- [Complete single-file documentation](${url}llms-full.txt)

## Facts

${counts}

- Release: \`v${version}\` (active 0.x release; page updated ${updated}; XCTest and simulator runs recorded at commits \`7658c09\` and \`c7a6cbf\` in docs/COMPATIBILITY.md; not yet tested on physical iPhone hardware).
- WebShell: Swift 6, iOS 16+, UIKit and WKWebView (core tests also compile on macOS 13+). One trusted origin. Drafts can live in files. Sign-in, accounts, permissions, and encryption belong to the app.
- ${pkg.name}: version \`${version}\`, page client at \`./client\`, message checks at the root entry, zero runtime dependencies, Node.js 24+ for tests. Installed from GitHub, not from the npm registry. The browser demo is not an iOS runtime.

## Install

SwiftPM (\`Package.swift\`, product \`WebShell\`):

${swiftInstall}

Pinned npm tarball (web client):

${npmInstall}

Clone and verify from source:

${setup}

## Source and verification

${links}
`
const runbook = `# Set up ${name}

${intro}

Use public source and synthetic data. If the checkout already exists, start in its root and skip the clone and cd commands. Stop on the first failed command and report the error. Ask before changing another project or using credentials.

## 1. Check prerequisites

Run \`git --version\`, \`node --version\` and \`npm --version\`. Use Node.js 24 or later. The bridge tests work without Xcode. For native checks use macOS with Swift 6, Xcode 16+, an installed iOS Simulator runtime and XcodeGen.

## 2. Clone and verify the TypeScript bridge

${setup}

The type check prints no error. The test script compiles the package to dist/ and runs ${facts.nodeTests} Node tests. Expect zero failures. To check duplicate handling, run from the same directory:

\`\`\`sh
node --input-type=module <<'JS'
import assert from 'node:assert/strict'
import { createNavigationEventReader, createTabGuard } from '${pkg.name}'
const read = createNavigationEventReader('demo', createTabGuard(['home', 'guide']), {
  version: 2, requireSeq: true, capabilities: ['navigation']
})
const message = { type: 'navigate', version: 2, epoch: 'demo', seq: 1, tab: 'guide' }
assert.equal(read(message)?.tab, 'guide')
assert.equal(read(message), null)
JS
\`\`\`

Success is silent. The fixed document identifier is a test fixture only. Supply a fresh unpredictable identifier for each real document.

## 3. Optional: test an installed consumer

This creates a local tarball and installs it in a new temporary npm project. It does not require a registry release of ${name}.

\`\`\`sh
work=$(mktemp -d)
tarball=$(npm pack --silent --pack-destination "$work")
mkdir "$work/consumer"
(
  set -e
  cd "$work/consumer"
  npm init -y
  npm install --no-audit --no-fund "$work/$tarball"
  node --input-type=module -e "import { createShellClient } from '${pkg.name}/client'; console.log(await createShellClient().ready)"
)
\`\`\`

The last line should print \`web\`: the consumer imported the page client, and it works without an app.

## 4. Run the native example on macOS

In the repository root:

\`\`\`sh
swift test
node Example/serve.mjs --port 8080
\`\`\`

Leave that terminal running. From another terminal at the repository root:

\`\`\`sh
cd Example && xcodegen generate && open Demo.xcodeproj
\`\`\`

Run Demo in Debug on an iPhone simulator. Type a note in Notes until it says that it is saved, stop the app and start it again. The note should be back. The external link in Home should ask before it opens Safari. Stop the server, open another tab, restart the server and tap Retry. The example uses loopback HTTP and its bridge in Debug only.

## 5. Add it to your own project

In the web project:

${npmInstall}

In the Swift package list of the app, or as a package with this revision in Xcode:

${swiftInstall}

Then follow the [quick start](${repo}#quick-start) with your own HTTPS origin. Check keyboard input, focus and web process recovery on a real phone.

Do not edit the draft folder of the app, and do not delete it in an upgrade or a rollback.

## Troubleshooting

- Dependency failure: verify Node.js 24+, network access and the checked-in lockfile. Run npm ci from the root, not Example/.
- Missing package export: run npm run build in the checkout, then repeat the smoke test.
- Blank example: check that the server shows the Home page at http://127.0.0.1:8080/ and that Demo uses Debug. Do not weaken release network policy.
- Notes are not saved: start the server with \`node Example/serve.mjs\`, not with another one, and switch the bridge on.
- More: [Troubleshooting](${repo}/blob/main/docs/TROUBLESHOOTING.md)
- No Apple tools: record native checks as unverified. The browser demo and Node tests cannot validate WebKit behavior.

${links}
`

const escape = value => value.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;')
function schema(compare) {
  const page = compare ? comparison : entity
  const pageUrl = compare ? comparisonUrl : url
  const person = { '@id': `${url}#author` }
  const website = { '@id': `${url}#website` }
  const project = { '@id': `${url}#project` }
  const app = { '@id': `${url}#app` }
  const breadcrumbId = { '@id': `${pageUrl}#breadcrumb` }
  const webPage = {
    '@id': `${pageUrl}#page`, '@type': 'WebPage', name: page.title, url: pageUrl, description: page.description,
    dateModified: updated, isPartOf: website, about: [project, app], author: person, inLanguage: 'en', image,
    mainEntity: compare ? { '@id': `${pageUrl}#faq` } : project,
    ...(compare ? { breadcrumb: breadcrumbId } : {}),
  }
  const graph = [
    { ...person, '@type': 'Person', name: author, alternateName: authorAlternate, url: authorUrl, sameAs: authorSameAs },
    { ...website, '@type': 'WebSite', name, url, author: person, inLanguage: 'en' },
    { ...project, '@type': 'SoftwareSourceCode', name, description: summary, url, author: person,
      license: spdxLicense, codeRepository: repo, programmingLanguage: ['Swift', 'TypeScript'],
      version, runtimePlatform: 'iOS 16+, macOS 13+ (tests), Web / Node.js 24+', image },
    { ...app, '@type': 'SoftwareApplication', name, description: summary, url, author: person,
      applicationCategory: 'DeveloperApplication', operatingSystem: 'iOS 16+, macOS 13+ (Swift tests), Web / Node.js 24+',
      softwareVersion: version, license: spdxLicense, isAccessibleForFree: true,
      offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' }, downloadUrl: repo, image },
    webPage,
  ]
  if (compare) {
    graph.push({
      ...breadcrumbId, '@type': 'BreadcrumbList',
      itemListElement: [
        { '@type': 'ListItem', position: 1, name, item: url },
        { '@type': 'ListItem', position: 2, name: 'Compare', item: comparisonUrl },
      ],
    })
    graph.push({
      '@id': `${pageUrl}#faq`, '@type': 'FAQPage', url: `${pageUrl}#faq`,
      mainEntity: comparison.faq.map(([question, answer]) => ({
        '@type': 'Question', name: question, acceptedAnswer: { '@type': 'Answer', text: answer },
      })),
    })
  }
  const json = JSON.stringify({ '@context': 'https://schema.org', '@graph': graph }, null, 2)
  return `<script type="application/ld+json">\n${json.replaceAll('<', '\\u003c')}\n</script>`
}

export function renderHome(source) {
  const start = '<!-- AEO:JSONLD:START -->'
  const end = '<!-- AEO:JSONLD:END -->'
  const head = source.split('</head>')[0]
  if (head.split(start).length !== 2 || head.split(end).length !== 2 || head.indexOf(start) >= head.indexOf(end)) {
    throw new Error('Expected one ordered pair of AEO:JSONLD markers in the homepage head')
  }
  const indent = head.split(start)[0].match(/[ \t]*$/)[0]
  // The install lines on the page follow the commit in the README.
  const body = source.slice(head.indexOf(end)).replace(/(\/tar\.gz\/|revision: ")[0-9a-f]{40}/g, `$1${pin}`)
  return source.slice(0, head.indexOf(start) + start.length) + `\n${indent}${schema(false)}\n${indent}` + body
}

const { columns, rows, faq, fit, alternative, title, description } = comparison
const comparisonMarkdown = `# ${title}

${fit}

${alternative}

## Side by side

${[columns, columns.map(() => '---'), ...rows].map(row => `| ${row.join(' | ')} |`).join('\n')}

## Frequently asked questions

${faq.map(([q, a]) => `### ${q}\n\n${a}`).join('\n\n')}

[Comparison page](${comparisonUrl}) · [Home](${url}) · [Setup](${url}setup.md) · [Agent index](${url}llms.txt) · [Source](${repo})
`
const comparisonHtml = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="color-scheme" content="light">
  <title>${escape(title)}</title>
  <meta name="description" content="${escape(description)}">
  <meta name="robots" content="index,follow,max-image-preview:large">
  <link rel="canonical" href="${comparisonUrl}">
  <link rel="alternate" type="text/markdown" href="./index.md" title="Comparison in Markdown">
  <link rel="alternate" type="text/plain" href="../llms.txt" title="Agent index">
  <link rel="icon" href="../favicon.ico" sizes="any">
  <link rel="icon" type="image/svg+xml" href="../favicon.svg">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="${escape(name)}">
  <meta property="og:title" content="${escape(title)}">
  <meta property="og:description" content="${escape(description)}">
  <meta property="og:url" content="${comparisonUrl}">
  <meta property="og:image" content="${image}">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:image:alt" content="${escape(imageAlt)}">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="${escape(title)}">
  <meta name="twitter:description" content="${escape(description)}">
  <meta name="twitter:image" content="${image}">
  <meta name="twitter:image:alt" content="${escape(imageAlt)}">
  <link rel="preload" href="../fonts/InstrumentSans-wdth-wght-latin.woff2" as="font" type="font/woff2" crossorigin>
  <link rel="preload" href="../fonts/FragmentMono-latin.woff2" as="font" type="font/woff2" crossorigin>
  <link rel="stylesheet" href="../styles.css">
  ${schema(true)}
</head>
<body id="top">
<a class="skip-link" href="#main">Skip to content</a>
<header class="nav" data-nav data-on="white">
  <div class="nav-id">
    <a class="nav-home" href="${authorUrl}/">Phil Li</a>
    <a class="nav-name" href="../">${escape(name)}</a>
  </div>
  <nav class="nav-links" aria-label="Page">
    <a href="../#demo" data-wide>Demo</a>
    <a href="../#start">Get started</a>
    <a href="${repo}">GitHub</a>
  </nav>
</header>
<main id="main" tabindex="-1">
  <article class="wrap doc">
    <h1 class="section-title">${escape(title)}</h1>
    <p class="lead">${escape(fit)}</p>
    <p>${escape(alternative)}</p>
    <h2 id="options">Side by side</h2>
    <div class="table" tabindex="0" role="region" aria-labelledby="options">
      <table>
        <thead><tr>${columns.map(c => `<th scope="col">${escape(c)}</th>`).join('')}</tr></thead>
        <tbody>
${rows.map(([key, ...values]) => `          <tr><th scope="row">${escape(key)}</th>${values.map(v => `<td>${escape(v)}</td>`).join('')}</tr>`).join('\n')}
        </tbody>
      </table>
    </div>
    <h2 id="faq">Frequently asked questions</h2>
${faq.map(([q, a]) => `    <article><h3>${escape(q)}</h3><p>${escape(a)}</p></article>`).join('\n')}
    <div class="links"><a class="link" href="../">Try the demo</a><a class="link" href="../setup.md">Setup guide</a><a class="link" href="./index.md">Comparison in Markdown</a></div>
  </article>
</main>
<footer class="footer" id="footer" data-scheme="black" data-compact>
  <div class="end">
    <nav aria-label="Project">
      <ul>
        <li><a href="${repo}">GitHub</a></li>
        <li><a href="../setup.md">Setup guide</a></li>
        <li><span aria-current="page">Compare</span></li>
        <li><a href="./index.md">Markdown page</a></li>
        <li><a href="../llms.txt">llms.txt</a></li>
        <li><a href="${repo}/issues">Issues</a></li>
      </ul>
    </nav>
    <nav aria-label="Open source by Phil Li">
      <details name="end">
      <summary>More open source</summary>
      <ul>
        <li><a href="https://phil8-li.github.io/open-design-system/">Design System</a></li>
        <li><a href="https://phil8-li.github.io/open-icon-library/">Icon Library</a></li>
        <li><a href="https://phil8-li.github.io/open-illustration/">Illustration</a></li>
        <li><a href="https://phil8-li.github.io/open-note-editor/">Note Editor</a></li>
        <li><a href="https://phil8-li.github.io/open-local-voice-runtime/">Local Voice Runtime</a></li>
        <li><a href="https://phil8-li.github.io/open-answer-markdown/">Answer Markdown</a></li>
        <li><a href="https://phil8-li.github.io/open-genui-protocol/">GenUI Protocol</a></li>
        <li><a href="../">iOS Web Shell</a></li>
        <li><a href="https://phil8-li.github.io/open-resumable-chat-stream/">Resumable Chat Stream</a></li>
        <li><a href="https://www.haoyangli.com/">haoyangli.com</a></li>
      </ul>
      </details>
    </nav>
    <details class="notices" name="end">
      <summary>Licenses and notices</summary>
      <div>
        <p>${escape(name)} is available under the <a href="${repo}/blob/main/LICENSE">MIT License</a>.</p>
        <p>This page uses <a href="../fonts/OFL-InstrumentSans.txt">Instrument Sans</a> and <a href="../fonts/OFL-FragmentMono.txt">Fragment Mono</a>, both under the SIL Open Font License 1.1.</p>
      </div>
    </details>
    <a href="#top">Back to top <span aria-hidden="true">&nbsp;↑</span></a>
  </div>
</footer>
<script type="module">import{initFamily}from"../family-motion.js";initFamily();const t=()=>import("../track.js").then(m=>m.initTracking?.()).catch(()=>{});document.readyState==="complete"?t():addEventListener("load",t,{once:true});</script>
</body>
</html>
`
const llmsFull = `# ${name} — Complete Documentation

> Canonical single-file documentation combining Overview (\`index.md\`), Setup Runbook (\`setup.md\`), and Comparison & FAQ (\`compare/index.md\`).

- Site: ${url}
- Repository: ${repo}
- Package: \`${pkg.name}\` v${version} (${pkg.license})
- Author: ${author} (${authorAlternate}) — ${authorUrl}
- Index: ${url}llms.txt

---

${index.trim()}

---

${runbook.trim()}

---

${comparisonMarkdown.trim()}
`
export const bots = ['*', 'Googlebot', 'Google-Extended', 'OAI-SearchBot', 'GPTBot', 'ChatGPT-User', 'ClaudeBot', 'Claude-SearchBot', 'Claude-User', 'PerplexityBot', 'Perplexity-User', 'Applebot', 'Applebot-Extended', 'bingbot']
const robots = bots.map(bot => `User-agent: ${bot}\nAllow: /\n`).join('\n') + `\nSitemap: ${url}sitemap.xml\n`
export const paths = ['', 'compare/', 'index.md', 'setup.md', 'compare/index.md', 'llms.txt', 'llms-full.txt']
const sitemap = `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${paths.map(path => `  <url><loc>${url}${path}</loc><lastmod>${updated}</lastmod></url>`).join('\n')}
</urlset>
`
export const guidesByPath = {
  'index.md': index, 'setup.md': runbook, 'llms.txt': llms, 'llms-full.txt': llmsFull,
  'compare/index.html': comparisonHtml, 'compare/index.md': comparisonMarkdown,
  'robots.txt': robots, 'sitemap.xml': sitemap,
}

export function generate(files, check) {
  for (const [path, expected] of Object.entries(files)) {
    const target = join(site, path)
    if (existsSync(target) && readFileSync(target, 'utf8') === expected) continue
    if (check) {
      console.error(`Stale or missing: site/${path}`)
      process.exitCode = 1
    } else {
      mkdirSync(dirname(target), { recursive: true })
      writeFileSync(target, expected)
      console.log(`Updated site/${path}`)
    }
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const { values } = parseArgs({ options: { check: { type: 'boolean' } } })
  const home = readFileSync(join(site, 'index.html'), 'utf8')
  generate({ ...guidesByPath, 'index.html': renderHome(home) }, values.check)
  if (!process.exitCode) console.log('AEO files are current.')
}
