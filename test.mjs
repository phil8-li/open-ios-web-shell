import test from "node:test"
import assert from "node:assert/strict"

import {
  EVENT_CAPABILITY,
  SUPPORTED_PROTOCOL_VERSIONS,
  createHandshakeController,
  createNavigationEventReader,
  createTabGuard,
  currentMessage,
  isValidOrigin,
  negotiateIOSBridge,
  negotiateProtocolVersion,
  readIOSBridge,
  readNavigationEvent,
  waitForBridgeHandshake,
} from "./dist/index.js"

test("requires a navigation bridge and a current document", () => {
  const bridge = {
    version: 1,
    platform: "ios",
    epoch: "a",
    capabilities: ["navigation"],
    postMessage() {},
  }
  assert.equal(readIOSBridge(bridge), bridge)
  assert.equal(readIOSBridge({ ...bridge, capabilities: [] }), null)
  const read = (extra) =>
    readNavigationEvent(
      { version: 1, epoch: "a", type: "navigate", tab: "docs", ...extra },
      "a",
      (v) => v === "docs",
    )
  assert.equal(read({}).tab, "docs")
  for (const invalid of [
    { epoch: "b" },
    { version: 2 },
    { tab: "other" },
    { type: "lifecycle", state: "bad" },
  ])
    assert.equal(read(invalid), null)
  assert.deepEqual(read({ type: "lifecycle", state: "active" }), {
    type: "lifecycle",
    state: "active",
  })
  const box = { type: "insets", top: 0, right: 0, bottom: 34, left: 0 }
  assert.deepEqual(read(box), box)
  for (const top of [Infinity, -1, 1001]) assert.equal(read({ ...box, top }), null)
})

test("readIOSBridge and currentMessage reject malformed payloads", () => {
  const valid = {
    version: 1,
    platform: "ios",
    epoch: "doc-1",
    capabilities: ["navigation"],
    postMessage() {},
  }
  for (const invalid of [
    null,
    undefined,
    "ios",
    42,
    [],
    { ...valid, platform: "android" },
    { ...valid, version: 2 },
    { ...valid, version: "1" },
    { ...valid, epoch: "" },
    { ...valid, epoch: 123 },
    { ...valid, capabilities: ["navigation", 123] },
    { ...valid, capabilities: ["navigation", ""] },
    { ...valid, capabilities: "navigation" },
    { ...valid, postMessage: "nope" },
  ]) {
    assert.equal(readIOSBridge(invalid), null)
  }

  assert.equal(currentMessage({ version: 1, epoch: "e1", type: "menu" }, "e1")?.type, "menu")
  assert.equal(currentMessage({ version: 1, epoch: "e1" }, ""), null)
  assert.equal(currentMessage({ version: 1, epoch: "e2" }, "e1"), null)
  assert.equal(currentMessage({ version: 2, epoch: "e1" }, "e1"), null)
  assert.equal(currentMessage({ version: 2, epoch: "e1" }, "e1", { version: 2 })?.version, 2)
  assert.equal(currentMessage({ version: 2, epoch: "e1" }, "e1", { version: [1, 2] })?.version, 2)
  assert.equal(currentMessage([], "e1"), null)
  assert.equal(currentMessage(null, "e1"), null)
})

test("createTabGuard accepts only configured non-empty tab IDs", () => {
  const acceptsTab = createTabGuard(["home", "guide", ""])
  assert.equal(acceptsTab("home"), true)
  assert.equal(acceptsTab("guide"), true)
  assert.equal(acceptsTab(""), false)
  assert.equal(acceptsTab("settings"), false)
  assert.equal(acceptsTab(123), false)
  assert.equal(acceptsTab(null), false)
  assert.equal(acceptsTab(undefined), false)
})

