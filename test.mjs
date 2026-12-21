import test from "node:test"
import assert from "node:assert/strict"

import { readIOSBridge, readNavigationEvent } from "./dist/index.js"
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
