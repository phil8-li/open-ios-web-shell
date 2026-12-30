// The documentation is checked like code: each JavaScript sample runs and prints what the page says, and each public
// name, error code, limit, link and command is right.
import { test } from "node:test"
import assert from "node:assert/strict"
import { execFile } from "node:child_process"
import { existsSync, readdirSync, readFileSync } from "node:fs"
import { dirname, join, normalize } from "node:path"
import { fileURLToPath } from "node:url"
import * as rootEntry from "./dist/index.js"
import * as clientEntry from "./dist/client.js"

const root = fileURLToPath(new URL(".", import.meta.url))
const read = (file) => readFileSync(join(root, file), "utf8")
const list = (folder, pattern) => readdirSync(join(root, folder)).filter((file) => pattern.test(file)).map((file) => join(folder, file))
const pages = ["README.md", "AGENTS.md", "CONTRIBUTING.md", "CHANGELOG.md", "DESIGN.md", "site/setup.md", "site/index.md", ...list("docs", /\.md$/)]
/** The code blocks of a page: language, text, and the position before and after the block. */
const blocks = (page) => [...page.matchAll(/^```(\w*)\n([\s\S]*?)^```$/gm)].map((match) => ({ language: match[1], text: match[2], start: match.index, end: match.index + match[0].length }))
const prose = (page) => blocks(page).reduceRight((text, { start, end }) => text.slice(0, start) + text.slice(end), page)

/** What a sample may use besides the package: an editor, a form, functions of the reader, and an app that keeps one draft. */
const surroundings = `
import { createShellClient as __create } from "@phil8-li/open-ios-web-shell/client"
const editor = { value: "" }, form = {}, log = []
const send = async () => {}, renderTab = async () => {}
const showStatus = (status) => log.push(status), showShared = (value) => log.push(value)
const handleLifecycle = () => {}, showNotice = () => {}
const showError = (error) => { throw error }
const ask = (question, answers) => log.push(question)
let __text = null, __revision = 0
globalThis.__webShellBridge = {
  platform: "ios", version: 2, supportedVersions: [1, 2], epoch: "sample", capabilities: ["navigation"], postMessage() {},
  async request({ method, params }) {
    if (method === "shell.hello") return { ok: true, value: { version: 2, lifecycle: "active", visible: true, methods: ["share"], limits: { messageBytes: 1114112, draftBytes: 65536, concurrentRequests: 16 } } }
    if (method === "share") return { ok: true, value: { shared: true } }
    if (method === "draft.load") return { ok: true, value: __text === null ? { found: false, revision: __revision } : { found: true, revision: __revision, text: __text, savedAt: "2027-01-15T08:00:00Z", stored: "disk" } }
    __text = method === "draft.save" ? params.text : null
    return { ok: true, value: { status: "saved", revision: ++__revision, stored: "disk" } }
  },
}
`
/** Run a module inside the package, so that it imports the package by its name, as an app does. */
const run = (code, language) => new Promise((resolve, reject) => {
  const child = execFile(process.execPath, [`--input-type=module${language === "ts" ? "-typescript" : ""}`, "--disable-warning=ExperimentalWarning"], { cwd: root, timeout: 60_000 },
    (error, stdout, stderr) => (error ? reject(new Error(`${stderr || error}\n${stdout}`)) : resolve(stdout)))
  child.stdin.end(code)
})

test("each JavaScript sample runs, and prints the text below it", async () => {
  let count = 0
  for (const file of pages) {
    const page = read(file)
    const found = blocks(page)
    for (const [index, { language, text, end }] of found.entries()) {
      // A sample of the wire format is no program.
      if (!/^[jt]s$/.test(language) || text.startsWith("{ ok: true")) continue
      const next = found[index + 1]
      const output = next?.language === "text" && page.slice(end, next.start).trim() === "" ? next.text : ""
      // A sample without an output is a part of a page. It gets the names around it.
      const needs = output ? "" : surroundings
        + (/\bclient\b/.test(text) && !/const client\b/.test(text) ? 'const client = __create()\n' : "")
        + (/\bdraft\b/.test(text) && !/const draft\b/.test(text) ? 'const draft = __create().draft("a")\n' : "")
      const own = /function showStatus/.test(text) ? needs.replace("const showStatus = (status) => log.push(status), showShared", "const showShared") : needs
      assert.equal(await run(own + text, language), output, `${file}: sample ${index + 1}`)
      count++
    }
  }
  assert.ok(count >= 9, `${count} samples`)
})

test("the API page has each public name", () => {
  const page = read("docs/API.md")
  const names = [...Object.keys(rootEntry), ...Object.keys(clientEntry)]
  for (const file of ["dist/index.d.ts", "dist/client.d.ts"]) {
    for (const [, name] of read(file).matchAll(/^export (?:type|declare (?:class|const|function)) (\w+)/gm)) names.push(name)
  }
  const options = [...read("Sources/WebShell/Providers.swift").split("public struct ShellOptions")[1].matchAll(/^ {2,4}public var (\w+)/gm)]
  // Members of the parts without UIKit are described in the source, so only types and the controller's functions count.
  const swift = list("Sources/WebShell", /\.swift$/).flatMap((file) => [...read(file).matchAll(/^ {0,2}public (?:final class|struct|enum|protocol) (\w+)/gm)])
  const controller = [...read("Sources/WebShell/WebShell.swift").matchAll(/^ {2,4}public (?:func|var) (\w+)/gm)]
  names.push(...[...options, ...swift, ...controller].map((match) => match[1]))
  assert.ok(names.length > 180, `${names.length} names`)
  assert.deepEqual([...new Set(names)].filter((name) => !new RegExp(`\\b${name}\\b`).test(page)), [])
})

