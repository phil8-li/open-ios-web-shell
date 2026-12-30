import test from "node:test"
import assert from "node:assert/strict"

import {
  EVENT_CAPABILITY,
  SUPPORTED_PROTOCOL_VERSIONS,
  createHandshakeController,
  createNavigationEventReader,
  createTabGuard,
  createOriginMatcher,
  createWarmTabStateStore,
  postNativeRequest,
  readNavigationBatch,
  syncViewportCSS,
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

test("origin fast path requires exact authority boundaries and caches loopback policy separately", () => {
  const origin = "https://example.org"
  const matches = createOriginMatcher(origin)
  for (const suffix of ["", "/", "?a=@example.com", "#other", "/p@q", ":443/page"]) {
    assert.equal(matches(origin + suffix), true)
    assert.equal(isValidOrigin(origin + suffix, origin), true)
  }
  for (const suffix of [".net", ":444", "@example.net", "\t", "/\naa", "/ ", "\n.evil"]) {
    assert.equal(matches(origin + suffix), false)
  }
  assert.equal(createOriginMatcher(origin + "/")(origin), false)
  assert.equal(isValidOrigin(origin, undefined), false)
  assert.equal(matches(new URL("https://example.org:443")), true)
  const loopback = "http://localhost"
  for (const allowLoopback of [true, false, true, false]) {
    assert.equal(isValidOrigin(loopback, loopback, { allowLoopback }), allowLoopback)
  }
})

const acceptsHome = createTabGuard(["home"])
const v2 = { version: 2, epoch: "current" }
const inset = { ...v2, type: "insets", top: 0, right: 0, bottom: 34, left: 0 }
const viewport = { ...inset, type: "viewport", seq: 1, width: 320, height: 640, keyboard: 100 }

test("batch coalescing validates every event and never crosses an action or advances on a rejection", () => {
  const capabilities = ["navigation", "insets", "action"]
  const reader = createNavigationEventReader(v2.epoch, acceptsHome, { version: 2, capabilities, snapshotCapabilities: true })
  capabilities.splice(0) // immutable policy snapshot until reset
  assert.equal(reader({ ...inset, epoch: undefined }), null)
  assert.equal(reader({ ...inset, epoch: 123 }), null)
  assert.equal(reader.stats().droppedStaleEpoch, 0)
  const a = { ...inset, seq: 1 }
  const b = { ...inset, seq: 2, bottom: 100 }
  const action = { ...v2, type: "action", revision: 1, id: "save", seq: 3 }
  const result = readNavigationBatch([
    a, { ...inset, seq: 99, left: NaN }, b, b, action,
    { ...inset, seq: 4 }, { ...inset, seq: 100, epoch: "old" },
    { ...v2, seq: 101, type: "navigate", tab: "missing" }, { ...v2, type: "menu", seq: 102 },
  ], reader, { coalesceInsets: true })
  assert.deepEqual(result.map(({ type, seq }) => [type, seq]), [["insets", 2], ["action", 3], ["insets", 4]])
  assert.equal(reader.getLastSeq(), 4)
  assert.equal(result[0].bottom, 100)
  assert.deepEqual(reader.stats(), {
    accepted: 4, droppedStaleEpoch: 1, droppedStaleSeq: 1,
    droppedMissingCap: 1, droppedUnknownTab: 1, coalescedInsets: 1,
  })
  reader.stats().accepted = 999
  reader.reset(v2.epoch)
  assert.deepEqual(reader.readBatch([a, b]).map(x => x.seq), [1, 2])
  assert.equal(reader.stats().accepted, 6)
  reader.reset(v2.epoch, { version: 2, capabilities: [] })
  assert.equal(reader(a), null)
})

test("structured v2 viewport metrics are opt-in and CSS updates use only fixed pixel properties", () => {
  const options = { capabilities: ["viewport"], version: [1, 2] }
  assert.equal(createNavigationEventReader(v2.epoch, acceptsHome, options)(viewport), null)
  const read = createNavigationEventReader(v2.epoch, acceptsHome, { ...options, structured: true })
  for (const bad of [{ version: 1 }, { seq: undefined }, { keyboard: Infinity }, { width: -1 },
    { height: 16385 }, { keyboard: "50px" }, { top: 1001 }, { left: -1 }]) {
    assert.equal(read({ ...viewport, ...bad }), null)
  }
  const parsed = read(viewport)
  const properties = new Map()
  const style = { setProperty: (key, value) => properties.set(key, value) }
  assert.equal(syncViewportCSS(style, { ...parsed, width: NaN }), false)
  assert.equal(properties.size, 0)
  assert.equal(syncViewportCSS(style, parsed), true)
  assert.equal(properties.size, 7)
  assert.equal(properties.get("--webshell-keyboard"), "100px")
  assert.equal(properties.get("--webshell-bottom"), "34px")
})

test("structured requests require v2 capabilities, fresh sequences and bounded fields", async () => {
  const sent = []
  const controller = createHandshakeController()
  const result = await controller.start({
    ...v2, platform: "ios", capabilities: ["navigation", "haptics", "sheet"],
    postMessage(message) { sent.push(message) },
  })
  const read = createNavigationEventReader(v2.epoch, acceptsHome, {
    version: 2, structured: true, capabilities: result.capabilities,
  })
  let seq = 0
  for (const style of ["light", "medium", "heavy", "selection", "success", "warning", "error"]) {
    const request = { type: "haptic", style, seq: ++seq }
    assert.equal(postNativeRequest(result, { ...request, version: 1, epoch: "old", extra: true }), true)
    assert.deepEqual(sent.at(-1), { ...v2, ...request })
    assert.deepEqual(read(sent.at(-1)), request)
    assert.equal(read(sent.at(-1)), null)
  }
  const sheet = { type: "sheet", id: "settings", detents: ["medium", "large"], seq: ++seq }
  for (const bad of [{ seq: true }, { seq: Number.MAX_SAFE_INTEGER + 1 }, { id: "" },
    { id: "x".repeat(257) }, { detents: [] }, { detents: ["small"] }, { detents: ["large", "large"] },
    { detents: ["medium", "large", "medium"] }, { type: "haptic", style: "custom" }]) {
    assert.equal(postNativeRequest(result, { ...sheet, ...bad }), false)
    assert.equal(read({ ...v2, ...sheet, ...bad }), null)
  }
  assert.equal(postNativeRequest({ ...result, version: 1 }, sheet), false)
  assert.equal(postNativeRequest({ ...result, capabilities: [] }, sheet), false)
  assert.equal(postNativeRequest(result, sheet), true)
  const parsed = read(sent.at(-1))
  assert.deepEqual(parsed, sheet)
  sheet.detents.pop()
  assert.equal(parsed.detents.length, 2)
  read.reset(v2.epoch, { version: 2 })
  assert.equal(read(sent.at(-1)), null)
  assert.equal(sent.length, 9)
  controller.dispose()
})

test("warm tabs enforce UTF-8 limits, isolate copies, evict least recently used and restore bounded state", () => {
  for (const value of [0, -1, 1.5, Infinity, NaN]) {
    assert.throws(() => createWarmTabStateStore({ maxTabs: value }), RangeError)
    assert.throws(() => createWarmTabStateStore({ maxEntryBytes: value }), RangeError)
  }
  const options = { maxTabs: 2, maxEntryBytes: 64 }
  const store = createWarmTabStateStore(options)
  const draft = { draft: "🧭", scrollY: 5 }
  assert.equal(store.set("a", draft), true)
  draft.draft = "mutated"
  store.set("b", { draft: "" })
  store.get("a").scrollY = 20
  store.set("c", { draft: "new" })
  assert.equal(store.get("b"), undefined)
  for (const bad of [null, {}, { draft: "🧭".repeat(16) }, { draft: "", scrollX: NaN }]) {
    assert.equal(store.set("a", bad), false)
  }
  const recovered = createWarmTabStateStore(options)
  const snapshot = JSON.parse(JSON.stringify(store.snapshot()))
  assert.equal(recovered.restore(snapshot), 2)
  snapshot[0][1].draft = "mutated"
  assert.deepEqual(recovered.get("a"), { draft: "🧭", scrollY: 5 })
  for (let i = 0; i < 100_000; i++) recovered.set(`destination-${i}`, { draft: "x" })
  assert.equal(recovered.size, 2)
  assert.deepEqual(recovered.snapshot().map(([key]) => key), ["destination-99998", "destination-99999"])
  assert.equal(recovered.restore([["bad", {}], ["clean", { draft: "a" }], null]), 1)
  recovered.clear()
  assert.equal(recovered.size, 0)
})

test("100,000 interleaved messages across 100 destinations retain isolated sequence watermarks", () => {
  const tabs = Array.from({ length: 100 }, (_, i) => `tab-${i}`)
  const guard = createTabGuard(tabs)
  const readers = tabs.map(epoch => createNavigationEventReader(epoch, guard, {
    version: 2, capabilities: ["navigation", "action", "insets"], requireSeq: true,
  }))
  for (let seq = 1; seq <= 1000; seq++) {
    for (const [i, read] of readers.entries()) {
      const epoch = tabs[i]
      const event = seq % 3 === 0 ? { type: "navigate", tab: tabs[(seq + i) % tabs.length] }
        : seq % 3 === 1 ? { type: "action", id: "tap", revision: seq } : inset
      assert.equal(read({ ...event, version: 2, epoch, seq }).seq, seq)
    }
  }
  for (const read of readers) {
    assert.equal(read.stats().accepted, 1000)
    assert.equal(read.getLastSeq(), 1000)
  }
})

test("10,000 tab switches acknowledge exactly once and retired controllers cannot issue late acks", async () => {
  let acks = 0
  const tabs = ["home", "guide"]
  const guard = createTabGuard(tabs)
  for (let i = 0; i < 100; i++) {
    const epoch = `d-${i}`
    const controller = createHandshakeController({ timeoutMs: 5000 })
    controller.start()
    assert.equal(controller.acceptBridge({
      version: 2, epoch, platform: "ios", capabilities: ["navigation"],
      postMessage(message) { if (message.type === "navigated") acks++ },
    }), true)
    const read = createNavigationEventReader(epoch, guard, { version: 2, requireSeq: true })
    for (let seq = 1; seq <= 100; seq++) {
      const request = { type: "navigate", tab: tabs[seq % 2], epoch, version: 2, seq }
      const event = read(request)
      assert.equal(controller.acknowledgeNavigation(event.tab, event.seq), true)
      assert.equal(read(request), null)
    }
    controller.dispose()
    assert.equal(controller.acknowledgeNavigation("home", 101), false)
    const timedOut = createHandshakeController({ timeoutMs: 0 })
    assert.deepEqual(await timedOut.start(), { mode: "web", reason: "timeout" })
  }
  assert.equal(acks, 10_000)
})


test("coalescing never mutates an earlier burst, skips a reordered sample and supports unsequenced inputs", () => {
  const reader = createNavigationEventReader(v2.epoch, acceptsHome, { version: 2 })
  const batch = values => reader.readBatch(values, { coalesceInsets: true })
  const first = batch([{ ...inset, seq: 1 }, { ...inset, seq: 10 }, { ...inset, seq: 2, bottom: 999 }])
  assert.equal(first[0].seq, 10)
  const second = batch([{ ...inset, seq: 11 }, inset, { ...inset, seq: 12, bottom: 123 }])
  assert.equal(second[0].bottom, 123)
  assert.equal(first[0].bottom, 34)
  assert.equal(first[0].seq, 10)
  assert.equal(reader.stats().coalescedInsets, 3)
  assert.equal(reader.stats().droppedStaleSeq, 1)
})


test("live grants observe both replacement and in-place revocation unless snapshotting is explicit", () => {
  const options = { version: 2, capabilities: ["insets"] }
  const reader = createNavigationEventReader(v2.epoch, acceptsHome, options)
  options.capabilities = []
  assert.equal(reader(inset), null)
  options.capabilities.push("insets")
  assert.equal(reader(inset).type, "insets")
  options.capabilities.pop()
  assert.equal(reader(inset), null)
  assert.equal(reader.stats().droppedMissingCap, 2)
})

test("reentrant reads and same-epoch resets cannot overwrite accepted insets or advance a new watermark", () => {
  const reader = createNavigationEventReader(v2.epoch, acceptsHome, { version: 2 })
  const result = reader.readBatch([
    { ...inset, seq: 1 },
    { ...inset, seq: 2, get bottom() { reader({ ...inset, seq: 3 }); return 2 } },
  ], { coalesceInsets: true })
  assert.deepEqual(result.map(event => [event.seq, event.bottom]), [[1, 34]])
  assert.equal(reader.getLastSeq(), 3)
  assert.equal(reader.stats().droppedStaleSeq, 1)
  const resetter = createNavigationEventReader(v2.epoch, () => {
    resetter.reset(v2.epoch)
    return true
  }, { version: 2 })
  const navigate = { ...v2, type: "navigate", tab: "home", seq: 100 }
  assert.equal(resetter(navigate), null)
  assert.equal(resetter.getLastSeq(), null)
  assert.deepEqual(resetter.readBatch([{ ...inset, seq: 1 }, navigate]), [])
  assert.equal(resetter.getLastSeq(), null)
})

import { readFileSync } from "node:fs"
import * as api from "./dist/index.js"

const origin = "https://example.org"
const destinations = ["home", "guide", "notes", "tasks", "settings"].map(id => ({ id, path: `/${id}` }))
const config = { origin, destinations, mode: "shared" }
const frame = { isMainFrame: true, sourceOrigin: origin }
const confirm = { type: "chrome", status: "confirmed" }
const peer = { platform: "ios", version: 2, epoch: "boot", capabilities: ["navigation", "chrome"], postMessage() {} }

test("handshake snapshots epoch once and never overwrites a reentrant fallback", async () => {
  for (const operation of ["dispose", "fallback"]) {
    const controller = createHandshakeController()
    const accepted = controller.acceptBridge({ ...peer, postMessage() { controller[operation]() } })
    assert.equal(accepted, false)
    assert.equal(controller.getState(), "fallback")
    assert.deepEqual(await controller.promise, { mode: "web", reason: operation === "dispose" ? "aborted" : "timeout" })
    assert.equal(controller.getResult(), await controller.promise)
    assert.equal(controller.acknowledgeNavigation("home"), false)
  }
  const nested = createHandshakeController()
  let acceptedNested
  assert.equal(nested.acceptBridge({ ...peer, postMessage() { acceptedNested = nested.acceptBridge(peer) } }), true)
  assert.equal(acceptedNested, false)
  let reads = 0, sent
  const connected = await createHandshakeController().start({
    ...peer, get epoch() { return String(++reads) }, postMessage(message) { sent = message.epoch },
  })
  assert.equal(reads, 1)
  assert.equal(connected.epoch, sent)
})

test("direct and polled getters both report incompatible iOS versions without waiting for timeout", async () => {
  const unsupported = { ...peer, version: 3, supportedVersions: [3] }
  for (const delay of [0, 1]) {
    let calls = 0
    const result = await waitForBridgeHandshake(() => calls++ < delay ? undefined : unsupported,
      { timeoutMs: delay ? 500 : 0, pollIntervalMs: 1 })
    assert.deepEqual(result, { mode: "web", reason: "unsupported-version" })
    assert.equal(calls, delay + 1)
  }
})

test("URL trust rejects lossy raw spellings on both authority paths; @ outside authority is valid", () => {
  for (const prefix of [origin, origin.toUpperCase(), origin + ":443"]) {
    for (const code of [...Array.from({ length: 33 }, (_, i) => i), 92, 127]) {
      const c = String.fromCharCode(code)
      for (const suffix of ["/a" + c + "z", "?x=" + c, "#" + c]) assert.equal(isValidOrigin(prefix + suffix, origin), false)
    }
    for (const suffix of ["/p@q", "?a=@example.com", "#@x", "/path:/foo", "/a%20b?q=%25#%40"]) {
      assert.equal(isValidOrigin(prefix + suffix, origin), true)
    }
  }
  assert.equal(isValidOrigin("https://%65xample.org/guide", origin), false)
  assert.equal(isValidOrigin("https://example%2eorg/guide", origin), false)
  assert.equal(isValidOrigin("https:example.org/path://other", origin), false)
  for (const suffix of [":", ":/", ":?", ":#", "\\@evil.org", ":4430/", ":443@evil.org"]) {
    assert.equal(isValidOrigin(origin + suffix, origin), false)
  }
  for (let i = 0; i < 40; i++) {
    const host = `https://demo${i}.example.org`
    assert.equal(isValidOrigin(host + ":443/x", host), true)
    assert.equal(isValidOrigin(origin, host), false)
  }
  assert.equal(isValidOrigin("http://localhost:80/x", "http://localhost", { allowLoopback: true }), true)
  assert.equal(isValidOrigin("http://localhost:80/x", "http://localhost"), false)
})

test("restore replaces drafts atomically with the last valid entries, not the last raw entries", () => {
  const store = createWarmTabStateStore({ maxTabs: 2, maxEntryBytes: 64 })
  store.set("local", { draft: "unsaved" })
  for (const invalid of [undefined, null, {}, [null, ["a", {}], ["b", { draft: "x".repeat(100) }]]]) {
    assert.equal(store.restore(invalid), 0)
    assert.equal(store.get("local").draft, "unsaved")
  }
  const item = id => [id, { draft: id }]
  assert.equal(store.restore([item("a"), item("b"), null, item("c"), null, ["bad", {}]]), 2)
  assert.deepEqual(store.snapshot(), [item("b"), item("c")])
  assert.equal(store.restore([]), 0)
  assert.equal(store.size, 0)
})

test("warm entry limits match exact UTF-8 JSON bytes for escapes, number formats and surrogate boundaries", () => {
  const samples = ["", "abc", "\"\\", "🍎🧭", "\ud800", "\udfff", "\udfff\ud800", "\ud800\ud800\udc00",
    "\x7f\u0080\u07ff\u0800\uffff", "中文", "\u2028\u2029", "a".repeat(127), "\u0001".repeat(100),
    ...Array.from({ length: 32 }, (_, i) => String.fromCharCode(i))]
  const encoder = new TextEncoder()
  for (const draft of samples) for (const tab of ["a", "🍎\n", "\ud800", "x\"\\"]) {
    for (const state of [{ draft }, { draft, scrollX: -0 }, { draft, scrollY: Number.MIN_VALUE },
      { draft, scrollX: -Number.MAX_VALUE, scrollY: -0.0000010000000000000002 }]) {
      const bytes = encoder.encode(JSON.stringify([tab, state])).length
      assert.equal(createWarmTabStateStore({ maxEntryBytes: bytes }).set(tab, state), true)
      assert.equal(createWarmTabStateStore({ maxEntryBytes: bytes - 1 }).set(tab, state), false)
    }
  }
})

test("viewport coalescing is opt-in and respects action, navigate and inset barriers", () => {
  const reader = createNavigationEventReader(v2.epoch, acceptsHome, {
    structured: true, version: [1, 2], capabilities: ["viewport", "action", "insets", "navigation"],
  })
  const events = [viewport, viewport, { ...v2, type: "action", revision: 0, id: "test" }, viewport,
    { ...v2, type: "navigate", tab: "home" }, viewport, inset, inset, viewport, viewport]
    .map((event, i) => ({ ...event, seq: i + 1 }))
  assert.equal(reader.readBatch(events).length, events.length)
  reader.reset(v2.epoch)
  const output = reader.readBatch(events, { coalesceViewport: true, coalesceInsets: true })
  assert.deepEqual(output.map(event => event.seq), [2, 3, 4, 5, 6, 8, 10])
  assert.equal(reader.stats().coalescedInsets, 1)
  assert.equal(Object.keys(reader.stats()).length, 6)
  const nextPolicy = { version: 1, capabilities: ["viewport"] }
  reader.reset(v2.epoch, nextPolicy)
  nextPolicy.version = 2
  assert.equal(reader(viewport), null)
  reader.reset(v2.epoch, nextPolicy)
  assert.equal(reader(viewport).type, "viewport")
})

test("prototype keys and unsafe theme values are rejected without rejecting ordinary CSS values", () => {
  const reader = createNavigationEventReader(v2.epoch, acceptsHome, { version: 2, structured: true })
  for (const type of ["__proto__", "toString", "constructor", "prototype", "hasOwnProperty"]) {
    assert.equal(reader({ ...v2, type }), null)
  }
  const theme = value => reader({ ...v2, type: "theme", colorScheme: "light", tokens: { accent: value } })
  for (const value of ["8px", "#0B57D0", "1rem", "0 2px 8px rgba(0,0,0,0.12)"]) assert.equal(theme(value).tokens.accent, value)
  for (const value of ["\x00", "\x7f", "red\n", "a;b", "a{", "b}", "URL (x)", "expression(x)", "u/**/rl(x)", "\\75rl(x)"]) {
    assert.equal(theme(value), null)
  }
})

test("chrome messages require structured mode, v2, explicit capability, valid status and monotonic seq", () => {
  const message = { ...v2, ...confirm, seq: 1 }
  const policy = { version: 2, capabilities: ["chrome"] }
  assert.equal(readNavigationEvent(message, v2.epoch, acceptsHome, policy), null)
  for (const options of [policy, { structured: true, version: 2 }, { ...policy, structured: true, capabilities: [] }]) {
    assert.equal(createNavigationEventReader(v2.epoch, acceptsHome, options)(message), null)
  }
  const read = createNavigationEventReader(v2.epoch, acceptsHome, { ...policy, version: [1, 2], structured: true })
  for (const invalid of [{ version: 1 }, { seq: undefined }, { status: "requested" }, { epoch: "old" }]) {
    assert.equal(read({ ...message, ...invalid }), null)
  }
  assert.deepEqual(read(message), { ...confirm, seq: 1 })
  assert.equal(read(message), null)
  assert.equal(read({ ...message, status: "released", seq: 2 }).status, "released")
})

test("deep links use longest segment match and validate raw paths before normalization", () => {
  const routes = [...destinations, { id: "advanced", path: "/guide/advanced/" }]
  const url = origin + "/guide/advanced/chapter?q=@a#top"
  assert.deepEqual(api.resolveDeepLink(url, origin, routes), {
    destinationId: "advanced", path: "/guide/advanced/chapter", search: "?q=@a", hash: "#top", url,
  })
  for (const bad of ["//example.org/guide", "https://@example.org/guide", "https://foreign.org/guide",
    origin + "//guide", origin + "/guide//x", origin + "/guides", origin + "/guide/../notes",
    origin + "/guide/%2e%2E/notes", origin + "/guide/%2f", origin + "/guide/%5c", origin + "/guide/\\x",
    origin + "/guide/%00", origin + "/guide/\t"]) assert.equal(api.resolveDeepLink(bad, origin, routes), null, bad)
  assert.equal(api.resolveDeepLink(origin + "/guides", origin, [...routes, { id: "root", path: "/" }]).destinationId, "root")
})

test("fragment policy distinguishes reloads, back/forward fragment removal and new documents", () => {
  const base = origin + "/home?q=1", a = base + "#a", b = base + "#b"
  for (const [from, to] of [[a, b], [base, b], [base, base + "#"], [a, "HTTPS://EXAMPLE.ORG:443/home?q=1#b"]]) {
    assert.equal(api.isSameDocumentNavigation(from, to), true)
    assert.equal(api.isSameDocumentNavigation(from, to, { isReload: true }), false)
    assert.equal(api.isSameDocumentNavigation(from, to, { hasActiveSession: false }), false)
  }
  for (const to of [base, a, origin + "/home?q=2#b", origin + "/other?q=1#b"]) assert.equal(api.isSameDocumentNavigation(a, to), false)
  assert.equal(api.isSameDocumentNavigation(a, base, { isBackForward: true }), true)
})

test("popup, retry and frame policies require an allowlisted origin and an active main frame", () => {
  const other = "https://other.example.org", url = other + "/guide", start = origin + "/home"
  const policy = { allowedOrigins: [other] }
  assert.deepEqual(api.classifyPopupIntent("/bad", origin), { action: "blocked", reason: "invalid-url" })
  assert.deepEqual(api.classifyPopupIntent(url, origin), { action: "blocked", reason: "untrusted-origin" })
  assert.deepEqual(api.classifyPopupIntent(url, origin, policy), { action: "same-origin", url })
  assert.equal(api.resolveRetryUrl(url, origin, start, origin, policy), url)
  assert.equal(api.resolveRetryUrl(url, origin, start, origin), origin)
  assert.equal(api.resolveRetryUrl(null, url, start, origin), start)
  assert.equal(api.resolveRetryUrl(url, null, url, origin), null)
  const h = api.createLifecycleTestHarness({ ...config, ...policy })
  const c = h.controller
  assert.equal(c.handleIncomingMessage({ ...confirm, version: 2, epoch: c.getState().epoch, seq: 10 }), false)
  h.setMainFrame(false)
  assert.equal(h.send({ ...confirm, seq: 10 }), false)
  h.setMainFrame(true)
  assert.equal(h.send({ ...confirm, seq: 10 }, { ...frame, sourceOrigin: other }), false)
  assert.equal(h.send({ ...confirm, seq: 10 }, { ...frame, sourceOrigin: "https://foreign.org" }), false)
  assert.equal(h.send({ ...confirm, seq: 1 }), true)
  assert.equal(c.getMetrics().rejectedNonMainFrame, 2)
  assert.equal(c.getMetrics().rejectedOrigin, 2)
  assert.equal(c.handlePopup("https://foreign.org"), false)
  assert.equal(c.routeDeepLink(url), true)
  assert.equal(c.getState().activeTab, "guide")
  assert.equal(h.connect(), true)
  assert.equal(h.send(confirm, frame), false)
  assert.equal(h.send(confirm), true)
  assert.equal(c.handlePopup(other + "/guide/help"), true)
  assert.equal(c.getActiveViewCount(), 1)
  c.dispose()
})

test("all old/new page and host combinations plus no peer keep web controls until explicit v2 confirmation", () => {
  for (const [host, versions, expected] of [["v1", [1], 1], ["v1", [1, 2], 1], ["v2", [1], 1],
    ["v2", [1, 2], 2], ["none", [1, 2], null]]) {
    const h = api.createLifecycleTestHarness({ ...config, peer: host, supportedVersions: versions, timeoutMs: 20 })
    const c = h.controller
    assert.equal(c.getState().version, expected)
    assert.equal(c.shouldHideWebControls(), false)
    assert.equal(h.send(confirm), expected === 2)
    assert.equal(c.shouldHideWebControls(), expected === 2)
    h.clock.advance(20)
    if (!expected) assert.equal(c.getState().handshake, "fallback")
    assert.equal(h.send({ type: "chrome", status: "released" }), expected === 2)
    assert.equal(c.shouldHideWebControls(), false)
    h.send(confirm)
    c.fallback()
    assert.equal(c.shouldHideWebControls(), false)
    assert.equal(h.send(confirm), false)
    c.dispose()
  }
  const withoutGrant = api.createLifecycleTestHarness({ ...config, capabilities: ["navigation"] })
  assert.equal(withoutGrant.send(confirm), false)
  withoutGrant.controller.dispose()
})

test("a provisional document cannot replace a committed session before ready, or after cancellation", () => {
  const h = api.createLifecycleTestHarness(config), c = h.controller
  const epoch = c.getState().epoch
  assert.equal(h.send(confirm), true)
  const first = c.beginTransition("guide")
  assert.equal(c.getState().epoch, epoch)
  assert.equal(c.shouldHideWebControls(), true)
  assert.equal(c.commitTransition(first.transitionId, first.epoch), false)
  assert.equal(c.markReady(first.transitionId, epoch), false)
  assert.equal(c.markReady(first.transitionId, first.epoch), true)
  assert.equal(c.cancelTransition(first.transitionId, first.epoch), true)
  assert.equal(c.commitTransition(first.transitionId, first.epoch), false)
  assert.equal(c.getState().epoch, epoch)
  assert.equal(c.shouldHideWebControls(), true)
  const next = c.beginTransition("guide")
  assert.equal(c.markReady(next.transitionId, next.epoch), true)
  assert.equal(c.commitTransition(first.transitionId, next.epoch), false)
  assert.equal(c.commitTransition(next.transitionId, first.epoch), false)
  assert.equal(c.commitTransition(next.transitionId, next.epoch), true)
  assert.equal(c.commitTransition(next.transitionId, next.epoch), false)
  assert.equal(c.shouldHideWebControls(), false)
  assert.equal(c.getState().epoch, next.epoch)
  assert.equal(h.connect(), true)
  assert.equal(h.send({ ...confirm, epoch, seq: 1000 }), false)
  assert.equal(h.send(confirm), true)
  h.terminate()
  assert.equal(c.shouldHideWebControls(), false)
  assert.equal(h.recover(), true)
  assert.equal(c.shouldHideWebControls(), false)
  assert.equal(c.getMetrics().duplicateCommits, 0)
  assert.equal(c.getMetrics().staleEpochAccepts, 0)
  c.dispose()
})

test("single-step gestures preserve focus, selection, draft and active epoch on cancellation", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode }), c = h.controller
    c.routeDeepLink(origin + "/home/1")
    c.routeDeepLink(origin + "/home/2")
    h.connect()
    h.send(confirm)
    c.saveDraft("home", "unsaved")
    h.focus("editor", 2, 5)
    const before = c.getState()
    const gesture = c.beginBackGesture()
    assert.equal(c.beginBackGesture(), null)
    assert.equal(c.cancelBackGesture(gesture.transitionId, gesture.epoch), true)
    assert.equal(c.commitBackGesture(gesture.transitionId, gesture.epoch), false)
    assert.deepEqual(c.getState(), before)
    assert.equal(c.getDraft("home").draft, "unsaved")
    const next = c.beginBackGesture()
    assert.equal(c.commitBackGesture(next.transitionId, next.epoch), true)
    assert.equal(c.commitBackGesture(next.transitionId, next.epoch), false)
    assert.equal(c.getState().backDepth, 1)
    assert.equal(c.getState().url, origin + "/home/1")
    c.switchTab("guide")
    c.routeDeepLink(origin + "/home/3")
    const returnGesture = c.beginBackGesture()
    c.commitBackGesture(returnGesture.transitionId, returnGesture.epoch)
    assert.equal(c.getState().url, origin + (mode === "shared" ? "/guide" : "/home/1"))
    c.dispose()
  }
})

