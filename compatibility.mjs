// Node 24+. Five-pair compatibility matrix across 0.1.0 (300d5ea) and 0.2.0 page/app models.
// Usage:
//   node compatibility.mjs
//   node compatibility.mjs --strict
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { existsSync, readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { parseArgs } from "node:util"

const HERE = dirname(fileURLToPath(import.meta.url))
const BASE_COMMIT = "300d5ea13766645a655ffb211b40537a033a0152"
const { values } = parseArgs({
  options: {
    strict: { type: "boolean", default: false },
    json: { type: "boolean", default: false },
  },
})

const encoder = new TextEncoder()
const utf8Bytes = (text) => encoder.encode(text).length

function loadOldLibrary() {
  try {
    const source = execFileSync("git", ["show", `${BASE_COMMIT}:dist/index.js`], {
      cwd: HERE,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    })
    return import(`data:text/javascript;base64,${Buffer.from(source).toString("base64")}`)
  } catch (err) {
    const detail = err?.stderr ? String(err.stderr).trim() : String(err)
    console.error(
      `ERROR: cannot read ${BASE_COMMIT}:dist/index.js from Git.\n` +
      `Fetch the baseline commit first:\n` +
      `  git fetch origin ${BASE_COMMIT}\n` +
      `Or in a shallow checkout:\n` +
      `  git fetch --unshallow\n` +
      `In GitHub Actions, set actions/checkout with fetch-depth: 0.\n` +
      `Git error: ${detail}`,
    )
    process.exit(1)
  }
}

/** Checks that every field in `expected` matches `actual` recursively. */
function assertSubset(actual, expected, path = "reply") {
  if (expected === null || typeof expected !== "object") {
    assert.equal(actual, expected, `${path}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`)
    return
  }
  assert.ok(actual !== null && typeof actual === "object", `${path}: expected object, got ${JSON.stringify(actual)}`)
  if (Array.isArray(expected)) {
    assert.ok(Array.isArray(actual), `${path}: expected array`)
    assert.deepEqual(actual, expected, `${path}: array mismatch`)
    return
  }
  for (const [key, value] of Object.entries(expected)) {
    assert.ok(Object.hasOwn(actual, key), `${path}.${key}: missing field`)
    assertSubset(actual[key], value, `${path}.${key}`)
  }
}

/** Protocol v2 request handler matching fixtures/requests.json. */
function createNewAppModel({
  epoch = "e1",
  destinationID = "notes",
  tabs = ["home", "notes"],
  isShared = false,
  draftBytes = 32,
  totalBytes = 1_048_576,
  maxEntries = 100,
  messageBytes = 1_114_112,
  concurrentRequests = 16,
  methods = ["echo"],
  fixedDate = "2026-12-23T00:00:00Z",
} = {}) {
  const tabSet = new Set(tabs)
  const methodSet = new Set(methods)
  const drafts = new Map() // `${tab}\0${key}` -> { text, revision, savedAt }
  const revisions = new Map() // `${tab}\0${key}` -> latest revision
  let connected = false
  const ok = (value) => ({ ok: true, value })
  const fail = (code, message) => ({ ok: false, error: { code, message } })

  function totalStoredBytes() {
    let sum = 0
    for (const rec of drafts.values()) sum += utf8Bytes(rec.text)
    return sum
  }

  function handle(raw) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
      return fail("invalid", "The request must be a JSON object.")
    }
    if (raw.version !== 2) {
      return fail("invalid", "Protocol version 2 is required for requests.")
    }
    if (typeof raw.id !== "string" || raw.id.length < 1 || raw.id.length > 64) {
      return fail("invalid", "Provide a request id between 1 and 64 UTF-16 units.")
    }
    if (utf8Bytes(JSON.stringify(raw)) > messageBytes) {
      return fail("too-large", `Message exceeds ${messageBytes} UTF-8 bytes; send a smaller payload.`)
    }
    if (raw.epoch !== epoch) {
      return fail("stale-document", "This document is no longer current; reload or reconnect.")
    }
    if (raw.type === "cancel") {
      return ok({ cancelled: false })
    }
    if (raw.type !== "request") {
      return fail("invalid", "Message type must be \"request\" or \"cancel\".")
    }
    if (typeof raw.method !== "string" || raw.method.length < 1 || raw.method.length > 128) {
      return fail("invalid", "Provide a method name between 1 and 128 UTF-16 units.")
    }
    const params = raw.params === undefined ? {} : raw.params
    if (!params || typeof params !== "object" || Array.isArray(params)) {
      return fail("invalid", "Request params must be a JSON object.")
    }

    if (raw.method === "shell.hello") {
      connected = true
      return ok({
        version: 2,
        lifecycle: "active",
        visible: true,
        methods: [...methodSet],
        limits: { messageBytes, draftBytes, concurrentRequests },
      })
    }

    if (!connected) {
      return fail("not-connected", "Send shell.hello before calling other methods.")
    }

    if (raw.method.startsWith("shell.") || raw.method.startsWith("draft.")) {
      if (raw.method === "draft.load" || raw.method === "draft.save" || raw.method === "draft.remove") {
        if (typeof params.key !== "string" || params.key.length > 256) {
          return fail("invalid", "Draft key must be a string up to 256 UTF-16 units.")
        }
        const tab = params.tab === undefined ? destinationID : params.tab
        if (typeof tab !== "string" || !tabSet.has(tab)) {
          return fail("invalid", "Unknown draft destination tab.")
        }
        if (!isShared && tab !== destinationID) {
          return fail("invalid", "Per-tab document can only access drafts of its own tab.")
        }
        const slot = `${tab}\0${params.key}`
        const currentRev = revisions.get(slot) ?? 0
        const current = drafts.get(slot) ?? null

        if (raw.method === "draft.load") {
          if (!current) return ok({ found: false, revision: currentRev })
          return ok({ found: true, text: current.text, revision: current.revision, savedAt: current.savedAt, stored: "memory" })
        }

        if (raw.method === "draft.remove") {
          const nextRev = currentRev + 1
          revisions.set(slot, nextRev)
          drafts.delete(slot)
          return ok({ revision: nextRev })
        }

        // draft.save
        if (typeof params.text !== "string" || typeof params.base !== "number" || !Number.isInteger(params.base) || params.base < 0) {
          return fail("invalid", "draft.save requires string text and non-negative integer base revision.")
        }
        if (params.base !== currentRev) {
          if (current && current.text === params.text) {
            return ok({ status: "saved", revision: currentRev, stored: "memory" })
          }
          return ok({
            status: "conflict",
            revision: currentRev,
            current: current ? { text: current.text, revision: current.revision, savedAt: current.savedAt, stored: "memory" } : null,
          })
        }
        const size = utf8Bytes(params.text)
        if (size > draftBytes) {
          return ok({ status: "refused", revision: currentRev, limit: "entry-bytes", size, max: draftBytes })
        }
        const existingSize = current ? utf8Bytes(current.text) : 0
        const projectedTotal = totalStoredBytes() - existingSize + size
        if (projectedTotal > totalBytes) {
          return ok({ status: "refused", revision: currentRev, limit: "total-bytes", size: projectedTotal, max: totalBytes })
        }
        if (!current && drafts.size >= maxEntries) {
          return ok({ status: "refused", revision: currentRev, limit: "entries", size: drafts.size + 1, max: maxEntries })
        }
        const nextRev = currentRev + 1
        revisions.set(slot, nextRev)
        drafts.set(slot, { text: params.text, revision: nextRev, savedAt: fixedDate })
        return ok({ status: "saved", revision: nextRev, stored: "memory" })
      }
      return fail("unsupported", `Reserved method "${raw.method}" is not supported by this shell.`)
    }

    if (!methodSet.has(raw.method)) {
      return fail("unsupported", `Method "${raw.method}" is not registered by the host app.`)
    }
    if (raw.method === "echo") {
      return ok(params)
    }
    return fail("failed", `Unhandled method "${raw.method}".`)
  }

  return {
    handle,
    bridge: {
      platform: "ios",
      version: 2,
      supportedVersions: [1, 2],
      epoch,
      capabilities: ["navigation", "chrome", "viewport", "lifecycle", "requests", "drafts"],
      postMessage() {},
      request(message) {
        return Promise.resolve(handle(message))
      },
    },
  }
}