test("readNavigationEvent validates all event types, invalid insets, and capabilities", () => {
  const acceptsTab = createTabGuard(["home", "guide"])
  const base = { version: 1, epoch: "e1" }

  assert.deepEqual(
    readNavigationEvent({ ...base, type: "navigate", tab: "guide" }, "e1", acceptsTab),
    { type: "navigate", tab: "guide" },
  )
  assert.deepEqual(
    readNavigationEvent({ ...base, type: "navigated", tab: "guide" }, "e1", acceptsTab),
    { type: "navigated", tab: "guide" },
  )
  assert.deepEqual(readNavigationEvent({ ...base, type: "menu" }, "e1", acceptsTab), {
    type: "menu",
  })
  assert.deepEqual(
    readNavigationEvent({ ...base, type: "action", revision: 0, id: "save-draft" }, "e1", acceptsTab),
    { type: "action", revision: 0, id: "save-draft" },
  )
  assert.deepEqual(
    readNavigationEvent({ ...base, type: "lifecycle", state: "background" }, "e1", acceptsTab),
    { type: "lifecycle", state: "background" },
  )
  assert.deepEqual(
    readNavigationEvent(
      { ...base, type: "theme", colorScheme: "dark", accentHex: "#0B57D0", tokens: { radius: "8px" } },
      "e1",
      acceptsTab,
    ),
    { type: "theme", colorScheme: "dark", accentHex: "#0B57D0", tokens: { radius: "8px" } },
  )

  // Reject invalid action, insets (NaN, -Infinity, strings, out-of-range), theme, seq, unknown types
  for (const invalid of [
    null,
    "navigate",
    [],
    { ...base, type: "unknown" },
    { ...base, type: "navigated", tab: "unknown" },
    { ...base, type: "action", revision: -1, id: "save" },
    { ...base, type: "action", revision: 1.5, id: "save" },
    { ...base, type: "action", revision: 1, id: "" },
    { ...base, type: "action", revision: 1, id: "x".repeat(257) },
    { ...base, type: "insets", top: Number.NaN, right: 0, bottom: 0, left: 0 },
    { ...base, type: "insets", top: 0, right: -Infinity, bottom: 0, left: 0 },
    { ...base, type: "insets", top: "0", right: 0, bottom: 0, left: 0 },
    { ...base, type: "insets", top: 0, right: 0, bottom: 1000.1, left: 0 },
    { ...base, type: "insets", top: 0, right: 0, bottom: -0.1, left: 0 },
    { ...base, type: "theme", colorScheme: "sepia" },
    { ...base, type: "theme", colorScheme: "dark", accentHex: "red" },
    { ...base, type: "theme", colorScheme: "dark", tokens: { k: 123 } },
    { ...base, type: "theme", colorScheme: "dark", tokens: JSON.parse('{"__proto__":"x"}') },
    { ...base, type: "theme", colorScheme: "dark", tokens: { constructor: "x" } },
    { ...base, type: "menu", seq: -1 },
    { ...base, type: "menu", seq: 1.5 },
    { ...base, type: "menu", seq: Number.NaN },
    { ...base, type: "menu", seq: "1" },
  ]) {
    assert.equal(readNavigationEvent(invalid, "e1", acceptsTab), null)
  }

  // Capability enforcement when capabilities option is supplied
  assert.equal(EVENT_CAPABILITY.navigate, "navigation")
  assert.equal(EVENT_CAPABILITY.navigated, "navigation")
  assert.equal(EVENT_CAPABILITY.menu, "menu")
  assert.equal(EVENT_CAPABILITY.action, "action")
  assert.equal(EVENT_CAPABILITY.lifecycle, "lifecycle")
  assert.equal(EVENT_CAPABILITY.insets, "insets")
  assert.equal(EVENT_CAPABILITY.theme, "theme")

  const navOnly = { capabilities: ["navigation"] }
  assert.deepEqual(
    readNavigationEvent({ ...base, type: "navigate", tab: "home" }, "e1", acceptsTab, navOnly),
    { type: "navigate", tab: "home" },
  )
  assert.deepEqual(
    readNavigationEvent({ ...base, type: "navigated", tab: "home" }, "e1", acceptsTab, navOnly),
    { type: "navigated", tab: "home" },
  )
  for (const event of [
    { ...base, type: "menu" },
    { ...base, type: "action", revision: 1, id: "a" },
    { ...base, type: "lifecycle", state: "active" },
    { ...base, type: "insets", top: 0, right: 0, bottom: 20, left: 0 },
    { ...base, type: "theme", colorScheme: "light" },
  ]) {
    assert.equal(readNavigationEvent(event, "e1", acceptsTab, navOnly), null)
  }
  assert.equal(
    readNavigationEvent({ ...base, type: "navigate", tab: "home" }, "e1", acceptsTab, {
      capabilities: [],
    }),
    null,
  )
})

