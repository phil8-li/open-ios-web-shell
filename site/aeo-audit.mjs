// No JavaScript execution or external packages required. Use --base-url for a staged subpath.
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { parseArgs } from 'node:util'
import entity from './entity.json' with { type: 'json' }
import pkg from '../package.json' with { type: 'json' }
import { bots, commands, guidesByPath, paths, renderHome, repo, site } from './aeo-gen.mjs'

const { values } = parseArgs({ options: {
  'base-url': { type: 'string' }, live: { type: 'boolean' }, rendered: { type: 'string' },
} })
const { url, name, version, author, authorAlternate, authorUrl, authorSameAs, facts, comparison, updated } = entity
assert(!(values.live && values['base-url']), 'Use either --live or --base-url')
const base = values.live ? url : values['base-url']
const read = file => readFileSync(join(site, file), 'utf8')
const contains = (text, term, label) => assert(text.includes(term), `${label} missing: ${term}`)
function text(html) {
  return html.replace(/<script\b[^>]*>[\s\S]*?<\/script>|<style\b[^>]*>[\s\S]*?<\/style>|<wbr\s*\/?\s*>|<\/?span>/gi, '')
    .replace(/<[^>]*>/g, ' ').replaceAll('&amp;', '&').replaceAll('&quot;', '"')
    .replaceAll('&lt;', '<').replaceAll('&gt;', '>').replace(/\s+/g, ' ').trim()
}

function checkHome(html, label) {
  const body = text(html.match(/<main\b[^>]*>([\s\S]*?)<\/main>/i)?.[1] ?? '')
  const lead = body.split(' ').slice(0, 60).join(' ')
  for (const term of [name, author, 'MIT', 'Swift', 'WKWebView']) contains(lead, term, `${label} first 60 words`)
  for (const command of commands) contains(body, command, label)
  for (const fact of [`${facts.tabs} Native tabs`, `${facts.versions.length} Bridge versions`, `${facts.nodeTests} Node tests`, `${facts.swiftTests} XCTest methods`]) {
    contains(body, fact, label)
  }
  contains(body, version, label)
  for (const path of ['compare/', 'index.md', 'llms.txt', 'setup.md']) contains(html, `href="./${path}"`, label)
}

function checkPage(html, compare) {
  const canonical = compare ? `${url}compare/` : url
  const page = compare ? comparison : entity
  assert.equal(html.match(/<h1\b/g)?.length, 1, `Expected a single h1: ${canonical}`)
  for (const term of [`<title>${page.title}</title>`, `name="description" content="${page.description}"`,
    `name="robots" content="index,follow,max-image-preview:large"`,
    `rel="canonical" href="${canonical}"`, `property="og:site_name" content="${name}"`,
    `property="og:url" content="${canonical}"`,
    `property="og:image" content="${url}og.jpg"`, 'name="twitter:card" content="summary_large_image"',
    'name="twitter:image:alt"',
    'rel="alternate" type="text/markdown" href="./index.md"',
    compare ? 'rel="alternate" type="text/plain" href="../llms.txt"' : 'rel="alternate" type="text/plain" href="./llms.txt"']) contains(html, term, canonical)
  const scripts = [...html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)]
  assert.equal(scripts.length, 1, `Expected one JSON-LD graph: ${canonical}`)
  assert.doesNotMatch(scripts[0][1], /"(?:review|reviewCount|ratingValue|aggregateRating|downloadCount)"\s*:/)
  const graph = JSON.parse(scripts[0][1])['@graph']
  const byType = type => graph.find(item => item['@type'] === type)
  const person = byType('Person')
  assert.equal(person?.name, author)
  assert.equal(person?.alternateName, authorAlternate)
  assert.equal(person?.url, authorUrl)
  assert.deepEqual(person?.sameAs, authorSameAs)
  assert.equal(byType('WebSite')?.url, url)
  assert.equal(byType('SoftwareSourceCode')?.codeRepository, repo)
  assert.equal(byType('SoftwareSourceCode')?.version, pkg.version)
  assert.equal('softwareVersion' in (byType('SoftwareSourceCode') ?? {}), false)
  assert.equal(byType('SoftwareApplication')?.softwareVersion, pkg.version)
  assert.equal(byType('WebPage')?.url, canonical)
  assert.equal(byType('WebPage')?.dateModified, updated)
  const faq = byType('FAQPage')
  if (!compare) {
    assert.equal(faq, undefined, 'Unexpected FAQPage on homepage')
    checkHome(html, 'Static homepage')
    return
  }
  const breadcrumb = byType('BreadcrumbList')
  assert(breadcrumb && breadcrumb.itemListElement?.length === 2, 'Compare page needs BreadcrumbList')
  const visible = [...html.matchAll(/<article><h3>(.*?)<\/h3><p>(.*?)<\/p><\/article>/g)].map(([, q, a]) => [text(q), text(a)])
  assert.deepEqual(visible, comparison.faq, 'Visible FAQ differs from the source')
  assert.deepEqual(faq.mainEntity.map(q => [q.name, q.acceptedAnswer.text]), visible, 'FAQ markup differs from visible answers')
}