const results = []
let failed = 0
let skipped = 0

async function runPair(name, fn) {
  try {
    const detail = await fn()
    results.push({ pair: name, status: "pass", detail })
    if (!values.json) console.log(`PASS  ${name}${detail ? ` (${detail})` : ""}`)
  } catch (err) {
    failed++
    const message = err instanceof Error ? err.message : String(err)
    results.push({ pair: name, status: "fail", error: message })
    if (!values.json) console.error(`FAIL  ${name}: ${message}`)
  }
}

function skipPair(name, missingFile) {
  skipped++
  results.push({ pair: name, status: "skipped", missing: missingFile })
  if (!values.json) console.log(`SKIP  ${name} (skipped: missing ${missingFile})`)
}

const oldApi = await loadOldLibrary()

// Pair 1: 0.1.0 page x new 0.2.0 app (with request, rejected notices, requests & drafts capabilities)
await runPair("0.1.0 page x 0.2.0 app", async () => {
  const posted = []
  const newBridge = {
    platform: "ios",
    version: 2,
    supportedVersions: [1, 2],
    epoch: "e-new-1",
    capabilities: ["navigation", "chrome", "viewport", "lifecycle", "insets", "haptics", "sheet", "requests", "drafts"],
    postMessage(msg) { posted.push(msg) },
    request() { return Promise.resolve({ ok: true, value: {} }) },
  }
  const ctrl = oldApi.createHandshakeController({ timeoutMs: 50 })
  const res = await ctrl.start(newBridge)
  assert.equal(res.mode, "native")
  assert.equal(res.version, 2)
  assert.equal(res.epoch, "e-new-1")
  assert.equal(posted.length, 1)
  assert.equal(posted[0].type, "handshake")

  const acceptsTab = oldApi.createTabGuard(["home", "guide"])
  const reader = oldApi.createNavigationEventReader("e-new-1", acceptsTab, {
    version: 2,
    structured: true,
    capabilities: newBridge.capabilities,
  })
  assert.deepEqual(
    reader({ version: 2, epoch: "e-new-1", type: "chrome", status: "confirmed", seq: 1 }),
    { type: "chrome", status: "confirmed", seq: 1 },
  )
  // 0.2.0 rejected notice (without seq, and also if a seq were attached) must read as null and never consume seq.
  assert.equal(
    reader({ version: 2, epoch: "e-new-1", type: "rejected", of: "action", reason: "inactive", ref: 1 }),
    null,
  )
  assert.equal(
    reader({ version: 2, epoch: "e-new-1", type: "rejected", of: "action", reason: "duplicate", ref: 1, seq: 2 }),
    null,
  )
  // Next valid event at seq: 2 must still be accepted.
  assert.deepEqual(
    reader({ version: 2, epoch: "e-new-1", type: "navigate", tab: "guide", seq: 2 }),
    { type: "navigate", tab: "guide", seq: 2 },
  )
  ctrl.dispose()
  return "mode=native, rejected->null, seq preserved"
})

