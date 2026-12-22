// Node 24+. Compares candidate dist/index.js against a pinned git baseline or file path.
// Usage:
//   node bench.mjs
//   node bench.mjs --baseline c1b394f
//   node bench.mjs --baseline /path/to/previous/dist/index.js
//   node bench.mjs --candidate /path/to/candidate/dist/index.js --warmup 4 --samples 11 --seed 20261222
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { existsSync, statSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { pathToFileURL } from "node:url"
import { parseArgs } from "node:util"

const DEFAULT_BASELINE = "bb5aa80601fd36b09145cce7d9b02db56d05d87a"
const DEFAULT_SEED = 20261222

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    baseline: { type: "string" },
    candidate: { type: "string" },
    warmup: { type: "string", default: "4" },
    samples: { type: "string", default: "11" },
    seed: { type: "string", default: String(DEFAULT_SEED) },
  },
})

const baselineSpec = values.baseline ?? positionals[0] ?? DEFAULT_BASELINE
const candidatePath = resolve(values.candidate ?? process.env.WEBSHELL_MODULE ?? "./dist/index.js")
const warmup = Math.max(1, Number.parseInt(values.warmup, 10) || 4)
const samples = Math.max(3, Number.parseInt(values.samples, 10) || 11)
const seed = (Number.parseInt(values.seed, 10) || DEFAULT_SEED) >>> 0

