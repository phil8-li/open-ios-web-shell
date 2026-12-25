import test from "node:test"
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { gzipSync } from "node:zlib"
import {
  ShellRequestError,
  createShellClient,
  textMetrics,
} from "./dist/client.js"

const HERE = dirname(fileURLToPath(import.meta.url))
const ENC = new TextEncoder()

function utf8Bytes(s) {
  return ENC.encode(s).byteLength
}

/** Counts as `MessageMeter` in RequestCenter.swift does. */
function measureAppBytes(v, max, depth = 1, acc = { n: 0, values: 0 }) {
  if (++acc.values > max) return "too-large"
  if (v == null) return "ok"
  const t = typeof v
  if (t === "string") {
    if (v.length > max - acc.n) return "too-large"
    acc.n += utf8Bytes(v)
    return acc.n > max ? "too-large" : "ok"
  }
  if (t === "number") {
    if (!Number.isFinite(v)) return "invalid"
    acc.n += 8
    return acc.n > max ? "too-large" : "ok"
  }
  if (t === "boolean") {
    acc.n += 8
    return acc.n > max ? "too-large" : "ok"
  }
  if (t === "object" && depth > 32) return "invalid"
  if (Array.isArray(v)) {
    for (const x of v) {
      const r = measureAppBytes(x, max, depth + 1, acc)
      if (r !== "ok") return r
    }
    return "ok"
  }
  if (t === "object") {
    for (const [k, val] of Object.entries(v)) {
      if (val === undefined) continue
      if (k.length > max - acc.n) return "too-large"
      acc.n += utf8Bytes(k)
      if (acc.n > max) return "too-large"
      const r = measureAppBytes(val, max, depth + 1, acc)
      if (r !== "ok") return r
    }
    return "ok"
  }
  return "invalid"
}

class MockTarget {
  constructor() {
    this.listeners = new Map()
    this.visibilityState = "visible"
  }
  addEventListener(type, fn) {
    let set = this.listeners.get(type)
    if (!set) { set = new Set(); this.listeners.set(type, set) }
    set.add(fn)
  }
  removeEventListener(type, fn) {
    const set = this.listeners.get(type)
    if (!set) return
    set.delete(fn)
    if (set.size === 0) this.listeners.delete(type)
  }
  dispatch(type, event = {}) {
    const set = this.listeners.get(type)
    if (!set) return
    for (const fn of [...set]) fn(event)
  }
  listenerCount() {
    let n = 0
    for (const set of this.listeners.values()) n += set.size
    return n
  }
}

function deferred() {
  let resolve, reject
  const promise = new Promise((res, rej) => { resolve = res; reject = rej })
  return { promise, resolve, reject }
}

/** Follows PLAN.md sections 5 and 7. */
class FakeApp {
  constructor(opts = {}) {
    this.epoch = opts.epoch ?? "e1"
    this.tab = opts.tab ?? "notes"
    this.tabs = opts.tabs ?? ["home", "notes"]
    this.isShared = opts.isShared ?? false
    this.capabilities = opts.capabilities ?? ["navigation", "requests", "drafts", "menu", "action", "lifecycle", "insets", "theme", "viewport", "chrome"]
    this.lifecycle = opts.lifecycle ?? "active"
    this.visible = opts.visible ?? true
    this.methods = opts.methods ?? ["echo"]
    this.backgroundMethods = new Set(opts.backgroundMethods ?? [])
    this.messageBytes = opts.messageBytes ?? 1_114_112
    this.draftBytes = opts.draftBytes ?? 65_536
    this.totalDraftBytes = opts.totalDraftBytes ?? 1_048_576
    this.maxEntries = opts.maxEntries ?? 100
    this.concurrentRequests = opts.concurrentRequests ?? 16
    this.draftsEnabled = opts.draftsEnabled ?? true
    this.storedMode = opts.storedMode ?? "memory"
    this.storageError = opts.storageError ?? null
    this.now = opts.now ?? (() => "2026-12-23T00:00:00Z")
    this.connected = false
    this.posted = []
    this.drafts = new Map()
    this.revisions = new Map()
    this.open = new Map()
    this.handlers = opts.handlers ?? {
      echo: (params) => params ?? {},
    }
    this.intercept = opts.intercept ?? null
    this.lastClean = null
  }

  draftKey(tab, key) {
    return `${tab}\0${key}`
  }

  get place() {
    return this.storageError ? "memory" : this.storedMode
  }

  totalBytes() {
    let total = 0
    for (const r of this.drafts.values()) total += utf8Bytes(r.text)
    return total
  }

  getDraft(tab, key) {
    return this.drafts.get(this.draftKey(tab, key)) ?? null
  }

  hostSave(tab, key, text) {
    const dk = this.draftKey(tab, key)
    const rev = (this.revisions.get(dk) ?? 0) + 1
    this.revisions.set(dk, rev)
    const rec = { text, revision: rev, savedAt: this.now() }
    this.drafts.set(dk, rec)
    return rec
  }

  hostRemove(tab, key) {
    const dk = this.draftKey(tab, key)
    const rev = (this.revisions.get(dk) ?? 0) + 1
    this.revisions.set(dk, rev)
    this.drafts.delete(dk)
    return rev
  }

  err(code, message) {
    return { ok: false, error: { code, message } }
  }

  receive(msg) {
    if (this.intercept) {
      const custom = this.intercept(msg, () => this._receive(msg))
      if (custom !== undefined) return custom
    }
    return this._receive(msg)
  }

  _receive(msg) {
    if (!msg || typeof msg !== "object" || Array.isArray(msg)) {
      return Promise.resolve(this.err("invalid", "Message must be an object."))
    }
    if (msg.version !== 2) {
      return Promise.resolve(this.err("invalid", "Version must be 2."))
    }
    const { type, id, epoch, method, params } = msg
    if (type !== "request" && type !== "cancel") {
      return Promise.resolve(this.err("invalid", "Type must be request or cancel."))
    }
    if (typeof id !== "string" || id.length < 1 || id.length > 64) {
      return Promise.resolve(this.err("invalid", "Request id must be 1 to 64 characters."))
    }
    const sz = measureAppBytes(msg, this.messageBytes)
    if (sz === "too-large") return Promise.resolve(this.err("too-large", "Message exceeds messageBytes."))
    if (sz === "invalid") return Promise.resolve(this.err("invalid", "Message exceeds depth limit or has invalid values."))
    if (epoch !== this.epoch) {
      return Promise.resolve(this.err("stale-document", "Document epoch does not match."))
    }

    if (type === "cancel") {
      if (!this.connected) return Promise.resolve(this.err("not-connected", "Send shell.hello first."))
      const open = this.open.get(id)
      if (!open || open.isDraft) return Promise.resolve({ ok: true, value: { cancelled: false } })
      this.open.delete(id)
      open.resolve(this.err("cancelled", "Cancelled by page."))
      return Promise.resolve({ ok: true, value: { cancelled: true } })
    }

    if (typeof method !== "string" || method.length < 1 || method.length > 128) {
      return Promise.resolve(this.err("invalid", "Method name must be 1 to 128 characters."))
    }
    if (method === "shell.hello") {
      this.connected = true
      return Promise.resolve({
        ok: true,
        value: {
          version: 2,
          lifecycle: this.lifecycle,
          visible: this.visible,
          methods: [...this.methods],
          limits: {
            messageBytes: this.messageBytes,
            draftBytes: this.draftsEnabled ? this.draftBytes : 0,
            concurrentRequests: this.concurrentRequests,
          },
        },
      })
    }
    if (!this.connected) {
      return Promise.resolve(this.err("not-connected", "Send shell.hello first."))
    }
    if (params !== undefined && (typeof params !== "object" || params === null || Array.isArray(params))) {
      return Promise.resolve(this.err("invalid", "Params must be an object."))
    }
    const p = params ?? {}

    if (method.startsWith("shell.") || method.startsWith("draft.")) {
      if (!this.draftsEnabled || !["draft.load", "draft.save", "draft.remove"].includes(method)) {
        return Promise.resolve(this.err("unsupported", `Method "${method}" is not supported.`))
      }
      if (typeof p.key !== "string" || p.key.length > 256) {
        return Promise.resolve(this.err("invalid", "Draft key must be 0 to 256 characters."))
      }
      const tab = p.tab ?? this.tab
      if (typeof tab !== "string" || !this.tabs.includes(tab) || (!this.isShared && tab !== this.tab)) {
        return Promise.resolve(this.err("invalid", `Tab "${tab}" is not owned by this web view.`))
      }
      const dk = this.draftKey(tab, p.key)
      const currentRev = this.revisions.get(dk) ?? 0
      const stored = this.drafts.get(dk) ?? null

      if (method === "draft.load") {
        if (!stored) return Promise.resolve({ ok: true, value: { found: false, revision: currentRev } })
        return Promise.resolve({ ok: true, value: { found: true, text: stored.text, revision: stored.revision, savedAt: stored.savedAt, stored: this.place } })
      }
      if (method === "draft.remove") {
        this.lastClean = p.clean === true
        const nextRev = currentRev + 1
        this.revisions.set(dk, nextRev)
        this.drafts.delete(dk)
        return Promise.resolve({ ok: true, value: { revision: nextRev } })
      }
      if (typeof p.text !== "string" || typeof p.base !== "number" || !Number.isSafeInteger(p.base) || p.base < 0) {
        return Promise.resolve(this.err("invalid", "draft.save requires string text and non-negative integer base."))
      }
      this.lastClean = p.clean === true
      if (stored && stored.text === p.text) {
        return Promise.resolve({
          ok: true,
          value: {
            status: "saved",
            revision: stored.revision,
            stored: this.storageError ? "memory" : this.storedMode,
            ...(this.storageError ? { storageError: this.storageError } : {}),
          },
        })
      }
      if (p.base !== currentRev) {
        return Promise.resolve({
          ok: true,
          value: {
            status: "conflict",
            revision: currentRev,
            current: stored ? { text: stored.text, revision: stored.revision, savedAt: stored.savedAt, stored: this.place } : null,
          },
        })
      }
      const size = utf8Bytes(p.text)
      if (size > this.draftBytes) {
        return Promise.resolve({
          ok: true,
          value: { status: "refused", revision: currentRev, limit: "entry-bytes", size, max: this.draftBytes },
        })
      }
      const prevBytes = stored ? utf8Bytes(stored.text) : 0
      const nextTotal = this.totalBytes() - prevBytes + size
      if (nextTotal > this.totalDraftBytes) {
        return Promise.resolve({
          ok: true,
          value: { status: "refused", revision: currentRev, limit: "total-bytes", size: nextTotal, max: this.totalDraftBytes },
        })
      }
      if (!stored && this.drafts.size >= this.maxEntries) {
        return Promise.resolve({
          ok: true,
          value: { status: "refused", revision: currentRev, limit: "entries", size: this.drafts.size + 1, max: this.maxEntries },
        })
      }
      const nextRev = currentRev + 1
      this.revisions.set(dk, nextRev)
      this.drafts.set(dk, { text: p.text, revision: nextRev, savedAt: this.now() })
      return Promise.resolve({
        ok: true,
        value: {
          status: "saved",
          revision: nextRev,
          stored: this.storageError ? "memory" : this.storedMode,
          ...(this.storageError ? { storageError: this.storageError } : {}),
        },
      })
    }

    if (!this.methods.includes(method)) {
      return Promise.resolve(this.err("unsupported", `Method "${method}" is not supported.`))
    }
    if (this.open.size >= this.concurrentRequests) {
      return Promise.resolve(this.err("busy", "Too many concurrent requests."))
    }
    if ((!this.visible || this.lifecycle !== "active") && !this.backgroundMethods.has(method)) {
      return Promise.resolve(this.err("inactive", "Page is not active or visible."))
    }

    const handler = this.handlers[method]
    const d = deferred()
    const entry = { isDraft: false, resolve: (val) => { this.open.delete(id); d.resolve(val) } }
    this.open.set(id, entry)
    Promise.resolve()
      .then(() => handler(p, { id, method }))
      .then(
        (value) => { if (this.open.has(id)) entry.resolve({ ok: true, value }) },
        (e) => {
          if (!this.open.has(id)) return
          if (e && typeof e.code === "string") entry.resolve(this.err(e.code, e.message || "Provider error."))
          else entry.resolve(this.err("failed", "Provider failed."))
        },
      )
    return d.promise
  }