test("createNavigationEventReader drops stale, reordered, and duplicate sequences without poisoning state", () => {
  const acceptsTab = createTabGuard(["home", "guide"])
  const reader = createNavigationEventReader("e1", acceptsTab, {
    version: 2,
    capabilities: ["navigation", "insets"],
  })

  // Invalid event with high seq must not advance lastSeq
  assert.equal(
    reader({ version: 2, epoch: "e1", seq: 99, type: "navigate", tab: "unknown" }),
    null,
  )
  assert.equal(reader.getLastSeq(), null)

  // Missing capability with high seq must not advance lastSeq
  assert.equal(reader({ version: 2, epoch: "e1", seq: 100, type: "menu" }), null)
  assert.equal(reader.getLastSeq(), null)

  // Valid increasing sequence numbers
  assert.deepEqual(
    reader({ version: 2, epoch: "e1", seq: 1, type: "navigate", tab: "guide" }),
    { type: "navigate", tab: "guide", seq: 1 },
  )
  assert.equal(reader.getLastSeq(), 1)

  // Duplicate and reordered sequences are dropped
  assert.equal(reader({ version: 2, epoch: "e1", seq: 1, type: "navigate", tab: "home" }), null)
  assert.equal(reader({ version: 2, epoch: "e1", seq: 0, type: "navigate", tab: "home" }), null)

  assert.deepEqual(
    reader({ version: 2, epoch: "e1", seq: 3, type: "navigate", tab: "home" }),
    { type: "navigate", tab: "home", seq: 3 },
  )
  assert.equal(reader({ version: 2, epoch: "e1", seq: 2, type: "navigate", tab: "guide" }), null)

  // requireSeq mode drops unsequenced events
  const strictReader = createNavigationEventReader("e1", acceptsTab, {
    version: 2,
    requireSeq: true,
  })
  assert.equal(strictReader({ version: 2, epoch: "e1", type: "navigate", tab: "home" }), null)
  assert.deepEqual(
    strictReader.read({ version: 2, epoch: "e1", seq: 1, type: "navigate", tab: "home" }),
    { type: "navigate", tab: "home", seq: 1 },
  )

  // Reset rotates epoch and clears sequence counter
  reader.reset("e2")
  assert.equal(reader.getEpoch(), "e2")
  assert.equal(reader.getLastSeq(), null)
  assert.equal(reader({ version: 2, epoch: "e1", seq: 4, type: "navigate", tab: "guide" }), null)
  assert.deepEqual(
    reader({ version: 2, epoch: "e2", seq: 1, type: "navigate", tab: "guide" }),
    { type: "navigate", tab: "guide", seq: 1 },
  )
})