test("viewport, keyboard, lifecycle and sheets only apply validated fields and respect backgrounding", () => {
  const h = api.createLifecycleTestHarness(config), c = h.controller
  assert.equal(h.send({ type: "viewport", width: 320, height: 640, top: 0, left: 0, bottom: 34, right: 0, keyboard: 24 }), true)
  assert.equal(c.getState().effectiveBottom, 34)
  assert.equal(c.setKeyboardInset(2000), true)
  assert.equal(c.getState().effectiveBottom, 2000)
  assert.equal(c.getState().insets.bottom, 1000)
  assert.equal(c.setKeyboardInset(-1), false)
  assert.equal(c.openSheet("draft", ["small"]), false)
  assert.equal(h.send({ type: "sheet", id: "draft", detents: ["medium", "large"] }), true)
  const busy = { type: "sheet", id: "second", detents: ["medium"] }
  assert.equal(h.send(busy), false)
  assert.equal(h.send({ ...busy, seq: 1000 }), false)
  assert.equal(c.getState().sheet.id, "draft")
  assert.equal(c.dismissSheet(), true)
  assert.equal(h.send(confirm), true)
  assert.equal(h.send({ type: "lifecycle", state: "background" }), true)
  assert.equal(h.send({ type: "navigate", tab: "guide", seq: 200 }), false)
  assert.equal(c.openSheet("draft", ["large"]), false)
  assert.equal(h.send({ type: "lifecycle", state: "active" }), true)
  assert.equal(h.send({ type: "navigate", tab: "missing" }), false)
  assert.equal(c.getMetrics().rejectedUnknownTab, 1)
  assert.equal(h.send({ type: "navigate", tab: "guide" }), true)
  assert.equal(c.getState().activeTab, "guide")
  c.dispose()
  const legacy = api.createLifecycleTestHarness({ ...config, peer: "v1" })
  assert.equal(legacy.send({ type: "insets", top: 0, left: 0, right: 0, bottom: 34 }), true)
  assert.equal(legacy.controller.getState().effectiveBottom, 34)
  legacy.controller.dispose()
})

