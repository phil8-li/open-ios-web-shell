// Set the commit in the install addresses of the README, for npm and for Swift. The setup page takes it from there.
//   node site/set-install-pin.mjs <40-character commit id>
//   node site/set-install-pin.mjs --check      both addresses name the same commit
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const README = new URL('../README.md', import.meta.url)
const ADDRESS = /(codeload\.github\.com\/phil8-li\/open-ios-web-shell\/tar\.gz\/|open-ios-web-shell\.git", revision: ")([0-9a-f]{40})/g

/** The commit that the README installs. */
export function installPin() {
  const pins = [...readFileSync(README, 'utf8').matchAll(ADDRESS)].map(match => match[2])
  if (pins.length !== 2 || pins[0] !== pins[1]) throw new Error(`README.md needs two install addresses with one commit, found: ${pins.join(', ') || 'none'}`)
  return pins[0]
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [argument] = process.argv.slice(2)
  if (/^[0-9a-f]{40}$/.test(argument ?? '')) {
    installPin()
    writeFileSync(README, readFileSync(README, 'utf8').replace(ADDRESS, `$1${argument}`))
    execFileSync(process.execPath, [fileURLToPath(new URL('aeo-gen.mjs', import.meta.url))], { stdio: 'inherit' })
  } else if (argument !== '--check') {
    console.error('Usage: node site/set-install-pin.mjs <40-character commit id> | --check')
    process.exit(2)
  }
  console.log(`Install address: ${installPin()}`)
}