// Pair 2: 0.1.0 page x 0.1.0 app (recorded baseline results at 300d5ea)
await runPair("0.1.0 page x 0.1.0 app", async () => {
  const posted = []
  const oldBridgeV2 = {
    platform: "ios",
    version: 2,
    supportedVersions: [1, 2],
    epoch: "e-old-2",
    capabilities: ["navigation", "chrome", "viewport", "lifecycle"],
    postMessage(msg) { posted.push(msg) },
  }
  const ctrl = oldApi.createHandshakeController({ timeoutMs: 50 })
  const res = await ctrl.start(oldBridgeV2)
  assert.equal(res.mode, "native")
  assert.equal(res.version, 2)
  assert.equal(res.epoch, "e-old-2")
  assert.equal(posted.length, 1)

  const acceptsTab = oldApi.createTabGuard(["home", "guide"])
  assert.equal(oldApi.isValidOrigin("https://example.org:443/guide", "https://example.org"), true)
  assert.equal(oldApi.isValidOrigin("https://foreign.example/guide", "https://example.org"), false)
  assert.deepEqual(
    oldApi.readNavigationEvent(
      { version: 1, epoch: "e1", type: "navigate", tab: "guide" },
      "e1",
      acceptsTab,
      { capabilities: ["navigation"] },
    ),
    { type: "navigate", tab: "guide" },
  )
  const reader = oldApi.createNavigationEventReader("e-old-2", acceptsTab, {
    version: 2,
    structured: true,
    capabilities: oldBridgeV2.capabilities,
  })
  assert.deepEqual(
    reader({ version: 2, epoch: "e-old-2", seq: 1, type: "navigated", tab: "home" }),
    { type: "navigated", tab: "home", seq: 1 },
  )
  assert.equal(reader({ version: 2, epoch: "e-old-2", seq: 1, type: "navigated", tab: "guide" }), null)
  assert.equal(reader({ version: 2, epoch: "wrong", seq: 2, type: "navigated", tab: "guide" }), null)
  assert.equal(Object.keys(oldApi).length, 25)
  ctrl.dispose()

  const fallback = await oldApi.waitForBridgeHandshake(undefined, { timeoutMs: 10 })
  assert.deepEqual(fallback, { mode: "web", reason: "missing-bridge" })
  return "25 exports, v1/v2 handshake, seq and origin parity"
})