test("five destinations × 100 switches preserve uncommitted drafts across rotation, background and recovery", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode }), c = h.controller
    let changes = 0
    const unsubscribe = c.subscribe(() => changes++)
    assert.equal(c.getActiveObserverCount(), 1)
    for (let round = 0; round < 100; round++) for (const { id } of destinations) {
      assert.equal(c.switchTab(id), true)
      if (round) assert.equal(c.getDraft(id).draft, `${id}-${round - 1}`)
      assert.equal(c.saveDraft(id, `${id}-${round}`, { scrollY: round }), true)
    }
    assert.equal(c.getActiveViewCount(), mode === "shared" ? 1 : 5)
    assert.equal(c.getHistory().length, mode === "shared" ? 64 : 4)
    assert.ok(changes >= 499)
    c.routeDeepLink(origin + "/settings/edit")
    h.focus("editor", 1, 3)
    c.setViewport({ width: 700, height: 320, keyboard: 110, top: 0, bottom: 34, left: 15, right: 15 })
    const back = c.beginBackGesture()
    c.cancelBackGesture(back.transitionId, back.epoch)
    assert.deepEqual(c.getState().selection, [1, 3])
    c.setAppLifecycle("background")
    c.setAppLifecycle("active")
    h.terminate()
    assert.equal(h.recover(), true)
    assert.equal(c.getMetrics().restoredDrafts, 1)
    for (const { id } of destinations) assert.deepEqual(c.getDraft(id), { draft: `${id}-99`, scrollY: 99 })
    unsubscribe()
    assert.equal(c.getActiveObserverCount(), 0)
    c.subscribe(() => {})
    c.dispose()
    c.dispose()
    assert.equal(c.getActiveObserverCount(), 0)
    assert.equal(c.getActiveViewCount(), 0)
    assert.equal(h.clock.pendingCount(), 0)
    assert.equal(c.switchTab("home"), false)
  }
})