test("isValidOrigin matches Swift WebOrigin and ShellConfig rules including :443 parity", () => {
  // Permitted canonical HTTPS origin and explicit :443 default port
  assert.equal(isValidOrigin("https://example.org/read?q=2", "https://example.org"), true)
  assert.equal(isValidOrigin("https://example.org:443/read?q=2", "https://example.org"), true)
  assert.equal(isValidOrigin("HTTPS://EXAMPLE.ORG:443/read", "https://example.org"), true)
  assert.equal(isValidOrigin(new URL("https://example.org/guide"), "https://example.org"), true)
  assert.equal(
    isValidOrigin("https://example.org:8443/path", "https://example.org:8443"),
    true,
  )

  // Reject foreign hosts, wrong ports, credentials, non-HTTPS schemes, invalid inputs
  for (const target of [
    "https://example.org.evil.org/",
    "https://sub.example.org/",
    "https://example.org:8443/read",
    "https://user@example.org/",
    "https://user:pass@example.org/",
    "https://@example.org/",
    " https://example.org/ ",
    "https://example.org/\n",
    "http://example.org/",
    "javascript:alert(1)",
    "data:text/html,hi",
    "/relative/path",
    "",
    null,
    undefined,
    42,
  ]) {
    assert.equal(isValidOrigin(target, "https://example.org"), false)
  }

  // Reject non-canonical trusted origins
  for (const badTrusted of [
    "https://example.org/",
    "https://example.org:443",
    "https://example.org/path",
    "https://user@example.org",
    "https://127.0.0.1",
    "https://intranet",
    "https://192.168.1.1",
    "https://a..b.org",
    "http://127.0.0.1:8080",
    "http://localhost:8000",
  ]) {
    assert.equal(isValidOrigin("https://example.org/", badTrusted), false)
  }

  // Opt-in loopback HTTP
  assert.equal(
    isValidOrigin("http://127.0.0.1:8080/guide.html", "http://127.0.0.1:8080", {
      allowLoopback: true,
    }),
    true,
  )
  assert.equal(
    isValidOrigin("http://127.0.0.1:9000/guide.html", "http://127.0.0.1:8080", {
      allowLoopback: true,
    }),
    false,
  )
  assert.equal(
    isValidOrigin("http://localhost:80/page", "http://localhost", { allowLoopback: true }),
    true,
  )
  assert.equal(
    isValidOrigin("http://[::1]:8080/page", "http://[::1]:8080", { allowLoopback: true }),
    true,
  )
  assert.equal(
    isValidOrigin("http://example.org/", "http://example.org", { allowLoopback: true }),
    false,
  )
})

test("waitForBridgeHandshake connects or falls back to plain web on timeout, abort, or version mismatch", async () => {
  // Immediate connection
  const sent = []
  const bridge = {
    platform: "ios",
    version: 1,
    supportedVersions: [1, 2],
    epoch: "e-boot",
    capabilities: ["navigation", "insets"],
    postMessage(msg) {
      sent.push(msg)
    },
  }
  const connected = await waitForBridgeHandshake(bridge, { timeoutMs: 100 })
  assert.equal(connected.mode, "native")
  assert.equal(connected.version, 2)
  assert.equal(connected.epoch, "e-boot")
  assert.deepEqual(sent, [
    { version: 2, epoch: "e-boot", type: "handshake", supportedVersions: [1, 2] },
  ])

  // Async late bridge attachment before timeout
  let lateBridge = null
  setTimeout(() => {
    lateBridge = {
      platform: "ios",
      version: 1,
      epoch: "e-late",
      capabilities: ["navigation"],
      postMessage() {},
    }
  }, 15)
  const asyncResult = await waitForBridgeHandshake(() => lateBridge, {
    timeoutMs: 200,
    pollIntervalMs: 5,
  })
  assert.equal(asyncResult.mode, "native")
  assert.equal(asyncResult.version, 1)
  assert.equal(asyncResult.epoch, "e-late")

  // Timeout triggers web fallback
  const reasons = []
  const timedOut = await waitForBridgeHandshake(() => null, {
    timeoutMs: 25,
    pollIntervalMs: 5,
    onFallback(reason) {
      reasons.push(reason)
    },
  })
  assert.deepEqual(timedOut, { mode: "web", reason: "timeout" })
  assert.deepEqual(reasons, ["timeout"])

  // Unsupported version triggers immediate web fallback
  const badVersion = await waitForBridgeHandshake(
    {
      platform: "ios",
      version: 3,
      supportedVersions: [3],
      epoch: "e-v3",
      capabilities: ["navigation"],
      postMessage() {},
    },
    { timeoutMs: 100 },
  )
  assert.deepEqual(badVersion, { mode: "web", reason: "unsupported-version" })

  // Direct missing bridge falls back immediately without waiting for timeout
  const missingResult = await waitForBridgeHandshake(undefined, { timeoutMs: 5000 })
  assert.deepEqual(missingResult, { mode: "web", reason: "missing-bridge" })

  // Bridge whose postMessage throws falls back cleanly
  const throwingResult = await waitForBridgeHandshake(
    {
      platform: "ios",
      version: 1,
      epoch: "e-throw",
      capabilities: ["navigation"],
      postMessage() {
        throw new Error("bridge disconnected")
      },
    },
    { timeoutMs: 100 },
  )
  assert.deepEqual(throwingResult, { mode: "web", reason: "missing-bridge" })

  // AbortSignal triggers clean web fallback without hanging
  const ac = new AbortController()
  const abortPromise = waitForBridgeHandshake(() => null, {
    timeoutMs: 5000,
    pollIntervalMs: 10,
    signal: ac.signal,
  })
  ac.abort()
  assert.deepEqual(await abortPromise, { mode: "web", reason: "aborted" })
})

