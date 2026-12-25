// Fast, dependency-free checks over the same allowlist that Pages receives.
import assert from 'node:assert/strict'
import { readFileSync, statSync } from 'node:fs'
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
assert.equal(home.match(/data-shader-host/g)?.length, 2)
assert.equal(home.match(/id="theme-toggle"/g)?.length, 1)
assert.match(home, /class="nav" data-visible="false" inert/)
assert.match(home, /<noscript>/)
assert.match(read('simulator.js'), /from '\.\/dist\/index.js'/)
const shaders = [...read('glass.js').matchAll(/`([^`]*gl_FragColor[^`]*)`/g)]
assert.equal(shaders.length, 2)
for (const [, body] of shaders) assert.doesNotMatch(body, /\b(?:active|asm|cast|class|common|enum|extern|external|filter|fixed|flat|fvec[234]|goto|half|hvec[234]|inline|input|interface|long|namespace|noinline|noperspective|output|packed|partition|patch|public|resource|sample|short|sizeof|static|subroutine|superp|template|this|typedef|union|unsigned|using|volatile)\b/)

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

function luminance(hex) {
  const [r, g, b] = hex.slice(1).match(/../g).map(byte => parseInt(byte, 16) / 255)
    .map(x => x <= .04045 ? x / 12.92 : ((x + .055) / 1.055) ** 2.4)
  return .2126 * r + .7152 * g + .0722 * b
}
function contrast(a, b, minimum) {
  const [low, high] = [luminance(a), luminance(b)].sort((x, y) => x - y)
  const ratio = (high + .05) / (low + .05)
  assert(ratio >= minimum, `${a} / ${b}: ${ratio.toFixed(2)} < ${minimum}`)
  return ratio
}
const dark = tokens(css.match(/\[data-theme="dark"\]\s*\{([^}]+)\}/)[1])
for (const theme of [doc, dark]) {
  for (const bg of ['--surface', '--bg']) {
    for (const text of ['--text', '--text-2', '--accent-text', '--sky', '--teal', '--indigo', '--berry']) contrast(theme[text], theme[bg], 4.5)
    contrast(theme['--accent'], theme[bg], 3)
  }
  contrast(theme['--surface'], theme['--text-2'], 3) // thumb against the unfilled track
  for (const fill of ['--sky', '--teal', '--indigo', '--berry']) {
    contrast(theme[fill], theme['--accent-on'], 4.5)
    // Thumb against the filled portion of the track.
    contrast(theme[fill], theme['--surface'], 3)
  }
}
console.log(`Static checks passed: ${files.length} files, ${bytes} bytes, ${Object.keys(doc).length} tokens, 2 themes × 4 swatches`)
