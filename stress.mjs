// Node 24+. Standalone deterministic stress & 5-batch memory/observer benchmark.
// Intentionally excluded from short CI `npm test`; invoke via `npm run stress`.
// Usage:
//   node stress.mjs                                     # 100 seeds with 200 steps in each walk, then the fixed runs
//   node stress.mjs --seed 20261230 --seeds 1           # one seed again
//   node stress.mjs --seeds 1000 --steps 500
//   node stress.mjs --module /path/to/dist/index.js --seed 20261222 --batches 5
//   node stress.mjs --self-test
//   node stress.mjs --minutes 10
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { pathToFileURL } from "node:url"
import { parseArgs } from "node:util"
import { runSeeds } from "./stress-seeds.mjs"

const { values } = parseArgs({
  options: {
    module: { type: "string" },
    seed: { type: "string", default: "20261222" },
    seeds: { type: "string", default: "100" },
    steps: { type: "string", default: "200" },
    client: { type: "string" },
    batches: { type: "string", default: "5" },
    minutes: { type: "string" },
    "self-test": { type: "boolean", default: false },
    json: { type: "boolean", default: false },
  },
})

const modulePath = resolve(values.module ?? process.env.WEBSHELL_MODULE ?? "./dist/index.js")
const seed = (Number.parseInt(values.seed, 10) || 20261222) >>> 0
for (const name of ["seeds", "steps"]) {
  if (!/^[1-9]\d{0,8}$/.test(values[name])) { console.error(`--${name} needs a whole number from 1`); process.exit(2) }
}
const seedCount = Number(values.seeds)
const stepCount = Number(values.steps)
const clientPath = resolve(values.client ?? join(dirname(modulePath), "client.js"))
const placePath = resolve(import.meta.dirname, "examples/adaptive-app/web/place.js")
const batchCount = Math.max(2, Number.parseInt(values.batches, 10) || 5)
const soakMinutes = values.minutes !== undefined ? Number.parseFloat(values.minutes) : null