test("the limits page has each error code, reason and limit of the source", () => {
  const page = read("docs/LIMITS.md")
  const rows = [...page.matchAll(/^\| (`[^|]*) \|/gm)].flatMap((match) => [...match[1].matchAll(/`([\w-]+)`/g)].map((name) => name[1]))
  const codes = read("src/client.ts").match(/export type ShellErrorCode =([\s\S]*?)\n\n/)[1].replace(/\/\/.*/g, "").match(/"[\w-]+"/g).map((code) => code.slice(1, -1))
  assert.equal(codes.length, 13)
  const cases = (file, type) => read(file).split(`public enum ${type}`)[1].split("\n}")[0].match(/^ +case [\w, ]+/gm).flatMap((line) => line.trim().slice(5).split(/, */))
  const refusals = read("Sources/WebShell/Providers.swift").split("public struct NavigationRefusal")[1].split("\n  }")[0].match(/^ +case \w+/gm).map((line) => line.trim().slice(5))
  for (const name of [...codes, ...cases("Sources/WebShell/ShellCoordinator.swift", "ShellMemoryReason"), ...refusals]) {
    assert.ok(rows.includes(name), `docs/LIMITS.md: ${name}`)
  }
  for (const name of cases("Sources/WebShell/ShellCoordinator.swift", "ShellDraftSaveFailure")) assert.ok(page.includes(`\`${name}\``), name)
  const center = read("Sources/WebShell/RequestCenter.swift")
  for (const name of ["maxMessageBytes", "maxOpenRequests", "maxAbandonedCalls"]) {
    const value = Number(center.match(new RegExp(`${name} = ([\\d_]+)`))[1].replaceAll("_", "")).toLocaleString("en-US")
    assert.ok(page.includes(`| ${value}`), `docs/LIMITS.md: ${name} ${value}`)
  }
})

test("links and headings in the documentation exist", () => {
  const slug = (heading) => heading.replace(/\[([^\]]*)\]\([^)]*\)/g, "$1").toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, "").replaceAll(" ", "-")
  const headings = (file) => [...prose(read(file)).matchAll(/^#+ (.+)$/gm)].map((match) => slug(match[1]))
  const github = "https://github.com/phil8-li/open-ios-web-shell/blob/main/"
  for (const file of pages) {
    for (const [, link] of prose(read(file)).replace(/`[^`\n]*`/g, "``").matchAll(/\]\(([^)\s]+)\)/g)) {
      if (/^https?:/.test(link) && !link.startsWith(github)) continue
      const [path, anchor] = link.replace(github, "").split("#")
      const target = link.startsWith(github) ? path : path ? normalize(join(dirname(file), path)) : file
      assert.ok(existsSync(join(root, target)), `${file}: ${link}`)
      if (anchor) assert.ok(headings(target).includes(anchor), `${file}: no heading for ${link}`)
    }
  }
})

test("commands, files and versions in the documentation are those of the repository", () => {
  const { scripts, version } = JSON.parse(read("package.json"))
  for (const file of pages) {
    const page = read(file)
    for (const [, name] of page.matchAll(/npm run ([\w:]+)/g)) assert.ok(scripts[name], `${file}: npm run ${name}`)
    for (const [, path] of page.matchAll(/node (?:--[\w-]+ )?((?:Example\/|fixtures\/|site\/)?[\w-]+\.mjs)/g)) {
      assert.ok(existsSync(join(root, path)), `${file}: node ${path}`)
    }
  }
  const sample = "Tests/WebShellTests/MinimalHostSampleTests.swift"
  if (existsSync(join(root, sample))) {
    const code = read(sample).split("// DOC:MINIMAL_HOST:START\n")[1].split("// DOC:MINIMAL_HOST:END")[0].replace(/^ {2}/gm, "").trim()
    assert.ok(read("docs/EXAMPLES.md").includes(code), `docs/EXAMPLES.md: the host differs from ${sample}`)
  }
  const testing = read("docs/TESTING.md")
  for (const file of list("Tests/WebShellTests", /Tests\.swift$/)) {
    const name = file.split(/[\\/]/).at(-1).replace(".swift", "")
    assert.ok(testing.includes(`\`${name}\``), `docs/TESTING.md: ${name}`)
  }
  for (const file of list("Sources/WebShell", /\.swift$/)) {
    const name = file.split(/[\\/]/).at(-1).replace(".swift", "")
    assert.ok(read("docs/ARCHITECTURE.md").includes(`\`${name}\``), `docs/ARCHITECTURE.md: ${name}`)
  }
  assert.match(read("CHANGELOG.md"), new RegExp(`^## ${version.replaceAll(".", "\\.")}$`, "m"))
})

test("README browser draft status starts blank and changes after input", async () => {
  const statuses = []
  const client = clientEntry.createShellClient()
  try {
    const draft = client.draft("note", { coversPage: true, onStatus: (status) => statuses.push(status) })
    await assert.rejects(draft.load(), { code: "no-shell" })
    assert.deepEqual(statuses, [])
    draft.update("note")
    await draft.flush()
    assert.deepEqual(statuses, ["waiting", "unsaved"])
    assert.match(read("README.md"), /status stays blank until you type/)
  } finally {
    client.dispose()
  }
})