test("acceptance scenario: draft -> switch tab -> return -> process termination -> retry rejects stale messages", async () => {
  const acceptsTab = createTabGuard(["home", "guide"])
  const posted = []
  const tabDrafts = new Map([["home", ""]])
  let selectedTab = "home"

  const makeNativeBridge = (epoch) => ({
    platform: "ios",
    version: 1,
    supportedVersions: [1, 2],
    epoch,
    capabilities: ["navigation", "lifecycle", "insets"],
    postMessage(msg) {
      posted.push(msg)
    },
  })

  // 1. Initial boot in doc-1
  const controller1 = createHandshakeController({ timeoutMs: 100 })
  const res1 = await controller1.start(makeNativeBridge("doc-1"))
  assert.equal(res1.mode, "native")
  assert.equal(res1.version, 2)

  const reader = createNavigationEventReader(res1.epoch, acceptsTab, {
    version: res1.version,
    capabilities: res1.capabilities,
    requireSeq: true,
  })

  // 2. Student writes a draft on Home
  tabDrafts.set("home", "Lab report introduction draft")
  assert.equal(selectedTab, "home")

  // 3. Switch to Guide and send navigation acknowledgement
  const toGuide = reader({
    version: 2,
    epoch: "doc-1",
    seq: 1,
    type: "navigate",
    tab: "guide",
  })
  assert.deepEqual(toGuide, { type: "navigate", tab: "guide", seq: 1 })
  selectedTab = toGuide.tab
  assert.equal(controller1.acknowledgeNavigation(selectedTab, toGuide.seq), true)

  // Stale/duplicate sequence must not change the page
  assert.equal(
    reader({ version: 2, epoch: "doc-1", seq: 1, type: "navigate", tab: "home" }),
    null,
  )
  assert.equal(selectedTab, "guide")

  // 4. Return to Home; draft is preserved
  const backHome = reader({
    version: 2,
    epoch: "doc-1",
    seq: 2,
    type: "navigate",
    tab: "home",
  })
  assert.deepEqual(backHome, { type: "navigate", tab: "home", seq: 2 })
  selectedTab = backHome.tab
  assert.equal(tabDrafts.get("home"), "Lab report introduction draft")
  assert.equal(controller1.acknowledgeNavigation(selectedTab, backHome.seq), true)

  // 5. Web content process terminates and Retry reloads permitted URL in new epoch doc-2
  assert.equal(isValidOrigin("https://example.org/home", "https://example.org"), true)
  controller1.dispose()

  const controller2 = createHandshakeController({ timeoutMs: 100 })
  const res2 = await controller2.start(makeNativeBridge("doc-2"))
  assert.equal(res2.mode, "native")
  assert.equal(res2.epoch, "doc-2")
  reader.reset(res2.epoch, {
    version: res2.version,
    capabilities: res2.capabilities,
    requireSeq: true,
  })

  // Late/stale message from doc-1 arrives after process recovery -> rejected!
  assert.equal(
    reader({ version: 2, epoch: "doc-1", seq: 3, type: "navigate", tab: "guide" }),
    null,
  )
  assert.equal(selectedTab, "home")
  assert.equal(tabDrafts.get("home"), "Lab report introduction draft")

  // Fresh message in doc-2 works and is acknowledged
  const fresh = reader({
    version: 2,
    epoch: "doc-2",
    seq: 1,
    type: "navigate",
    tab: "guide",
  })
  assert.deepEqual(fresh, { type: "navigate", tab: "guide", seq: 1 })
  selectedTab = fresh.tab
  assert.equal(controller2.acknowledgeNavigation(selectedTab, fresh.seq), true)
  controller2.dispose()

  // Verify acknowledgements were sent with matching epochs and sequences
  const acks = posted.filter((m) => m.type === "navigated")
  assert.deepEqual(acks, [
    { version: 2, epoch: "doc-1", type: "navigated", tab: "guide", seq: 1 },
    { version: 2, epoch: "doc-1", type: "navigated", tab: "home", seq: 2 },
    { version: 2, epoch: "doc-2", type: "navigated", tab: "guide", seq: 1 },
  ])
})

