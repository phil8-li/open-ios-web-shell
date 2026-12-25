// Generates fixtures/model-events.json by executing 200 seeded event sequences (seed 20261223)
// against the Swift ShellCoordinator in Sources/WebShell/.
// Usage:
//   node fixtures/generate-model-events.mjs
//   node fixtures/generate-model-events.mjs --out fixtures/model-events.json
import { execFileSync } from "node:child_process"
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { parseArgs } from "node:util"

const HERE = dirname(fileURLToPath(import.meta.url))
const REPO = resolve(HERE, "..")

const { values } = parseArgs({
  options: {
    out: { type: "string", default: join(HERE, "model-events.json") },
  },
})

const SEED = 20261223
const ORIGIN = "https://example.org"
const DESTINATIONS = [
  { id: "home", path: "/" },
  { id: "guide", path: "/guide" },
  { id: "notes", path: "/notes" },
  { id: "tasks", path: "/tasks" },
  { id: "settings", path: "/settings" },
]

function makeRng(seed) {
  let s = seed | 0
  return (n) => {
    s = (s + 0x6d2b79f5) | 0
    let t = Math.imul(s ^ (s >>> 15), 1 | s)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) % n
  }
}

function buildCases() {
  const rnd = makeRng(SEED)
  const pick = (arr) => arr[rnd(arr.length)]
  const cases = []

  for (let id = 0; id < 200; id++) {
    const mode = id % 2 === 0 ? "per-tab" : "shared"
    const events = []
    let refs = 0
    let activeTerminated = false
    let lifecycleState = "active"
    const everCommitted = new Set(["home"])
    const terminatedTabs = new Set()
    const total = 10 + rnd(18)

    for (let k = 0; k < total; k++) {
      const tab = pick(DESTINATIONS)
      const op = rnd(13)
      if (op < 3) {
        const suffix = pick(["", "/p1", "/p2", "/p3"])
        const base = tab.path === "/" ? "" : tab.path
        const url = ORIGIN + (base + suffix || "/")
        events.push({ type: "begin", tab: tab.id, url })
        const ref = refs++
        if (rnd(3) !== 0) {
          events.push({ type: "ready", ref })
          if (rnd(4) === 0) {
            events.push({ type: "cancel", ref })
          } else if (rnd(3) !== 0) {
            events.push({ type: "commit", ref })
            everCommitted.add(tab.id)
            terminatedTabs.delete(tab.id)
            activeTerminated = false
          }
        }
      } else if (op === 3 && refs > 0) {
        events.push({ type: "ready", ref: rnd(refs) })
      } else if (op === 4 && refs > 0) {
        events.push({ type: "commit", ref: rnd(refs) })
      } else if (op === 5 && refs > 0) {
        events.push({ type: "cancel", ref: rnd(refs) })
      } else if (op === 6) {
        lifecycleState = pick(["active", "inactive", "background"])
        events.push({ type: "lifecycle", state: lifecycleState })
      } else if (op === 7) {
        events.push({ type: "terminate" })
        activeTerminated = true
      } else if (op === 8) {
        events.push({ type: "recover" })
        const ref = refs++
        if (rnd(2) === 0) {
          events.push({ type: "ready", ref })
          if (rnd(2) === 0) {
            events.push({ type: "commit", ref })
            if (lifecycleState !== "background") activeTerminated = false
          }
        }
      } else if (op === 9) {
        events.push({ type: "focus" })
      } else if (op === 10) {
        events.push({ type: "saveDraft", tab: tab.id, text: `d-${id}-${k}` })
      } else if (op === 11) {
        events.push({ type: "clearDraft", tab: tab.id })
      } else if (op === 12 && mode === "per-tab" && terminatedTabs.size === 0 && !activeTerminated) {
        // Only evict when tabs have committed documents (avoids listed Swift/TS provisional-liveness difference).
        if (everCommitted.size > 1 && refs === 0) {
          events.push({ type: "evict", keeping: 1 + rnd(3) })
        }
      }
    }

    cases.push({ id, mode, events })
  }

  return cases
}