const clientPath = join(HERE, "dist/client.js")
const fixturePath = join(HERE, "fixtures/requests.json")
const hasClient = existsSync(clientPath)
const hasFixture = existsSync(fixturePath)

let clientApi = null
if (hasClient) {
  clientApi = await import(pathToFileURL(clientPath).href)
}

// Pair 3: new client x 0.1.0 app
if (!hasClient) {
  skipPair("new client x 0.1.0 app", "dist/client.js")
} else {
  await runPair("new client x 0.1.0 app", async () => {
    const posted = []
    const oldBridge = {
      platform: "ios",
      version: 2,
      supportedVersions: [1, 2],
      epoch: "e-old-app",
      capabilities: ["navigation", "chrome", "viewport", "lifecycle"],
      postMessage(msg) { posted.push(msg) },
    }
    const target = new EventTarget()
    const client = clientApi.createShellClient({
      bridge: () => oldBridge,
      target,
      timeoutMs: 50,
    })
    const mode = await client.ready
    assert.equal(mode, "native")
    assert.equal(client.mode, "native")
    assert.equal(client.info, null)
    assert.ok(posted.some((m) => m.type === "handshake" && m.epoch === "e-old-app"))

    await assert.rejects(
      () => client.request("share", { text: "hi" }),
      (err) => err instanceof clientApi.ShellRequestError && err.code === "no-shell",
    )

    const editor = client.draft("chat-1")
    editor.update("draft text")
    const status = await editor.flush()
    assert.equal(status, "unsaved")
    assert.equal(editor.status, "unsaved")
    client.dispose()
    return "mode=native, request->no-shell, draft->unsaved"
  })
}

// Pair 4: new client x no app (plain browser)
if (!hasClient) {
  skipPair("new client x no app", "dist/client.js")
} else {
  await runPair("new client x no app", async () => {
    const target = new EventTarget()
    const client = clientApi.createShellClient({
      bridge: () => undefined,
      target,
      timeoutMs: 50,
    })
    const mode = await client.ready
    assert.equal(mode, "web")
    assert.equal(client.mode, "web")
    assert.equal(client.info, null)

    await assert.rejects(
      () => client.request("echo", { n: 1 }),
      (err) => err instanceof clientApi.ShellRequestError && err.code === "no-shell",
    )

    const editor = client.draft("chat-1")
    editor.update("plain browser note")
    assert.equal(await editor.flush(), "unsaved")
    client.dispose()
    return "mode=web, no error"
  })
}