test("four-way protocol version matrix: old/new web (v1/v2) x old/new native (v1/v2)", async () => {
  assert.deepEqual(SUPPORTED_PROTOCOL_VERSIONS, [1, 2])
  const acceptsTab = createTabGuard(["home", "guide"])

  const oldNativeBridge = {
    platform: "ios",
    version: 1,
    epoch: "e-old-native",
    capabilities: ["navigation"],
    postMessage() {},
  }
  const newNativeBridge = {
    platform: "ios",
    version: 1,
    supportedVersions: [1, 2],
    epoch: "e-new-native",
    capabilities: ["navigation", "theme"],
    postMessage() {},
  }

  // 1. Old web (v1 only) x Old native (v1 only) -> v1
  assert.equal(readIOSBridge(oldNativeBridge), oldNativeBridge)
  assert.equal(negotiateProtocolVersion(oldNativeBridge, [1]), 1)
  assert.deepEqual(
    readNavigationEvent(
      { version: 1, epoch: "e-old-native", type: "navigate", tab: "guide" },
      "e-old-native",
      acceptsTab,
    ),
    { type: "navigate", tab: "guide" },
  )

  // 2. Old web (v1 only) x New native (v1 & v2) -> v1
  assert.equal(readIOSBridge(newNativeBridge), newNativeBridge)
  const oldWebNewNative = negotiateIOSBridge(newNativeBridge, { supportedVersions: [1] })
  assert.equal(oldWebNewNative?.version, 1)
  assert.deepEqual(
    readNavigationEvent(
      { version: 1, epoch: "e-new-native", type: "navigate", tab: "home" },
      "e-new-native",
      acceptsTab,
      { version: oldWebNewNative.version, capabilities: oldWebNewNative.capabilities },
    ),
    { type: "navigate", tab: "home" },
  )

  // 3. New web (v1 & v2) x Old native (v1 only) -> v1
  const newWebOldNative = negotiateIOSBridge(oldNativeBridge, { supportedVersions: [1, 2] })
  assert.equal(newWebOldNative?.version, 1)
  const r3 = createNavigationEventReader("e-old-native", acceptsTab, {
    version: newWebOldNative.version,
    capabilities: newWebOldNative.capabilities,
  })
  assert.deepEqual(
    r3({ version: 1, epoch: "e-old-native", type: "navigate", tab: "guide" }),
    { type: "navigate", tab: "guide" },
  )
  assert.equal(
    r3({ version: 2, epoch: "e-old-native", seq: 1, type: "navigate", tab: "home" }),
    null,
  )

  // 4. New web (v1 & v2) x New native (v1 & v2) -> v2
  const newWebNewNative = negotiateIOSBridge(newNativeBridge, { supportedVersions: [1, 2] })
  assert.equal(newWebNewNative?.version, 2)
  const r4 = createNavigationEventReader("e-new-native", acceptsTab, {
    version: newWebNewNative.version,
    capabilities: newWebNewNative.capabilities,
  })
  assert.deepEqual(
    r4({ version: 2, epoch: "e-new-native", seq: 1, type: "navigated", tab: "guide" }),
    { type: "navigated", tab: "guide", seq: 1 },
  )
  assert.deepEqual(
    r4({ version: 2, epoch: "e-new-native", seq: 2, type: "theme", colorScheme: "dark" }),
    { type: "theme", colorScheme: "dark", seq: 2 },
  )
  assert.equal(
    r4({ version: 1, epoch: "e-new-native", type: "navigate", tab: "home" }),
    null,
  )

  // Also verify v2-advertising native ({ version: 2, supportedVersions: [1, 2] })
  const v2PrimaryNative = { ...newNativeBridge, version: 2 }
  assert.equal(negotiateIOSBridge(v2PrimaryNative, { supportedVersions: [1] })?.version, 1)
  assert.equal(negotiateIOSBridge(v2PrimaryNative, { supportedVersions: [1, 2] })?.version, 2)

  // Incompatible versions negotiate to null
  assert.equal(negotiateProtocolVersion({ version: 3 }, [1, 2]), null)
  assert.equal(negotiateProtocolVersion({ version: 1, supportedVersions: [] }, [1, 2]), null)
  assert.equal(negotiateProtocolVersion({ version: 1, supportedVersions: ["2"] }, [1, 2]), null)
})

