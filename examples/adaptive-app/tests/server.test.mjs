// The server of `npm start`. The Swift tests have a server of their own with the same routes.
import assert from "node:assert/strict"
import { after, before, test } from "node:test"
import { createApp } from "../server.mjs"

let app, base
before(async () => {
  app = await createApp()
  await new Promise((done) => app.listen(0, "127.0.0.1", done))
  base = `http://127.0.0.1:${app.address().port}`
})
after(() => app.close())

const read = async (path) => (await fetch(base + path)).json()
const post = (save, headers = {}) =>
  fetch(`${base}/api/notes/bread`, { method: "POST", headers, body: JSON.stringify(save) })
const id = (digit) => digit.repeat(32)

test("the same save counts once, and says when another save replaced it", async () => {
  const first = { id: id("a"), base: 1, text: "one 草稿 👩🏽‍🚀" }
  assert.deepEqual(await (await post(first)).json(), { outcome: "saved", version: 2 })
  assert.deepEqual(await (await post(first)).json(), { outcome: "saved", version: 2 })
  assert.deepEqual(await (await post({ id: id("b"), base: 2, text: "two" })).json(), { outcome: "saved", version: 3 })
  assert.deepEqual(await (await post(first)).json(), { outcome: "changed", version: 3 })
  const { text, version, savedBy } = await read("/api/notes/bread")
  assert.deepEqual({ text, version, savedBy }, { text: "two", version: 3, savedBy: id("b") })
})

test("a save of an old version changes nothing", async () => {
  assert.deepEqual(await (await post({ id: id("c"), base: 1, text: "late" })).json(), { outcome: "changed", version: 3 })
  assert.equal((await read("/api/notes/bread")).text, "two")
})

test("a wrong save and a save from another web site are refused", async () => {
  assert.equal((await post({ id: "short", base: 3, text: "x" })).status, 400)
  assert.equal((await post({ id: id("d"), base: 3, text: "x" }, { origin: "https://foreign.example" })).status, 403)
  assert.equal((await fetch(`${base}/api/notes/none`)).status, 404)
})

test("every file of the pages is there, and nothing else", async () => {
  for (const page of ["/notes", "/notes/bread", "/settings"]) {
    const html = await (await fetch(base + page)).text()
    for (const [, path] of html.matchAll(/(?:src|href)="(\/(?:app|lib)\/[^"]+)"/g)) {
      const answer = await fetch(base + path)
      assert.equal(answer.status, 200, path)
      for (const [, next] of (await answer.text()).matchAll(/(?:from|import) "([^"]+)"/g)) {
        assert.equal((await fetch(new URL(next, base + path))).status, 200, next)
      }
    }
  }
  for (const path of ["/server.mjs", "/app/..%2f..%2fserver.mjs", "/lib/shell/package.json", "/notes/a/b"]) {
    assert.equal((await fetch(base + path)).status, 404, path)
  }
})