  endDocument() {
    for (const [id, entry] of [...this.open.entries()]) {
      if (!entry.isDraft) entry.resolve(this.err("cancelled", "Document ended."))
    }
  }

  teardown() {
    for (const [, entry] of [...this.open.entries()]) {
      entry.resolve(this.err("closed", "Shell closed."))
    }
  }

  bridge(extra = {}) {
    return Object.freeze({
      platform: "ios",
      version: 2,
      supportedVersions: Object.freeze([1, 2]),
      epoch: this.epoch,
      capabilities: Object.freeze([...this.capabilities]),
      postMessage: (m) => { this.posted.push(m) },
      request: (m) => this.receive(m),
      ...extra,
    })
  }
}

function matchesExpected(actual, expected) {
  if (expected === null || typeof expected !== "object") {
    assert.deepEqual(actual, expected)
    return
  }
  if (Array.isArray(expected)) {
    assert.deepEqual(actual, expected)
    return
  }
  assert.equal(typeof actual, "object")
  assert.notEqual(actual, null)
  for (const [k, v] of Object.entries(expected)) {
    matchesExpected(actual[k], v)
  }
}

// 1. Prove FakeApp against all 22 contract steps in fixtures/requests.json.
test("FakeApp passes all 22 steps of fixtures/requests.json", async () => {
  const fixture = JSON.parse(readFileSync(join(HERE, "fixtures/requests.json"), "utf8"))
  assert.equal(fixture.steps.length, 22)
  const app = new FakeApp({
    epoch: "e1",
    tab: "notes",
    tabs: ["home", "notes"],
    draftBytes: 32,
    storedMode: "memory",
    now: () => "2026-12-23T00:00:00Z",
  })
  for (const step of fixture.steps) {
    const reply = await app.receive(step.request)
    matchesExpected(reply, step.reply)
    if (step.reply.ok === false) {
      assert.equal(typeof reply.error.message, "string")
      assert.ok(reply.error.message.length > 0, `empty error message in step: ${step.name}`)
    }
  }
})

// 2. Connect tests
test("connect: no bridge gives web mode immediately", async () => {
  const modes = []
  const target = new MockTarget()
  const client = createShellClient({ bridge: () => undefined, target, onMode: (m) => modes.push(m) })
  assert.equal(client.mode, "web")
  assert.equal(client.info, null)
  assert.equal(await client.ready, "web")
  assert.deepEqual(modes, [])
  assert.equal(target.listenerCount(), 0)
  await assert.rejects(() => client.request("echo"), (e) => e instanceof ShellRequestError && e.code === "no-shell")
  const draft = client.draft("k")
  draft.update("hello")
  assert.equal(await draft.flush(), "unsaved")
  await assert.rejects(() => draft.load(), (e) => e instanceof ShellRequestError && e.code === "no-shell")
  client.dispose()
})

test("connect: 0.1.0 bridge without request posts handshake, mode native, info null", async () => {
  const posted = []
  const target = new MockTarget()
  const bridge = Object.freeze({
    platform: "ios",
    version: 2,
    supportedVersions: [1, 2],
    epoch: "e-old",
    capabilities: ["navigation", "menu"],
    postMessage: (m) => posted.push(m),
  })
  const events = []
  const navs = []
  const client = createShellClient({
    bridge: () => bridge,
    target,
    tabs: ["home", "notes"],
    onNavigate: (tab) => { navs.push(tab) },
    onEvent: (ev) => events.push(ev),
  })
  assert.equal(client.mode, "native")
  assert.equal(client.info, null)
  assert.equal(await client.ready, "native")
  assert.equal(posted.length, 1)
  assert.deepEqual(posted[0], { version: 2, epoch: "e-old", type: "handshake", supportedVersions: [1, 2] })

  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e-old", type: "navigate", tab: "notes", seq: 1 } })
  await Promise.resolve()
  assert.deepEqual(navs, ["notes"])
  assert.deepEqual(posted[1], { version: 2, epoch: "e-old", type: "navigated", tab: "notes", seq: 1 })

  await assert.rejects(() => client.request("echo"), (e) => e instanceof ShellRequestError && e.code === "no-shell")
  const draft = client.draft("a")
  draft.update("typed")
  assert.equal(await draft.flush(), "unsaved")
  client.dispose()
  assert.equal(target.listenerCount(), 0)
})

test("connect: slow hello before and after timeout, and rejected hello promise", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const target = new MockTarget()
  const hold = deferred()
  const app = new FakeApp({
    intercept: (msg, next) => msg.method === "shell.hello" ? hold.promise.then(() => next()) : undefined,
  })
  const modes = []
  const client = createShellClient({
    bridge: () => app.bridge(),
    target,
    timeoutMs: 100,
    onMode: (m) => modes.push(m),
  })
  assert.equal(client.mode, "connecting")
  t.mock.timers.tick(50)
  assert.equal(client.mode, "connecting")
  hold.resolve()
  assert.equal(await client.ready, "native")
  assert.equal(client.mode, "native")
  assert.deepEqual(modes, ["native"])
  assert.equal(client.info?.limits.concurrentRequests, 16)
  client.dispose()

  // After timeout: mode -> web, ready resolves web; late ok changes mode -> native and calls onMode; ready stays web.
  const hold2 = deferred()
  const app2 = new FakeApp({
    intercept: (msg, next) => msg.method === "shell.hello" ? hold2.promise.then(() => next()) : undefined,
  })
  const modes2 = []
  const statuses2 = []
  const client2 = createShellClient({
    bridge: () => app2.bridge(),
    target,
    timeoutMs: 100,
    onMode: (m) => modes2.push(m),
  })
  const ed2 = client2.draft("k", { onStatus: (s) => statuses2.push(s) })
  t.mock.timers.tick(100)
  assert.equal(await client2.ready, "web")
  assert.equal(client2.mode, "web")
  assert.deepEqual(modes2, ["web"])
  ed2.update("saved-after-late-hello")
  assert.equal(await ed2.flush(), "unsaved")

  hold2.resolve()
  await new Promise((r) => queueMicrotask(r))
  await new Promise((r) => queueMicrotask(r))
  await new Promise((r) => queueMicrotask(r))
  assert.equal(client2.mode, "native")
  assert.deepEqual(modes2, ["web", "native"])
  assert.equal(await client2.ready, "web")
  // Late hello triggered saving unsaved text.
  await ed2.flush()
  assert.equal(app2.getDraft("notes", "k")?.text, "saved-after-late-hello")
  client2.dispose()

  // Rejected hello promise -> web
  const modes3 = []
  const badBridge = app.bridge({ request: () => Promise.reject(new Error("gone")) })
  const client3 = createShellClient({ bridge: () => badBridge, target, onMode: (m) => modes3.push(m) })
  assert.equal(await client3.ready, "web")
  assert.equal(client3.mode, "web")
  assert.deepEqual(modes3, ["web"])
  client3.dispose()
  assert.equal(target.listenerCount(), 0)
})

