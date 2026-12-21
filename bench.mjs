// Node 24. Pass the previous built module's path, or use the pinned git baseline.
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { pathToFileURL } from "node:url"
import * as upgraded from "./dist/index.js"

const revision = "bb5aa80601fd36b09145cce7d9b02db56d05d87a"
const baseline = await import(process.argv[2] ? pathToFileURL(process.argv[2]).href
  : `data:text/javascript;base64,${execFileSync("git", ["show", `${revision}:dist/index.js`]).toString("base64")}`)
const count = 100_000
const tabs = Array.from({ length: 100 }, (_, i) => `tab-${i}`)
const options = { version: 2, requireSeq: true, snapshotCapabilities: true, capabilities: ["navigation", "action", "insets"] }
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
function measure(fn, api) {
  const start = performance.now()
  const checksum = fn(api)
  return [performance.now() - start, checksum]
}
console.log(`${process.version}, ${count.toLocaleString("en-US")} inputs per run; median of 11 alternating pairs`)
for (const fn of [originChecks, dispatch, coalesce]) {
  const old = [], next = []
  for (let i = -4; i < 11; i++) {
    const first = i % 2 ? baseline : upgraded
    const a = measure(fn, first)
    const b = measure(fn, first === upgraded ? baseline : upgraded)
    assert.equal(a[1], b[1])
    if (i >= 0) {
      old.push(first === baseline ? a[0] : b[0])
      next.push(first === upgraded ? a[0] : b[0])
    }
  }
  const median = values => values.sort((a, b) => a - b)[5]
  const before = median(old), after = median(next)
  console.log(`${fn.name}: ${before.toFixed(3)} → ${after.toFixed(3)} ms (${(before / after).toFixed(2)}×), ${Math.round(count * 1000 / after)} inputs/s`)
}
console.log(`Final process RSS including fixtures and both versions: ${Math.round(process.memoryUsage.rss() / 1024)} KiB`)