function mulberry32(initial) {
  let a = initial >>> 0
  return () => {
    a = (a + 0x6d2b79f5) >>> 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

function readGitBlob(rev, file) {
  try {
    return execFileSync("git", ["show", `${rev}:${file}`], { stdio: ["ignore", "pipe", "ignore"] })
  } catch {
    return null
  }
}

async function loadBaseline(spec) {
  const asPath = resolve(spec)
  if (existsSync(asPath)) {
    const jsBytes = statSync(asPath).size
    const dtsPath = join(dirname(asPath), "index.d.ts")
    const dtsBytes = existsSync(dtsPath) ? statSync(dtsPath).size : null
    return {
      label: spec,
      api: await import(pathToFileURL(asPath).href),
      jsBytes,
      dtsBytes,
    }
  }
  const jsBuf = execFileSync("git", ["show", `${spec}:dist/index.js`])
  const dtsBuf = readGitBlob(spec, "dist/index.d.ts")
  const shortRev = spec.length > 12 ? spec.slice(0, 7) : spec
  return {
    label: shortRev,
    api: await import(`data:text/javascript;base64,${jsBuf.toString("base64")}`),
    jsBytes: jsBuf.byteLength,
    dtsBytes: dtsBuf ? dtsBuf.byteLength : null,
  }
}

const upgraded = await import(pathToFileURL(candidatePath).href)
const candidateJsBytes = statSync(candidatePath).size
const candidateDtsPath = join(dirname(candidatePath), "index.d.ts")
const candidateDtsBytes = existsSync(candidateDtsPath) ? statSync(candidateDtsPath).size : null
const baseline = await loadBaseline(baselineSpec)

const rng = mulberry32(seed)
const count = 100_000
const tabs = Array.from({ length: 100 }, (_, i) => `tab-${i}`)
const options = { version: 2, requireSeq: true, snapshotCapabilities: true, capabilities: ["navigation", "action", "insets"] }
const viewportOptions = { version: 2, requireSeq: true, snapshotCapabilities: true, structured: true, capabilities: ["navigation", "viewport"] }
const origin = "https://example.org"
const urls = Array.from({ length: count }, (_, i) => `${origin}/article/${i}?lang=en`)
const insets = Array.from({ length: count }, (_, seq) => ({
  type: "insets", epoch: "doc", version: 2, seq, top: 0, right: 0, bottom: seq % 400, left: 0,
}))
const mixed = insets.map((msg, seq) => seq % 2 === 0 ? msg : {
  type: "action", epoch: "doc", version: 2, seq, revision: seq, id: tabs[seq % tabs.length],
})
const bursts = []
for (let i = 0; i < count; i += 100) bursts.push(insets.slice(i, i + 100))

// Seeded fixtures for v2 / lifecycle workloads
const viewports = Array.from({ length: count }, (_, seq) => ({
  type: "viewport", epoch: "doc", version: 2, seq,
  width: 393, height: 852, top: 59, right: 0, bottom: 34, left: 0, keyboard: seq % 350,
}))
const viewportBursts = []
for (let i = 0; i < count; i += 100) viewportBursts.push(viewports.slice(i, i + 100))

const warmCount = 50_000
const warmSnippets = [
  "Ridge trail check: clear sky, spare battery packed.",
  "Creek gauge 1.4m — café stop & \"quoted\" note\\line\nnext",
  "Unicode sample: 🏔️🌲日本語テスト café naïve résumé",
  "Short note",
  "Longer field report: ".repeat(12) + "end",
]
const warmTabs = ["home", "guide", "notes", "tasks", "settings"]
const warmInputs = Array.from({ length: warmCount }, (_, i) => [
  warmTabs[Math.floor(rng() * warmTabs.length)],
  { draft: `${warmSnippets[Math.floor(rng() * warmSnippets.length)]} #${i}`, scrollY: Math.floor(rng() * 1200) },
])

const destinations = [
  { id: "home", path: "/" },
  { id: "guide", path: "/guide" },
  { id: "notes", path: "/notes" },
  { id: "tasks", path: "/tasks" },
  { id: "settings", path: "/settings" },
]
const deepLinkCount = 10_000
const deepLinkPaths = ["/", "/guide", "/guide/back", "/guides", "/notes/42?k=v#top", "/tasks/open", "/settings"]
const deepLinkUrls = Array.from({ length: deepLinkCount }, () => `${origin}${deepLinkPaths[Math.floor(rng() * deepLinkPaths.length)]}`)

const transitionCount = 5_000
const transitionPlan = Array.from({ length: transitionCount }, () => ({
  tab: warmTabs[Math.floor(rng() * warmTabs.length)],
  pageMs: 2 + Math.floor(rng() * 18),
  nativeMs: 1 + Math.floor(rng() * 6),
}))

function originChecks(api) {
  let accepted = 0
  for (const url of urls) if (api.isValidOrigin(url, origin)) accepted++
  return accepted
}
function reader(api) {
  return api.createNavigationEventReader("doc", api.createTabGuard(tabs), options)
}
function dispatch(api) {
  const read = reader(api)
  let sum = 0
  for (const value of mixed) {
    const event = read(value)
    sum += event.type === "insets" ? event.bottom : event.revision
  }
  return sum
}
function coalesce(api) {
  const read = reader(api)
  let sum = 0
  // Equivalent last-valid-inset consumer; both implementations validate every input.
  for (const burst of bursts) {
    let last
    if (api.readNavigationBatch) {
      const output = api.readNavigationBatch(burst, read, { coalesceInsets: true })
      if (output.length !== 1) throw Error("Unexpected output count")
      last = output[0]
    } else {
      for (const message of burst) last = read(message) ?? last
    }
    sum += last.bottom
  }
  return sum
}
function warmStoreSet(api) {
  const store = api.createWarmTabStateStore({ maxTabs: 5, maxEntryBytes: 65536 })
  let accepted = 0
  for (const [tab, state] of warmInputs) if (store.set(tab, state)) accepted++
  return accepted
}
function coalesceViewport(api) {
  const read = api.createNavigationEventReader("doc", api.createTabGuard(tabs), viewportOptions)
  let sum = 0
  const expectsCoalesced = api === upgraded && Boolean(api.STRUCTURED_CAPABILITY?.chrome)
  for (const burst of viewportBursts) {
    const output = api.readNavigationBatch(burst, read, { coalesceViewport: true })
    if (expectsCoalesced && output.length !== 1) throw Error(`Expected 1 coalesced viewport, got ${output.length}`)
    sum += output[output.length - 1].keyboard
  }
  return sum
}
function deepLinkResolve(api) {
  let matched = 0
  for (const url of deepLinkUrls) {
    const hit = api.resolveDeepLink(url, origin, destinations)
    if (hit) matched += hit.destinationId.length
  }
  return matched
}

let peakRss = process.memoryUsage.rss()
let peakHeap = process.memoryUsage().heapUsed
function sampleMemory() {
  const mem = process.memoryUsage()
  if (mem.rss > peakRss) peakRss = mem.rss
  if (mem.heapUsed > peakHeap) peakHeap = mem.heapUsed
}

function percentile(values, p) {
  const sorted = [...values].sort((a, b) => a - b)
  const idx = Math.min(sorted.length - 1, Math.ceil((p / 100) * sorted.length) - 1)
  return sorted[Math.max(0, idx)]
}

function measure(fn, api) {
  const start = performance.now()
  const checksum = fn(api)
  const elapsed = performance.now() - start
  sampleMemory()
  return [elapsed, checksum]
}

function runPair(name, fn, items) {
  const old = []
  const next = []
  for (let i = -warmup; i < samples; i++) {
    const first = i % 2 ? baseline.api : upgraded
    const a = measure(fn, first)
    const b = measure(fn, first === upgraded ? baseline.api : upgraded)
    assert.equal(a[1], b[1], `Checksum mismatch in ${name}: ${a[1]} !== ${b[1]}`)
    if (i >= 0) {
      old.push(first === baseline.api ? a[0] : b[0])
      next.push(first === upgraded ? a[0] : b[0])
    }
  }
  const bMed = percentile(old, 50)
  const bP95 = percentile(old, 95)
  const cMed = percentile(next, 50)
  const cP95 = percentile(next, 95)
  const rate = Math.round((items * 1000) / cMed).toLocaleString("en-US")
  console.log(
    `${name.padEnd(18)} n=${String(items).padStart(7)} | ` +
    `med ${bMed.toFixed(3)} -> ${cMed.toFixed(3)} ms (${(bMed / cMed).toFixed(2)}x) | ` +
    `p95 ${bP95.toFixed(3)} -> ${cP95.toFixed(3)} ms | ${rate} inputs/s`
  )
}

function runCandidateOnly(name, fn, items) {
  const times = []
  for (let i = -warmup; i < samples; i++) {
    const [elapsed] = measure(fn, upgraded)
    if (i >= 0) times.push(elapsed)
  }
  const med = percentile(times, 50)
  const p95 = percentile(times, 95)
  const rate = Math.round((items * 1000) / med).toLocaleString("en-US")
  console.log(
    `${name.padEnd(18)} n=${String(items).padStart(7)} | ` +
    `med ${med.toFixed(3)} ms | p95 ${p95.toFixed(3)} ms | ${rate} inputs/s (candidate-only)`
  )
}

console.log(`Node ${process.version} | seed=${seed} | warmup=${warmup} | samples=${samples} | baseline=${baseline.label}`)
console.log(
  `Artifacts: dist/index.js ${baseline.jsBytes} -> ${candidateJsBytes} B` +
  (baseline.dtsBytes !== null && candidateDtsBytes !== null
    ? `, dist/index.d.ts ${baseline.dtsBytes} -> ${candidateDtsBytes} B`
    : candidateDtsBytes !== null ? `, dist/index.d.ts ${candidateDtsBytes} B` : "")
)
console.log("--- Paired alternating runs (baseline vs candidate) ---")
runPair("originChecks", originChecks, count)
runPair("dispatch", dispatch, count)
runPair("coalesce", coalesce, count)

if (baseline.api.createWarmTabStateStore && upgraded.createWarmTabStateStore) {
  runPair("warmStoreSet", warmStoreSet, warmCount)
} else if (upgraded.createWarmTabStateStore) {
  runCandidateOnly("warmStoreSet", warmStoreSet, warmCount)
}

if (upgraded.STRUCTURED_CAPABILITY?.viewport) {
  if (baseline.api.STRUCTURED_CAPABILITY?.viewport) {
    runPair("coalesceViewport", coalesceViewport, count)
  } else {
    runCandidateOnly("coalesceViewport", coalesceViewport, count)
  }
}

if (upgraded.resolveDeepLink) {
  if (baseline.api.resolveDeepLink) {
    runPair("deepLinkResolve", deepLinkResolve, deepLinkCount)
  } else {
    runCandidateOnly("deepLinkResolve", deepLinkResolve, deepLinkCount)
  }
}

if (upgraded.createLifecycleTestHarness) {
  console.log("--- Lifecycle transition timing split (virtual clock + Node wall clock) ---")
  const wallTimes = []
  let lastPageVirtual = 0
  let lastNativeVirtual = 0
  let lastCommitted = 0
  for (let i = -warmup; i < samples; i++) {
    const start = performance.now()
    const h = upgraded.createLifecycleTestHarness({
      origin,
      mode: "shared",
      destinations,
      peer: "v2",
      capabilities: ["navigation", "chrome", "viewport", "lifecycle"],
    })
    let committed = 0
    for (const step of transitionPlan) {
      const tr = h.controller.beginTransition(step.tab)
      if (!tr) continue
      h.clock.advance(step.pageMs)
      assert.equal(h.controller.markReady(tr.transitionId, tr.epoch), true)
      h.clock.advance(step.nativeMs)
      assert.equal(h.controller.commitTransition(tr.transitionId, tr.epoch), true)
      committed++
    }
    const metrics = h.controller.getMetrics()
    h.controller.dispose()
    const elapsed = performance.now() - start
    sampleMemory()
    assert.equal(metrics.duplicateCommits, 0)
    assert.equal(metrics.staleEpochAccepts, 0)
    if (i >= 0) {
      wallTimes.push(elapsed)
      lastPageVirtual = metrics.pageContentMs
      lastNativeVirtual = metrics.nativeTransitionMs
      lastCommitted = committed
    }
  }
  const med = percentile(wallTimes, 50)
  const p95 = percentile(wallTimes, 95)
  console.log(
    `lifecycleTrans     n=${String(lastCommitted).padStart(7)} | ` +
    `wall med ${med.toFixed(3)} ms | p95 ${p95.toFixed(3)} ms | ` +
    `${Math.round((lastCommitted * 1000) / med).toLocaleString("en-US")} transitions/s`
  )
  console.log(
    `  virtual split (cumulative): pageContent(begin->ready)=${lastPageVirtual} ms ` +
    `(${(lastPageVirtual / lastCommitted).toFixed(2)} ms/tx), ` +
    `nativeTransition(ready->commit)=${lastNativeVirtual} ms ` +
    `(${(lastNativeVirtual / lastCommitted).toFixed(2)} ms/tx)`
  )
}

const mem = process.memoryUsage()
console.log(
  `Memory: peakRSS=${Math.round(peakRss / 1024)} KiB, ` +
  `finalRSS=${Math.round(mem.rss / 1024)} KiB, ` +
  `peakHeap=${Math.round(peakHeap / 1024)} KiB, ` +
  `finalHeap=${Math.round(mem.heapUsed / 1024)} KiB (includes fixtures & both modules)`
)
console.log("Note: Node timings and RSS do not measure iOS WKWebView latency or on-device memory.")