test("connect: events before hello answer, rejected messages, navigate sequencing and callback errors", async () => {
  const target = new MockTarget()
  const hold = deferred()
  const app = new FakeApp({
    intercept: (msg, next) => msg.method === "shell.hello" ? hold.promise.then(() => next()) : undefined,
  })
  const events = []
  const rejected = []
  const navGates = []
  const client = createShellClient({
    bridge: () => app.bridge(),
    target,
    tabs: ["home", "notes"],
    onEvent: (ev) => events.push(ev),
    onRejected: (m) => rejected.push(m),
    onNavigate: (tab) => {
      const d = deferred()
      navGates.push({ tab, d })
      return d.promise
    },
  })

  // Events arrive BEFORE hello answers!
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "menu", seq: 1 } })
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "rejected", of: "action", reason: "inactive", ref: 7 } })
  // Invalid rejected messages are ignored (wrong version, wrong epoch, empty of, negative ref)
  target.dispatch("webshell:message", { detail: { version: 1, epoch: "e1", type: "rejected", of: "action", reason: "inactive" } })
  target.dispatch("webshell:message", { detail: { version: 3, epoch: "e1", type: "rejected", of: "action", reason: "inactive" } })
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "wrong", type: "rejected", of: "action", reason: "inactive" } })
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "rejected", of: "", reason: "inactive" } })
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "rejected", of: "action", reason: "inactive", ref: -1 } })

  assert.equal(events.length, 1)
  assert.equal(events[0].type, "menu")
  assert.deepEqual(rejected, [{ of: "action", reason: "inactive", ref: 7 }])

  // Two navigate events: newer supersedes older; only newer is acknowledged.
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "navigate", tab: "home", seq: 2 } })
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "navigate", tab: "notes", seq: 3 } })
  navGates[0].d.resolve()
  await Promise.resolve()
  assert.equal(app.posted.length, 0)
  navGates[1].d.resolve()
  await Promise.resolve()
  assert.deepEqual(app.posted, [{ version: 2, epoch: "e1", type: "navigated", tab: "notes", seq: 3 }])

  hold.resolve()
  assert.equal(await client.ready, "native")
  client.dispose()

  // Callback errors are reported via queueMicrotask and never stop the client.
  const reported = []
  const origQM = globalThis.queueMicrotask
  globalThis.queueMicrotask = (fn) => {
    origQM(() => {
      try { fn() } catch (e) { reported.push(e) }
    })
  }
  try {
    const appErr = new FakeApp()
    let modeCalls = 0
    let eventCalls = 0
    const errClient = createShellClient({
      bridge: () => appErr.bridge(),
      target,
      tabs: ["home", "notes"],
      onMode: () => { modeCalls++; throw new Error("mode-boom") },
      onEvent: () => { eventCalls++; throw new Error("event-boom") },
      onRejected: () => { throw new Error("rejected-boom") },
      onNavigate: (tab) => tab === "home" ? (() => { throw new Error("nav-sync-boom") })() : Promise.reject(new Error("nav-async-boom")),
    })
    assert.equal(await errClient.ready, "native")
    target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "menu", seq: 1 } })
    target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "rejected", of: "action", reason: "inactive" } })
    target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "navigate", tab: "home", seq: 2 } })
    target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "navigate", tab: "notes", seq: 3 } })
    const edErr = errClient.draft("err", { onStatus: () => { throw new Error("status-boom") } })
    edErr.update("ok")
    assert.equal(await edErr.flush(), "memory")
    // Client still processes later events and requests cleanly.
    target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "menu", seq: 4 } })
    assert.deepEqual(await errClient.request("echo", { stillAlive: true }), { stillAlive: true })
    await new Promise((r) => origQM(() => origQM(r)))
    assert.equal(modeCalls, 1)
    assert.equal(eventCalls, 2)
    assert.equal(appErr.posted.length, 0) // throwing onNavigate never acknowledges
    const msgs = reported.map((e) => e.message)
    for (const expected of ["mode-boom", "event-boom", "rejected-boom", "nav-sync-boom", "nav-async-boom", "status-boom"]) {
      assert.ok(msgs.includes(expected), `expected reported error ${expected}, saw ${JSON.stringify(msgs)}`)
    }
    errClient.dispose()
  } finally {
    globalThis.queueMicrotask = origQM
  }
  assert.equal(target.listenerCount(), 0)
})

test("connect: Back (pageshow persisted) re-sends hello and saves editor text; two clients in one page", async () => {
  const target = new MockTarget()
  let hellos = 0
  const app = new FakeApp({
    intercept: (msg, next) => {
      if (msg.method === "shell.hello") hellos++
      return undefined
    },
  })
  const b = app.bridge()
  const c1 = createShellClient({ bridge: () => b, target })
  const c2 = createShellClient({ bridge: () => b, target })
  assert.equal(await c1.ready, "native")
  assert.equal(await c2.ready, "native")
  assert.equal(hellos, 2)

  // Both clients send concurrent requests without id collision.
  const [r1, r2] = await Promise.all([c1.request("echo", { from: 1 }), c2.request("echo", { from: 2 })])
  assert.deepEqual(r1, { from: 1 })
  assert.deepEqual(r2, { from: 2 })

  const ed = c1.draft("note")
  ed.update("before-back")
  // pagehide triggers immediate save; open request stays untouched.
  const slowGate = deferred()
  app.handlers.slow = () => slowGate.promise
  app.methods = ["echo", "slow"]
  const openReq = c1.request("slow")
  target.dispatch("pagehide", { persisted: true })
  await ed.flush()
  assert.equal(app.getDraft("notes", "note")?.text, "before-back")

  // Simulate Back via pageshow with persisted: true
  ed.update("after-back")
  target.dispatch("pageshow", { persisted: true })
  await new Promise((r) => setTimeout(r, 10))
  assert.equal(hellos, 4) // both clients re-sent hello
  assert.equal(app.getDraft("notes", "note")?.text, "after-back")

  // Open request was NOT touched by pagehide and resolves when answered!
  slowGate.resolve({ ok: 1 })
  assert.deepEqual(await openReq, { ok: 1 })

  c1.dispose()
  c2.dispose()
  assert.equal(target.listenerCount(), 0)
})

// 3. Requests tests
test("requests: every error code, abort before/during/after, 16 open, late answer after cancel, dispose", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const target = new MockTarget()
  const gates = new Map()
  const cancels = []
  const app = new FakeApp({
    messageBytes: 512,
    methods: ["echo", "hold", "failErr"],
    handlers: {
      echo: (p) => p,
      hold: (_p, ctx) => {
        const d = deferred()
        gates.set(ctx.id, d)
        return d.promise
      },
      failErr: () => { throw new Error("boom") },
    },
    intercept: (msg) => {
      if (msg.type === "cancel") cancels.push(msg.id)
      return undefined
    },
  })
  const client = createShellClient({ bridge: () => app.bridge(), target })
  assert.equal(await client.ready, "native")

  // unsupported
  await assert.rejects(() => client.request("nope"), (e) => e instanceof ShellRequestError && e.code === "unsupported")
  // too-large (client-side check before sending)
  await assert.rejects(() => client.request("echo", { big: "a".repeat(600) }), (e) => e instanceof ShellRequestError && e.code === "too-large")
  // invalid (nesting depth > 32)
  let deep = { x: 1 }
  for (let i = 0; i < 35; i++) deep = { next: deep }
  await assert.rejects(() => client.request("echo", deep), (e) => e instanceof ShellRequestError && e.code === "invalid")
  // failed
  await assert.rejects(() => client.request("failErr"), (e) => e instanceof ShellRequestError && e.code === "failed")
  // inactive
  app.visible = false
  await assert.rejects(() => client.request("echo"), (e) => e instanceof ShellRequestError && e.code === "inactive")
  app.visible = true
  // stale-document
  app.epoch = "e2"
  await assert.rejects(() => client.request("echo"), (e) => e instanceof ShellRequestError && e.code === "stale-document")
  app.epoch = "e1"
  // not-connected
  app.connected = false
  await assert.rejects(() => client.request("echo"), (e) => e instanceof ShellRequestError && e.code === "not-connected")
  app.connected = true

  // Abort BEFORE send: sends nothing
  const pre = new AbortController()
  pre.abort()
  const openBefore = gates.size
  await assert.rejects(() => client.request("hold", {}, { signal: pre.signal }), (e) => e instanceof ShellRequestError && e.code === "cancelled")
  assert.equal(gates.size, openBefore)

  // Abort DURING request: sends cancel, rejects at once, ignores late answer
  const mid = new AbortController()
  const pMid = client.request("hold", {}, { signal: mid.signal })
  await Promise.resolve()
  const midId = [...gates.keys()].pop()
  mid.abort()
  await assert.rejects(() => pMid, (e) => e instanceof ShellRequestError && e.code === "cancelled")
  assert.ok(cancels.includes(midId))
  gates.get(midId).resolve({ late: true }) // must be ignored cleanly
  await Promise.resolve()

  // Abort AFTER answer: resolved value stays
  const post = new AbortController()
  const resPost = await client.request("echo", { v: 9 }, { signal: post.signal })
  post.abort()
  assert.deepEqual(resPost, { v: 9 })

  // Timeout sends cancel and rejects with timeout
  const pTime = client.request("hold", {}, { timeoutMs: 200 })
  await Promise.resolve()
  const timeId = [...gates.keys()].pop()
  t.mock.timers.tick(200)
  await assert.rejects(() => pTime, (e) => e instanceof ShellRequestError && e.code === "timeout")
  assert.ok(cancels.includes(timeId))

  // App-initiated cancel becomes left-page
  const pLeft = client.request("hold")
  await Promise.resolve()
  app.endDocument()
  await assert.rejects(() => pLeft, (e) => e instanceof ShellRequestError && e.code === "left-page")

  // 16 open requests succeed; 17th gets busy
  gates.clear()
  const batch = Array.from({ length: 16 }, (_, i) => client.request("hold", { i }))
  await Promise.resolve()
  assert.equal(app.open.size, 16)
  await assert.rejects(() => client.request("echo"), (e) => e instanceof ShellRequestError && e.code === "busy")
  for (const d of gates.values()) d.resolve({ done: true })
  const results = await Promise.all(batch)
  assert.equal(results.length, 16)

  // dispose with open requests rejects them with closed
  gates.clear()
  const pOpen = client.request("hold")
  await Promise.resolve()
  client.dispose()
  await assert.rejects(() => pOpen, (e) => e instanceof ShellRequestError && e.code === "closed")
  await assert.rejects(() => client.request("echo"), (e) => e instanceof ShellRequestError && e.code === "closed")

  // True late answer after abort and timeout: bridge resolves the original promise AFTER cancel.
  const rawGates = []
  const rawCancels = []
  const appLate = new FakeApp({
    intercept: (msg) => {
      if (msg.type === "cancel") { rawCancels.push(msg.id); return Promise.resolve({ ok: true, value: { cancelled: true } }) }
      if (msg.method === "echo") { const g = deferred(); rawGates.push(g); return g.promise }
      return undefined
    },
  })
  const cLate = createShellClient({ bridge: () => appLate.bridge(), target })
  await cLate.ready
  const acLate = new AbortController()
  const settledLate = []
  const pLateAbort = cLate.request("echo", {}, { signal: acLate.signal }).then(() => settledLate.push("ok"), (e) => settledLate.push(e.code))
  const pLateTime = cLate.request("echo", {}, { timeoutMs: 50 }).then(() => settledLate.push("ok"), (e) => settledLate.push(e.code))
  acLate.abort()
  t.mock.timers.tick(50)
  await Promise.all([pLateAbort, pLateTime])
  assert.equal(rawGates.length, 2)
  assert.equal(rawCancels.length, 2)
  rawGates[0].resolve({ ok: true, value: { late: 1 } })
  rawGates[1].resolve({ ok: false, error: { code: "failed", message: "late" } })
  await Promise.resolve(); await Promise.resolve()
  assert.deepEqual(settledLate, ["cancelled", "timeout"])
  cLate.dispose()
  assert.equal(target.listenerCount(), 0)
})