test("1,000 deterministic replays isolate page and promotion time and reject duplicate or late callbacks", () => {
  const events = [
    { type: "draft", tab: "home", draft: "draft" }, { type: "terminate" }, { type: "recover" },
    { type: "advance", ms: 17 }, { type: "ready" }, { type: "advance", ms: 3 },
    { type: "commit", epoch: "old" }, { type: "commit" }, { type: "commit", transitionId: 1, epoch: "document-0:1" },
    { type: "connect" }, { type: "message", message: { ...confirm, epoch: "document-0" } },
    { type: "message", message: { type: "navigate", tab: "bad" } },
    { type: "message", message: confirm, frameInfo: { ...frame, isMainFrame: false } },
    { type: "message", message: confirm }, { type: "begin", tab: "guide" }, { type: "cancel" },
  ]
  const expected = api.replayShellEvents(config, events)
  assert.equal(expected.nativeTransitionMs, 3)
  assert.equal(expected.pageContentMs, 17)
  assert.equal(expected.staleEpochAccepts, 0)
  assert.equal(expected.duplicateCommits, 0)
  assert.equal(expected.rejectedStaleEpoch, 1)
  assert.equal(expected.rejectedNonMainFrame, 1)
  assert.equal(expected.rejectedUnknownTab, 1)
  assert.equal(expected.rejectedCommits, 2)
  assert.equal(expected.chromeTakeoverConfirmed, true)
  assert.equal(expected.transitionsProcessed, 2)
  assert.equal(expected.restoredDrafts, 1)
  assert.equal(expected.finalState.activeTab, "home")
  for (let i = 1; i < 1000; i++) assert.deepEqual(api.replayShellEvents(config, events), expected)
})

test("50 recoveries in each mode reject superseded callbacks after all four interruption types", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode }), c = h.controller
    c.saveDraft("home", "retain me")
    for (let i = 0; i < 50; i++) {
      const old = c.getState().epoch
      h.terminate()
      const pending = c.beginRecovery()
      c.markReady(pending.transitionId, pending.epoch)
      switch (i % 4) {
        case 0: c.switchTab("guide"); break
        case 1: c.routeDeepLink(origin + "/tasks/1"); break
        case 2: c.setAppLifecycle("background"); c.setAppLifecycle("active"); break
        case 3: h.terminate(); break
      }
      const before = c.getState()
      assert.equal(c.commitTransition(pending.transitionId, pending.epoch), false)
      assert.deepEqual(c.getState(), before)
      c.switchTab("home")
      h.terminate()
      assert.equal(h.recover(), true)
      assert.equal(h.send({ type: "navigate", epoch: old, tab: "guide" }), false)
      assert.equal(c.getState().activeTab, "home")
      assert.equal(c.getDraft("home").draft, "retain me")
    }
    assert.equal(c.getMetrics().staleEpochAccepts, 0)
    assert.equal(c.getMetrics().duplicateCommits, 0)
    assert.equal(c.getMetrics().restoredDrafts, 50)
    c.dispose()
  }
})

test("late native attachment and listener-driven invalidation cannot revive a retired session", () => {
  const h = api.createLifecycleTestHarness({ ...config, peer: "none", timeoutMs: 100 }), c = h.controller
  const epoch = c.getState().epoch
  assert.equal(c.acceptBridge({ ...peer, epoch, postMessage() { c.handleWebContentTermination() } }), false)
  assert.equal(c.getState().terminated, true)
  h.recover()
  h.clock.advance(100)
  assert.equal(c.acceptBridge({ ...peer, epoch: c.getState().epoch }), false)
  assert.equal(c.shouldHideWebControls(), false)
  c.switchTab("guide")
  assert.equal(c.acceptBridge({ ...peer, epoch }), false)
  assert.equal(c.acceptBridge({ ...peer, epoch: c.getState().epoch }), true)
  const stop = c.subscribe(state => { if (state.chromeTakeoverConfirmed) c.invalidate() })
  h.send(confirm)
  assert.equal(c.shouldHideWebControls(), false)
  stop()
  c.dispose()
})

