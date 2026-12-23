// Node 24+. Standalone deterministic stress & 5-batch memory/observer benchmark.
// Intentionally excluded from short CI `npm test`; invoke via `npm run stress`.
// Usage:
//   node stress.mjs
//   node stress.mjs --module /path/to/dist/index.js --seed 20261222 --batches 5
import assert from "node:assert/strict"
import { resolve } from "node:path"
import { pathToFileURL } from "node:url"
import { parseArgs } from "node:util"

const { values } = parseArgs({
  options: {
    module: { type: "string" },
    seed: { type: "string", default: "20261222" },
    batches: { type: "string", default: "5" },
    json: { type: "boolean", default: false },
  },
})

const modulePath = resolve(values.module ?? process.env.WEBSHELL_MODULE ?? "./dist/index.js")
const seed = (Number.parseInt(values.seed, 10) || 20261222) >>> 0
const batchCount = Math.max(2, Number.parseInt(values.batches, 10) || 5)
const api = await import(pathToFileURL(modulePath).href)

const requiredExports = ["createLifecycleTestHarness", "replayShellEvents"]
for (const name of requiredExports) {
  if (typeof api[name] !== "function") {
    throw new Error(`Missing required export "${name}" in ${modulePath}. Pass --module <path> or run npm run build.`)
  }
}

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

function assertDraftsIntact(controller, expectedDrafts, context) {
  for (const [tab, expected] of expectedDrafts) {
    assert.equal(
      controller.getDraft(tab)?.draft,
      expected,
      `Lost/corrupted draft for "${tab}" (${context})`,
    )
  }
}