// 4. Drafts tests
test("drafts: same pair returns same editor; different options throw TypeError", async () => {
  const target = new MockTarget()
  const app = new FakeApp()
  const client = createShellClient({ bridge: () => app.bridge(), target })
  await client.ready
  const onStatus = () => {}
  const e1 = client.draft("chat", { coversPage: true, delayMs: 100, onStatus })
  assert.equal(client.draft("chat"), e1)
  assert.equal(client.draft("chat", { coversPage: true, delayMs: 100, onStatus }), e1)
  assert.throws(() => client.draft("chat", { coversPage: false }), TypeError)
  assert.throws(() => client.draft("chat", { coversPage: true, delayMs: 500, onStatus }), TypeError)
  assert.throws(() => client.draft("chat", { coversPage: true, delayMs: 100, onStatus: () => {} }), TypeError)
  // Different tab is a different editor
  const e2 = client.draft("chat", { tab: "home", coversPage: false })
  assert.notEqual(e1, e2)
  client.dispose()
})

test("drafts: fast typing during slow save has at most 1 in flight and stores newest text", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const target = new MockTarget()
  let inFlight = 0
  let maxInFlight = 0
  const saveGates = []
  const app = new FakeApp({
    storedMode: "disk",
    intercept: (msg, next) => {
      if (msg.method !== "draft.save") return undefined
      inFlight++
      maxInFlight = Math.max(maxInFlight, inFlight)
      const g = deferred()
      saveGates.push({ msg, g, next })
      return g.promise.then((res) => { inFlight--; return res })
    },
  })
  const statuses = []
  const client = createShellClient({ bridge: () => app.bridge(), target })
  await client.ready
  const ed = client.draft("chat", { coversPage: true, delayMs: 250, onStatus: (s) => statuses.push(s) })

  // Type continuously every 200ms -> 1s maxWait triggers first save!
  ed.update("t1")
  t.mock.timers.tick(200)
  ed.update("t2")
  t.mock.timers.tick(200)
  ed.update("t3")
  t.mock.timers.tick(200)
  ed.update("t4")
  t.mock.timers.tick(200)
  ed.update("t5")
  t.mock.timers.tick(200) // hits 1000ms maxWait!
  assert.equal(saveGates.length, 1)
  assert.equal(saveGates[0].msg.params.text, "t5")
  assert.equal(saveGates[0].msg.params.clean, true)

  // Type rapidly while first save is in flight
  ed.update("t6")
  ed.update("t7")
  ed.update("t8")
  assert.equal(saveGates.length, 1)
  assert.equal(maxInFlight, 1)

  // Finish first save -> must NOT emit disk for stale t5, must immediately start saving t8
  saveGates[0].g.resolve(await saveGates[0].next())
  await Promise.resolve(); await Promise.resolve(); await Promise.resolve()
  assert.ok(!statuses.includes("disk"))
  assert.equal(saveGates.length, 2)
  assert.equal(saveGates[1].msg.params.text, "t8")

  saveGates[1].g.resolve(await saveGates[1].next())
  assert.equal(await ed.flush(), "disk")
  // coversPage omitted / false must NEVER send clean: true on save or remove
  const seenParams = []
  const origInt = app.intercept
  app.intercept = (msg) => {
    if (msg.method === "draft.save" || msg.method === "draft.remove") seenParams.push({ method: msg.method, clean: msg.params.clean })
    return undefined
  }
  const edNoCov = client.draft("no-cov")
  edNoCov.update("partial")
  assert.equal(await edNoCov.flush(), "disk")
  assert.equal(app.lastClean, false)
  await edNoCov.clear()
  assert.equal(app.lastClean, false)
  assert.deepEqual(seenParams, [
    { method: "draft.save", clean: undefined },
    { method: "draft.remove", clean: undefined },
  ])
  app.intercept = origInt

  assert.equal(maxInFlight, 1)
  assert.equal(app.getDraft("notes", "chat")?.text, "t8")
  client.dispose()
})

test("drafts: load and a conflict say whether the stored text is on the disk", async () => {
  for (const [app, expected] of [
    [new FakeApp({ storedMode: "disk" }), "disk"],
    [new FakeApp({ storedMode: "memory" }), "memory"],
    [new FakeApp({ storedMode: "disk", storageError: "failed" }), "memory"],
    // An answer without the field promises less, not more.
    [new FakeApp({ storedMode: "disk", intercept: (message, next) => message.method === "draft.load" || message.method === "draft.save"
      ? next().then((reply) => {
        const { stored: _, ...value } = reply.value.current ?? reply.value
        return { ok: true, value: reply.value.current ? { ...reply.value, current: value } : message.method === "draft.load" ? value : reply.value }
      })
      : undefined }), "memory"],
  ]) {
    app.hostSave(app.tab, "note", "from the app")
    const details = []
    const client = createShellClient({ bridge: () => app.bridge(), target: new MockTarget() })
    const draft = client.draft("note", { onStatus: (status, detail) => details.push([status, detail]) })
    draft.update("typed first")
    assert.equal(await draft.flush(), "conflict")
    assert.equal(details.at(-1)[1].current.stored, expected)
    assert.deepEqual(await draft.load(), { text: "from the app", revision: 1, savedAt: app.getDraft(app.tab, "note").savedAt, stored: expected })
    client.dispose()
  }
})

test("drafts: own save with lost answer recovers; real conflict waits for overwrite or load", async () => {
  const target = new MockTarget()
  let loseNext = true
  const app = new FakeApp({
    storedMode: "disk",
    intercept: (msg, next) => {
      if (msg.method === "draft.save" && loseNext) {
        loseNext = false
        // App saves it, then reply is lost (timeout/failed)!
        return next().then(() => ({ ok: false, error: { code: "timeout", message: "lost reply" } }))
      }
      return undefined
    },
  })
  const client = createShellClient({ bridge: () => app.bridge(), target })
  await client.ready
  const details = []
  const ed = client.draft("doc", { onStatus: (s, d) => details.push({ s, d }) })

  // Save "v1": app stores rev 1 = "v1", reply is lost -> status failed
  ed.update("v1")
  assert.equal(await ed.flush(), "failed")
  assert.equal(app.getDraft("notes", "doc")?.text, "v1")

  // User types "v2": client sends base 0, app returns conflict with current.text === "v1" (our own lost save!).
  // Client takes rev 1 and automatically saves "v2" -> disk!
  ed.update("v2")
  assert.equal(await ed.flush(), "disk")
  assert.equal(app.getDraft("notes", "doc")?.text, "v2")
  assert.equal(app.getDraft("notes", "doc")?.revision, 2)

  // Real external conflict: host writes rev 3 = "from-host"
  app.hostSave("notes", "doc", "from-host")
  ed.update("v3")
  assert.equal(await ed.flush(), "conflict")
  const conflictEvent = details.at(-1)
  assert.equal(conflictEvent.s, "conflict")
  assert.equal(conflictEvent.d.current?.text, "from-host")
  assert.equal(conflictEvent.d.revision, 3)

  // Further update while conflicted does NOT overwrite!
  ed.update("v4")
  assert.equal(await ed.flush(), "conflict")
  assert.equal(app.getDraft("notes", "doc")?.text, "from-host")

  // overwrite replaces it
  assert.equal(await ed.overwrite("v4"), "disk")
  assert.equal(app.getDraft("notes", "doc")?.text, "v4")

  // Another conflict resolved via load
  app.hostSave("notes", "doc", "host-again")
  ed.update("v5")
  assert.equal(await ed.flush(), "conflict")
  const loaded = await ed.load()
  assert.equal(loaded?.text, "host-again")
  assert.equal(ed.status, "idle")
  ed.update("v6")
  assert.equal(await ed.flush(), "disk")
  assert.equal(app.getDraft("notes", "doc")?.text, "v6")

  client.dispose()
})

