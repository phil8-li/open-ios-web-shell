// Says what the first run of the UI tests gave: `node .github/report-ui-tests.mjs <xcresult> <log of xcodebuild>`.
// It reads the result bundle, and the log if the bundle is missing or has another shape. A test that ran twice counts
// with its first result, so a second try can hide nothing.
import { execFileSync } from "node:child_process"
import { appendFileSync, existsSync, readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"

/** The answer of `xcresulttool get test-results tests`: a tree, with one node for each test case. */
export function fromBundle(tree) {
  const tests = []
  const walk = (node) => {
    if (node.nodeType !== "Test Case") return (node.children ?? []).forEach(walk)
    const below = (item) => [item, ...(item.children ?? []).flatMap(below)]
    const all = below(node).slice(1)
    // The result of a repetition can be in the node itself or in the run below it.
    const runs = all.filter(({ nodeType }) => nodeType === "Repetition")
      .map((item) => below(item).find(({ result }) => result)?.result ?? "unknown")
    const texts = all.filter(({ nodeType }) => nodeType === "Failure Message" || nodeType === "Skip Message").map(({ name }) => name)
    tests.push({ name: node.name.replace(/\(\)$/, ""), runs: runs.length ? runs : [node.result ?? "unknown"], note: texts[0] ?? "" })
  }
  for (const node of tree.testNodes ?? []) walk(node)
  return tests
}

/** Both forms that xcodebuild prints: `Test Case '-[Module.Class test]' passed`, and `Test case 'Class.test()' passed`. */
export function fromLog(log) {
  const tests = new Map()
  const notes = new Map()
  for (const line of log.split(/\r?\n/)) {
    const note = line.match(/(?:-\[\S+ (\w+)\]|\.(\w+)\(\)) : (.+)$/)
    const isSkip = note?.[3].startsWith("Test skipped")
    if (note && (isSkip || /error:/.test(line)) && !notes.has(note[1] ?? note[2])) notes.set(note[1] ?? note[2], note[3])
    const end = line.match(/^\s*Test [Cc]ase '(?:-\[\S+ (\w+)\]|\S*?(\w+)\(\))' (passed|failed|skipped)/)
    if (!end) continue
    const name = end[1] ?? end[2]
    tests.set(name, [...(tests.get(name) ?? []), end[3][0].toUpperCase() + end[3].slice(1)])
  }
  return [...tests].map(([name, runs]) => ({ name, runs, note: notes.get(name) ?? "" }))
}

/** Only a pass is a pass. A result that this file does not know counts as a failure. */
const isFailed = ({ runs }) => runs[0] !== "Passed" && runs[0] !== "Skipped"

export function summarize(tests) {
  const first = (result) => tests.filter(({ runs }) => runs[0] === result)
  return {
    first_run_passed: first("Passed").length, first_run_failed: tests.filter(isFailed).length,
    retries: tests.reduce((sum, { runs }) => sum + runs.length - 1, 0), skipped: first("Skipped").length,
  }
}

function main([bundle, logFile]) {
  const log = logFile && existsSync(logFile) ? readFileSync(logFile, "utf8") : ""
  const logged = fromLog(log)
  let tests = []
  if (bundle && existsSync(bundle)) {
    try {
      const answer = execFileSync("xcrun", ["xcresulttool", "get", "test-results", "tests", "--path", bundle], { encoding: "utf8", maxBuffer: 1 << 28 })
      tests = fromBundle(JSON.parse(answer))
    } catch (error) { console.log(`The result bundle could not be read, so this is from the log: ${error.message.split("\n")[0]}`) }
  }
  if (!tests.length) tests = logged
  for (const test of tests) test.note ||= logged.find(({ name }) => name === test.name)?.note ?? ""

  const counts = summarize(tests)
  const lines = Object.entries(counts).map(([name, count]) => `${name}=${count}`)
  console.log(lines.join("\n"))
  const plain = (text) => text.replace(/\s+/g, " ").slice(0, 400)
  for (const { name, runs, note } of tests) {
    if (isFailed({ runs })) console.log(`::error title=${name} failed on its first run::${runs[0]}. ${plain(note)}`)
    if (runs[0] === "Skipped") console.log(`::warning title=${name} was skipped::${plain(note) || "no reason given"}`)
  }
  if (!tests.length) console.log("::error::No UI test ran")
  if (process.env.GITHUB_STEP_SUMMARY) {
    const rows = tests.map(({ name, runs, note }) => `| ${name} | ${runs[0]} | ${runs.length - 1} | ${plain(note).replaceAll("|", "\\|")} |`)
    appendFileSync(process.env.GITHUB_STEP_SUMMARY,
      [`### UI tests, iOS ${process.env.IOS ?? ""}`, "", lines.map((line) => `\`${line}\``).join(" · "), "",
        "| Test | First run | Tries after it | Why |", "| --- | --- | ---: | --- |", ...rows, ""].join("\n"))
  }
  return tests.length && !counts.first_run_failed && !counts.retries ? 0 : 1
}

if (process.argv[1] === fileURLToPath(import.meta.url)) process.exit(main(process.argv.slice(2)))