// Pair 5: new client x new app replaying fixtures/requests.json
if (!hasClient || !hasFixture) {
  const missing = [!hasClient && "dist/client.js", !hasFixture && "fixtures/requests.json"].filter(Boolean).join(", ")
  skipPair("new client x new app (fixtures/requests.json)", missing)
} else {
  await runPair("new client x new app (fixtures/requests.json)", async () => {
    const fixture = JSON.parse(readFileSync(fixturePath, "utf8"))
    assert.ok(Array.isArray(fixture.steps) && fixture.steps.length === 22, "expected 22 steps in fixtures/requests.json")

    // 1. Verify every single wire pair in fixtures/requests.json against the app model.
    const wireApp = createNewAppModel()
    for (let i = 0; i < fixture.steps.length; i++) {
      const step = fixture.steps[i]
      const actual = wireApp.handle(step.request)
      assertSubset(actual, step.reply, `step[${i}] (${step.name})`)
      if (actual.ok === false) {
        assert.ok(
          typeof actual.error?.message === "string" && actual.error.message.length > 0,
          `step[${i}] (${step.name}): error must include non-empty message`,
        )
      }
    }

    // 2. Drive the real new client against a fresh app model through the same protocol steps.
    const app = createNewAppModel()
    const target = new EventTarget()
    const client = clientApi.createShellClient({
      bridge: () => app.bridge,
      target,
      timeoutMs: 500,
    })
    assert.equal(await client.ready, "native")
    assert.deepEqual(client.info, {
      lifecycle: "active",
      visible: true,
      methods: ["echo"],
      limits: { messageBytes: 1_114_112, draftBytes: 32, concurrentRequests: 16 },
    })

    const chat42 = client.draft("chat-42", { coversPage: true })
    assert.equal(await chat42.load(), null)

    chat42.update("hello")
    assert.equal(await chat42.flush(), "memory")

    // Simulate an external save on chat-42 so client sees a real conflict.
    const extSave = app.handle({
      version: 2, epoch: "e1", type: "request", id: "ext-1",
      method: "draft.save", params: { key: "chat-42", text: "from elsewhere", base: 1 },
    })
    assert.equal(extSave.ok, true)
    assert.equal(extSave.value.status, "saved")

    chat42.update("local edit")
    assert.equal(await chat42.flush(), "conflict")

    // Overwrite resolves conflict cleanly.
    assert.equal(await chat42.overwrite("hello world"), "memory")
    assert.deepEqual(await chat42.load(), {
      text: "hello world",
      revision: 3,
      savedAt: "2026-12-23T00:00:00Z",
      stored: "memory",
    })

    // 33-byte CJK refusal preserves stored text.
    chat42.update("草".repeat(11))
    assert.equal(await chat42.flush(), "refused")
    assert.equal((await chat42.load())?.text, "hello world")

    // Second document key is isolated.
    const chat43 = client.draft("chat-43")
    chat43.update("second")
    assert.equal(await chat43.flush(), "memory")

    // Clear removes draft and advances revision.
    await chat42.clear()
    assert.equal(await chat42.load(), null)
    chat42.update("next")
    assert.equal(await chat42.flush(), "memory")

    // App method succeeds; missing & reserved methods fail with unsupported.
    assert.deepEqual(await client.request("echo", { n: 1 }), { n: 1 })
    await assert.rejects(
      () => client.request("share", {}),
      (err) => err instanceof clientApi.ShellRequestError && err.code === "unsupported",
    )
    await assert.rejects(
      () => client.request("draft.export", {}),
      (err) => err instanceof clientApi.ShellRequestError && err.code === "unsupported",
    )

    client.dispose()
    return `${fixture.steps.length}/22 fixture pairs + client flow matched`
  })
}

const strictFailed = values.strict && skipped > 0
const ok = failed === 0 && !strictFailed

if (values.json) {
  console.log(JSON.stringify({ ok, strict: values.strict, failed, skipped, results }, null, 2))
} else {
  const passed = results.filter((r) => r.status === "pass").length
  console.log(
    `Compatibility matrix: ${passed} passed, ${skipped} skipped, ${failed} failed` +
    (strictFailed ? " (--strict treats skipped pairs as failure)" : ""),
  )
}

process.exit(ok ? 0 : 1)