test("drafts: a text over the message limit is refused like one over the draft limit, and not sent again", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const app = new FakeApp({ messageBytes: 600, draftBytes: 300, storedMode: "disk" })
  const client = createShellClient({ bridge: () => app.bridge(), target: new MockTarget() })
  await client.ready
  const log = []
  const ed = client.draft("long", { onStatus: (status, detail) => log.push([status, detail]) })
  for (const length of [400, 700]) {
    ed.update("a".repeat(length))
    assert.equal(await ed.flush(), "refused", `${length} bytes`)
    assert.equal(log.at(-1)[1].limit, "entry-bytes")
    assert.equal(log.at(-1)[1].size, length)
    assert.equal(log.at(-1)[1].max, 300)
  }
  const count = log.length
  t.mock.timers.tick(5000)
  await new Promise((done) => setImmediate(done))
  assert.equal(log.length, count, "No second try")
  ed.update("short")
  assert.equal(await ed.flush(), "disk")
  client.dispose()
})

test("drafts: a text over the message limit ends as refused also when the app stops answering during the save", async () => {
  let isGone = false, refuse
  const target = new MockTarget()
  const app = new FakeApp({
    draftBytes: 300,
    intercept: (msg) => {
      if (msg.method === "draft.save") return new Promise((done) => { refuse = () => done(app.err("too-large", "")) })
      return isGone ? Promise.reject(new Error("gone")) : undefined
    },
  })
  const client = createShellClient({ bridge: () => app.bridge(), target })
  await client.ready
  const log = []
  const ed = client.draft("long", { onStatus: (status, detail) => log.push([status, detail]) })
  ed.update("a".repeat(400))
  const flushed = ed.flush()
  await new Promise((done) => setImmediate(done))
  isGone = true
  target.dispatch("pageshow", { persisted: true })
  await new Promise((done) => setImmediate(done))
  assert.equal(client.info, null)
  refuse()
  assert.equal(await flushed, "refused")
  assert.deepEqual(log.at(-1)[1], { revision: 0, limit: "entry-bytes", size: 400, max: 300 })
  client.dispose()
})

test("drafts: storageError, refusal and recovery, clear during save, pagehide during save, kill and new client", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const target = new MockTarget()
  const app = new FakeApp({ draftBytes: 10, storedMode: "disk" })
  const client = createShellClient({ bridge: () => app.bridge(), target })
  await client.ready

  // Refusal & recovery
  const log = []
  const ed = client.draft("r", { onStatus: (s, d) => log.push({ s, d }) })
  ed.update("ok")
  assert.equal(await ed.flush(), "disk")
  ed.update("12345678901") // 11 bytes > 10
  assert.equal(await ed.flush(), "refused")
  const ref = log.at(-1)
  assert.equal(ref.d.limit, "entry-bytes")
  assert.equal(ref.d.size, 11)
  assert.equal(ref.d.max, 10)
  assert.equal(app.getDraft("notes", "r")?.text, "ok") // unchanged!
  ed.update("shorter")
  assert.equal(await ed.flush(), "disk")
  assert.equal(app.getDraft("notes", "r")?.text, "shorter")

  // storageError -> memory with detail.error
  app.storageError = "failed"
  ed.update("mem-only")
  assert.equal(await ed.flush(), "memory")
  assert.equal(log.at(-1).d.error, "failed")
  app.storageError = null

  // Failed save retries once after 2s, then waits for next update/flush
  let failSaves = 2
  const origIntercept = app.intercept
  app.intercept = (msg) => {
    if (msg.method === "draft.save" && failSaves > 0) {
      failSaves--
      return Promise.resolve({ ok: false, error: { code: "failed", message: "temp" } })
    }
    return undefined
  }
  ed.update("retry-me")
  assert.equal(await ed.flush(), "failed")
  assert.equal(failSaves, 1)
  t.mock.timers.tick(2000)
  await Promise.resolve(); await Promise.resolve(); await Promise.resolve()
  assert.equal(failSaves, 0) // retried once after 2s
  assert.equal(ed.status, "failed")
  // No second auto-retry after another 2s
  let calls = 0
  app.intercept = (msg) => { if (msg.method === "draft.save") calls++; return undefined }
  t.mock.timers.tick(5000)
  await Promise.resolve()
  assert.equal(calls, 0)
  // Next flush tries again and succeeds
  assert.equal(await ed.flush(), "disk")
  assert.equal(app.getDraft("notes", "r")?.text, "retry-me")

  // clear() during a save in flight: waits for in-flight save, removes draft, next update starts cleanly
  const gate = deferred()
  app.intercept = (msg, next) => {
    if (msg.method === "draft.save") return gate.promise.then(() => next())
    return undefined
  }
  const edClear = client.draft("c", { coversPage: true })
  edClear.update("sending")
  const flushP = edClear.flush()
  await Promise.resolve()
  const clearP = edClear.clear()
  gate.resolve()
  await Promise.all([flushP, clearP])
  assert.equal(app.getDraft("notes", "c"), null)
  assert.equal(edClear.status, "idle")
  app.intercept = origIntercept
  edClear.update("fresh")
  assert.equal(await edClear.flush(), "disk")
  assert.equal(app.getDraft("notes", "c")?.text, "fresh")

  // pagehide during a save in flight + kill and new client
  const gate2 = deferred()
  app.intercept = (msg, next) => {
    if (msg.method === "draft.save" && msg.params.text === "first") return gate2.promise.then(() => next())
    return undefined
  }
  const edHide = client.draft("h")
  edHide.update("first")
  const p1 = edHide.flush()
  await Promise.resolve()
  edHide.update("second")
  target.dispatch("pagehide", { persisted: true })
  gate2.resolve()
  await p1
  await edHide.flush()
  assert.equal(app.getDraft("notes", "h")?.text, "second")

  // Simulate process kill: old client disposed, new client with new epoch loads the saved draft
  client.dispose()
  app.epoch = "e-after-kill"
  app.connected = false
  app.intercept = null
  const client2 = createShellClient({ bridge: () => app.bridge(), target })
  await client2.ready
  const ed2 = client2.draft("h")
  const restored = await ed2.load()
  assert.equal(restored?.text, "second")
  client2.dispose()
  assert.equal(target.listenerCount(), 0)
})

