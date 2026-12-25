// npm test, and npm run stress -- --rounds 100 --seed 1 [--only testBack]
import { spawnSync } from "node:child_process"
import { fileURLToPath } from "node:url"
import { parseArgs } from "node:util"

const { values } = parseArgs({
  options: {
    stress: { type: "boolean", default: false },
    rounds: { type: "string", default: "100" },
    seed: { type: "string", default: "1" },
    only: { type: "string", default: "" },
  },
})
for (const name of ["rounds", "seed"]) {
  if (!/^[1-9]\d{0,8}$/.test(values[name])) { console.error(`--${name} needs a whole number from 1`); process.exit(2) }
}
const folder = fileURLToPath(new URL("..", import.meta.url))

if (!values.stress) {
  const node = spawnSync(process.execPath, ["--test", "tests/server.test.mjs", "tests/place.test.mjs"], { cwd: folder, stdio: "inherit" })
  if (node.status !== 0) process.exit(1)
}
if (process.platform !== "darwin") {
  console.log("Skipped: the scenarios need macOS and Swift 6, because they run in a real WKWebView")
  process.exit(values.stress ? 1 : 0)
}

console.log(`Seed ${values.seed}`)
const env = { ...process.env, ADAPTIVE_APP_SEED: values.seed }
if (values.stress) env.ADAPTIVE_APP_ROUNDS = values.rounds
// Some Macs do not let a program start that was just built. Then name a command that runs the same tests.
const own = process.env.ADAPTIVE_APP_SWIFT
const swift = own
  ? spawnSync(own, [values.only], { cwd: folder, env, stdio: "inherit" })
  : spawnSync("swift", ["test", ...(values.only ? ["--filter", values.only] : [])], { cwd: folder, env, stdio: "inherit" })
process.exit(swift.status ?? 1)