test("the distribution exposes only the explicit bridge API, never script or credential operations", () => {
  assert.deepEqual(Object.keys(api).sort(), [
    "EVENT_CAPABILITY", "STRUCTURED_CAPABILITY", "SUPPORTED_PROTOCOL_VERSIONS", "classifyPopupIntent",
    "createHandshakeController", "createLifecycleTestHarness", "createNavigationEventReader", "createOriginMatcher",
    "createShellLifecycleController", "createTabGuard", "createWarmTabStateStore", "currentMessage",
    "isSameDocumentNavigation", "isValidOrigin", "negotiateIOSBridge", "negotiateProtocolVersion", "postNativeRequest",
    "readIOSBridge", "readNavigationBatch", "readNavigationEvent", "replayShellEvents", "resolveDeepLink", "resolveRetryUrl",
    "syncViewportCSS", "waitForBridgeHandshake",
  ].sort())
  const js = readFileSync(new URL("./dist/index.js", import.meta.url), "utf8")
  assert.doesNotMatch(js, /\beval\b|\bFunction\s*\(|\b(?:script|cookie|authorization|token|body)\b|executeScript|evaluateJavaScript|rawBody|accessToken|authToken|setCookie/i)
  assert.equal(Object.keys(EVENT_CAPABILITY).length, 7)
  assert.deepEqual(SUPPORTED_PROTOCOL_VERSIONS, [1, 2])
})

test("draft store parity: 65,536 UTF-8 byte boundary (ASCII & 3-byte CJK), 6th-entry eviction, oversize preservation, and host-identifiable failure results", () => {
  // Raw UTF-8 draft byte accounting matches Swift ShellDraftStore (65,536 UTF-8 bytes, 5-entry cap).
  const store = createWarmTabStateStore({ maxTabs: 5, maxEntryBytes: 65536, byteAccounting: "utf8-draft" })
  const asciiExact = "a".repeat(65536)
  const cjkExact = "汉".repeat(21845) + "a" // 21,845 * 3 + 1 = 65,536 UTF-8 bytes
  const cjkOver1 = "汉".repeat(21845) + "ab" // 65,537 UTF-8 bytes
  const cjkOver2 = "汉".repeat(21846) // 65,538 UTF-8 bytes
  const emojiExact = "🧭".repeat(16384) // 16,384 * 4 = 65,536 UTF-8 bytes
  const emojiOver = "🧭".repeat(16385) // 65,540 UTF-8 bytes

  assert.deepEqual(store.setDetailed("home", { draft: asciiExact }), {
    ok: true, reason: null, bytes: 65536, maxEntryBytes: 65536, evictedKey: null, preservedPrevious: false,
  })
  assert.deepEqual(store.setDetailed("home", { draft: cjkExact }), {
    ok: true, reason: null, bytes: 65536, maxEntryBytes: 65536, evictedKey: null, preservedPrevious: false,
  })
  assert.deepEqual(store.setDetailed("home", { draft: cjkOver1 }), {
    ok: false, reason: "oversize", bytes: 65537, maxEntryBytes: 65536, evictedKey: null, preservedPrevious: true,
  })
  assert.equal(store.peek("home")?.draft, cjkExact)
  assert.deepEqual(store.setDetailed("home", { draft: cjkOver2 }), {
    ok: false, reason: "oversize", bytes: 65538, maxEntryBytes: 65536, evictedKey: null, preservedPrevious: true,
  })
  assert.equal(store.peek("home")?.draft, cjkExact)
  assert.equal(store.set("guide", { draft: emojiExact }), true)
  assert.deepEqual(store.setDetailed("guide", { draft: emojiOver }), {
    ok: false, reason: "oversize", bytes: 65540, maxEntryBytes: 65536, evictedKey: null, preservedPrevious: true,
  })
  assert.equal(store.peek("guide")?.draft, emojiExact)
  assert.deepEqual(store.setDetailed("", { draft: "x" }), {
    ok: false, reason: "invalid-tab", bytes: 1, maxEntryBytes: 65536, evictedKey: null, preservedPrevious: false,
  })

  // 6th-entry eviction reports the evicted key cleanly.
  store.clear()
  for (const id of ["t1", "t2", "t3", "t4", "t5"]) {
    assert.equal(store.setDetailed(id, { draft: `draft-${id}` }).evictedKey, null)
  }
  const sixth = store.setDetailed("t6", { draft: "draft-t6" })
  assert.equal(sixth.ok, true)
  assert.equal(sixth.evictedKey, "t1")
  assert.equal(store.size, 5)
  assert.equal(store.peek("t1"), undefined)
  assert.equal(store.peek("t6")?.draft, "draft-t6")

  // Lifecycle controller saveDraft & saveDraftDetailed use 65,536 UTF-8 draft parity with Swift ShellCoordinator.
  const h = api.createLifecycleTestHarness({ ...config, mode: "per-tab" })
  const c = h.controller
  assert.equal(c.saveDraft("home", asciiExact), true)
  assert.equal(c.saveDraft("home", cjkExact), true)
  assert.equal(c.saveDraft("home", cjkOver1), false)
  assert.equal(c.getDraft("home")?.draft, cjkExact)
  assert.deepEqual(c.saveDraftDetailed("home", cjkOver2), {
    ok: false, reason: "oversize", bytes: 65538, maxEntryBytes: 65536, evictedKey: null, preservedPrevious: true,
  })
  assert.equal(c.getDraft("home")?.draft, cjkExact)
  assert.equal(c.saveDraftDetailed("unknown", "x").reason, "unknown-destination")
  // Exact optional property compatibility: explicit undefined options fall back to defaults.
  const storeUndefined = api.createWarmTabStateStore({
    maxTabs: undefined,
    maxEntryBytes: undefined,
    byteAccounting: undefined,
  })
  assert.equal(storeUndefined.set("home", { draft: "ok" }), true)
  c.dispose()
  assert.equal(c.saveDraftDetailed("home", "x").reason, "disposed")
})

test("per-tab lifecycle mode preserves independent per-tab sessions, epochs, chrome, sequence watermarks, and focus", () => {
  const h = api.createLifecycleTestHarness({ ...config, mode: "per-tab" })
  const c = h.controller
  const homeEpoch = c.getState().epoch
  assert.equal(h.send(confirm), true)
  assert.equal(c.shouldHideWebControls(), true)
  assert.equal(c.setFocus("home-editor", 2, 6), true)
  assert.equal(h.send({ type: "action", revision: 1, id: "home-save" }), true)

  // Switch to guide (cold load -> distinct epoch & independent session)
  assert.equal(c.switchTab("guide"), true)
  const guideEpoch = c.getState().epoch
  assert.notEqual(guideEpoch, homeEpoch)
  assert.equal(c.getState().handshake, "pending")
  assert.equal(h.connect(), true)
  assert.equal(c.shouldHideWebControls(), false)
  assert.equal(c.setFocus("guide-editor", 0, 1), true)
  assert.equal(h.send({ type: "action", revision: 1, id: "guide-save" }), true)

  // Hidden-tab messages from home (including lifecycle) must be rejected while guide is active without consuming home's seq
  const pendingTasks = c.beginTransition("tasks")
  assert(pendingTasks)
  for (const hiddenMsg of [
    { type: "lifecycle", state: "background", epoch: homeEpoch, version: 2, seq: 3 },
    { type: "action", revision: 2, id: "hidden-act", epoch: homeEpoch, version: 2, seq: 3 },
    { type: "navigate", tab: "notes", epoch: homeEpoch, version: 2, seq: 3 },
    { type: "menu", epoch: homeEpoch, version: 2, seq: 3 },
    { type: "haptic", style: "light", epoch: homeEpoch, version: 2, seq: 3 },
    { type: "sheet", id: "s1", detents: ["medium"], epoch: homeEpoch, version: 2, seq: 3 },
  ]) {
    assert.equal(
      c.handleIncomingMessage(hiddenMsg, { isMainFrame: true, sourceOrigin: origin, tab: "home" }),
      false,
    )
  }
  assert.equal(c.getState().lifecycle, "active")
  assert.equal(c.getState().pending?.transitionId, pendingTasks.transitionId)
  assert.equal(c.cancelTransition(pendingTasks.transitionId, pendingTasks.epoch), true)

  // Return to warm home tab: epoch, handshake, chrome, focus, selection, and seq watermark are preserved!
  assert.equal(c.switchTab("home"), true)
  assert.equal(c.getState().epoch, homeEpoch)
  assert.equal(c.getState().handshake, "connected")
  assert.equal(c.getState().version, 2)
  assert.equal(c.shouldHideWebControls(), true)
  assert.equal(c.getState().focus, "home-editor")
  assert.deepEqual(c.getState().selection, [2, 6])
  // Replay of seq 2 (already accepted on home) is rejected; seq 3 (previously blocked while hidden) is now accepted!
  assert.equal(
    c.handleIncomingMessage(
      { type: "action", revision: 2, id: "replay", epoch: homeEpoch, version: 2, seq: 2 },
      frame,
    ),
    false,
  )
  assert.equal(
    c.handleIncomingMessage(
      { type: "action", revision: 2, id: "now-visible", epoch: homeEpoch, version: 2, seq: 3 },
      frame,
    ),
    true,
  )

  // Hidden per-tab chrome:released stays strictly slot-local without affecting active guide chrome.
  assert.equal(c.switchTab("guide"), true)
  assert.equal(h.send(confirm), true)
  assert.equal(c.shouldHideWebControls(), true)
  assert.equal(
    c.handleIncomingMessage(
      { type: "chrome", status: "released", epoch: homeEpoch, version: 2, seq: 4 },
      { isMainFrame: true, sourceOrigin: origin, tab: "home" },
    ),
    true,
  )
  assert.equal(c.shouldHideWebControls(), true)
  assert.equal(c.switchTab("home"), true)
  assert.equal(c.shouldHideWebControls(), false)
  assert.equal(
    c.handleIncomingMessage(
      { type: "chrome", status: "confirmed", epoch: homeEpoch, version: 2, seq: 5 },
      frame,
    ),
    true,
  )

  // Terminating guide only invalidates guide; home remains warm & connected
  assert.equal(c.switchTab("guide"), true)
  assert.equal(c.getState().epoch, guideEpoch)
  h.terminate()
  assert.equal(c.getState().terminated, true)
  assert.equal(c.switchTab("home"), true)
  assert.equal(c.getState().terminated, false)
  assert.equal(c.getState().epoch, homeEpoch)
  assert.equal(c.shouldHideWebControls(), true)
  c.dispose()

  // Shared mode rejects ALL mismatched frame.tab messages (including chrome:released & lifecycle) without touching active reader.
  const sh = api.createLifecycleTestHarness({ ...config, mode: "shared" })
  const sc = sh.controller
  assert.equal(sc.switchTab("guide"), true)
  assert.equal(sh.connect(), true)
  assert.equal(sh.send(confirm), true)
  assert.equal(sc.shouldHideWebControls(), true)
  const sharedGuideEpoch = sc.getState().epoch
  for (const mismatched of [
    { type: "chrome", status: "released", epoch: sharedGuideEpoch, version: 2, seq: 2 },
    { type: "lifecycle", state: "background", epoch: sharedGuideEpoch, version: 2, seq: 2 },
    { type: "action", revision: 1, id: "x", epoch: sharedGuideEpoch, version: 2, seq: 2 },
  ]) {
    assert.equal(
      sc.handleIncomingMessage(mismatched, { isMainFrame: true, sourceOrigin: origin, tab: "home" }),
      false,
    )
  }
  assert.equal(sc.shouldHideWebControls(), true)
  assert.equal(sc.getState().lifecycle, "active")
  // Active tab seq 2 must still be accepted because mismatched frames did not touch the active reader.
  assert.equal(
    sc.handleIncomingMessage(
      { type: "action", revision: 1, id: "ok", epoch: sharedGuideEpoch, version: 2, seq: 2 },
      { isMainFrame: true, sourceOrigin: origin, tab: "guide" },
    ),
    true,
  )
  sc.dispose()
})

test("recovery state distinguishes recoverable WebContent process failures from unrecoverable memory states", () => {
  const h = api.createLifecycleTestHarness({ ...config, mode: "per-tab" })
  const c = h.controller
  assert.equal(c.getRecoveryState("home").memoryState, "healthy")
  assert.equal(c.getRecoveryState("home").reason, "active")

  // Recoverable process failure when host saved draft in memory
  assert.equal(c.saveDraft("home", "saved draft"), true)
  h.terminate()
  const recSaved = c.getRecoveryState("home")
  assert.equal(recSaved.memoryState, "recoverable-process")
  assert.equal(recSaved.reason, "process-terminated")
  assert.equal(recSaved.canRecoverUrl, true)
  assert.equal(recSaved.hasInMemoryDraft, true)
  assert.equal(h.recover(), true)
  assert.equal(c.getRecoveryState("home").memoryState, "healthy")
  assert.equal(c.getDraft("home")?.draft, "saved draft")

  // Unrecoverable page-memory loss when user was editing (focused) without a host-saved draft
  assert.equal(c.switchTab("guide"), true)
  assert.equal(h.connect(), true)
  assert.equal(c.setFocus("guide-textarea", 0, 5), true)
  h.terminate()
  const recUnsaved = c.getRecoveryState("guide")
  assert.equal(recUnsaved.memoryState, "unrecoverable-memory")
  assert.equal(recUnsaved.reason, "unsaved-webcontent-lost")
  assert.equal(recUnsaved.canRecoverUrl, true)
  assert.equal(recUnsaved.hasInMemoryDraft, false)
  assert.equal(h.recover(), true)

  // Unrecoverable draft capacity rejection surfaced cleanly to host
  assert.equal(c.saveDraft("guide", "汉".repeat(21846)), false)
  assert.equal(c.getRecoveryState("guide").memoryState, "unrecoverable-memory")
  assert.equal(c.getRecoveryState("guide").reason, "draft-capacity-rejected")
  assert.equal(c.saveDraft("guide", "fits"), true)
  assert.equal(c.getRecoveryState("guide").memoryState, "healthy")

  // Clean inactive per-tab view eviction is recoverable; dirty tabs are protected
  assert.equal(c.switchTab("notes"), true)
  assert.equal(h.connect(), true)
  assert.equal(c.switchTab("tasks"), true)
  assert.equal(h.connect(), true)
  const evicted = c.evictCleanInactive(1)
  assert.deepEqual(evicted, ["notes"])
  assert.equal(c.getRecoveryState("notes").memoryState, "recoverable-process")
  assert.equal(c.getRecoveryState("notes").reason, "clean-view-evicted")

  // Disposed shell (app eviction) is unrecoverable memory state
  c.dispose()
  const recDisposed = c.getRecoveryState("home")
  assert.equal(recDisposed.memoryState, "unrecoverable-memory")
  assert.equal(recDisposed.reason, "shell-disposed")
  assert.equal(recDisposed.canRecoverUrl, false)
  assert.equal(recDisposed.recoveryUrl, null)
  assert.equal(recDisposed.hasInMemoryDraft, false)
})

test("background and inactive lifecycles block action, navigate, menu, haptic, and sheet without consuming seq", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode })
    const c = h.controller
    for (const state of ["inactive", "background"]) {
      assert.equal(c.setAppLifecycle(state), true)
      for (const msg of [
        { type: "action", revision: 1, id: "save", seq: 1 },
        { type: "navigate", tab: "guide", seq: 1 },
        { type: "menu", seq: 1 },
        { type: "haptic", style: "selection", seq: 1 },
        { type: "sheet", id: "info", detents: ["medium"], seq: 1 },
      ]) {
        assert.equal(h.send(msg), false, `${mode}/${state}/${msg.type}`)
      }
    }
    assert.equal(c.setAppLifecycle("active"), true)
    // Seq 1 must still be accepted because blocked inactive/background messages did not consume seq
    assert.equal(h.send({ type: "action", revision: 1, id: "save", seq: 1 }), true)
    c.dispose()
  }
})