// 5. 10,000 random sequences with seed 20261223
test("property (seed 20261223): 10,000 random sequences preserve draft truth invariant", async () => {
  let state = 20261223 >>> 0
  const rand = () => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0
    return state / 4294967296
  }
  const pick = (n) => Math.floor(rand() * n)

  const target = new MockTarget()
  let pendingSaves = []
  let activeSaves = 0
  let maxActiveSaves = 0
  let seqNum = 0

  const app = new FakeApp({
    storedMode: "disk",
    intercept: (msg, next) => {
      if (msg.method === "draft.save") {
        activeSaves++
        maxActiveSaves = Math.max(maxActiveSaves, activeSaves)
        const d = deferred()
        pendingSaves.push({ msg, next, d })
        return d.promise.finally(() => { activeSaves-- })
      }
      return undefined
    },
  })

  const client = createShellClient({ bridge: () => app.bridge(), target })
  await client.ready
  const ed = client.draft("prop", { delayMs: 0 })
  let newestText = null
  let hostOverwroteAfterConfirm = false
  let everSaved = false
  let memoryOrDiskChecks = 0
  let loadCalls = 0
  let lastLoaded = null
  let staleBeforeLoad = new Set()
  const allTyped = new Set()

  const checkInvariant = () => {
    assert.ok(maxActiveSaves <= 1, `at most 1 save in flight, saw ${maxActiveSaves}`)
    if ((ed.status === "memory" || ed.status === "disk") && !hostOverwroteAfterConfirm) {
      memoryOrDiskChecks++
      const stored = app.getDraft("notes", "prop")
      assert.notEqual(stored, null, "status memory/disk with no stored draft")
      assert.equal(stored.text, newestText, `status ${ed.status} but stored "${stored.text}" !== newest "${newestText}"`)
    }
  }

  for (let step = 0; step < 10_000; step++) {
    const op = pick(9)
    if (op === 0 || op === 1) {
      // update
      const txt = `txt-${++seqNum}`
      newestText = txt
      allTyped.add(txt)
      ed.update(txt)
      if (pick(2) === 0) void ed.flush()
    } else if (op === 2 || op === 3) {
      // answer pending save (disk or memory)
      if (pendingSaves.length > 0) {
        const item = pendingSaves.shift()
        const before = app.getDraft("notes", "prop")?.text ?? null
        app.storedMode = pick(2) === 0 ? "disk" : "memory"
        const res = await item.next()
        const after = app.getDraft("notes", "prop")?.text ?? null
        if (before !== after && before !== null && before === lastLoaded && staleBeforeLoad.has(after)) {
          assert.fail(`text "${after}" typed before load() replaced loaded draft "${before}"`)
        }
        if (res.ok && res.value.status === "saved") hostOverwroteAfterConfirm = false
        item.d.resolve(res)
        everSaved = true
      }
    } else if (op === 4) {
      // lose the answer (app commits it, page receives timeout)
      if (pendingSaves.length > 0) {
        const item = pendingSaves.shift()
        const before = app.getDraft("notes", "prop")?.text ?? null
        await item.next()
        const after = app.getDraft("notes", "prop")?.text ?? null
        if (before !== after && before !== null && before === lastLoaded && staleBeforeLoad.has(after)) {
          assert.fail(`text "${after}" typed before load() replaced loaded draft "${before}"`)
        }
        item.d.resolve({ ok: false, error: { code: "timeout", message: "lost" } })
      }
    } else if (op === 5) {
      // external conflict on app, then resolve via overwrite or load
      if (ed.status === "conflict") {
        if (pick(2) === 0) {
          const txt = `ov-${++seqNum}`
          newestText = txt
          allTyped.add(txt)
          hostOverwroteAfterConfirm = false
          void ed.overwrite(txt)
        } else {
          loadCalls++
          const loaded = await ed.load()
          lastLoaded = loaded?.text ?? null
          staleBeforeLoad = new Set(allTyped)
          hostOverwroteAfterConfirm = false
          if (loaded) newestText = loaded.text
        }
      } else if (pick(3) === 0) {
        app.hostSave("notes", "prop", `host-${++seqNum}`)
        hostOverwroteAfterConfirm = true
      }
    } else if (op === 6) {
      // leave (pagehide) and return (pageshow persisted)
      target.dispatch("pagehide", { persisted: true })
      if (pendingSaves.length > 0 && pick(2) === 0) {
        const item = pendingSaves.shift()
        item.d.resolve({ ok: false, error: { code: "cancelled", message: "left" } })
      }
      target.dispatch("pageshow", { persisted: true })
    } else if (op === 7) {
      // call load() in any state (not only conflict)
      if (pendingSaves.length === 0) {
        loadCalls++
        const loaded = await ed.load()
        lastLoaded = loaded?.text ?? null
        staleBeforeLoad = new Set(allTyped)
        hostOverwroteAfterConfirm = false
      }
    } else {
      // drain microtasks
      await Promise.resolve()
    }
    await Promise.resolve()
    await Promise.resolve()
    checkInvariant()
  }

  // Drain any remaining saves cleanly
  while (pendingSaves.length > 0) {
    const item = pendingSaves.shift()
    const before = app.getDraft("notes", "prop")?.text ?? null
    const res = await item.next()
    const after = app.getDraft("notes", "prop")?.text ?? null
    if (before !== after && before !== null && before === lastLoaded && staleBeforeLoad.has(after)) {
      assert.fail(`text "${after}" typed before load() replaced loaded draft "${before}"`)
    }
    item.d.resolve(res)
    await Promise.resolve()
    await Promise.resolve()
    checkInvariant()
  }
  assert.ok(everSaved, "expected saves to occur")
  assert.ok(loadCalls > 100, `expected load() in many states, got ${loadCalls}`)
  assert.ok(memoryOrDiskChecks > 200, `expected many memory/disk checks, got ${memoryOrDiskChecks}`)
  client.dispose()
  assert.equal(target.listenerCount(), 0)
})

// 6. text-metrics.json & missing Intl.Segmenter & source check
test("textMetrics matches fixtures/text-metrics.json", () => {
  const cases = JSON.parse(readFileSync(join(HERE, "fixtures/text-metrics.json"), "utf8"))
  assert.equal(cases.length, 14)
  for (const c of cases) {
    assert.deepEqual(textMetrics(c.text), {
      utf8Bytes: c.utf8Bytes,
      utf16Units: c.utf16Units,
      codePoints: c.codePoints,
      graphemes: c.graphemes,
    }, `mismatch for ${c.name}`)
  }
})

test("textMetrics throws clearly when Intl.Segmenter is unavailable", () => {
  const out = execFileSync(process.execPath, [
    "--input-type=module",
    "-e",
    `import { textMetrics } from ${JSON.stringify(join(HERE, "dist/client.js"))};
     Object.defineProperty(Intl, "Segmenter", { value: undefined, configurable: true });
     try { textMetrics("hi"); process.exit(2); } catch (e) { console.log(e.message); }`,
  ], { encoding: "utf8" }).trim()
  assert.match(out, /Segmenter/i)
})

test("drafts disabled (draftBytes: 0), visibilitychange hidden saves synchronously, and pagehide saves synchronously", async () => {
  const target = new MockTarget()
  const appDisabled = new FakeApp({ draftsEnabled: false })
  const c0 = createShellClient({ bridge: () => appDisabled.bridge(), target })
  await c0.ready
  assert.equal(c0.info?.limits.draftBytes, 0)
  const d0 = c0.draft("x")
  d0.update("abc")
  assert.equal(await d0.flush(), "unsaved")
  await assert.rejects(() => d0.load(), (e) => e instanceof ShellRequestError && e.code === "unsupported")
  c0.dispose()

  const sentSync = []
  const app = new FakeApp({
    intercept: (msg) => { if (msg.method === "draft.save") sentSync.push(msg.params.text); return undefined },
  })
  const c1 = createShellClient({ bridge: () => app.bridge(), target })
  await c1.ready
  const d1 = c1.draft("sync")
  d1.update("on-hide")
  assert.equal(sentSync.length, 0)
  target.dispatch("pagehide", { persisted: true })
  assert.deepEqual(sentSync, ["on-hide"]) // sent synchronously inside pagehide!
  await d1.flush()

  target.visibilityState = "hidden"
  d1.update("while-hidden")
  assert.deepEqual(sentSync, ["on-hide", "while-hidden"]) // sent immediately while hidden!
  await d1.flush()
  c1.dispose()
  assert.equal(target.listenerCount(), 0)
})

test("source check: dist/client.js has no unload, eval, innerHTML, console, external imports, and stays within +3% size guard", () => {
  const src = readFileSync(join(HERE, "src/client.ts"), "utf8")
  const dist = readFileSync(join(HERE, "dist/client.js"), "utf8")
  const forbidden = /\bunload\b|\beval\b|\binnerHTML\b|\bconsole\b/
  assert.doesNotMatch(src, forbidden)
  assert.doesNotMatch(dist, forbidden)
  const imports = [...dist.matchAll(/from\s+["']([^"']+)["']/g)].map((m) => m[1])
  assert.deepEqual(imports, ["./index.js"])
  const gz = gzipSync(Buffer.from(dist, "utf8")).length
  assert.ok(gz <= 6435, `dist/client.js gzip ${gz} B exceeded +3% size guard (6435 B)`)
  const root = gzipSync(readFileSync(join(HERE, "dist/index.js"))).length
  assert.ok(root <= 17892, `dist/index.js gzip ${root} B exceeded the size of 0.1.0 by more than 3% (17892 B)`)
})

// 8. Regression tests for review findings
test("regression (P0-1): load() drops older saved text and conflicts with unsaved text before Back or delayed save", async () => {
  // Case 1: saved "old text", app updates to "newer text", load() returns "newer text", Back must not overwrite it.
  const target = new MockTarget()
  const app = new FakeApp()
  const c = createShellClient({ bridge: () => app.bridge(), target })
  await c.ready
  const ed = c.draft("k")
  ed.update("old text of this page")
  assert.equal(await ed.flush(), "memory")
  app.hostSave("notes", "k", "newer text from app")
  const shown = await ed.load()
  assert.equal(shown?.text, "newer text from app")
  assert.equal(ed.status, "idle")
  target.dispatch("pagehide", { persisted: true })
  target.dispatch("pageshow", { persisted: true })
  await new Promise((r) => setTimeout(r, 15))
  assert.equal(app.getDraft("notes", "k")?.text, "newer text from app")
  c.dispose()

  // Case 2: typing before load() answers conflicts instead of overwriting stored draft.
  const app2 = new FakeApp()
  app2.hostSave("notes", "k", "stored yesterday")
  const c2 = createShellClient({ bridge: () => app2.bridge(), target })
  const ed2 = c2.draft("k", { delayMs: 10 })
  const loading = ed2.load()
  ed2.update("h")
  const loaded2 = await loading
  assert.equal(loaded2?.text, "stored yesterday")
  await new Promise((r) => setTimeout(r, 30))
  assert.equal(app2.getDraft("notes", "k")?.text, "stored yesterday")
  assert.equal(ed2.status, "conflict")
  c2.dispose()
})

test("regression (P1-1): silent shell.hello after Back times out to web mode and late ok reconnects", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const target = new MockTarget()
  let hellos = 0
  const lateGate = deferred()
  const app = new FakeApp({
    intercept: (msg, next) => {
      if (msg.method === "shell.hello" && ++hellos > 1) return lateGate.promise.then(() => next())
      return undefined
    },
  })
  const modes = []
  const c = createShellClient({ bridge: () => app.bridge(), target, timeoutMs: 100, onMode: (m) => modes.push(m) })
  await c.ready
  const ed = c.draft("k", { delayMs: 10 })
  target.dispatch("pagehide", { persisted: true })
  target.dispatch("pageshow", { persisted: true })
  ed.update("typed after Back")
  t.mock.timers.tick(100)
  await Promise.resolve(); await Promise.resolve(); await Promise.resolve()
  assert.equal(c.mode, "web")
  assert.equal(await ed.flush(), "unsaved")
  await assert.rejects(() => ed.load(), (e) => e instanceof ShellRequestError && e.code === "no-shell")
  await ed.clear()

  // Late ok for the second hello switches back to native and flushes pending clear.
  lateGate.resolve()
  for (let i = 0; i < 10; i++) await Promise.resolve()
  assert.equal(c.mode, "native")
  assert.deepEqual(modes, ["native", "web", "native"])
  assert.equal(ed.status, "idle")
  c.dispose()
})

