// Fast, dependency-free checks over the same allowlist that Pages receives.
import assert from 'node:assert/strict'
import { readFileSync, readdirSync, statSync } from 'node:fs'
import { posix } from 'node:path'
import { files, source } from './stage.mjs'
import { SUPPORTED_PROTOCOL_VERSIONS } from '../dist/index.js'
import entity from './entity.json' with { type: 'json' }

const read = file => readFileSync(source(file), 'utf8')
const home = read('index.html')
const css = read('styles.css')
const rules = read('../DESIGN.md').split('---')[1]
const rootBlock = css.match(/:root\s*\{([^}]+)\}/)[1]
const tokens = block => Object.fromEntries([...block.matchAll(/(--[\w-]+):\s*([^;]+);/g)].map(([, k, v]) => [k, v.trim()]))
const doc = Object.fromEntries([...rules.matchAll(/^  (--[\w-]+): (.+)$/gm)].map(([, k, v]) => [k, JSON.parse(v)]))
assert.deepEqual(doc, tokens(rootBlock), 'Keep design tokens in sync')
assert.deepEqual(SUPPORTED_PROTOCOL_VERSIONS, entity.facts.versions)
assert.doesNotMatch(css, /100v[wh]|transition:\s*all\b|@import/)
assert.doesNotMatch(css.replace(/(?:^:root|^\[data-theme[^\]]+\]|^\.dark)\s*\{[^}]*\}/gm, ''), /#[\da-f]{3,8}\b/i)
for (const hook of ['data-hero', 'data-hero-scene', 'data-paper', 'data-beat']) {
  assert.equal(home.match(new RegExp(`\\s${hook}(?=[\\s>])`, 'g'))?.length, 1, `Expected one ${hook}`)
}
const factsHtml = home.match(/<ul\b[^>]*\bid="facts"[^>]*>([\s\S]*?)<\/ul>/)?.[1] ?? ''
assert.equal(factsHtml.match(/<li\b/g)?.length, 4, 'Expected four #facts items')
assert.match(home, /class="footer-scene" id="footer-stage"/)
assert.equal(home.match(/<h1[^>]*>([^<]+)<\/h1>/)[1], entity.headline)
assert.match(home, /<noscript>/)
assert.match(read('simulator.js'), /from '\.\/dist\/index.js'/)
assert.match(read('simulator.js'), /from '\.\/dist\/client.js'/)
assert(!readdirSync(import.meta.dirname).some(file => /shader|glass/.test(file)), 'The page draws no shaders')
assert.deepEqual(files.filter(file => file.endsWith('.woff2')).length, 2)
// The page shows the same install lines and examples as the README.
const readme = read('../README.md')
for (const id of ['install-cmd', 'install-swift', 'quickstart', 'swift-app']) {
  const code = home.match(new RegExp(`<code id="${id}">([\\s\\S]*?)</code>`))[1]
    .replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&')
  assert(readme.includes(`\n${code}\n`), `#${id} differs from the README`)
}

let bytes = 0
for (const file of files) {
  const size = statSync(source(file)).size
  assert(size > 0, `Empty: ${file}`)
  bytes += size
  if (/\.(?:woff2|jpg|ico)$/.test(file)) continue
  const text = read(file)
  assert.doesNotMatch(text, /\/(?:home|Users|usr\/local|google)\/|@users\.noreply\.|phils-\w+-skills|jet[s]ki|cloud[c]ode|design[ ]layer|\bas[t]ra\b|mid[d]ay|google[3]|\bgo[/]|\b(?:gemini|gpt|lyria)-\d/i, file)
  if (!file.endsWith('.html')) continue
  const ids = [...text.matchAll(/\sid="([^"]+)"/g)].map(m => m[1])
  assert.equal(new Set(ids).size, ids.length, `Duplicate IDs: ${file}`)
  assert.equal(text.match(/<main id="main" tabindex="-1">/g)?.length, 1)
  assert.equal(text.match(/as="font" type="font\/woff2" crossorigin/g)?.length, 2)
  assert.match(text, /<meta name="description" content="[^"]+"/)
  assert.match(text, /<link rel="canonical" href="https:\/\//)
  assert.doesNotMatch(text, /<(div|span)\b(?![^>]*\srole=")[^>]*\saria-label=|(?:src|as="font" href)="https?:/)
  let last = 0
  for (const [, rank] of text.matchAll(/<h([1-6])\b/g)) {
    assert(+rank <= last + 1, `Skipped heading in ${file}`)
    last = Number(rank)
  }
  for (const [, link] of text.matchAll(/(?:href|src)="([^"]*)"/g)) {
    if (link.startsWith('https://')) continue
    const [path, hash] = link.split('#')
    if (!path) assert(ids.includes(hash), `Unknown fragment ${link}`)
    else assert(files.includes(posix.join(posix.dirname(file), path, path.endsWith('/') ? 'index.html' : '')), `Unstaged link: ${link}`)
  }
}
assert(bytes < 600_000, `Static site budget exceeded: ${bytes}`)
const jpg = readFileSync(source('og.jpg'))
const start = jpg.indexOf(Buffer.from([0xff, 0xc0]))
assert(start >= 0 && jpg.readUInt16BE(start + 5) === 630 && jpg.readUInt16BE(start + 7) === 1200, 'Expected a 1200 × 630 baseline JPEG')

// Colors are #rrggbb or rgba(). A clear color is mixed with its ground first.
const channels = value => value.startsWith('#')
  ? [...value.slice(1).match(/../g).map(byte => parseInt(byte, 16)), 1]
  : value.match(/[\d.]+/g).map(Number)
function luminance(rgb) {
  const [r, g, b] = rgb.map(x => x / 255).map(x => x <= .04045 ? x / 12.92 : ((x + .055) / 1.055) ** 2.4)
  return .2126 * r + .7152 * g + .0722 * b
}
function contrast(text, ground, minimum) {
  const back = channels(doc[ground]).slice(0, 3)
  const [r, g, b, alpha] = channels(doc[text])
  const [low, high] = [luminance(back), luminance([r, g, b].map((x, i) => x * alpha + back[i] * (1 - alpha)))].sort((x, y) => x - y)
  const ratio = (high + .05) / (low + .05)
  assert(ratio >= minimum, `${text} on ${ground}: ${ratio.toFixed(2)} < ${minimum}`)
}
const pairs = [
  ...['--ink', '--ink-2', '--ink-3'].flatMap(text => [[text, '--paper', 4.5], [text, '--paper-soft', 4.5]]),
  ...['--on-stage', '--on-stage-2', '--on-stage-3'].map(text => [text, '--stage', 4.5]),
  ['--on-stage', '--twilight', 4.5], ['--on-stage-2', '--water-deep', 4.5],
  ['--ink', '--screen-field', 4.5], ['--ink', '--tab-on', 4.5], ['--ink', '--tab-bar', 4.5],
  ['--tab-off', '--screen', 4.5], ['--tab-off', '--tab-bar', 4.5], ['--tab-dim', '--bar-off', 3],
  ['--focus', '--paper', 3], ['--focus', '--screen', 3], ['--focus-on-stage', '--stage', 3],
]
for (const pair of pairs) contrast(...pair)
console.log(`Static checks passed: ${files.length} files, ${bytes} bytes, ${Object.keys(doc).length} tokens, ${pairs.length} contrast pairs`)