test("per-tab hidden load cannot take over selection and shared getRecoveryState resolves per-destination URL", () => {
  // Mirror Swift testAHiddenLoadCannotTakeOverTheSelection in per-tab mode.
  const h = api.createLifecycleTestHarness({ ...config, mode: "per-tab" })
  const c = h.controller
  const guide = c.beginTransition("guide")
  assert(guide)
  assert.equal(c.markReady(guide.transitionId, guide.epoch), true)
  // User selects notes before guide finishes committing.
  assert.equal(c.switchTab("notes"), true)
  const notesEpoch = c.getState().epoch
  assert.equal(c.getState().activeTab, "notes")
  assert.equal(c.getState().url, `${origin}/notes`)
  assert.equal(c.getState().pending, null)
  // Hidden guide commits in its own slot without hijacking activeTab or counting a duplicate commit.
  assert.equal(c.commitTransition(guide.transitionId, guide.epoch), true)
  assert.equal(c.getState().activeTab, "notes")
  assert.equal(c.getState().epoch, notesEpoch)
  assert.equal(c.getState().url, `${origin}/notes`)
  assert.equal(c.getState().pending, null)
  assert.equal(c.getMetrics().duplicateCommits, 0)
  assert.equal(c.getMetrics().rejectedCommits, 0)
  // Switching to guide later uses the warm hidden-committed document without reloading.
  assert.equal(c.switchTab("guide"), true)
  assert.equal(c.getState().epoch, guide.epoch)
  assert.equal(c.getState().url, `${origin}/guide`)
  assert.equal(c.getMetrics().duplicateCommits, 0)

  // Also verify when switching to an ALREADY warm tab while another tab has a pending load.
  const tasks = c.beginTransition("tasks", `${origin}/tasks/1`)
  assert(tasks)
  assert.equal(c.markReady(tasks.transitionId, tasks.epoch), true)
  assert.equal(c.switchTab("notes"), true)
  assert.equal(c.getState().activeTab, "notes")
  assert.equal(c.getState().epoch, notesEpoch)
  assert.equal(c.getState().pending, null)
  assert.equal(c.commitTransition(tasks.transitionId, tasks.epoch), true)
  assert.equal(c.getState().activeTab, "notes")
  assert.equal(c.getState().epoch, notesEpoch)
  assert.equal(c.getMetrics().duplicateCommits, 0)
  assert.equal(c.switchTab("tasks"), true)
  assert.equal(c.getState().epoch, tasks.epoch)
  assert.equal(c.getState().url, `${origin}/tasks/1`)
  // Re-committing an already committed transition is rejected (never counted as duplicateCommit).
  assert.equal(c.commitTransition(tasks.transitionId, tasks.epoch), false)
  assert.equal(c.getMetrics().duplicateCommits, 0)
  assert.equal(c.getMetrics().rejectedCommits, 1)
  c.dispose()

  // Shared mode getRecoveryState resolves each destination's own recovery URL, not active shared slot URL.
  const sh = api.createLifecycleTestHarness({ ...config, mode: "shared" })
  const sc = sh.controller
  assert.equal(sc.routeDeepLink(`${origin}/home/42`), true)
  assert.equal(sc.switchTab("notes"), true)
  assert.equal(sc.getState().activeTab, "notes")
  assert.equal(sc.getState().url, `${origin}/notes`)
  assert.equal(sc.getRecoveryState("notes").recoveryUrl, `${origin}/notes`)
  assert.equal(sc.getRecoveryState("home").recoveryUrl, `${origin}/home/42`)
  assert.equal(sc.getRecoveryState("guide").recoveryUrl, `${origin}/guide`)

  // Unsaved-edit termination on notes in shared mode attributes unsaved loss to notes, not home.
  assert.equal(sh.connect(), true)
  assert.equal(sc.setFocus("notes-input", 0, 3), true)
  sh.terminate()
  const notesState = sc.getRecoveryState("notes")
  assert.equal(notesState.memoryState, "unrecoverable-memory")
  assert.equal(notesState.reason, "unsaved-webcontent-lost")
  assert.equal(notesState.recoveryUrl, `${origin}/notes`)
  const homeState = sc.getRecoveryState("home")
  assert.equal(homeState.memoryState, "recoverable-process")
  assert.equal(homeState.reason, "process-terminated")
  assert.equal(homeState.recoveryUrl, `${origin}/home/42`)
  sc.dispose()
})

test("staleEpochAccepts rises on a mutated copy with epoch guards removed", async () => {
  const source = readFileSync(new URL("./dist/index.js", import.meta.url), "utf8")
  const mutant = source
    .replace("message.epoch !== current", "false")
    .replace("incoming !== epoch) {", "false) {")
  assert.equal(
    mutant.split("false").length,
    source.split("false").length + 2,
    "expected both epoch guard expressions in dist/index.js",
  )
  const mutated = await import(`data:text/javascript;base64,${Buffer.from(mutant).toString("base64")}`)
  const h = mutated.createLifecycleTestHarness({
    origin: "https://example.org",
    mode: "shared",
    destinations: [{ id: "home", path: "/" }, { id: "guide", path: "/guide" }],
  })
  const accepted = h.send({ type: "navigate", tab: "guide", epoch: "forged" })
  assert.equal(accepted, true)
  assert.ok(h.controller.getMetrics().staleEpochAccepts >= 1)
  h.controller.dispose()
})