function mulberry32(initial) {
  let a = initial >>> 0
  return () => {
    a = (a + 0x6d2b79f5) >>> 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

const ORIGIN = "https://example.org"
const DESTINATIONS = [
  { id: "home", path: "/" },
  { id: "guide", path: "/guide" },
  { id: "notes", path: "/notes" },
  { id: "tasks", path: "/tasks" },
  { id: "settings", path: "/settings" },
]
const CAPS = ["navigation", "menu", "action", "chrome", "viewport", "lifecycle", "insets", "haptics", "sheet"]

/**
 * Independent ledger outside the lifecycle model. Records every saved draft and every forged
 * stale-epoch message sent so `lostDrafts` and `staleEpochAccepts` are measured from observed
 * state rather than trusted from the model's own counters.
 */
function createExternalLedger() {
  const savedDrafts = new Map()
  let lostDraftChecks = 0
  let forgedAccepted = 0
  let forgedStateChanges = 0

  return {
    recordDraft(tab, text) {
      savedDrafts.set(tab, text)
    },
    checkDraft(controller, tab) {
      if (!savedDrafts.has(tab)) return true
      const actual = controller.getDraft(tab)?.draft
      if (actual !== savedDrafts.get(tab)) {
        lostDraftChecks++
        return false
      }
      return true
    },
    auditAllDrafts(controller) {
      let missingNow = 0
      for (const [tab, expected] of savedDrafts) {
        if (controller.getDraft(tab)?.draft !== expected) missingNow++
      }
      lostDraftChecks += missingNow
      return missingNow
    },
    sendForged(harness, message) {
      const c = harness.controller
      const before = c.getState()
      const beforeChrome = c.shouldHideWebControls()
      const accepted = harness.send(message)
      const after = c.getState()
      const afterChrome = c.shouldHideWebControls()
      const mutated =
        after.activeTab !== before.activeTab ||
        after.epoch !== before.epoch ||
        after.url !== before.url ||
        afterChrome !== beforeChrome
      if (accepted) forgedAccepted++
      if (mutated) forgedStateChanges++
      return accepted
    },
    get lostDrafts() {
      return lostDraftChecks
    },
    get staleEpochAccepts() {
      return Math.max(forgedAccepted, forgedStateChanges)
    },
  }
}

function runUserJourney(api, mode, rng) {
  const wallStart = performance.now()
  const h = api.createLifecycleTestHarness({
    origin: ORIGIN,
    mode,
    destinations: DESTINATIONS,
    peer: "v2",
    capabilities: CAPS,
  })
  const c = h.controller
  const ledger = createExternalLedger()
  let notifications = 0
  const unsub1 = c.subscribe(() => { notifications++ })
  const unsub2 = c.subscribe(() => {})
  assert.equal(c.getActiveObserverCount(), 2)

  // Confirm chrome takeover only after explicit native v2 chrome message.
  assert.equal(c.shouldHideWebControls(), false)
  assert.equal(h.send({ type: "chrome", status: "confirmed" }), true)
  assert.equal(c.shouldHideWebControls(), true)

  // Non-main-frame message must be rejected fail-closed.
  h.setMainFrame(false)
  assert.equal(h.send({ type: "chrome", status: "released" }), false)
  h.setMainFrame(true)
  assert.equal(c.shouldHideWebControls(), true)

  const staleEpochsSeen = []
  let switches = 0
  let backGesturesCancelled = 0

  // 5 destinations x 200 switches = 1,000 switches
  for (let round = 0; round < 200; round++) {
    for (let d = 0; d < DESTINATIONS.length; d++) {
      const dest = DESTINATIONS[d]
      const otherTab = DESTINATIONS[(d + 1) % DESTINATIONS.length].id
      const prevEpoch = c.getState().epoch
      staleEpochsSeen.push(prevEpoch)
      if (staleEpochsSeen.length > 8) staleEpochsSeen.shift()

      const tr = c.beginTransition(dest.id)
      assert(tr, `${mode}: beginTransition(${dest.id}) returned null at round ${round}`)
      // Provisional begin must not corrupt committed epoch.
      assert.equal(c.getState().epoch, prevEpoch)

      h.clock.advance(2 + Math.floor(rng() * 12)) // page content ms
      assert.equal(c.markReady(tr.transitionId, tr.epoch), true)
      h.clock.advance(1 + Math.floor(rng() * 4)) // native transition ms
      assert.equal(c.commitTransition(tr.transitionId, tr.epoch), true)
      // Duplicate commit must be rejected.
      assert.equal(c.commitTransition(tr.transitionId, tr.epoch), false)
      switches++

      assert.equal(h.connect(), true)

      // Verify existing committed draft before overwriting it through the external ledger.
      assert.equal(
        ledger.checkDraft(c, dest.id),
        true,
        `${mode}: draft lost before overwrite for ${dest.id} at round ${round}`,
      )
      // Edit draft and record it in the external ledger.
      const draftText = `${mode}-draft-${dest.id}-r${round}`
      assert.equal(c.saveDraft(dest.id, draftText, { scrollY: round * 10 + d }), true)
      ledger.recordDraft(dest.id, draftText)

      // Rotate viewport & update keyboard inset periodically.
      if (switches % 10 === 0) {
        const landscape = (switches / 10) % 2 === 1
        assert.equal(
          c.setViewport(
            landscape
              ? { width: 852, height: 393, top: 0, right: 59, bottom: 21, left: 59, keyboard: 162 }
              : { width: 393, height: 852, top: 59, right: 0, bottom: 34, left: 0, keyboard: 0 },
          ),
          true,
        )
      }

      // Exercise cancelled back gesture & focus preservation periodically (never silently skip).
      if (switches % 15 === 0) {
        if (c.getState().backDepth === 0) {
          assert.equal(
            c.routeDeepLink(`${ORIGIN}${dest.path === "/" ? "" : dest.path}/detail-${round}`),
            true,
            `${mode}: setup deep link failed for back gesture at switch ${switches}`,
          )
          assert.equal(h.connect(), true)
        }
        assert(c.getState().backDepth > 0, `${mode}: expected backDepth > 0 at switch ${switches}`)
        h.focus("draft-editor", 2, 7)
        const beforeEpoch = c.getState().epoch
        const back = c.beginBackGesture()
        assert(back, `${mode}: scheduled beginBackGesture() returned null at switch ${switches}`)
        // Concurrent second back gesture must be rejected (<= 1 step).
        assert.equal(c.beginBackGesture(), null)
        h.clock.advance(3)
        assert.equal(c.cancelBackGesture(back.transitionId, back.epoch), true)
        assert.equal(c.getState().epoch, beforeEpoch)
        assert.equal(c.getState().focus, "draft-editor")
        assert.deepEqual(c.getState().selection, [2, 7])
        backGesturesCancelled++
      }

      // Inject forged stale-epoch message targeting another tab; ledger verifies no acceptance or mutation.
      if (staleEpochsSeen.length > 0) {
        const oldEpoch = staleEpochsSeen[0]
        if (oldEpoch !== c.getState().epoch) {
          assert.equal(
            ledger.sendForged(h, { type: "navigate", tab: otherTab, epoch: oldEpoch }),
            false,
            `${mode}: forged stale-epoch message accepted at switch ${switches}`,
          )
        }
      }

      // Background, terminate WebContent, and recover periodically.
      if (switches % 50 === 0) {
        assert.equal(h.send({ type: "chrome", status: "confirmed" }), true)
        assert.equal(c.shouldHideWebControls(), true)
        assert.equal(c.setAppLifecycle("background"), true)
        h.terminate()
        assert.equal(c.shouldHideWebControls(), false)
        assert.equal(c.getState().terminated, true)
        assert.equal(c.setAppLifecycle("active"), true)
        assert.equal(h.recover(), true)
        assert.equal(c.getState().terminated, false)
        // Chrome takeover remains false until native re-confirms on the new epoch.
        assert.equal(c.shouldHideWebControls(), false)
        assert.equal(
          ledger.auditAllDrafts(c),
          0,
          `${mode}: draft lost after recovery at switch ${switches}`,
        )
      }
    }
  }

  // 100 background round-trips verifying hidden/background action gating without seq consumption.
  let backgroundRoundTrips = 0
  for (let bg = 0; bg < 100; bg++) {
    assert.equal(c.setAppLifecycle("inactive"), true)
    assert.equal(c.setAppLifecycle("background"), true)
    assert.equal(h.send({ type: "action", revision: bg, id: `bg-blocked-${bg}` }), false)
    assert.equal(c.setAppLifecycle("inactive"), true)
    assert.equal(c.setAppLifecycle("active"), true)
    backgroundRoundTrips++
  }

  // Verify warm per-tab switches preserve committed epochs without reloading.
  let warmSwitchesPreserved = 0
  if (mode === "per-tab") {
    const epochMap = new Map()
    for (const dest of DESTINATIONS) {
      assert.equal(c.switchTab(dest.id), true)
      epochMap.set(dest.id, c.getState().epoch)
    }
    for (let i = 0; i < 25; i++) {
      const dest = DESTINATIONS[i % DESTINATIONS.length]
      assert.equal(c.switchTab(dest.id), true)
      assert.equal(c.getState().epoch, epochMap.get(dest.id))
      warmSwitchesPreserved++
    }
  }

  // Compute final lostDrafts and staleEpochAccepts from the external ledger and model metrics.
  ledger.auditAllDrafts(c)
  const metrics = c.getMetrics()
  const lostDrafts = ledger.lostDrafts
  const staleEpochAccepts = Math.max(metrics.staleEpochAccepts, ledger.staleEpochAccepts)

  assert.equal(switches, 1000)
  assert.equal(backgroundRoundTrips, 100)
  assert.equal(backGesturesCancelled, Math.floor(1000 / 15))
  assert.equal(lostDrafts, 0)
  assert.equal(metrics.duplicateCommits, 0)
  assert.equal(staleEpochAccepts, 0)
  assert(metrics.rejectedNonMainFrame >= 1)
  assert(notifications > 0)

  unsub1()
  unsub2()
  assert.equal(c.getActiveObserverCount(), 0)
  c.dispose()
  assert.equal(c.getActiveObserverCount(), 0)
  assert.equal(c.getActiveViewCount(), 0)

  return {
    mode,
    switches,
    backgroundRoundTrips,
    warmSwitchesPreserved,
    backGesturesCancelled,
    wallMs: performance.now() - wallStart,
    pageContentMs: metrics.pageContentMs,
    nativeTransitionMs: metrics.nativeTransitionMs,
    duplicateCommits: metrics.duplicateCommits,
    staleEpochAccepts,
    rejectedNonMainFrame: metrics.rejectedNonMainFrame,
    lostDrafts,
    transitionsProcessed: metrics.transitionsProcessed,
  }
}

function runDeterministicReplays(api, rng) {
  const wallStart = performance.now()
  const replayRuns = 1_000
  let totalEvents = 0
  let totalDuplicateCommits = 0
  let totalStaleEpochAccepts = 0
  let totalPageMs = 0
  let totalNativeMs = 0
  const tabIds = DESTINATIONS.map((d) => d.id)

  for (let i = 0; i < replayRuns; i++) {
    const mode = i % 2 === 0 ? "shared" : "per-tab"
    const events = []
    let expectedTab = "home"
    for (let step = 0; step < 5; step++) {
      const tab = tabIds[Math.floor(rng() * tabIds.length)]
      events.push({ type: "begin", tab })
      events.push({ type: "advance", ms: 1 + Math.floor(rng() * 10) })
      events.push({ type: "ready" })
      events.push({ type: "advance", ms: 1 + Math.floor(rng() * 4) })
      if ((i + step) % 4 === 0) {
        events.push({ type: "cancel" })
      } else {
        events.push({ type: "commit" })
        events.push({ type: "connect" })
        expectedTab = tab
      }
      events.push({ type: "draft", tab, draft: `replay-${i}-${step}` })
    }
    // Inject forged stale-epoch message targeting another tab + recovery cycle.
    const forgedTab = expectedTab === "settings" ? "guide" : "settings"
    events.push({ type: "message", message: { type: "navigate", tab: forgedTab, epoch: "stale-epoch" } })
    events.push({ type: "terminate" })
    events.push({ type: "recover" })
    events.push({ type: "advance", ms: 4 })
    events.push({ type: "ready" })
    events.push({ type: "advance", ms: 2 })
    events.push({ type: "commit" })
    events.push({ type: "connect" })
    events.push({ type: "dispose" })

    const config = { origin: ORIGIN, mode, destinations: DESTINATIONS, peer: "v2", capabilities: CAPS }
    const report = api.replayShellEvents(config, events)
    // Verify bit-for-bit determinism on sampled runs.
    if (i < 10) {
      const again = api.replayShellEvents(config, events)
      assert.deepEqual(again, report, `Non-deterministic replay at run ${i}`)
    }
    assert.equal(report.duplicateCommits, 0)
    assert.equal(report.staleEpochAccepts, 0)
    assert(report.rejectedStaleEpoch >= 1, `Expected rejectedStaleEpoch >= 1 at replay ${i}`)
    assert.equal(report.transitionsProcessed, 6, `Expected 6 processed transitions at replay ${i}`)
    assert.equal(report.finalState.activeTab, expectedTab, `Unexpected final tab at replay ${i}`)
    assert.equal(report.activeObserverCount, 0)
    assert.equal(report.activeViewCount, 0)
    assert.equal(report.chromeTakeoverConfirmed, false)

    totalEvents += events.length
    totalDuplicateCommits += report.duplicateCommits
    totalStaleEpochAccepts += report.staleEpochAccepts
    totalPageMs += report.pageContentMs
    totalNativeMs += report.nativeTransitionMs
  }

  return {
    replayRuns,
    totalEvents,
    wallMs: performance.now() - wallStart,
    duplicateCommits: totalDuplicateCommits,
    staleEpochAccepts: totalStaleEpochAccepts,
    pageContentMs: totalPageMs,
    nativeTransitionMs: totalNativeMs,
  }
}

function runRecoveryInterruptions(api, rng) {
  const wallStart = performance.now()
  let recoveries = 0
  let interruptions = 0
  let lostDrafts = 0
  let duplicateCommits = 0
  let staleEpochAccepts = 0

  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({
      origin: ORIGIN,
      mode,
      destinations: DESTINATIONS,
      peer: "v2",
      capabilities: CAPS,
    })
    const c = h.controller
    const ledger = createExternalLedger()
    for (const d of DESTINATIONS) {
      const text = `committed-${mode}-${d.id}`
      assert.equal(c.saveDraft(d.id, text), true)
      ledger.recordDraft(d.id, text)
    }

    for (let i = 0; i < 100; i++) {
      const targetTab = DESTINATIONS[i % DESTINATIONS.length].id
      const otherTab = DESTINATIONS[(i + 1) % DESTINATIONS.length].id
      assert.equal(
        ledger.checkDraft(c, targetTab),
        true,
        `${mode}: draft lost before overwrite at recovery ${i}`,
      )
      const updatedText = `committed-${mode}-${targetTab}-${i}`
      assert.equal(c.saveDraft(targetTab, updatedText), true)
      ledger.recordDraft(targetTab, updatedText)

      const staleEpoch = c.getState().epoch
      h.send({ type: "chrome", status: "confirmed" })
      h.terminate()
      assert.equal(c.shouldHideWebControls(), false)
      assert.equal(c.getState().terminated, true)
      if (typeof c.getRecoveryState === "function") {
        const recState = c.getRecoveryState()
        assert.equal(recState.memoryState, "recoverable-process")
        assert.equal(recState.canRecoverUrl, true)
        assert.equal(recState.hasInMemoryDraft, true)
      }

      const rec = c.beginRecovery()
      assert(rec, `${mode}: beginRecovery failed at ${i}`)
      h.clock.advance(2 + Math.floor(rng() * 5))

      const kind = i % 4
      if (kind === 0) {
        assert.equal(c.switchTab(otherTab), true, `${mode}: switchTab interruption failed at ${i}`)
        assert.equal(
          c.getState().handshake === "connected" || h.connect(),
          true,
          `${mode}: reconnect after switchTab interruption failed at ${i}`,
        )
        assert.equal(c.getState().activeTab, otherTab)
        interruptions++
      } else if (kind === 1) {
        const nextDest = DESTINATIONS[(i + 2) % DESTINATIONS.length]
        const dl = `${ORIGIN}${nextDest.path === "/" ? "" : nextDest.path}/item-${i}`
        assert.equal(c.routeDeepLink(dl), true, `${mode}: routeDeepLink interruption failed at ${i}`)
        assert.equal(h.connect(), true, `${mode}: reconnect after deep-link interruption failed at ${i}`)
        assert.equal(c.getState().activeTab, nextDest.id)
        interruptions++
      } else if (kind === 2) {
        assert.equal(c.setAppLifecycle("background"), true)
        h.terminate()
        assert.equal(c.shouldHideWebControls(), false)
        assert.equal(c.setAppLifecycle("active"), true)
        interruptions++
      } else {
        assert.equal(c.markReady(rec.transitionId, rec.epoch), true)
        h.clock.advance(2)
        assert.equal(c.commitTransition(rec.transitionId, rec.epoch), true)
        assert.equal(c.commitTransition(rec.transitionId, rec.epoch), false)
        assert.equal(h.connect(), true)
      }

      // Late callbacks for superseded/completed recovery must be strictly rejected.
      assert.equal(c.markReady(rec.transitionId, rec.epoch), false)
      assert.equal(c.commitTransition(rec.transitionId, rec.epoch), false)

      // Ensure active recovered state before next iteration if still terminated.
      if (c.getState().terminated) {
        assert.equal(h.recover(), true)
      }
      assert.equal(c.getState().terminated, false)
      assert.equal(c.getState().pending, null)

      // Send a forged message using the pre-crash epoch; ledger ensures no acceptance or hijack.
      const hijackTab = c.getState().activeTab === "home" ? "guide" : "home"
      assert.equal(
        ledger.sendForged(h, { type: "navigate", tab: hijackTab, epoch: staleEpoch }),
        false,
        `${mode}: pre-crash stale epoch accepted at recovery ${i}`,
      )

      // Verify all committed drafts survive every single recovery cycle.
      assert.equal(ledger.auditAllDrafts(c), 0, `${mode}: draft lost after recovery ${i}`)

      recoveries++
    }

    ledger.auditAllDrafts(c)
    const m = c.getMetrics()
    lostDrafts += ledger.lostDrafts
    duplicateCommits += m.duplicateCommits
    staleEpochAccepts += Math.max(m.staleEpochAccepts, ledger.staleEpochAccepts)
    c.dispose()
    assert.equal(c.getActiveObserverCount(), 0)
    assert.equal(c.getActiveViewCount(), 0)
  }

  assert.equal(recoveries, 200)
  assert.equal(duplicateCommits, 0)
  assert.equal(staleEpochAccepts, 0)
  assert.equal(lostDrafts, 0)

  return {
    recoveries,
    interruptions,
    wallMs: performance.now() - wallStart,
    duplicateCommits,
    staleEpochAccepts,
    lostDrafts,
  }
}

function runMemoryBatchForMode(api, mode, batchIndex) {
  const rng = mulberry32(seed + (mode === "shared" ? 1000 : 2000) + batchIndex)
  const h = api.createLifecycleTestHarness({
    origin: ORIGIN,
    mode,
    destinations: DESTINATIONS,
    peer: "v2",
    capabilities: CAPS,
  })
  const c = h.controller
  const unsub = c.subscribe(() => {})
  for (let i = 0; i < 200; i++) {
    const tab = DESTINATIONS[i % DESTINATIONS.length].id
    const tr = c.beginTransition(tab)
    if (!tr) continue
    h.clock.advance(1 + Math.floor(rng() * 5))
    c.markReady(tr.transitionId, tr.epoch)
    h.clock.advance(1)
    if (i % 5 === 0) {
      c.cancelTransition(tr.transitionId, tr.epoch)
    } else {
      c.commitTransition(tr.transitionId, tr.epoch)
      h.connect()
    }
    c.saveDraft(tab, `batch-${batchIndex}-${mode}-item-${i}`)
  }
  const activeObserversMid = c.getActiveObserverCount()
  const activeViewsMid = c.getActiveViewCount()
  unsub()
  c.dispose()
  assert.equal(c.getActiveObserverCount(), 0)
  assert.equal(c.getActiveViewCount(), 0)
  assert.equal(h.clock.pendingCount(), 0)
  return { activeObserversMid, activeViewsMid, activeObserversAfter: 0, activeViewsAfter: 0 }
}

function measureStrategyMemory(api, mode, warmupBatches) {
  for (let w = 0; w < warmupBatches; w++) runMemoryBatchForMode(api, mode, -1 - w)
  if (typeof globalThis.gc === "function") globalThis.gc()
  const batches = []
  let peakRssBytes = 0
  let peakHeapBytes = 0
  for (let b = 0; b < batchCount; b++) {
    const counts = runMemoryBatchForMode(api, mode, b)
    if (typeof globalThis.gc === "function") globalThis.gc()
    const mem = process.memoryUsage()
    if (mem.rss > peakRssBytes) peakRssBytes = mem.rss
    if (mem.heapUsed > peakHeapBytes) peakHeapBytes = mem.heapUsed
    batches.push({
      batch: b + 1,
      rssBytes: mem.rss,
      heapUsedBytes: mem.heapUsed,
      ...counts,
    })
  }
  const first = batches[0]
  const last = batches[batches.length - 1]
  const rssGrowthPct = ((last.rssBytes - first.rssBytes) / first.rssBytes) * 100
  const heapGrowthPct = ((last.heapUsedBytes - first.heapUsedBytes) / first.heapUsedBytes) * 100
  assert(
    rssGrowthPct <= 10,
    `${mode} Batch-${batchCount} RSS growth ${rssGrowthPct.toFixed(2)}% exceeded 10% limit vs batch 1 (${first.rssBytes} -> ${last.rssBytes})`,
  )
  if (typeof globalThis.gc === "function") {
    assert(
      heapGrowthPct <= 10,
      `${mode} Batch-${batchCount} heapUsed growth ${heapGrowthPct.toFixed(2)}% exceeded 10% limit vs batch 1 (${first.heapUsedBytes} -> ${last.heapUsedBytes})`,
    )
  }
  return {
    batches,
    peakRssBytes,
    peakHeapBytes,
    rssGrowthPct: Number(rssGrowthPct.toFixed(2)),
    heapGrowthPct: Number(heapGrowthPct.toFixed(2)),
  }
}

function linearSlopeMBPerMin(points, key) {
  if (points.length < 2) return 0
  const n = points.length
  let sumX = 0
  let sumY = 0
  let sumXX = 0
  let sumXY = 0
  for (const p of points) {
    const x = p.elapsedMs / 60_000
    const y = p[key] / (1024 * 1024)
    sumX += x
    sumY += y
    sumXX += x * x
    sumXY += x * y
  }
  const denom = n * sumXX - sumX * sumX
  if (denom <= 0) return 0
  return (n * sumXY - sumX * sumY) / denom
}

function runSuite(api, runSeed) {
  const rng = mulberry32(runSeed)
  const sharedJourney = runUserJourney(api, "shared", rng)
  const perTabJourney = runUserJourney(api, "per-tab", rng)
  const replays = runDeterministicReplays(api, rng)
  const recoveries = runRecoveryInterruptions(api, rng)

  const warmupBatches = 3
  const sharedMemory = measureStrategyMemory(api, "shared", warmupBatches)
  const perTabMemory = measureStrategyMemory(api, "per-tab", warmupBatches)
  return {
    sharedJourney,
    perTabJourney,
    replays,
    recoveries,
    warmupBatches,
    sharedMemory,
    perTabMemory,
  }
}

/** One fault for each promise: its name, the walk that must see it, and what changes in the built file. */
const FAULTS = [
  ["late-callback: the number of a load is enough", "model", [["slot.pending.transitionId === id && slot.pending.epoch === document", "slot.pending.transitionId === id"]]],
  ["late-callback: any load that is open will do", "model", [["slot.pending.transitionId === id && slot.pending.epoch === document", "true"]]],
  ["late-message: an old epoch is accepted", "model", [["message.epoch !== current", "false"], ["incoming !== epoch) {", "false) {"]]],
  ["late-message: a sequence can come twice", "model", [["parsed.seq <= lastSeq", "false"]]],
  ["cancel: the tab changes all the same", "model", [["function cancelTransition(id, document) {\n        const slot = findPendingSlot(id, document);\n        if (!slot)\n            return false;", "function cancelTransition(id, document) {\n        const slot = findPendingSlot(id, document);\n        if (!slot)\n            return false;\n        activeTab = slot.pending.tab;"]]],
  ["cancel: the address of the page changes", "model", [["function cancelTransition(id, document) {\n        const slot = findPendingSlot(id, document);\n        if (!slot)\n            return false;", "function cancelTransition(id, document) {\n        const slot = findPendingSlot(id, document);\n        if (!slot)\n            return false;\n        slot.url = slot.pending.url;"]]],
  ["kill: the load of the dead process goes on", "model", [["discardSlotPending(slot);\n        invalidateSlot(slot);\n        slot.terminated = true;", "invalidateSlot(slot);\n        slot.terminated = true;"]]],
  ["kill: the page on its way is forgotten", "model", [["failedUrls.set(slot.pending.tab, slot.pending.url);", ""]]],
  ["kill: the web controls stay hidden", "model", [["return !disposed && !slot.terminated && slot.version === 2 && slot.chrome;", "return !disposed && slot.chrome;"], ["slot.chrome = false;\n        slot.version = null;", "slot.version = null;"]]],
  ["keyboard: added to the bar at the bottom", "model", [["const effectiveBottom = Math.max(bottom, keyboard);", "const effectiveBottom = bottom + keyboard;"]]],
  ["second session: it gets the drafts of the first", "model", [["const drafts = createWarmTabStateStore({", "const drafts = globalThis.sharedDrafts ??= createWarmTabStateStore({"], ["        drafts.clear();\n        draftCapacityIssues", "        draftCapacityIssues"]]],
  ["second session: a timer of the first goes on", "model", [["if (slot.timer !== undefined)\n            clock.clearTimeout(slot.timer);", ""]]],
  ["second session: the listeners of the first stay", "model", [["        listeners.clear();\n", ""]]],
  ["client: two saves at once", "client", [["            if (busy)\n                return;", ""]]],
  ["client: a conflict does not stop the saves", "client", [["!dead && !cf && !ld", "!dead && !ld"], ["                if (cf)\n                    return;", ""]]],
  ["client: a notice for an old page is accepted", "client", [["d.epoch === ep", "true"]]],
  ["client: an old epoch is accepted", "client", [["createNavigationEventReader(ep,", "((e, ...a) => { const r = createNavigationEventReader(e, ...a); return (d) => r({ ...d, epoch: e }) })(ep,"]]],
  ["client: an older save counts as the newest", "client", [["if (ver !== sVer)\n                            continue;\n                        saved = sVer;", "saved = sVer;"]]],
  ["second client: the listeners of the first stay", "client", [["offs.splice(0).forEach", "[].forEach"]]],
  ["place: a person who scrolls does not go first", "place", [["isNew && !isHeld && place <= top + ROUNDING_PX", "isNew"]]],
  ["place: the keyboard moves the text", "place", [["${area.offsetWidth} ", "${area.offsetWidth} ${area.clientHeight} "], ["place <= top + ROUNDING_PX) area.scrollTop = part *", "place <= top + ROUNDING_PX) area.scrollTop = 0.9 * part *"]]],
]

async function runSelfTest() {
  const source = readFileSync(modulePath, "utf8")
  const cases = [
    {
      name: "epoch-guards-removed",
      mutate: (src) => {
        const next = src
          .replace("message.epoch !== current", "false")
          .replace("incoming !== epoch) {", "false) {")
        assert.equal(
          next.split("false").length,
          src.split("false").length + 2,
          "self-test setup failed: epoch guards not found in module",
        )
        return next
      },
    },
    {
      name: "draft-writes-dropped",
      mutate: (src) => {
        const target = "drafts.setDetailed(tab, { ...meta, draft })"
        assert(src.includes(target), "self-test setup failed: draft save call not found in module")
        return src.replace(
          target,
          "{ ok: true, reason: null, bytes, maxEntryBytes: 65536, evictedKey: null, preservedPrevious: false }",
        )
      },
    },
  ]

  const results = []
  for (const item of cases) {
    const mutatedSource = item.mutate(source)
    const mutatedApi = await import(`data:text/javascript;base64,${Buffer.from(mutatedSource).toString("base64")}`)
    let failedAsExpected = false
    let errorMessage = ""
    try {
      const rng = mulberry32(seed)
      runUserJourney(mutatedApi, "shared", rng)
      runUserJourney(mutatedApi, "per-tab", rng)
      runRecoveryInterruptions(mutatedApi, rng)
    } catch (err) {
      failedAsExpected = true
      errorMessage = err instanceof Error ? err.message : String(err)
    }
    if (!failedAsExpected) {
      console.error(`SELF-TEST FAILED: mutation "${item.name}" was not caught by stress.mjs`)
      process.exit(1)
    }
    results.push({ mutation: item.name, caught: true, error: errorMessage })
  }

  // Each of these faults must fail in the walk that looks for it, and in no more than the usual number of seeds.
  const load = (path, change) => {
    let text = readFileSync(path, "utf8")
    for (const [from, to] of change) {
      assert(text.includes(from), `self-test setup failed: "${from}" is not in ${path}`)
      text = text.replace(from, to)
    }
    text = text.replaceAll('"./index.js"', JSON.stringify(pathToFileURL(modulePath).href))
    return import(`data:text/javascript;base64,${Buffer.from(text).toString("base64")}`)
  }
  const real = {
    model: await import(pathToFileURL(modulePath).href),
    client: await import(pathToFileURL(clientPath).href),
    place: await import(pathToFileURL(placePath).href),
  }
  const control = await runSeeds(real, { seed, seeds: seedCount, steps: stepCount })
  assert.equal(control.failed, 0, `the library without a fault failed: ${control.shortest?.message}`)
  for (const [name, walk, change] of FAULTS) {
    const path = { model: modulePath, client: clientPath, place: placePath }[walk]
    const result = await runSeeds({ ...real, [walk]: await load(path, change) }, { seed, seeds: seedCount, steps: stepCount, stopsEarly: true })
    const failure = result.failures[0]
    if (failure?.walk !== walk) {
      console.error(`SELF-TEST FAILED: the fault "${name}" was not seen in ${seedCount} seeds`)
      process.exit(1)
    }
    results.push({ mutation: name, caught: true, error: `seed ${failure.seed}, step ${failure.step}: ${failure.message}` })
  }

  if (values.json) {
    console.log(JSON.stringify({ selfTestPassed: true, modulePath, results }, null, 2))
  } else {
    console.log(`Stress self-test PASSED | ${results.length}/${results.length} mutations caught`)
    for (const r of results) {
      console.log(`  [caught] ${r.mutation}: ${r.error}`)
    }
  }
}

function runSoak(api, minutes) {
  if (!Number.isFinite(minutes) || minutes <= 0) {
    throw new RangeError(`--minutes must be a positive number, got: ${values.minutes}`)
  }
  const targetMs = minutes * 60_000
  const started = performance.now()
  const samples = []
  const rng = mulberry32(seed)
  let rounds = 0
  let totalSwitches = 0
  let totalRecoveries = 0
  let totalLostDrafts = 0
  let totalStaleEpochAccepts = 0
  let totalDuplicateCommits = 0

  if (typeof globalThis.gc === "function") globalThis.gc()
  const initialMem = process.memoryUsage()
  samples.push({ elapsedMs: 0, rssBytes: initialMem.rss, heapUsedBytes: initialMem.heapUsed })

  while (performance.now() - started < targetMs) {
    const shared = runUserJourney(api, "shared", rng)
    const perTab = runUserJourney(api, "per-tab", rng)
    const rec = runRecoveryInterruptions(api, rng)
    rounds++
    totalSwitches += shared.switches + perTab.switches
    totalRecoveries += rec.recoveries
    totalLostDrafts += shared.lostDrafts + perTab.lostDrafts + rec.lostDrafts
    totalStaleEpochAccepts += shared.staleEpochAccepts + perTab.staleEpochAccepts + rec.staleEpochAccepts
    totalDuplicateCommits += shared.duplicateCommits + perTab.duplicateCommits + rec.duplicateCommits

    if (typeof globalThis.gc === "function") globalThis.gc()
    const mem = process.memoryUsage()
    samples.push({ elapsedMs: performance.now() - started, rssBytes: mem.rss, heapUsedBytes: mem.heapUsed })
  }

  const durationMs = performance.now() - started
  const secondHalf = samples.length >= 4 ? samples.slice(Math.floor(samples.length / 2)) : samples
  const rssSlopeMBPerMin = linearSlopeMBPerMin(secondHalf, "rssBytes")
  const heapSlopeMBPerMin = linearSlopeMBPerMin(secondHalf, "heapUsedBytes")

  assert.equal(totalLostDrafts, 0)
  assert.equal(totalStaleEpochAccepts, 0)
  assert.equal(totalDuplicateCommits, 0)

  const report = {
    mode: "soak",
    node: process.version,
    platform: `${process.platform}-${process.arch}`,
    seed,
    requestedMinutes: minutes,
    actualDurationSeconds: Number((durationMs / 1000).toFixed(2)),
    actualDurationMinutes: Number((durationMs / 60_000).toFixed(3)),
    rounds,
    totalSwitches,
    totalRecoveries,
    lostDrafts: totalLostDrafts,
    staleEpochAccepts: totalStaleEpochAccepts,
    duplicateCommits: totalDuplicateCommits,
    samples: samples.length,
    rssSlopeMBPerMin: Number(rssSlopeMBPerMin.toFixed(4)),
    heapSlopeMBPerMin: Number(heapSlopeMBPerMin.toFixed(4)),
    gcExposed: typeof globalThis.gc === "function",
  }

  if (values.json) {
    console.log(JSON.stringify(report, null, 2))
  } else {
    console.log(
      `Stress soak PASSED | Node ${process.version} (${report.platform}) | seed=${seed} | ` +
      `duration=${report.actualDurationSeconds}s (${report.actualDurationMinutes} min)`
    )
    console.log(
      `[soak] rounds=${rounds}, switches=${totalSwitches}, recoveries=${totalRecoveries} | ` +
      `dupCommits=${totalDuplicateCommits}, staleAccepts=${totalStaleEpochAccepts}, lostDrafts=${totalLostDrafts}`
    )
    console.log(
      `[memory:soak] samples=${samples.length} (gcExposed=${report.gcExposed}) | ` +
      `second-half slope: RSS=${report.rssSlopeMBPerMin} MB/min, heapUsed=${report.heapSlopeMBPerMin} MB/min`
    )
  }
}

if (values["self-test"]) {
  await runSelfTest()
  process.exit(0)
}

const api = await import(pathToFileURL(modulePath).href)
const requiredExports = ["createLifecycleTestHarness", "replayShellEvents"]
for (const name of requiredExports) {
  if (typeof api[name] !== "function") {
    throw new Error(`Missing required export "${name}" in ${modulePath}. Pass --module <path> or run npm run build.`)
  }
}

const apis = { model: api, client: await import(pathToFileURL(clientPath).href), place: await import(pathToFileURL(placePath).href) }

if (soakMinutes !== null) {
  runSoak(api, soakMinutes)
  process.exit(0)
}

const walks = await runSeeds(apis, { seed, seeds: seedCount, steps: stepCount })
// The same seed must make the same steps, or nobody could look at a failure again.
const first = await runSeeds(apis, { seed, seeds: 1, steps: stepCount })
const again = await runSeeds(apis, { seed, seeds: 1, steps: stepCount })
assert.deepEqual([again.totals, again.kinds, again.failures], [first.totals, first.kinds, first.failures], "the same seed made other steps")
if (!values.json) printWalks(walks)
if (walks.failed) {
  if (values.json) console.log(JSON.stringify({ walks }, null, 2))
  process.exit(1)
}

function printWalks({ firstSeed, seeds, passed, failed, retries, fewestStepsOfASeed, totals, shortest, wallMs }) {
  const line = failed ? "FAILED" : "PASSED"
  console.log(`Stress walks ${line} | Node ${process.version} | seeds ${firstSeed} to ${(firstSeed + seeds - 1) >>> 0} in ${wallMs.toFixed(0)} ms`)
  console.log(
    `[walks]    seeds=${seeds}, passed on the first run=${passed} (${((passed / seeds) * 100).toFixed(1)}%), failed=${failed}, retries=${retries} | ` +
    `steps=${totals.steps}, at least ${fewestStepsOfASeed} in each seed that passed (${stepCount} model, ${stepCount} client, the rest in the text)`
  )
  console.log(
    `[walks]    late or wrong callbacks, messages and answers refused=${totals.stale}, taken back=${totals.takenBack}, web processes ended=${totals.kills}, ` +
    `keyboard and size changes=${totals.keyboard}, second sessions=${totals.reused}, steps skipped because they made no sense then=${totals.skipped}`
  )
  if (!shortest) return console.log("[walks]    shortest failing seed: none")
  console.log(`[walks]    shortest failing seed: ${shortest.seed}, step ${shortest.step} of the ${shortest.walk} walk: ${shortest.message}`)
  for (const step of shortest.trace) console.log(`             ${step}`)
  console.log(`           again: node stress.mjs --seed ${shortest.seed} --seeds 1 --steps ${stepCount}`)
}

const {
  sharedJourney,
  perTabJourney,
  replays,
  recoveries,
  warmupBatches,
  sharedMemory,
  perTabMemory,
} = runSuite(api, seed)

const batches = perTabMemory.batches
const rssGrowthPct = perTabMemory.rssGrowthPct
const heapGrowthPct = perTabMemory.heapGrowthPct

const summary = {
  node: process.version,
  platform: `${process.platform}-${process.arch}`,
  seed,
  walks,
  warmupBatches,
  batchCount,
  journeys: { shared: sharedJourney, perTab: perTabJourney },
  replays,
  recoveries,
  memoryByStrategy: { shared: sharedMemory, perTab: perTabMemory },
  memoryBatches: batches,
  rssGrowthPct,
  heapGrowthPct,
  gcExposed: typeof globalThis.gc === "function",
  hardwareTargets: {
    hotTabSwitchP95TargetMs: 150,
    offlineColdStartP95TargetMs: 1500,
    realWebContentRSS: "UNVERIFIED_ON_LINUX",
    status: "UNVERIFIED — requires physical iPhone (see docs/TESTING.md)",
  },
}

if (values.json) {
  console.log(JSON.stringify(summary, null, 2))
} else {
  console.log(`Stress suite PASSED | Node ${process.version} (${summary.platform}) | seed=${seed}`)
  console.log(
    `[shared]   ${sharedJourney.switches} switches, ${sharedJourney.backgroundRoundTrips} bg round-trips in ${sharedJourney.wallMs.toFixed(1)} ms wall | ` +
    `virtual page=${sharedJourney.pageContentMs} ms, native=${sharedJourney.nativeTransitionMs} ms | ` +
    `dupCommits=${sharedJourney.duplicateCommits}, staleAccepts=${sharedJourney.staleEpochAccepts}, lostDrafts=${sharedJourney.lostDrafts}`
  )
  console.log(
    `[per-tab]  ${perTabJourney.switches} switches, ${perTabJourney.backgroundRoundTrips} bg round-trips, ${perTabJourney.warmSwitchesPreserved} warm-preserved in ${perTabJourney.wallMs.toFixed(1)} ms wall | ` +
    `virtual page=${perTabJourney.pageContentMs} ms, native=${perTabJourney.nativeTransitionMs} ms | ` +
    `dupCommits=${perTabJourney.duplicateCommits}, staleAccepts=${perTabJourney.staleEpochAccepts}, lostDrafts=${perTabJourney.lostDrafts}`
  )
  console.log(
    `[replays]  ${replays.replayRuns} deterministic replays (${replays.totalEvents} events) in ${replays.wallMs.toFixed(1)} ms wall | ` +
    `virtual page=${replays.pageContentMs} ms, native=${replays.nativeTransitionMs} ms | ` +
    `dupCommits=${replays.duplicateCommits}, staleAccepts=${replays.staleEpochAccepts}`
  )
  console.log(
    `[recovery] ${recoveries.recoveries} recoveries (${recoveries.interruptions} interrupted) in ${recoveries.wallMs.toFixed(1)} ms wall | ` +
    `dupCommits=${recoveries.duplicateCommits}, staleAccepts=${recoveries.staleEpochAccepts}, lostDrafts=${recoveries.lostDrafts}`
  )
  for (const [label, memData] of [["shared", sharedMemory], ["per-tab", perTabMemory]]) {
    console.log(`[memory:${label}] ${warmupBatches} warmup + ${batchCount} post-warmup batches (gcExposed=${summary.gcExposed}):`)
    for (const b of memData.batches) {
      console.log(
        `  batch ${b.batch}: rss=${Math.round(b.rssBytes / 1024)} KiB, ` +
        `heapUsed=${Math.round(b.heapUsedBytes / 1024)} KiB, ` +
        `views(mid/after)=${b.activeViewsMid}/${b.activeViewsAfter}, ` +
        `observers(mid/after)=${b.activeObserversMid}/${b.activeObserversAfter}`
      )
    }
    console.log(
      `  peakRSS=${Math.round(memData.peakRssBytes / 1024)} KiB, peakHeap=${Math.round(memData.peakHeapBytes / 1024)} KiB | ` +
      `growth (batch ${batchCount} vs batch 1): RSS=${memData.rssGrowthPct.toFixed(2)}% (limit <= 10%), ` +
      `heapUsed=${memData.heapGrowthPct.toFixed(2)}%`
    )
  }
  console.log("[hardware] iOS targets (hot-tab P95 <= 150 ms, offline cold-start P95 <= 1.5 s, real WebContent RSS): UNVERIFIED on Linux.")
}