const SWIFT_DRIVER = String.raw`import Foundation
import WebShell

struct EventRecord: Decodable {
  let type: String
  let tab: String?
  let url: String?
  let ref: Int?
  let state: String?
  let text: String?
  let keeping: Int?
}

struct CaseInput: Decodable {
  let id: Int
  let mode: String
  let events: [EventRecord]
}

struct ExpectedOutput: Encodable {
  let tab: String
  let epochOrder: [String]
  let commitResults: [Bool]
  let recoveryReason: String
  let recoveryReasons: [String: String]
  let recoveryUrls: [String: String]
}

let args = CommandLine.arguments
let inputPath = args[1]
let outputPath = args[2]

let ids = ["home", "guide", "notes", "tasks", "settings"]
let config = try ShellConfig(
  origin: "https://example.org",
  destinations: ids.map { Destination(id: $0, title: $0, path: $0 == "home" ? "/" : "/\($0)") }
)
let reasonMap: [String: String] = [
  "active": "active",
  "processTerminated": "process-terminated",
  "cleanViewEvicted": "clean-view-evicted",
  "unsavedWebContentLost": "unsaved-webcontent-lost",
  "draftCapacityRejected": "draft-capacity-rejected",
  "draftCapacityEvicted": "draft-capacity-evicted",
  "loadFailed": "load-failed",
  "shellTornDown": "shell-disposed",
]

func normalizeURL(_ url: URL?) -> String {
  guard let url else { return "null" }
  return url.path.isEmpty ? url.absoluteString + "/" : url.absoluteString
}

let inputs = try JSONDecoder().decode([CaseInput].self, from: Data(contentsOf: URL(fileURLWithPath: inputPath)))
var outputs: [ExpectedOutput] = []

for item in inputs {
  var c = ShellCoordinator(config: config, mode: item.mode == "shared" ? .sharedWebView : .perTab)
  let initial = c.begin(destinationID: "home", url: URL(string: "https://example.org/")!, kind: .initial, epoch: "e0")!
  _ = c.markReady(transitionID: initial.id, epoch: initial.epoch)
  _ = c.commit(transitionID: initial.id, epoch: initial.epoch)

  var handles: [ShellTransition?] = []
  var commitResults: [Bool] = []
  var epochOrder: [String] = []
  var epochRank: [String: Int] = [:]
  var nextRank = 0
  var n = 0

  func recordEpoch(_ ep: String) {
    guard !ep.isEmpty else { return }
    if epochRank[ep] == nil {
      nextRank += 1
      epochRank[ep] = nextRank
    }
    let tag = "E\(epochRank[ep]!)"
    if epochOrder.last != tag { epochOrder.append(tag) }
  }
  recordEpoch(c.session(for: c.activeDestinationID)?.epoch ?? "")

  for ev in item.events {
    n += 1
    let t = ev.ref.flatMap { $0 < handles.count ? handles[$0] : nil }
    switch ev.type {
    case "begin":
      handles.append(c.begin(destinationID: ev.tab!, url: URL(string: ev.url!)!, kind: .tabSwitch, epoch: "e\(n)"))
    case "recover":
      handles.append(c.beginRecovery(for: c.activeDestinationID, epoch: "e\(n)"))
    case "ready":
      if let t { _ = c.markReady(transitionID: t.id, epoch: t.epoch) }
    case "commit":
      let ok = t.map { c.commit(transitionID: $0.id, epoch: $0.epoch) == .applied } ?? false
      commitResults.append(ok)
      recordEpoch(c.session(for: c.activeDestinationID)?.epoch ?? "")
    case "cancel":
      if let t { _ = c.cancel(transitionID: t.id, epoch: t.epoch) }
    case "lifecycle":
      let st: ShellLifecycleState = ev.state == "active" ? .active : ev.state == "inactive" ? .inactive : .background
      _ = c.setLifecycle(st)
    case "terminate":
      c.handleWebContentProcessTerminated(for: c.activeDestinationID)
    case "focus":
      c.setEditing(true, for: c.activeDestinationID)
    case "saveDraft":
      _ = c.saveDraft(ev.text!, for: ev.tab!)
    case "clearDraft":
      c.clearDraft(for: ev.tab!)
    case "evict":
      _ = c.evictCleanInactive(keeping: ev.keeping!)
    default:
      break
    }
  }

  let active = c.activeDestinationID
  var reasons: [String: String] = [:]
  var urls: [String: String] = [:]
  for id in ids {
    let st = c.recoveryState(for: id)
    reasons[id] = reasonMap[st.reason.rawValue] ?? st.reason.rawValue
    urls[id] = normalizeURL(st.recoveryURL)
  }
  outputs.append(ExpectedOutput(
    tab: active,
    epochOrder: epochOrder,
    commitResults: commitResults,
    recoveryReason: reasons[active] ?? "active",
    recoveryReasons: reasons,
    recoveryUrls: urls
  ))
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
try encoder.encode(outputs).write(to: URL(fileURLWithPath: outputPath))
`

const tmp = mkdtempSync(join(tmpdir(), "webshell-model-events-"))
try {
  const sourcesDir = join(REPO, "Sources", "WebShell")
  const swiftFiles = readdirSync(sourcesDir)
    .filter((f) => f.endsWith(".swift"))
    .sort()
    .map((f) => join(sourcesDir, f))

  execFileSync("swiftc", [
    "-emit-library",
    "-emit-module",
    "-swift-version", "6",
    "-module-name", "WebShell",
    "-emit-module-path", join(tmp, "WebShell.swiftmodule"),
    "-o", join(tmp, "libWebShell.dylib"),
    ...swiftFiles,
  ], { stdio: "inherit" })

  const cases = buildCases()
  const inputPath = join(tmp, "cases.json")
  const outputPath = join(tmp, "expected.json")
  const driverPath = join(tmp, "driver.swift")
  writeFileSync(inputPath, JSON.stringify(cases))
  writeFileSync(driverPath, SWIFT_DRIVER)

  execFileSync("swift", [
    "-swift-version", "6",
    "-I", tmp,
    "-L", tmp,
    "-lWebShell",
    driverPath,
    inputPath,
    outputPath,
  ], { stdio: "inherit" })

  const expected = JSON.parse(readFileSync(outputPath, "utf8"))
  const fixture = {
    seed: SEED,
    origin: ORIGIN,
    destinations: DESTINATIONS,
    notes: "200 seeded event sequences generated from Swift ShellCoordinator via fixtures/generate-model-events.mjs and replayed by both Swift ModelEventsTests and Node test.mjs.",
    cases: cases.map((c, i) => ({ ...c, expected: expected[i] })),
  }

  // One case on each line, so a diff names the cases that changed.
  const { cases: rows, ...head } = fixture
  const lines = rows.map((row) => "  " + JSON.stringify(row)).join(",\n")
  writeFileSync(resolve(values.out), `${JSON.stringify(head, null, 2).slice(0, -2)},\n  "cases": [\n${lines}\n  ]\n}\n`)
  console.log(`Wrote ${fixture.cases.length} cases to ${resolve(values.out)}`)
} finally {
  rmSync(tmp, { recursive: true, force: true })
}