test("setAppLifecycle discards only recovery loads in background and beginRecovery returns null in background", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode })
    const c = h.controller

    // Normal navigation stays pending across inactive and background.
    const nav = c.beginTransition("guide")
    assert.ok(nav)
    assert.equal(c.setAppLifecycle("inactive"), true)
    assert.equal(c.getState().pending?.transitionId, nav.transitionId)
    assert.equal(c.setAppLifecycle("background"), true)
    assert.equal(c.getState().pending?.transitionId, nav.transitionId)
    assert.equal(c.markReady(nav.transitionId, nav.epoch), true)
    assert.equal(c.commitTransition(nav.transitionId, nav.epoch), true)
    assert.equal(c.getState().activeTab, "guide")

    // Recovery cannot begin in background, can begin in inactive, and is discarded on background.
    h.terminate()
    assert.equal(c.beginRecovery(), null)
    assert.equal(c.setAppLifecycle("inactive"), true)
    const rec = c.beginRecovery()
    assert.ok(rec)
    assert.equal(c.setAppLifecycle("background"), true)
    assert.equal(c.getState().pending, null)
    assert.equal(c.markReady(rec.transitionId, rec.epoch), false)
    assert.equal(c.commitTransition(rec.transitionId, rec.epoch), false)

    // Recovery completes when returning to inactive or active.
    assert.equal(c.setAppLifecycle("inactive"), true)
    const rec2 = c.beginRecovery()
    assert.ok(rec2)
    assert.equal(c.markReady(rec2.transitionId, rec2.epoch), true)
    assert.equal(c.commitTransition(rec2.transitionId, rec2.epoch), true)
    assert.equal(c.getState().terminated, false)
    c.dispose()
  }
})

test("a load that commits while inactive applies in both shared and per-tab modes", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode })
    const c = h.controller
    const tr = c.beginTransition("guide")
    assert.ok(tr)
    assert.equal(c.setAppLifecycle("inactive"), true)
    assert.equal(c.markReady(tr.transitionId, tr.epoch), true)
    assert.equal(c.commitTransition(tr.transitionId, tr.epoch), true)
    assert.equal(c.getState().activeTab, "guide")
    assert.equal(c.getState().epoch, tr.epoch)
    assert.equal(c.getState().url, `${origin}/guide`)
    c.dispose()
  }
})

test("200 seeded event sequences match Swift ShellCoordinator across tab, epoch order, commit results and recovery reasons", () => {
  const table = JSON.parse(readFileSync(new URL("./fixtures/model-events.json", import.meta.url), "utf8"))
  assert.equal(table.seed, 20261223)
  assert.equal(table.cases.length, 200)

  for (const item of table.cases) {
    const h = api.createLifecycleTestHarness({
      origin: table.origin,
      mode: item.mode,
      destinations: table.destinations,
    })
    const c = h.controller
    const handles = []
    const commitResults = []
    const epochOrder = []
    const epochRank = new Map()
    let nextRank = 0
    const recordEpoch = (ep) => {
      if (!ep) return
      if (!epochRank.has(ep)) epochRank.set(ep, ++nextRank)
      const tag = `E${epochRank.get(ep)}`
      if (epochOrder.at(-1) !== tag) epochOrder.push(tag)
    }
    recordEpoch(c.getState().epoch)

    for (const ev of item.events) {
      switch (ev.type) {
        case "begin": handles.push(c.beginTransition(ev.tab, ev.url)); break
        case "ready": { const t = handles[ev.ref]; if (t) c.markReady(t.transitionId, t.epoch); break }
        case "commit": {
          const t = handles[ev.ref]
          commitResults.push(t ? c.commitTransition(t.transitionId, t.epoch) : false)
          recordEpoch(c.getState().epoch)
          break
        }
        case "cancel": { const t = handles[ev.ref]; if (t) c.cancelTransition(t.transitionId, t.epoch); break }
        case "lifecycle": c.setAppLifecycle(ev.state); break
        case "terminate": c.handleWebContentTermination(); break
        case "recover": handles.push(c.beginRecovery()); break
        case "focus": c.setFocus("editor"); break
        case "saveDraft": c.saveDraft(ev.tab, ev.text); break
        case "clearDraft": c.clearDraft(ev.tab); break
        case "evict": c.evictCleanInactive(ev.keeping); break
      }
    }

    const tab = c.getState().activeTab
    const recoveryReasons = Object.fromEntries(
      table.destinations.map((d) => [d.id, c.getRecoveryState(d.id).reason]),
    )
    const recoveryUrls = Object.fromEntries(
      table.destinations.map((d) => [
        d.id,
        (c.getRecoveryState(d.id).recoveryUrl ?? "null").replace(/^(https:\/\/[^/]+)$/, "$1/"),
      ]),
    )
    assert.equal(tab, item.expected.tab, `case ${item.id} (${item.mode}): activeTab`)
    assert.deepEqual(epochOrder, item.expected.epochOrder, `case ${item.id} (${item.mode}): epochOrder`)
    assert.deepEqual(commitResults, item.expected.commitResults, `case ${item.id} (${item.mode}): commitResults`)
    assert.equal(recoveryReasons[tab], item.expected.recoveryReason, `case ${item.id} (${item.mode}): recoveryReason`)
    assert.deepEqual(recoveryReasons, item.expected.recoveryReasons, `case ${item.id} (${item.mode}): recoveryReasons`)
    assert.deepEqual(recoveryUrls, item.expected.recoveryUrls, `case ${item.id} (${item.mode}): recoveryUrls`)
    c.dispose()
  }
})

test("text typed after the last draft is reported as lost, for its own tab, until that tab has a page again", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode })
    const c = h.controller
    const reason = tab => c.getRecoveryState(tab).reason
    // A draft has the text, so a kill loses nothing.
    assert.equal(c.setFocus("editor"), true)
    assert.equal(c.saveDraft("home", "saved"), true)
    h.terminate()
    assert.equal(reason("home"), "process-terminated")
    assert.equal(h.recover(), true)
    // The older draft must not hide text that was typed after it.
    assert.equal(c.setFocus("editor"), true)
    h.terminate()
    assert.equal(reason("home"), "unsaved-webcontent-lost")
    assert.equal(c.getRecoveryState("home").hasInMemoryDraft, true)
    h.terminate()
    assert.equal(reason("home"), "unsaved-webcontent-lost", "A second kill keeps the reason")
    // Another tab gets a page. The loss of the first one is still true.
    assert.equal(c.switchTab("notes"), true)
    assert.equal(reason("notes"), "active")
    assert.equal(reason("home"), "unsaved-webcontent-lost")
    assert.equal(c.switchTab("home"), true)
    assert.equal(reason("home"), "active")
    // Text whose draft was removed is unsaved again.
    assert.equal(c.setFocus("editor"), true)
    assert.equal(c.saveDraft("home", "again"), true)
    c.clearDraft("home")
    c.clearDraft("unknown")
    h.terminate()
    assert.equal(reason("home"), "unsaved-webcontent-lost")
    c.dispose()
  }
})

test("text on a page behind Back keeps its tab, and a kill reports it as lost", () => {
  const model = () => api.createLifecycleTestHarness({ ...config, mode: "per-tab" }).controller
  const follow = (c, tab, path) => {
    const load = c.beginTransition(tab, origin + path)
    c.markReady(load.transitionId, load.epoch)
    assert.equal(c.commitTransition(load.transitionId, load.epoch), true)
  }
  const kept = model()
  kept.setFocus("comment")
  follow(kept, "home", "/next")
  kept.switchTab("notes")
  assert.deepEqual(kept.evictCleanInactive(1), [])
  kept.switchTab("home")
  kept.handleWebContentTermination()
  assert.equal(kept.getRecoveryState("home").reason, "unsaved-webcontent-lost")
  kept.dispose()

  const empty = model()
  follow(empty, "home", "/next")
  empty.switchTab("notes")
  assert.deepEqual(empty.evictCleanInactive(1), ["home"])
  empty.dispose()
})

test("backgrounding ends an open back gesture in both shared and per-tab modes", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode })
    const c = h.controller
    const nav = c.beginTransition("home", `${origin}/p1`)
    assert.ok(nav)
    assert.equal(c.markReady(nav.transitionId, nav.epoch), true)
    assert.equal(c.commitTransition(nav.transitionId, nav.epoch), true)
    const back = c.beginBackGesture()
    assert.ok(back)
    assert.equal(c.setAppLifecycle("background"), true)
    assert.equal(c.getState().pending, null)
    assert.equal(c.setAppLifecycle("active"), true)
    assert.equal(c.commitBackGesture(back.transitionId, back.epoch), false)
    assert.equal(c.getState().url, `${origin}/p1`)
    c.dispose()
  }
})

test("termination during a provisional load recovers to the pending target URL", () => {
  for (const mode of ["shared", "per-tab"]) {
    const h = api.createLifecycleTestHarness({ ...config, mode })
    const c = h.controller
    const p1 = c.beginTransition("home", `${origin}/p1`)
    assert.ok(p1)
    assert.equal(c.markReady(p1.transitionId, p1.epoch), true)
    assert.equal(c.commitTransition(p1.transitionId, p1.epoch), true)

    const p2 = c.beginTransition("home", `${origin}/p2`)
    assert.ok(p2)
    c.handleWebContentTermination()
    assert.equal(c.getRecoveryState("home").recoveryUrl, `${origin}/p2`)

    const rec = c.beginRecovery()
    assert.ok(rec)
    assert.equal(rec.url, `${origin}/p2`)
    assert.equal(c.markReady(rec.transitionId, rec.epoch), true)
    assert.equal(c.commitTransition(rec.transitionId, rec.epoch), true)
    assert.equal(c.getState().url, `${origin}/p2`)
    c.dispose()
  }
})