const home = read('index.html')
assert(home === renderHome(home), 'Run node site/aeo-gen.mjs to refresh the homepage JSON-LD')
for (const [file, expected] of Object.entries(guidesByPath)) {
  assert(read(file) === expected, `Stale ${file}: run node site/aeo-gen.mjs`)
}
checkPage(home, false)
checkPage(read('compare/index.html'), true)
if (values.rendered) checkHome(readFileSync(values.rendered, 'utf8'), 'Rendered homepage')

const readme = read('../README.md')
assert(readme.startsWith(`# ${name}\n`), 'README needs the project name on line one')
for (const link of [url, `${url}setup.md`, `${url}llms.txt`]) contains(readme, link, 'README')
contains(readme, version, 'README')
for (const file of ['../README.md', '../CONTRIBUTING.md', 'setup.md', 'index.md', 'llms.txt', 'llms-full.txt']) {
  contains(read(file), commands.join('\n'), file)
}
contains(read('llms.txt'), `${url}llms-full.txt`, 'llms.txt')
contains(read('llms.txt'), version, 'llms.txt')
contains(read('llms.txt'), 'codeload.github.com', 'llms.txt')
contains(read('llms.txt'), '.package(url:', 'llms.txt')
for (const heading of [`# ${name}`, `# Set up ${name}`, `# ${comparison.title}`]) contains(read('llms-full.txt'), heading, 'llms-full.txt')
const swiftDir = '../Tests/WebShellTests'
const swift = readdirSync(join(site, swiftDir)).filter(f => f.endsWith('.swift')).map(f => read(`${swiftDir}/${f}`)).join('\n')
assert.equal(swift.match(/^\s*func test\w*\(/gm)?.length, facts.swiftTests, 'Recheck XCTest count')
const nodeTests = ['../test.mjs', '../client.test.mjs', '../test-docs.mjs'].flatMap(file => read(file).match(/^test\(/gm) ?? []).length
assert.equal(nodeTests, facts.nodeTests, 'Recheck Node test count')
contains(read('../src/index.ts'), `SUPPORTED_PROTOCOL_VERSIONS = [${facts.versions.join(', ')}]`, 'Bridge source')
contains(read('../Sources/WebShell/ShellConfig.swift'), `(${facts.tabs.replace('–', '...')}).contains(destinations.count)`, 'Native tab policy')
for (const bot of bots) contains(read('robots.txt'), `User-agent: ${bot}\nAllow: /\n`, 'robots.txt')
assert.match(updated, /^\d{4}-\d{2}-\d{2}$/)
assert.equal(new Date(updated).toISOString().slice(0, 10), updated, 'Invalid lastmod date')
// The build server uses UTC, and the author can be up to 14 hours ahead of it.
assert(updated <= new Date(Date.now() + 14 * 3600_000).toISOString().slice(0, 10), 'Future lastmod date')
for (const path of paths) contains(read('sitemap.xml'), `<loc>${url}${path}</loc><lastmod>${updated}</lastmod>`, 'sitemap.xml')
console.log(`Static audit passed: ${paths.length} URLs, ${bots.length} crawler groups, ${comparison.faq.length} visible FAQ pairs, project facts and setup commands.`)

if (base) {
  const root = new URL(base.replace(/\/+$/, '') + '/')
  for (const path of [...paths, 'robots.txt', 'sitemap.xml', 'og.jpg']) {
    const target = new URL(path, root)
    const response = await fetch(target, { signal: AbortSignal.timeout(15000), redirect: 'error' })
    assert.equal(response.status, 200, `${target}: HTTP ${response.status}`)
    const mime = response.headers.get('content-type')?.split(';')[0] ?? ''
    if (path === 'og.jpg') {
      assert.equal(mime, 'image/jpeg', `Unexpected image type at ${target}`)
      assert((await response.arrayBuffer()).byteLength > 0, `Empty image at ${target}`)
    } else {
      const content = await response.text()
      const file = path === '' || path.endsWith('/') ? `${path}index.html` : path
      const types = { html: ['text/html'], md: ['text/markdown', 'text/plain', 'text/x-markdown'],
        txt: ['text/plain'], xml: ['application/xml', 'text/xml'] }
      assert(types[file.split('.').at(-1)].includes(mime), `${target}: unexpected content type ${mime}`)
      assert(content === read(file), `${target} differs from the local ${file}`)
    }
    console.log(`200 ${target}`)
  }
}
