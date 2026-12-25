// The random walks of `stress.mjs`. Each seed makes three of them: one through the lifecycle model, one through the page
// client with an app that answers late, twice or never, and one through a long text that a person scrolls.
//
// The walks keep their own books. They compare what the library says with what they did, and never with its counters.
// The same seed makes the same steps, so `node stress.mjs --seed <seed> --seeds 1` shows a failure again.
import assert from "node:assert/strict"
import { Area } from "./examples/adaptive-app/tests/area.mjs"

const ORIGIN = "https://example.org"
const TABS = [
  { id: "home", path: "/" }, { id: "guide", path: "/guide" }, { id: "notes", path: "/notes" },
  { id: "tasks", path: "/tasks" }, { id: "settings", path: "/settings" },
]
const CAPS = ["navigation", "menu", "action", "chrome", "viewport", "lifecycle", "insets", "haptics", "sheet"]
const REMEMBERED = 40

export function mulberry32(initial) {
  let a = initial >>> 0
  return () => {
    a = (a + 0x6d2b79f5) >>> 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

/** Counts, and the last steps for a failure. `skipped` are steps that made no sense at that moment, for example Back without a page. */
function createLog() {
  const counts = { steps: 0, skipped: 0, stale: 0, takenBack: 0, kills: 0, keyboard: 0, reused: 0 }
  const kinds = {}
  const trace = []
  return {
    counts, kinds, trace,
    step(name) {
      counts.steps++
      kinds[name] = (kinds[name] ?? 0) + 1
      trace.push(`${counts.steps}. ${name}`)
      if (trace.length > REMEMBERED) trace.shift()
    },
  }
}

function chooser(rng) {
  const below = (limit) => Math.floor(rng() * limit)
  return { below, pick: (list) => list[below(list.length)], chance: (part) => rng() < part }
}

/** Runs steps until `total` of them did something. A step that returns `false` did nothing and is not counted. */
async function walk(steps, total, log, { pick }, after) {
  const names = Object.entries(steps).flatMap(([name, { often }]) => Array(often).fill(name))
  while (log.counts.steps < total) {
    const name = pick(names)
    log.step(name)
    const did = steps[name].run()
    if ((did instanceof Promise ? await did : did) === false) {
      log.counts.steps--
      log.kinds[name]--
      log.trace.pop()
      log.counts.skipped++
      continue
    }
    const checks = after()
    if (checks instanceof Promise) await checks
  }
}

// MARK: The model

/** The page, the tab and the text of a person. Loads that something is still waiting for are not part of it. */
const committed = ({ pending, handshake, ...rest }) => rest

async function modelWalk(api, seed, total, log) {
  const rng = mulberry32(seed)
  const { below, pick, chance } = chooser(rng)
  const mode = seed % 2 ? "shared" : "per-tab"
  const config = (name) => ({ origin: ORIGIN, mode, destinations: TABS, peer: "v2", capabilities: CAPS, epoch: `${seed}-${name}` })
  const h = api.createLifecycleTestHarness(config("first"))
  const c = h.controller
  let heard = 0
  const stopHearing = c.subscribe(() => { heard++ })

  const drafts = new Map()
  const epochs = new Set([c.getState().epoch])
  const retired = []
  const oldMessages = [] // Epochs of pages that are gone.
  const open = new Map() // By web view: a load that nobody finished yet, and whether its tab comes on screen then.
  let page = 0
  let revision = 0
  let order = 0
  const key = (tab) => (mode === "shared" ? "" : tab)
  const retire = (item) => { retired.push(item); if (retired.length > REMEMBERED) retired.shift() }
  const drop = (slot) => { if (open.has(slot)) { retire(open.get(slot).item); open.delete(slot) } }

  /** Something that must be refused, and must leave no mark. */
  function refused(what, attempt) {
    const before = c.getState()
    assert.equal(attempt(), false, `${what} was accepted`)
    assert.deepEqual(c.getState(), before, `${what} left a mark`)
    log.counts.stale++
  }

  /** The rules of the shell: which loads end when the person chooses `tab`. */
  function choose(tab, isActivating) {
    for (const [slot, load] of open) {
      if (load.item.tab === tab) continue
      if (mode === "shared" || load.item.kind === "recovery") drop(slot)
      else if (isActivating) load.activates = false
    }
  }
  function begin(kind) {
    const { activeTab, epoch, url, terminated } = c.getState()
    const tab = chance(0.3) ? activeTab : pick(TABS).id
    const back = kind === "back"
    const item = back ? c.beginBackGesture() : c.beginTransition(tab, `${ORIGIN}${TABS.find(({ id }) => id === tab).path}?page=${++page}`)
    if (!item) return null
    const now = c.getState()
    assert.deepEqual([now.epoch, now.url, now.activeTab, now.terminated], [epoch, url, activeTab, terminated], "a load that began changed the page on screen")
    const activates = item.tab !== activeTab && (!back || mode === "shared")
    choose(item.tab, activates)
    drop(key(item.tab))
    open.set(key(item.tab), { item, activates })
    return item
  }
  function finish(slot) {
    const { item, activates } = open.get(slot)
    const before = c.getState()
    if (chance(0.3)) refused("a page that is not ready", () => c.commitTransition(item.transitionId, item.epoch))
    if (chance(0.7)) h.clock.advance(1 + below(30))
    assert.equal(c.markReady(item.transitionId, item.epoch), true)
    refused("a second ready", () => c.markReady(item.transitionId, item.epoch))
    h.clock.advance(1 + below(10))
    assert.equal(c.commitTransition(item.transitionId, item.epoch), true, "the page that the person chose was refused")
    open.delete(slot)
    retire(item)
    const after = c.getState()
    if (activates) choose(item.tab, true)
    assert.equal(after.activeTab, activates ? item.tab : before.activeTab, "the wrong tab is on screen")
    assert.ok(!epochs.has(item.epoch), "an epoch names two pages")
    epochs.add(item.epoch)
    if (item.tab !== after.activeTab) {
      assert.deepEqual(committed(after), committed(before), "a late page of a hidden tab changed the tab on screen")
      return
    }
    assert.deepEqual([after.url, after.epoch, after.terminated], [item.url, item.epoch, false], "another page is on screen")
    if (before.activeTab === after.activeTab || mode === "shared") oldMessages.push(before.epoch)
    refused("the same page twice", () => c.commitTransition(item.transitionId, item.epoch))
  }
  function connect() {
    if (c.getState().handshake !== "pending") return false
    assert.equal(h.connect(), true)
    return true
  }
  /** Ends the web process, and says which address must come back. */
  function kill() {
    const before = c.getState()
    const load = open.get(key(before.activeTab))
    h.terminate()
    drop(key(before.activeTab))
    log.counts.kills++
    const after = c.getState()
    assert.equal(after.terminated, true)
    assert.equal(after.chromeTakeoverConfirmed, false, "a dead page still hides the web controls")
    assert.equal(after.epoch, before.epoch)
    if (load) refused("a load of the dead process", () => c.commitTransition(load.item.transitionId, load.item.epoch))
    refused("a message of the dead page", () => h.send({ type: "chrome", status: "confirmed" }))
    const isOwn = load && load.item.kind !== "recovery" && load.item.tab === before.activeTab
    return isOwn ? load.item.url : null
  }
  function recover(url) {
    const { activeTab, epoch } = c.getState()
    const item = c.beginRecovery()
    assert.ok(item, "nothing brings the page back")
    if (url) assert.equal(item.url, url, "the page that was on its way did not come back")
    choose(activeTab, false)
    drop(key(activeTab))
    open.set(key(activeTab), { item, activates: false })
    return { item, epoch }
  }

  const steps = {
    begin: { often: 5, run: () => Boolean(begin("navigate")) },
    finish: { often: 7, run: () => { if (!open.size) return false; finish(pick([...open.keys()])) } },
    connect: { often: 6, run: connect },
    "take back a load": {
      often: 3,
      run() {
        const before = committed(c.getState())
        const item = begin(chance(0.5) ? "back" : "navigate")
        if (!item) return false
        if (chance(0.5)) c.markReady(item.transitionId, item.epoch)
        if (chance(0.5) && retired.length) refused("an old load", () => c.commitTransition(pick(retired).transitionId, item.epoch))
        const isBack = item.kind === "back"
        assert.equal(isBack ? c.cancelBackGesture(item.transitionId, item.epoch) : c.cancelTransition(item.transitionId, item.epoch), true)
        drop(key(item.tab))
        assert.deepEqual(committed(c.getState()), before, "a load that was taken back changed the page")
        const last = c.getHistory().at(-1)
        assert.deepEqual([last.transitionId, last.outcome], [item.transitionId, "cancelled"])
        refused("a load that was taken back", () => c.commitTransition(item.transitionId, item.epoch))
        log.counts.takenBack++
      },
    },
    back: {
      often: 3,
      run() {
        const { backDepth } = c.getState()
        const item = begin("back")
        if (!item) return false
        assert.equal(c.beginBackGesture(), null, "two gestures at once")
        assert.equal(c.commitBackGesture(item.transitionId, item.epoch), true)
        const load = open.get(key(item.tab))
        open.delete(key(item.tab))
        retire(item)
        if (load.activates) choose(item.tab, true)
        epochs.add(item.epoch)
        const after = c.getState()
        assert.deepEqual([after.activeTab, after.url], [item.tab, item.url])
        assert.equal(after.backDepth, backDepth - 1)
      },
    },
    "late callback": {
      often: 6,
      run() {
        if (!retired.length) return false
        const { transitionId: id, epoch } = pick(retired)
        const name = pick(["markReady", "commitTransition", "cancelTransition", "commitBackGesture", "cancelBackGesture"])
        refused(`a late ${name}`, () => c[name](id, epoch))
        const other = [...open.values()][0]
        // Half of an identity is not one.
        if (other) refused("the number of one load with the epoch of another", () => c.commitTransition(other.item.transitionId, epoch))
      },
    },
    "late message": {
      often: 6,
      run() {
        const now = c.getState()
        const tab = pick(TABS).id
        const epoch = oldMessages.length ? pick(oldMessages) : "an-epoch-of-nobody"
        if (epoch === now.epoch) return false
        refused("a message of an old page", () => h.send({ type: "navigate", tab, epoch }))
        refused("a bridge of an old page", () => c.acceptBridge({ platform: "ios", version: 1, supportedVersions: [1, 2], capabilities: CAPS, epoch, postMessage() {} }))
        const own = { type: "chrome", status: "confirmed" }
        const sourceOrigin = new URL(now.url).origin
        refused("a message of a frame", () => h.send(own, { isMainFrame: false, sourceOrigin }))
        refused("a message of another site", () => h.send(own, { isMainFrame: true, sourceOrigin: "https://foreign.example" }))
        if (now.version) {
          const first = { type: "lifecycle", state: now.lifecycle, seq: (order += 1_000) }
          assert.equal(h.send(first), true)
          refused("the same message twice", () => h.send(first))
          refused("a message that was overtaken", () => h.send({ ...own, seq: first.seq - 1 }))
          const hidden = TABS.find(({ id }) => id !== now.activeTab).id
          refused("a message of a hidden tab", () => h.send(own, { isMainFrame: true, sourceOrigin, tab: hidden }))
        }
      },
    },
    chrome: {
      often: 2,
      run() {
        if (!c.getState().version || c.getState().lifecycle !== "active") return false
        assert.equal(h.send({ type: "chrome", status: "confirmed" }), true)
        assert.equal(c.shouldHideWebControls(), true)
      },
    },
    "type and keep": {
      often: 6,
      run() {
        const tab = c.getState().activeTab
        if (chance(0.5) && h.focus("editor", 1, 3) !== !c.getState().terminated) assert.fail("the focus did not follow the page")
        const text = `${tab} ${++revision} 草稿 👩🏽‍🚀`
        assert.equal(c.saveDraft(tab, text), true)
        drafts.set(tab, text)
      },
    },
    "a draft that is too long": {
      often: 1,
      run() {
        const tab = pick(TABS).id
        assert.equal(c.saveDraftDetailed(tab, "長".repeat(21_846)).reason, "oversize")
      },
    },
    "clear a draft": { often: 1, run() { const tab = pick(TABS).id; c.clearDraft(tab); drafts.delete(tab) } },
    "the web process ends": {
      often: 5,
      run() {
        if (c.getState().terminated || c.getState().lifecycle === "background") return false
        const moment = pick(["now", "before ready", "after ready", "before the connection", "during Back", "in the background"])
        if (moment === "during Back") begin("back")
        else if (moment !== "now" && moment !== "in the background") {
          const { activeTab } = c.getState()
          const item = c.beginTransition(activeTab, `${ORIGIN}${TABS.find(({ id }) => id === activeTab).path}?page=${++page}`)
          choose(activeTab, false)
          drop(key(activeTab))
          open.set(key(activeTab), { item, activates: false })
          if (moment === "after ready") c.markReady(item.transitionId, item.epoch)
          if (moment === "before the connection") finish(key(activeTab))
        } else if (moment === "in the background") {
          c.setAppLifecycle("background")
          for (const [slot, { item }] of open) if (item.kind !== "navigate") drop(slot)
        }
        const url = kill()
        if (moment === "in the background") {
          refused("a recovery in the background", () => Boolean(c.beginRecovery()))
          c.setAppLifecycle("active")
        }
        if (chance(0.3)) {
          // Retry is on screen. The process that brings the page back ends too.
          const { item } = recover(url)
          kill()
          refused("the page of the first try", () => c.commitTransition(item.transitionId, item.epoch))
        }
        if (chance(0.25)) return // The person sees Retry and does something else first.
        const { epoch } = recover(url)
        finish(key(c.getState().activeTab))
        assert.notEqual(c.getState().epoch, epoch)
        refused("a message from before the end", () => h.send({ type: "chrome", status: "confirmed", epoch }))
        assert.equal(h.connect(), true)
      },
    },
    "try again": {
      often: 3,
      run() {
        if (!c.getState().terminated || c.getState().lifecycle === "background") return false
        recover(null)
        finish(key(c.getState().activeTab))
      },
    },
    "keyboard and size": {
      often: 5,
      run() {
        const before = c.getState()
        for (let change = 1 + below(6); change > 0; change--) {
          const turned = chance(0.3)
          const bottom = pick([0, 21, 34])
          const keyboard = pick([0, 0, 216, 291, 336])
          const size = { width: turned ? 852 : 393, height: turned ? 393 : 852, top: turned ? 0 : 59, right: 0, bottom, left: 0, keyboard }
          assert.equal(c.setViewport(size), true)
          assert.equal(c.getState().effectiveBottom, Math.max(bottom, keyboard), "the keyboard and the bar were added up")
          log.counts.keyboard++
        }
        refused("a size that is not a number", () => c.setKeyboardInset(NaN))
        refused("a keyboard below nothing", () => c.setKeyboardInset(-1))
        const { viewport, effectiveBottom, insets, ...after } = c.getState()
        const { viewport: _v, effectiveBottom: _b, insets: _i, ...expected } = before
        assert.deepEqual(after, expected, "the keyboard changed more than the size")
      },
    },
    "home and back": {
      often: 3,
      run() {
        const before = c.getState()
        c.setAppLifecycle("inactive")
        c.setAppLifecycle("background")
        for (const [slot, { item }] of open) if (item.kind !== "navigate") drop(slot)
        refused("an action in the background", () => h.send({ type: "action", revision: 1, id: "share" }))
        c.setAppLifecycle("active")
        assert.deepEqual(committed(c.getState()), committed({ ...before, lifecycle: "active" }), "Home changed the page")
      },
    },
    "nobody answers": {
      often: 2,
      run() {
        if (c.getState().handshake !== "pending") return false
        h.clock.advance(1_500)
        assert.equal(c.getState().handshake, "fallback")
        refused("a bridge that came too late", () => h.connect())
      },
    },
    "memory warning": {
      often: 2,
      run() {
        if (mode !== "per-tab") return false
        const { activeTab } = c.getState()
        const gone = c.evictCleanInactive(1)
        assert.ok(!gone.includes(activeTab), "the tab on screen was released")
        for (const tab of gone) assert.ok(!drafts.has(tab) && !open.has(tab), `${tab} was released with a draft or a load`)
      },
    },
  }
  await walk(steps, total, log, { pick }, () => {
    for (const { id } of TABS) assert.equal(c.getDraft(id)?.draft, drafts.get(id), `the draft of ${id} is another one`)
    if (oldMessages.length > REMEMBERED) oldMessages.splice(0, oldMessages.length - REMEMBERED)
  })

  // The end of this app, with a load still open. Then a second one on the same addresses, and late news from the first.
  begin("navigate")
  const lost = [...retired, ...[...open.values()].map(({ item }) => item)]
  const lastEpoch = c.getState().epoch
  const { duplicateCommits, staleEpochAccepts } = c.getMetrics()
  assert.deepEqual([duplicateCommits, staleEpochAccepts], [0, 0])
  assert.ok(heard > 0)
  if (chance(0.5)) stopHearing()
  c.dispose()
  assert.deepEqual([c.getActiveObserverCount(), c.getActiveViewCount(), h.clock.pendingCount()], [0, 0, 0], "a listener, a view or a timer outlived the shell")

  const second = api.createLifecycleTestHarness(config("second"))
  const s = second.controller
  assert.deepEqual(TABS.map(({ id }) => s.getDraft(id)), TABS.map(() => undefined), "a draft of the first session is in the second")
  assert.equal(s.beginTransition("notes", `${ORIGIN}/notes?page=1`)?.tab, "notes")
  const fresh = s.getState()
  for (const { transitionId: id, epoch } of lost) {
    for (const name of ["markReady", "commitTransition", "cancelTransition", "cancelBackGesture"]) {
      assert.equal(c[name](id, epoch), false, `${name} works after the end`)
      assert.equal(s[name](id, epoch), false, `${name} of the first session works in the second`)
      log.counts.stale += 2
    }
  }
  assert.equal(second.send({ type: "chrome", status: "confirmed", epoch: lastEpoch }), false, "a message of the first session")
  assert.deepEqual(s.getState(), fresh, "the first session changed the second")
  assert.equal(c.saveDraft("notes", "late"), false)
  assert.equal(s.getDraft("notes"), undefined)
  s.dispose()
  assert.equal(second.clock.pendingCount(), 0)
  log.counts.reused++
}

// MARK: The page client

function virtualTimers() {
  const timers = new Map()
  let now = 0
  let id = 0
  return {
    set: (call, ms = 0, ...args) => { timers.set(++id, { due: now + ms, call: () => call(...args) }); return id },
    clear: (timer) => { timers.delete(timer) },
    get size() { return timers.size },
    async advance(ms) {
      const until = now + ms
      for (;;) {
        const next = [...timers].filter(([, { due }]) => due <= until).sort((a, b) => a[1].due - b[1].due || a[0] - b[0])[0]
        if (!next) break
        timers.delete(next[0])
        now = next[1].due
        next[1].call()
        await settle()
      }
      now = until
    },
  }
}
const settle = () => new Promise((done) => setImmediate(done))

class Page extends EventTarget {
  visibilityState = "visible"
  #count = 0
  addEventListener(...args) { this.#count++; super.addEventListener(...args) }
  removeEventListener(...args) { this.#count--; super.removeEventListener(...args) }
  get listeners() { return this.#count }
  tell(type, extra) { this.dispatchEvent(Object.assign(new Event(type), extra)) }
}

/** The app. It keeps every request until the walk says what happens to it. */
class App {
  waiting = []
  drafts = new Map()
  revisions = new Map()
  posted = []
  holdsHello = false
  /** What went wrong inside a call of the client. It catches every error of the app, so the walk has to ask. */
  faults = []
  constructor(epoch, onSave = () => {}) { this.epoch = epoch; this.onSave = onSave }
  must(isTrue, fault) { if (!isTrue) this.faults.push(fault) }

  get bridge() {
    return {
      platform: "ios", version: 1, supportedVersions: [1, 2], epoch: this.epoch,
      capabilities: ["navigation", "requests", "drafts", "lifecycle"],
      postMessage: (message) => { this.must(message.epoch === this.epoch, "a message with the epoch of another page"); this.posted.push(message) },
      request: (message) => this.#receive(message),
    }
  }
  #receive(message) {
    this.must(message.epoch === this.epoch, "a request with the epoch of another page")
    if (message.type === "cancel") return Promise.resolve({ ok: true, value: { cancelled: true } })
    if (message.method === "shell.hello" && !this.holdsHello) return Promise.resolve(this.run(message))
    if (message.method === "draft.save" || message.method === "draft.remove") {
      const { key } = message.params
      this.must(!this.waiting.some((other) => other.isWrite && other.message.params.key === key), `two saves of "${key}" at once`)
    }
    return new Promise((answer) => {
      this.waiting.push({ message, answer, isWrite: /save|remove/.test(message.method) })
    })
  }
  write(key, text) {
    const revision = (this.revisions.get(key) ?? 0) + 1
    this.revisions.set(key, revision)
    if (text === null) this.drafts.delete(key)
    else this.drafts.set(key, { text, revision, savedAt: "2026-01-01T00:00:00Z", stored: "disk" })
    return revision
  }
  run({ method, params }) {
    const value = (value) => ({ ok: true, value })
    if (method === "shell.hello") {
      return value({ version: 2, lifecycle: "active", visible: true, methods: ["echo"], limits: { messageBytes: 100_000, draftBytes: 2_000, concurrentRequests: 16 } })
    }
    if (method === "echo") return value(params)
    const { key, text, base } = params
    const stored = this.drafts.get(key) ?? null
    const revision = this.revisions.get(key) ?? 0
    if (method === "draft.load") return value(stored ? { found: true, ...stored } : { found: false, revision })
    if (method === "draft.remove") return value({ revision: this.write(key, null) })
    if (stored?.text === text) return value({ status: "saved", revision, stored: "disk" })
    if (base !== revision) return value({ status: "conflict", revision, current: stored })
    const size = Buffer.byteLength(text)
    if (size > 2_000) return value({ status: "refused", revision, limit: "entry-bytes", size, max: 2_000 })
    this.onSave(key, stored)
    return value({ status: "saved", revision: this.write(key, text), stored: "disk" })
  }
}

async function clientWalk(api, seed, total, log) {
  const rng = mulberry32(seed ^ 0x5bd1e995)
  const { below, pick, chance } = chooser(rng)
  const timers = virtualTimers()
  const { setTimeout: realSet, clearTimeout: realClear } = globalThis
  globalThis.setTimeout = timers.set
  globalThis.clearTimeout = timers.clear
  try {
    const page = new Page()
    const notes = ["", "a", "b"].map((key) => ({ key, newest: null, outside: false, foreign: null, isKnown: true, isBusy: 0, isClearing: false }))
    const noteOf = (key) => notes.find((note) => note.key === key)
    const app = new App(`${seed}-client`, (key, stored) => {
      const note = noteOf(key)
      assert.ok(!stored || stored.text !== note.foreign || note.isKnown, `a text of another page in "${key}" was replaced without a question`)
    })
    const heard = []
    const shown = []
    let isOver = false
    const client = api.createShellClient({
      bridge: () => app.bridge, target: page, tabs: ["notes"],
      onNavigate: (tab) => { shown.push(tab) },
      onEvent: (event) => { app.must(!isOver, "an event after the end"); heard.push(event.seq) },
      onRejected: (message) => { heard.push(message.reason) },
    })
    assert.equal(await client.ready, "native")
    for (const note of notes) {
      note.editor = client.draft(note.key, { onStatus: () => app.must(!isOver, "a status after the end") })
    }
    const requests = []
    let texts = 0
    let seq = 0
    let accepted = 0
    let lastNavigate = null
    const news = (detail) => page.dispatchEvent(new CustomEvent("webshell:message", { detail }))
    const own = (extra) => ({ version: 2, epoch: app.epoch, seq: ++seq, ...extra })

    /** The app does the work, and the page may hear of it. */
    async function answer(entry, ending) {
      app.waiting.splice(app.waiting.indexOf(entry), 1)
      const { message } = entry
      const isDone = ending !== "never arrived"
      const reply = isDone ? app.run(message) : null
      const note = message.params?.key === undefined ? null : noteOf(message.params.key)
      if (note && isDone && entry.isWrite && reply.value.status !== "conflict" && reply.value.status !== "refused") note.outside = false
      const request = requests.find(({ id }) => message.method === "echo" && message.params.id === id)
      if (request) {
        if (request.outcome === undefined && request.expected === undefined) request.expected = ending === "answered" ? "answered" : ending === "lost" ? "timeout" : "left-page"
        else log.counts.stale++
      }
      entry.answer(ending === "answered" ? reply
        : { ok: false, error: { code: ending === "lost" ? "timeout" : "cancelled", message: "no answer" } })
      await settle()
    }

    const steps = {
      type: {
        often: 9,
        run() {
          const note = pick(notes)
          note.newest = chance(0.05) ? "長".repeat(700 + below(9)) + ++texts : `text ${++texts}`
          note.isClearing = false
          note.editor.update(note.newest)
          if (chance(0.2)) void note.editor.flush()
        },
      },
      answer: { often: 9, run: () => (app.waiting.length ? answer(app.waiting[0], "answered") : false) },
      "answer out of order": { often: 3, run: () => (app.waiting.length > 1 ? answer(app.waiting.at(-1), "answered") : false) },
      "lose the answer": {
        often: 2,
        run() {
          const entry = app.waiting.find(({ message }) => message.method !== "shell.hello")
          return entry ? answer(entry, chance(0.5) ? "lost" : "never arrived") : false
        },
      },
      wait: { often: 6, run: () => timers.advance(pick([10, 250, 300, 1_000, 2_100])) },
      "another page writes": {
        often: 2,
        run() {
          const note = pick(notes)
          note.foreign = `foreign ${++texts}`
          note.isKnown = note.isClearing // `clear()` takes every text that is there when the app hears of it.
          note.outside = true
          app.write(note.key, note.foreign)
        },
      },
      "answer the question": {
        often: 5,
        run() {
          const note = notes.find(({ editor }) => editor.status === "conflict")
          if (!note) return false
          note.isKnown = true
          note.newest = `mine ${++texts}`
          void note.editor.overwrite(note.newest)
        },
      },
      "load again": {
        often: 2,
        run() {
          const note = pick(notes)
          if (note.isBusy || note.isClearing) return false
          note.isBusy++
          note.editor.load().then((stored) => {
            note.isKnown = true
            if (note.editor.status === "idle" && !note.isClearing) note.newest = stored?.text ?? null
          }, () => {}).finally(() => { note.isBusy-- })
        },
      },
      "clear after a send": {
        often: 2,
        run() {
          const note = pick(notes)
          if (note.isBusy) return false
          note.newest = null
          note.isClearing = note.isKnown = true
          void note.editor.clear()
        },
      },
      "leave and come back": {
        often: 2,
        run() {
          page.tell("pagehide", { persisted: true })
          app.holdsHello = chance(0.5)
          page.tell("pageshow", { persisted: true })
          app.holdsHello = false
        },
      },
      "hide and show": {
        often: 2,
        run() {
          for (const state of ["hidden", "visible"]) { page.visibilityState = state; page.tell("visibilitychange") }
        },
      },
      ask: {
        often: 4,
        run() {
          if (client.mode !== "native" || app.waiting.some(({ message }) => message.method === "shell.hello")) return false
          const request = { id: requests.length, abort: new AbortController() }
          requests.push(request)
          client.request("echo", { id: request.id }, { signal: request.abort.signal, timeoutMs: 500 }).then(
            ({ id }) => { request.outcome = id === request.id ? "answered" : `the answer to ${id}` },
            ({ code }) => { request.outcome = code })
        },
      },
      "stop asking": {
        often: 2,
        run() {
          const request = requests.find(({ outcome, expected }) => outcome === undefined && expected === undefined)
          if (!request) return false
          request.expected = "cancelled"
          request.abort.abort()
          log.counts.takenBack++
        },
      },
      "a message": {
        often: 3,
        run() {
          const event = own({ type: "lifecycle", state: "active" })
          const before = heard.length
          news(event)
          assert.equal(heard.length, before + 1)
          accepted = event.seq
        },
      },
      "go to a tab": {
        often: 2,
        run() {
          const before = shown.length
          lastNavigate = own({ type: "navigate", tab: "notes" })
          news(lastNavigate)
          assert.equal(shown.length, before + 1)
          accepted = lastNavigate.seq
        },
      },
      "a late message": {
        often: 5,
        run() {
          const before = [heard.length, shown.length, app.posted.length]
          const old = `${seed}-page-before`
          news({ ...own({ type: "lifecycle", state: "background" }), epoch: old })
          news({ version: 2, epoch: old, type: "rejected", of: "navigated", reason: "stale-sequence" })
          news({ ...own({ type: "navigate", tab: "notes" }), epoch: old })
          if (accepted) news({ version: 2, epoch: app.epoch, seq: accepted, type: "navigate", tab: "notes" })
          assert.deepEqual([heard.length, shown.length, app.posted.length], before, "a late message reached the page")
          log.counts.stale += accepted ? 4 : 3
        },
      },
    }
    const check = () => {
      assert.equal(app.faults[0], undefined, app.faults[0])
      for (const note of notes) {
        const { key, editor, newest, outside } = note
        // `clear()` has no status of its own while the app still removes the draft.
        if (editor.status === "idle") note.isClearing = false
        if (!note.isClearing && (editor.status === "disk" || editor.status === "memory") && !outside) {
          assert.equal(app.drafts.get(key)?.text ?? null, newest, `"${key}" is called ${editor.status}, and the app has another text`)
        }
      }
    }
    await walk(steps, total, log, { pick }, async () => { await settle(); check() })

    // Everything is answered now, so every text must be kept, and every request must have had one ending.
    const isQuiet = () => app.waiting.length === 0 && notes.every(({ editor, newest }) =>
      ["disk", "memory", "idle"].includes(editor.status) || (newest === null && editor.status === "refused"))
    for (let round = 0; round < 40 && !isQuiet(); round++) {
      while (app.waiting.length) await answer(app.waiting[0], "answered")
      await timers.advance(2_500)
      for (const note of notes) {
        if (["conflict", "refused"].includes(note.editor.status)) {
          note.isKnown = true
          note.newest = `last ${++texts}`
          void note.editor.overwrite(note.newest)
        } else void note.editor.flush()
      }
      await settle()
      check()
    }
    assert.ok(isQuiet(), `no quiet end: ${notes.map(({ editor }) => editor.status)}`)
    for (const { key, newest, outside } of notes) {
      if (!outside) assert.equal(app.drafts.get(key)?.text ?? null, newest, `the last text of "${key}" is gone`)
    }
    for (const { id, expected, outcome } of requests) assert.equal(outcome, expected ?? "timeout", `request ${id}`)
    const acks = app.posted.filter(({ type }) => type === "navigated").map((message) => message.seq)
    assert.deepEqual(acks, [...new Set(acks)].sort((a, b) => a - b), "an answer came twice or in the wrong order")
    if (lastNavigate) assert.equal(acks.at(-1), lastNavigate.seq, "the last tab got no answer")

    // The end of the page with a save and a request on their way. The next page has the same address and the same keys.
    void notes[1].editor.overwrite("the last word")
    const ending = client.request("echo", { id: -1 }).then(() => "answered", (error) => error.code)
    await settle()
    client.dispose() // It may still say that nobody keeps the text of a waiting editor. That is the last word.
    isOver = true
    assert.equal(await ending, "closed")
    assert.deepEqual([page.listeners, timers.size], [0, 0], "a listener or a timer outlived the client")

    const nextApp = new App(`${seed}-next`)
    const next = api.createShellClient({ bridge: () => nextApp.bridge, target: page, tabs: ["notes"] })
    assert.equal(await next.ready, "native")
    const editor = next.draft("a")
    const loading = editor.load()
    await settle()
    while (nextApp.waiting.length) { const { message, answer } = nextApp.waiting.shift(); answer(nextApp.run(message)) }
    assert.equal(await loading, null, "a draft of the first session is in the second")
    editor.update("the next text")
    const flushed = editor.flush()
    await settle()
    while (app.waiting.length) { log.counts.stale++; await answer(app.waiting[0], "answered") }
    news({ ...own({ type: "navigate", tab: "notes" }) })
    assert.equal(nextApp.waiting.length, 1, "the first page changed the save of the second")
    const { message, answer: reply } = nextApp.waiting.shift()
    reply(nextApp.run(message))
    assert.equal(await flushed, "disk")
    assert.deepEqual([...nextApp.drafts.values()].map(({ text }) => text), ["the next text"])
    const fault = [...app.faults, ...nextApp.faults][0]
    assert.equal(fault, undefined, fault)
    assert.deepEqual(nextApp.posted, [], "the second page answered a message for the first")
    next.dispose()
    assert.deepEqual([page.listeners, timers.size], [0, 0])
    log.counts.reused++
  } finally {
    globalThis.setTimeout = realSet
    globalThis.clearTimeout = realClear
  }
}

// MARK: The place in a long text

async function placeWalk({ keepPlace }, seed, total, log) {
  const rng = mulberry32(seed ^ 0x2545f491)
  const { below, pick, chance } = chooser(rng)
  const area = new Area({ length: 6_000 + below(16_000), bar: pick([0, 15]) })
  keepPlace(area, area.options)
  let part = 0 // Where the person was last.
  const end = () => area.scrollHeight - area.clientHeight
  const isStill = (top, what) => assert.equal(area.scrollTop, Math.min(top, end()), what)
  const turn = () => Object.assign(area, pick([{ width: 390, height: 400 }, { width: 844, height: 180 }, { width: 500, height: 640 }, { width: 1_024, height: 500 }]))
  const shape = () => `${area.clientWidth} ${area.font}`

  // The first frame has not come yet.
  if (chance(0.5)) { area.scrollTop = below(end()); part = area.place; area.frame() }

  const steps = {
    scroll: { often: 4, run() { area.rest(); area.scrollTop = below(end() + 1); part = area.place; area.rest() } },
    turn: {
      often: 5,
      run() {
        turn()
        if (chance(0.3)) area.font = pick([16, 20, 32])
        area.height -= area.font // Larger text needs more room below the field, so its height always changes too.
        area.rest()
        const most = end() / area.scrollHeight
        // Lines of another length do not end at the same words. Two lines are close enough.
        const allowed = 0.03 + (2 * area.font * 1.5) / area.scrollHeight
        assert.ok(Math.abs(area.place - Math.min(part, most)) <= allowed, `a turn moved the text from ${part} to ${area.place}`)
      },
    },
    keyboard: {
      often: 5,
      run() {
        const before = area.scrollTop
        const height = area.height
        area.height = pick([120, 150, 180])
        area.frame()
        isStill(before, "the keyboard moved the text")
        const covered = area.scrollTop
        area.height = height
        area.rest()
        isStill(covered, "the end of the keyboard moved the text")
        if (area.scrollTop !== before) part = area.place
        log.counts.keyboard += 2
      },
    },
    "scroll or type during a turn": {
      often: 5,
      run() {
        area.act(pick(["wheel", "touchmove", "touchend", "keydown", "input"]))
        const old = shape()
        turn()
        const top = below(end() + 1)
        area.scrollTop = top
        for (let frame = 0; frame < 5; frame++) { area.frame(); isStill(top, `a turn moved a person who scrolls, from "${old}"`) }
        part = area.place
        area.rest()
        isStill(top, "the text went back after the person let go")
      },
    },
  }
  await walk(steps, total, log, { pick }, () => assert.ok(Number.isFinite(area.scrollTop)))
}

// MARK: All seeds

/** Runs the walks of each seed. `steps` is for each walk of the model and the client; the text gets a quarter of that. */
export async function runSeeds(apis, { seed, seeds, steps, stopsEarly = false }) {
  const started = performance.now()
  const walks = [["model", modelWalk, apis.model, steps], ["client", clientWalk, apis.client, steps], ["place", placeWalk, apis.place, Math.ceil(steps / 4)]]
  const totals = { steps: 0, skipped: 0, stale: 0, takenBack: 0, kills: 0, keyboard: 0, reused: 0 }
  const kinds = {}
  const failures = []
  let passed = 0
  let fewest = Infinity
  for (let index = 0; index < seeds; index++) {
    const current = (seed + index) >>> 0
    let ofSeed = 0
    let isGood = true
    for (const [name, run, api, total] of walks) {
      const log = createLog()
      try {
        await run(api, current, total, log)
      } catch (error) {
        isGood = false
        failures.push({ seed: current, walk: name, step: log.counts.steps, message: error.message.split("\n")[0], trace: log.trace.slice(-12) })
      }
      ofSeed += log.counts.steps
      for (const key of Object.keys(totals)) totals[key] += log.counts[key]
      for (const [kind, count] of Object.entries(log.kinds)) kinds[`${name}: ${kind}`] = (kinds[`${name}: ${kind}`] ?? 0) + count
      if (!isGood && stopsEarly) break
    }
    if (isGood) { passed++; fewest = Math.min(fewest, ofSeed) }
    if (!isGood && stopsEarly) break
  }
  const shortest = failures.reduce((best, failure) => (!best || failure.step < best.step ? failure : best), null)
  return {
    firstSeed: seed, seeds, passed, failed: new Set(failures.map((failure) => failure.seed)).size, retries: 0, fewestStepsOfASeed: fewest === Infinity ? 0 : fewest,
    totals, kinds, failures, shortest, wallMs: performance.now() - started,
  }
}