test("Example/serve.mjs answers 400 on malformed request URLs without crashing", async () => {
  const { spawn } = await import("node:child_process")
  const net = await import("node:net")
  const { fileURLToPath } = await import("node:url")
  const serverPath = fileURLToPath(new URL("./Example/serve.mjs", import.meta.url))
  const child = spawn(process.execPath, [serverPath, "--port", "0"], {
    stdio: ["ignore", "pipe", "pipe"],
  })
  let dead = null
  child.on("exit", (code) => { dead = code })
  try {
    const port = await new Promise((resolve, reject) => {
      let buf = ""
      child.stdout.on("data", (chunk) => {
        buf += chunk
        const m = /127\.0\.0\.1:(\d+)/.exec(buf)
        if (m) resolve(Number(m[1]))
      })
      child.on("error", reject)
      child.on("exit", (code) => reject(new Error(`serve.mjs exited early with ${code}`)))
    })
    const sendRaw = (reqLine) =>
      new Promise((resolve, reject) => {
        const sock = net.connect(port, "127.0.0.1", () => {
          sock.write(`${reqLine} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n`)
        })
        let data = ""
        sock.on("data", (d) => { data += d })
        sock.on("close", () => resolve(data.split("\r\n")[0]))
        sock.on("error", reject)
      })

    assert.equal(await sendRaw("GET //"), "HTTP/1.1 400 Bad Request")
    assert.equal(dead, null)
    assert.equal(await sendRaw("GET /"), "HTTP/1.1 200 OK")
  } finally {
    if (dead === null) child.kill()
  }
})

test("compatibility.mjs uses a full 40-character SHA so shallow fetch hints work", () => {
  const source = readFileSync(new URL("./compatibility.mjs", import.meta.url), "utf8")
  const match = /const BASE_COMMIT = "([0-9a-f]+)"/.exec(source)
  assert.ok(match, "BASE_COMMIT must be declared")
  assert.equal(match[1], "300d5ea13766645a655ffb211b40537a033a0152")
})

test("Example/web/notes-client.js preserves early edits, handles cancelled share, removed conflict, and late connect", async () => {
  const { attachNotesClient } = await import("./Example/web/notes-client.js")

  function makeFakeDOM(defaultValue = "sample") {
    const mk = (extra = {}) => {
      const listeners = new Map()
      return {
        hidden: false,
        textContent: "",
        dataset: {},
        addEventListener(type, fn) {
          if (!listeners.has(type)) listeners.set(type, [])
          listeners.get(type).push(fn)
        },
        dispatch(type) {
          for (const fn of listeners.get(type) ?? []) fn()
        },
        ...extra,
      }
    }
    const nodes = {
      "#notes-draft": mk({ defaultValue, value: defaultValue }),
      "[data-draft-status]": mk(),
      "[data-draft-restore]": mk({ hidden: true }),
      "[data-draft-restore-text]": mk(),
      "[data-draft-apply]": mk(),
      "[data-draft-dismiss]": mk(),
      "[data-draft-conflict]": mk({ hidden: true }),
      "[data-draft-conflict-text]": mk(),
      "[data-conflict-keep-saved]": mk(),
      "[data-conflict-overwrite]": mk(),
      "[data-share-note]": mk({ hidden: true }),
      "[data-clear-saved-draft]": mk(),
    }
    return {
      nodes,
      root: { querySelector: (sel) => nodes[sel] ?? null },
    }
  }

  // Clean helper with controllable ready, load, mode transitions, share, and conflict.
  function makeMockClient({ initialMode = "native", stored = null, loadGate = null, shareReply = { shared: false } } = {}) {
    let onModeCb = null
    let onStatusCb = null
    let saved = []
    let shareCall = null
    let currentStored = stored
    let resolveReady
    const readyPromise = new Promise((r) => { resolveReady = r })
    const client = {
      mode: "connecting",
      info: null,
      ready: readyPromise,
      async request(method, params, opts) {
        if (method === "share") {
          shareCall = { params, opts }
          return shareReply
        }
        return {}
      },
      draft(_key, opts) {
        onStatusCb = opts?.onStatus
        return {
          async load() {
            if (loadGate) await loadGate
            return currentStored
          },
          update(text) {
            saved.push(text)
            onStatusCb?.("disk", { revision: saved.length })
          },
          async overwrite(text) {
            saved.push(text)
            onStatusCb?.("disk", { revision: saved.length })
            return "disk"
          },
          async clear() {
            currentStored = null
          },
        }
      },
    }
    const connect = (mode = initialMode) => {
      client.mode = mode
      if (mode === "native") {
        client.info = {
          lifecycle: "active",
          visible: true,
          methods: ["share"],
          limits: { messageBytes: 1_114_112, draftBytes: 65536, concurrentRequests: 16 },
        }
      }
      resolveReady(mode)
      if (mode === "native") onModeCb?.("native")
    }
    return {
      clientModule: {
        createShellClient(opts) {
          onModeCb = opts?.onMode ?? null
          return client
        },
      },
      connect,
      lateNative() {
        client.mode = "native"
        client.info = {
          lifecycle: "active",
          visible: true,
          methods: ["share"],
          limits: { messageBytes: 1_114_112, draftBytes: 65536, concurrentRequests: 16 },
        }
        onModeCb?.("native")
      },
      triggerConflict(current) {
        currentStored = current
        onStatusCb?.("conflict", { revision: 2, current })
      },
      setStored(v) { currentStored = v },
      get saved() { return saved },
      get shareCall() { return shareCall },
    }
  }

  // Early edit before ready: typed text stays intact and restore box is shown.
  {
    const { nodes, root } = makeFakeDOM("sample")
    const mock = makeMockClient({ stored: { text: "old saved note", revision: 1, savedAt: "2026-12-23T00:00:00Z" } })
    const h = attachNotesClient(root, { clientModule: mock.clientModule })
    nodes["#notes-draft"].value = "typed before ready"
    nodes["#notes-draft"].dispatch("input")
    mock.connect("native")
    await h.ready
    assert.equal(nodes["#notes-draft"].value, "typed before ready")
    assert.equal(nodes["[data-draft-restore]"].hidden, false)
  }

  // Edit while load() is in flight with no stored draft: saved automatically once load() finishes.
  {
    const { nodes, root } = makeFakeDOM("sample")
    let finishLoad
    const mock = makeMockClient({ stored: null, loadGate: new Promise((r) => { finishLoad = r }) })
    const h = attachNotesClient(root, { clientModule: mock.clientModule })
    mock.connect("native")
    await new Promise((r) => setTimeout(r, 5))
    nodes["#notes-draft"].value = "typed during load"
    nodes["#notes-draft"].dispatch("input")
    finishLoad()
    await h.ready
    assert.deepEqual(mock.saved, ["typed during load"])
    assert.equal(nodes["[data-draft-status]"].textContent, "Saved on this iPhone")
  }

  // Cancelled share reports "Share cancelled" with a 5-minute timeout; removed draft in conflict does not claim restore.
  {
    const { nodes, root } = makeFakeDOM("sample")
    const mock = makeMockClient({ stored: { text: "a note", revision: 1, savedAt: "2026-12-23T00:00:00Z" }, shareReply: { shared: false } })
    const h = attachNotesClient(root, { clientModule: mock.clientModule })
    mock.connect("native")
    await h.ready
    nodes["[data-share-note]"].dispatch("click")
    await new Promise((r) => setTimeout(r, 5))
    assert.equal(nodes["[data-draft-status]"].textContent, "Share cancelled")
    assert.equal(mock.shareCall?.opts?.timeoutMs, 300_000)

    mock.triggerConflict(null)
    assert.equal(nodes["[data-draft-conflict]"].hidden, false)
    nodes["[data-conflict-keep-saved]"].dispatch("click")
    await new Promise((r) => setTimeout(r, 5))
    assert.equal(nodes["[data-draft-status]"].textContent, "No saved draft on this iPhone; current text is not saved")
  }

  // Late native connection via onMode("native") activates draft saving.
  {
    const { nodes, root } = makeFakeDOM("sample")
    const mock = makeMockClient({ initialMode: "web", stored: null })
    const h = attachNotesClient(root, { clientModule: mock.clientModule })
    mock.connect("web")
    await h.ready
    mock.lateNative()
    await new Promise((r) => setTimeout(r, 10))
    nodes["#notes-draft"].value = "after late connect"
    nodes["#notes-draft"].dispatch("input")
    assert.deepEqual(mock.saved, ["after late connect"])
  }
})

test("example bounds delayed responses and ends them on SIGTERM", async (t) => {
  const { default: http } = await import("node:http")
  const { EventEmitter } = await import("node:events")
  let handle, closed = false, idleClosed = false
  t.mock.method(http, "createServer", (handler) => {
    handle = handler
    return {
      listen() {},
      close() { closed = true },
      closeIdleConnections() { idleClosed = true },
    }
  })
  const signals = new Map()
  t.mock.method(process, "on", (signal, handler) => signals.set(signal, handler))
  await import("./Example/serve.mjs")
  const request = () => {
    const res = new EventEmitter()
    res.writeHead = (status) => { res.status = status }
    res.end = () => { res.writableEnded = true }
    handle({ method: "GET", url: "/no-content?delay=5000" }, res)
    return res
  }
  const pending = Array.from({ length: 64 }, request)
  const excess = request()
  pending.pop().emit("close")
  pending.push(request())
  assert.ok(pending.every((res) => !res.writableEnded))
  signals.get("SIGTERM")()
  assert.equal(pending.filter((res) => res.writableEnded).length, 64)
  assert.equal(excess.status, 503)
  assert.ok(excess.writableEnded && closed && idleClosed)
})