test("handshake termination is deterministic under pre-abort, dispose, and throwing onFallback", async () => {
  // 1. Pre-aborted signal with getter never invokes getter or posts handshake
  const preAborted = new AbortController()
  preAborted.abort()
  let getterCalls = 0
  let postCalls = 0
  const validBridge = {
    platform: "ios",
    version: 1,
    supportedVersions: [1, 2],
    epoch: "e-abort",
    capabilities: ["navigation"],
    postMessage() {
      postCalls += 1
    },
  }
  const preAbortGetterResult = await waitForBridgeHandshake(
    () => {
      getterCalls += 1
      return validBridge
    },
    { signal: preAborted.signal, timeoutMs: 200 },
  )
  assert.deepEqual(preAbortGetterResult, { mode: "web", reason: "aborted" })
  assert.equal(getterCalls, 0)
  assert.equal(postCalls, 0)

  // 2. Pre-aborted signal on acceptBridge does not post handshake
  const preAbortCtrl = createHandshakeController({ signal: preAborted.signal, timeoutMs: 200 })
  assert.equal(preAbortCtrl.acceptBridge(validBridge), false)
  assert.equal(postCalls, 0)
  assert.deepEqual(await preAbortCtrl.promise, { mode: "web", reason: "aborted" })

  // 3. dispose() while pending resolves promise deterministically and blocks subsequent accepts
  const pendingCtrl = createHandshakeController({ timeoutMs: 5000 })
  const pendingPromise = pendingCtrl.start()
  pendingCtrl.dispose()
  assert.deepEqual(await pendingPromise, { mode: "web", reason: "aborted" })
  assert.equal(pendingCtrl.getState(), "fallback")
  assert.equal(pendingCtrl.acceptBridge(validBridge), false)
  assert.equal(postCalls, 0)
  assert.equal(pendingCtrl.acknowledgeNavigation("home", 1), false)

  // 4. dispose() after connection blocks subsequent navigation acknowledgements
  const posted = []
  const connectedCtrl = createHandshakeController({ timeoutMs: 200 })
  const connectedRes = await connectedCtrl.start({
    ...validBridge,
    postMessage(msg) {
      posted.push(msg)
    },
  })
  assert.equal(connectedRes.mode, "native")
  assert.equal(connectedCtrl.acknowledgeNavigation("guide", 1), true)
  connectedCtrl.dispose()
  assert.equal(connectedCtrl.acknowledgeNavigation("home", 2), false)
  assert.equal(posted.filter((m) => m.type === "navigated").length, 1)

  // 5. Throwing onFallback does not strand the promise (timeout, abort, missing-bridge, dispose)
  let fallbackAttempts = 0
  const throwingTimeout = await waitForBridgeHandshake(() => null, {
    timeoutMs: 15,
    pollIntervalMs: 5,
    onFallback() {
      fallbackAttempts += 1
      throw new Error("callback boom")
    },
  })
  assert.deepEqual(throwingTimeout, { mode: "web", reason: "timeout" })

  const throwingMissing = await waitForBridgeHandshake(undefined, {
    timeoutMs: 100,
    onFallback() {
      fallbackAttempts += 1
      throw new Error("missing boom")
    },
  })
  assert.deepEqual(throwingMissing, { mode: "web", reason: "missing-bridge" })

  const throwingDisposeCtrl = createHandshakeController({
    timeoutMs: 5000,
    onFallback() {
      fallbackAttempts += 1
      throw new Error("dispose boom")
    },
  })
  const disposePromise = throwingDisposeCtrl.start()
  throwingDisposeCtrl.dispose()
  assert.deepEqual(await disposePromise, { mode: "web", reason: "aborted" })
  assert.equal(fallbackAttempts, 3)
})