test("regression (P1-2): clear() reports failed remove, retries, sends after late hello, and recovers lost remove reply", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const target = new MockTarget()

  // Failed remove (busy/timeout/failed) sets status failed with detail.error and retries once after 2s.
  for (const code of ["busy", "timeout", "failed"]) {
    const app = new FakeApp()
    const seen = []
    const c = createShellClient({ bridge: () => app.bridge(), target })
    await c.ready
    const ed = c.draft("k", { onStatus: (s, d) => seen.push([s, d.error]) })
    ed.update("sent message")
    assert.equal(await ed.flush(), "memory")
    let failOnce = true
    app.intercept = (m) => {
      if (m.method === "draft.remove" && failOnce) {
        failOnce = false
        return Promise.resolve({ ok: false, error: { code, message: `${code}.` } })
      }
      return undefined
    }
    seen.length = 0
    await ed.clear()
    assert.equal(ed.status, "failed")
    assert.deepEqual(seen.at(-1), ["failed", code])
    assert.equal(app.getDraft("notes", "k")?.text, "sent message")
    // 2s retry removes it cleanly.
    t.mock.timers.tick(2000)
    await new Promise((r) => queueMicrotask(() => queueMicrotask(() => queueMicrotask(r))))
    assert.equal(app.getDraft("notes", "k"), null)
    assert.equal(ed.status, "idle")
    c.dispose()
  }

  // clear() during slow start sends draft.remove once late hello answers.
  const helloGate = deferred()
  const appLate = new FakeApp({
    intercept: (m, next) => m.method === "shell.hello" ? helloGate.promise.then(() => next()) : undefined,
  })
  appLate.hostSave("notes", "k", "sent message")
  const cLate = createShellClient({ bridge: () => appLate.bridge(), target, timeoutMs: 20 })
  t.mock.timers.tick(20)
  assert.equal(await cLate.ready, "web")
  const edLate = cLate.draft("k")
  await edLate.clear()
  assert.equal(edLate.status, "unsaved")
  helloGate.resolve()
  for (let i = 0; i < 10; i++) await Promise.resolve()
  assert.equal(cLate.mode, "native")
  assert.equal(appLate.getDraft("notes", "k"), null)
  assert.equal(edLate.status, "idle")
  cLate.dispose()

  // Own remove whose reply was lost does not cause a conflict on the next message.
  const appLost = new FakeApp()
  const cLost = createShellClient({ bridge: () => appLost.bridge(), target })
  await cLost.ready
  const edLost = cLost.draft("k")
  edLost.update("one")
  assert.equal(await edLost.flush(), "memory")
  appLost.intercept = (m, next) => {
    if (m.method === "draft.remove") return next().then(() => ({ ok: false, error: { code: "timeout", message: "lost" } }))
    return undefined
  }
  await edLost.clear()
  assert.equal(appLost.getDraft("notes", "k"), null)
  appLost.intercept = null
  edLost.update("next message")
  assert.equal(await edLost.flush(), "memory")
  assert.equal(appLost.getDraft("notes", "k")?.text, "next message")
  cLost.dispose()
})

test("regression (P1-3, P1-6): docs/CLIENT.md quick-start runs in browser, 0.1.0, and 0.2.0, and entries limit has separate copy", async () => {
  const md = readFileSync(join(HERE, "docs/CLIENT.md"), "utf8")
  const code = md.match(/```js\n([\s\S]*?)```/)[1]
  assert.match(md, /Too many saved drafts/i)

  const runSnippet = async (bridgeVal) => {
    const dir = mkdtempSync(join(HERE, ".doc-"))
    const prevBridge = globalThis.__webShellBridge
    const prevEditor = globalThis.editor
    const prevForm = globalThis.form
    const prevShow = globalThis.showStatus
    const prevSend = globalThis.send
    try {
      globalThis.__webShellBridge = bridgeVal
      globalThis.editor = { value: "" }
      globalThis.form = {}
      globalThis.showStatus = () => {}
      globalThis.send = async () => {}
      const file = join(dir, "example.mjs")
      writeFileSync(file, code.replace("@phil8-li/open-ios-web-shell/client", pathToFileURL(join(HERE, "dist/client.js")).href))
      await import(pathToFileURL(file).href)
      assert.equal(typeof globalThis.editor.oninput, "function")
      assert.equal(typeof globalThis.form.onsubmit, "function")
    } finally {
      globalThis.__webShellBridge = prevBridge
      globalThis.editor = prevEditor
      globalThis.form = prevForm
      globalThis.showStatus = prevShow
      globalThis.send = prevSend
      rmSync(dir, { recursive: true, force: true })
    }
  }

  await runSnippet(undefined)
  const oldBridge = { platform: "ios", version: 2, supportedVersions: [1, 2], epoch: "e-old", capabilities: ["navigation"], postMessage() {} }
  await runSnippet(oldBridge)
  const app = new FakeApp()
  await runSnippet(app.bridge())
})

test("regression (P1-4): shared web view flushes before navigated and binds un-tabbed edits to last navigated tab", async () => {
  const target = new MockTarget()
  // Case 1: Host switches shownDestinationID on navigated (matching ShellRuntime/ShellCoordinator).
  const app1 = new FakeApp({ tab: "notes", tabs: ["home", "notes"], isShared: true })
  const baseBridge1 = app1.bridge()
  const bridge1 = {
    ...baseBridge1,
    postMessage: (m) => {
      app1.posted.push(m)
      if (m.type === "navigated") app1.tab = m.tab
    },
  }
  const c1 = createShellClient({ bridge: () => bridge1, target, tabs: ["home", "notes"], onNavigate() {} })
  await c1.ready
  const ed1 = c1.draft("main", { delayMs: 500 })
  ed1.update("typed in notes")
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "navigate", tab: "home", seq: 1 } })
  await new Promise((r) => setTimeout(r, 20))
  assert.equal(app1.getDraft("notes", "main")?.text, "typed in notes")
  assert.equal(app1.getDraft("home", "main"), null)
  assert.equal(app1.tab, "home")
  c1.dispose()

  // Case 2: After a navigate("notes") event, update() binds to "notes" even if host changes app.tab early.
  const app2 = new FakeApp({ tab: "notes", tabs: ["home", "notes"], isShared: true })
  const c2 = createShellClient({ bridge: () => app2.bridge(), target, tabs: ["home", "notes"], onNavigate() {} })
  await c2.ready
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "navigate", tab: "notes", seq: 1 } })
  await Promise.resolve()
  const ed2 = c2.draft("main", { delayMs: 500 })
  ed2.update("bound to notes")
  app2.tab = "home"
  target.dispatch("webshell:message", { detail: { version: 2, epoch: "e1", type: "navigate", tab: "home", seq: 2 } })
  await new Promise((r) => setTimeout(r, 20))
  assert.equal(app2.getDraft("notes", "main")?.text, "bound to notes")
  assert.equal(app2.getDraft("home", "main"), null)
  c2.dispose()
})

test("regression (P1-5): flush() and overwrite() always resolve to a final status", async () => {
  const isFinal = (s) => s !== "saving" && s !== "waiting"
  const mk = async () => {
    const target = new MockTarget()
    const app = new FakeApp({
      intercept: (m, next) =>
        m.method === "draft.save" || m.method === "draft.remove"
          ? new Promise((r) => setTimeout(() => r(next()), 15))
          : undefined,
    })
    const c = createShellClient({ bridge: () => app.bridge(), target })
    await c.ready
    return { app, c, ed: c.draft("k") }
  }

  // flush() then dispose()
  {
    const { c, ed } = await mk()
    ed.update("a")
    const f = ed.flush()
    c.dispose()
    const s = await f
    assert.ok(isFinal(s), `expected final status, got ${s}`)
    assert.equal(s, "unsaved")
  }
  // flush() then clear()
  {
    const { c, ed } = await mk()
    ed.update("a")
    const f = ed.flush()
    const cl = ed.clear()
    const s = await f
    await cl
    assert.ok(isFinal(s), `expected final status, got ${s}`)
    assert.equal(s, "idle")
    c.dispose()
  }
  // flush() of new text while clear() runs
  {
    const { app, c, ed } = await mk()
    ed.update("a")
    await ed.flush()
    const cl = ed.clear()
    ed.update("b")
    const s = await ed.flush()
    await cl
    assert.equal(s, "memory")
    assert.equal(app.getDraft("notes", "k")?.text, "b")
    c.dispose()
  }
  // overwrite("b") while clear() runs
  {
    const { app, c, ed } = await mk()
    ed.update("a")
    await ed.flush()
    const cl = ed.clear()
    const s = await ed.overwrite("b")
    await cl
    assert.equal(s, "memory")
    assert.equal(app.getDraft("notes", "k")?.text, "b")
    c.dispose()
  }
})