function runUserJourney(mode, rng) {
  const wallStart = performance.now()
  const h = api.createLifecycleTestHarness({
    origin: ORIGIN,
    mode,
    destinations: DESTINATIONS,
    peer: "v2",
    capabilities: CAPS,
  })
  const c = h.controller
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

  const expectedDrafts = new Map()
  let staleEpochsSeen = []
  let switches = 0
  let backGesturesCancelled = 0

  // 5 destinations x 200 switches = 1,000 switches
  for (let round = 0; round < 200; round++) {
    for (let d = 0; d < DESTINATIONS.length; d++) {
      const dest = DESTINATIONS[d]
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

      // Verify existing committed draft before overwriting it.
      if (expectedDrafts.has(dest.id)) {
        assert.equal(
          c.getDraft(dest.id)?.draft,
          expectedDrafts.get(dest.id),
          `${mode}: draft lost before overwrite for ${dest.id} at round ${round}`,
        )
      }
      // Edit draft and verify stored immediately in bounded store.
      const draftText = `${mode}-draft-${dest.id}-r${round}`
      assert.equal(c.saveDraft(dest.id, draftText, { scrollY: round * 10 + d }), true)
      expectedDrafts.set(dest.id, draftText)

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

      // Inject stale-epoch message; must be dropped.
      if (staleEpochsSeen.length > 0) {
        const oldEpoch = staleEpochsSeen[0]
        if (oldEpoch !== c.getState().epoch) {
          assert.equal(h.send({ type: "navigate", tab: "settings", epoch: oldEpoch }), false)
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
        assertDraftsIntact(c, expectedDrafts, `${mode} post-recovery switch ${switches}`)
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

  // Verify zero lost committed drafts across all 5 destinations.
  assertDraftsIntact(c, expectedDrafts, `${mode} final`)
  const lostDrafts = 0

  const metrics = c.getMetrics()
  assert.equal(switches, 1000)
  assert.equal(backgroundRoundTrips, 100)
  assert.equal(backGesturesCancelled, Math.floor(1000 / 15))
  assert.equal(lostDrafts, 0)
  assert.equal(metrics.duplicateCommits, 0)
  assert.equal(metrics.staleEpochAccepts, 0)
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
    staleEpochAccepts: metrics.staleEpochAccepts,
    rejectedNonMainFrame: metrics.rejectedNonMainFrame,
    lostDrafts,
    transitionsProcessed: metrics.transitionsProcessed,
  }
}

function runDeterministicReplays(rng) {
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
    // Inject stale epoch message + recovery cycle.
    events.push({ type: "message", message: { type: "navigate", tab: "settings", epoch: "stale-epoch" } })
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

function runRecoveryInterruptions(rng) {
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
    const expected = new Map()
    for (const d of DESTINATIONS) {
      const text = `committed-${mode}-${d.id}`
      assert.equal(c.saveDraft(d.id, text), true)
      expected.set(d.id, text)
    }

    for (let i = 0; i < 100; i++) {
      const targetTab = DESTINATIONS[i % DESTINATIONS.length].id
      // Check committed draft before overwriting it.
      assert.equal(
        c.getDraft(targetTab)?.draft,
        expected.get(targetTab),
        `${mode}: draft lost before overwrite at recovery ${i}`,
      )
      const updatedText = `committed-${mode}-${targetTab}-${i}`
      assert.equal(c.saveDraft(targetTab, updatedText), true)
      expected.set(targetTab, updatedText)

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
        // Interrupt with tab switch
        const nextTab = DESTINATIONS[(i + 1) % DESTINATIONS.length].id
        assert.equal(c.switchTab(nextTab), true, `${mode}: switchTab interruption failed at ${i}`)
        assert.equal(
          c.getState().handshake === "connected" || h.connect(),
          true,
          `${mode}: reconnect after switchTab interruption failed at ${i}`,
        )
        assert.equal(c.getState().activeTab, nextTab)
        interruptions++
      } else if (kind === 1) {
        // Interrupt with deep link
        const nextDest = DESTINATIONS[(i + 2) % DESTINATIONS.length]
        const dl = `${ORIGIN}${nextDest.path === "/" ? "" : nextDest.path}/item-${i}`
        assert.equal(c.routeDeepLink(dl), true, `${mode}: routeDeepLink interruption failed at ${i}`)
        assert.equal(h.connect(), true, `${mode}: reconnect after deep-link interruption failed at ${i}`)
        assert.equal(c.getState().activeTab, nextDest.id)
        interruptions++
      } else if (kind === 2) {
        // Interrupt with backgrounding + second termination
        assert.equal(c.setAppLifecycle("background"), true)
        h.terminate()
        assert.equal(c.shouldHideWebControls(), false)
        assert.equal(c.setAppLifecycle("active"), true)
        interruptions++
      } else {
        // Clean completion
        assert.equal(c.markReady(rec.transitionId, rec.epoch), true)
        h.clock.advance(2)
        assert.equal(c.commitTransition(rec.transitionId, rec.epoch), true)
        // Duplicate commit must fail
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
      // Verify all committed drafts survive every single recovery cycle.
      assertDraftsIntact(c, expected, `${mode} recovery ${i}`)

      recoveries++
    }

    for (const [tab, text] of expected) {
      if (c.getDraft(tab)?.draft !== text) lostDrafts++
    }
    const m = c.getMetrics()
    duplicateCommits += m.duplicateCommits
    staleEpochAccepts += m.staleEpochAccepts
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

function runMemoryBatchForMode(mode, batchIndex) {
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

function measureStrategyMemory(mode, warmupBatches) {
  for (let w = 0; w < warmupBatches; w++) runMemoryBatchForMode(mode, -1 - w)
  if (typeof globalThis.gc === "function") globalThis.gc()
  const batches = []
  let peakRssBytes = 0
  let peakHeapBytes = 0
  for (let b = 0; b < batchCount; b++) {
    const counts = runMemoryBatchForMode(mode, b)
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

const rng = mulberry32(seed)
const sharedJourney = runUserJourney("shared", rng)
const perTabJourney = runUserJourney("per-tab", rng)
const replays = runDeterministicReplays(rng)
const recoveries = runRecoveryInterruptions(rng)

// Warmup + 5-batch steady-state memory accounting measured separately for both strategies.
const warmupBatches = 3
const sharedMemory = measureStrategyMemory("shared", warmupBatches)
const perTabMemory = measureStrategyMemory("per-tab", warmupBatches)
const batches = perTabMemory.batches
const rssGrowthPct = perTabMemory.rssGrowthPct
const heapGrowthPct = perTabMemory.heapGrowthPct

const summary = {
  node: process.version,
  platform: `${process.platform}-${process.arch}`,
  seed,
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
    `dupCommits=0, staleAccepts=0, lostDrafts=0`
  )
  console.log(
    `[per-tab]  ${perTabJourney.switches} switches, ${perTabJourney.backgroundRoundTrips} bg round-trips, ${perTabJourney.warmSwitchesPreserved} warm-preserved in ${perTabJourney.wallMs.toFixed(1)} ms wall | ` +
    `virtual page=${perTabJourney.pageContentMs} ms, native=${perTabJourney.nativeTransitionMs} ms | ` +
    `dupCommits=0, staleAccepts=0, lostDrafts=0`
  )
  console.log(
    `[replays]  ${replays.replayRuns} deterministic replays (${replays.totalEvents} events) in ${replays.wallMs.toFixed(1)} ms wall | ` +
    `virtual page=${replays.pageContentMs} ms, native=${replays.nativeTransitionMs} ms | ` +
    `dupCommits=0, staleAccepts=0`
  )
  console.log(
    `[recovery] ${recoveries.recoveries} recoveries (${recoveries.interruptions} interrupted) in ${recoveries.wallMs.toFixed(1)} ms wall | ` +
    `dupCommits=0, staleAccepts=0, lostDrafts=0`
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