test("regression (P2-1): reentrant flush/update from onStatus('saving') keeps at most 1 save in flight", async () => {
  for (const mode of ["flush", "update-hidden"]) {
    const target = new MockTarget()
    let inFlight = 0
    let maxInFlight = 0
    const cleanFlags = []
    const app = new FakeApp({
      intercept: (m, next) => {
        if (m.method !== "draft.save") return undefined
        inFlight++
        maxInFlight = Math.max(maxInFlight, inFlight)
        cleanFlags.push({ text: m.params.text, clean: m.params.clean })
        return new Promise((r) => setTimeout(() => { inFlight--; r(next()) }, 5))
      },
    })
    const c = createShellClient({ bridge: () => app.bridge(), target })
    await c.ready
    if (mode === "update-hidden") target.visibilityState = "hidden"
    let n = 0
    let ed
    ed = c.draft("k", {
      coversPage: true,
      onStatus: (s) => {
        if (s !== "saving") return
        if (mode === "flush") void ed.flush()
        else if (++n < 3) ed.update(`v${n}`)
      },
    })
    ed.update("x")
    await ed.flush()
    await new Promise((r) => setTimeout(r, 30))
    assert.equal(maxInFlight, 1)
    if (mode === "update-hidden") {
      assert.equal(app.getDraft("notes", "k")?.text, "v2")
      assert.equal(cleanFlags[0].clean, undefined) // stale "x" must not send clean: true
      assert.equal(cleanFlags.at(-1).clean, true)  // newest "v2" sends clean: true
    }
    c.dispose()
  }
})

test("regression (P2-2): timeouts above 2^31-1 ms clamp instead of firing immediately", async () => {
  const target = new MockTarget()
  const app = new FakeApp({
    intercept: (m, next) => m.method === "echo" ? new Promise((r) => setTimeout(() => r(next()), 25)) : undefined,
  })
  const c = createShellClient({ bridge: () => app.bridge(), target })
  await c.ready
  for (const timeoutMs of [2 ** 31 - 1, 2 ** 31, Number.MAX_SAFE_INTEGER]) {
    const res = await c.request("echo", { ok: 1 }, { timeoutMs })
    assert.deepEqual(res, { ok: 1 })
  }
  c.dispose()
})

test("regression (P2-3): confirmed drafts drop retained text and editor table is bounded", async () => {
  const target = new MockTarget()
  const app = new FakeApp()
  const c = createShellClient({ bridge: () => app.bridge(), target })
  await c.ready
  const first = c.draft("chat-0")
  first.update("hello")
  assert.equal(await first.flush(), "memory")
  for (let i = 1; i <= 1050; i++) {
    const ed = c.draft(`chat-${i}`)
    ed.update(`v-${i}`)
    await ed.flush()
  }
  // Oldest settled editor ("chat-0") was evicted once table reached 1,000 entries.
  const firstAgain = c.draft("chat-0")
  assert.notEqual(firstAgain, first)
  c.dispose()
})

test("a message is refused in the page exactly when the app would refuse it", async () => {
  const sent = []
  const limit = 2_000
  const app = new FakeApp({ messageBytes: limit, intercept: (msg) => { if (msg.method === "echo") sent.push(msg); return undefined } })
  const client = createShellClient({ bridge: () => app.bridge(), target: new MockTarget() })
  await client.ready
  const answer = (params) => client.request("echo", params).then(() => "ok", (error) => error.code)
  const nest = (levels, inner) => { let value = inner; for (let i = 0; i < levels; i++) value = i % 2 ? [value] : { a: value }; return value }

  // The message and its parameters are the first two of 32 levels.
  assert.equal(await answer({ a: nest(30, 1) }), "ok")
  assert.equal(await answer({ a: nest(30, {}) }), "invalid")
  assert.equal(await answer({ a: nest(31, 1) }), "invalid")
  // Values without bytes cost the app time.
  assert.equal(await answer({ a: Array(limit - 20).fill(null) }), "ok")
  assert.equal(await answer({ a: Array(limit).fill(null) }), "too-large")
  assert.equal(await answer({ a: "x".repeat(limit) }), "too-large")
  // WebKit makes an empty object of these, or a value that the app refuses.
  const before = sent.length
  for (const value of [new Date(), new Map([[1, 2]]), new Set([1]), /x/, new Uint8Array(2), new Blob(["x"]), Promise.resolve(), 1n, NaN, () => {}, Symbol("x")]) {
    assert.equal(await answer({ a: value }), "invalid", Object.prototype.toString.call(value))
  }
  assert.equal(sent.length, before, "Nothing went to the app")
  class Point { x = 1 }
  assert.equal(await answer({ a: new Point(), b: Object.assign(Object.create(null), { y: 2 }), c: undefined }), "ok")
  client.dispose()
})

test("the table of editors has a limit, and no unsaved text is dropped for it", async () => {
  // In a browser nothing can be saved, so an old editor may go and the page works on.
  const web = createShellClient({ bridge: () => undefined, target: new MockTarget() })
  const first = web.draft("d-0")
  for (let i = 0; i < 1_500; i++) web.draft(`d-${i}`).update("hello")
  assert.notEqual(web.draft("d-0"), first)
  web.dispose()

  const app = new FakeApp({ maxEntries: 5_000 })
  const client = createShellClient({ bridge: () => app.bridge(), target: new MockTarget() })
  await client.ready
  for (let i = 0; i < 1_000; i++) client.draft(`d-${i}`, { delayMs: 60_000 }).update(`text ${i}`)
  assert.throws(() => client.draft("one more"), RangeError)
  const known = client.draft("d-7")
  assert.equal(known.status, "waiting", "An editor that exists still works")
  assert.equal(await known.flush(), "memory")
  client.draft("one more", { delayMs: 60_000 }).update("text")
  assert.throws(() => client.draft("and another"), RangeError)
  client.dispose()
})

test("regression (P2-5, P2-6): error messages name cause+repair; throwing getter and invalid save replies fail safely", async () => {
  const target = new MockTarget()
  const appHang = new FakeApp({
    intercept: (m) => m.method === "shell.hello" ? new Promise(() => {}) : undefined,
  })
  const cHang = createShellClient({ bridge: () => appHang.bridge(), target, timeoutMs: 10 })
  await cHang.ready
  const eNoShell = await cHang.request("echo").catch((e) => e)
  assert.ok(eNoShell instanceof ShellRequestError && eNoShell.code === "no-shell")
  assert.doesNotMatch(eNoShell.message, /^No bridge/)
  assert.match(eNoShell.message, /;/)

  cHang.draft("k", { delayMs: 1 })
  assert.throws(
    () => cHang.draft("k", { delayMs: 2 }),
    (e) => e instanceof TypeError && e.message !== "Draft options" && /different options/i.test(e.message),
  )
  cHang.dispose()

  const app = new FakeApp()
  const c = createShellClient({ bridge: () => app.bridge(), target })
  await c.ready

  // left-page message names navigation cause and repair
  app.intercept = (m) => m.method === "echo" ? Promise.resolve({ ok: false, error: { code: "cancelled", message: "ended" } }) : undefined
  const eLeft = await c.request("echo").catch((e) => e)
  assert.equal(eLeft.code, "left-page")
  assert.match(eLeft.message, /navigation/i)
  app.intercept = null

  // Throwing getter in params -> ShellRequestError("invalid"), not raw Error
  const hostile = { get x() { throw new Error("boom-getter") } }
  await assert.rejects(() => c.request("echo", hostile), (e) => e instanceof ShellRequestError && e.code === "invalid")

  // Malformed draft.save replies -> failed (never disk/memory)
  for (const bad of [
    { status: "saved" },
    { status: "saved", revision: -1, stored: "disk" },
    { status: "saved", revision: 1, stored: "elsewhere" },
    { status: "conflict", revision: 1, current: { text: 4 } },
  ]) {
    app.intercept = (m) => m.method === "draft.save" ? Promise.resolve({ ok: true, value: bad }) : undefined
    const ed = c.draft(JSON.stringify(bad))
    ed.update("t")
    assert.equal(await ed.flush(), "failed")
  }
  c.dispose()
})

// 7. TypeScript strict + exactOptionalPropertyTypes check
test("types compile with strict and exactOptionalPropertyTypes (README example + typed tabs)", () => {
  const dir = mkdtempSync(join(HERE, ".typecheck-"))
  try {
    const sample = `
import { createShellClient, ShellRequestError, textMetrics, type DraftStatus, type ShellErrorCode, type ShellMode } from "${join(HERE, "dist/client.js")}"

// README example
const showStatus = (s: DraftStatus) => { void s }
const editor = { value: "", oninput: null as null | (() => void) }
const send = async (text: string) => { void text }
const draft = createShellClient().draft("chat-42", { coversPage: true, onStatus: showStatus })
editor.oninput = () => draft.update(editor.value)
async function readmeFlow() {
  try {
    const stored = await draft.load()
    if (stored && !editor.value) editor.value = stored.text
  } catch (error) {
    if (!(error instanceof ShellRequestError && (error.code === "no-shell" || error.code === "unsupported"))) throw error
  }
  await send(editor.value)
  await draft.clear()
}
void readmeFlow()

// Typed tabs list
const tabs = ["home", "notes"] as const
type Tab = (typeof tabs)[number]
const typed = createShellClient<Tab>({
  tabs,
  onNavigate(tab) {
    const check: "home" | "notes" = tab
    void check
  },
  onEvent(event) {
    if (event.type === "navigated") {
      const check: "home" | "notes" = event.tab
      void check
    }
  },
  onMode(mode: ShellMode) { void mode },
  onRejected(msg) {
    const ofName: string = msg.of
    const ref: number | undefined = msg.ref
    void ofName; void ref
  },
})
const m = textMetrics("café")
const bytes: number = m.utf8Bytes
const err = new ShellRequestError("timeout", "Timed out.")
const code: ShellErrorCode = err.code
void typed; void bytes; void code
`
    const file = join(dir, "check.ts")
    writeFileSync(file, sample)
    execFileSync(
      join(HERE, "node_modules/.bin/tsc"),
      ["--noEmit", "--strict", "--exactOptionalPropertyTypes", "--target", "ES2022", "--module", "NodeNext", "--moduleResolution", "NodeNext", file],
      { stdio: "pipe" },
    )
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
