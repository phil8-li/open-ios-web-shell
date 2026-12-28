import { initFamily } from './family-motion.js'

const $ = selector => document.querySelector(selector)
initFamily()

/* The last frame: only the tab that the reader chose last is lit. */
const macro = $('.macro')
function lightFooter(tab) {
  for (const [i, button] of [...macro.querySelectorAll('[data-tab]')].entries()) {
    const on = button.dataset.tab === tab
    button.setAttribute('aria-pressed', String(on))
    if (on) macro.style.setProperty('--lit', i)
  }
}

// One short example per case. The names are the exports of the package.
const examples = {
  restart: `const draft = createShellClient().draft("note")
note.oninput = () => draft.update(note.value)
const stored = await draft.load()
if (stored && !note.value) note.value = stored.text`,
  tabs: `createShellClient({
  tabs: ["draft", "guide", "notes"],
  onNavigate: (tab) => showTab(tab),
})`,
  foreign: `const permits = createOriginMatcher("https://example.org")
permits("https://other.example/") // false`,
  late: `const read = createNavigationEventReader(epoch, createTabGuard(["draft", "guide", "notes"]))
const event = read(message) // null when the message is from an older page`,
}

try {
  const { createShell, nameOf, origin, tabs } = await import('./simulator.js')

  const hero = await createShell($('#hero-stage .journal'), lightFooter)
  const say = message => { $('#hero-status').textContent = `Simulated in your browser\u00a0· ${message}` }
  $('#hero-run').addEventListener('click', async () => {
    say('Page ended, text cleared')
    const { name, revision } = await hero.restart()
    say(`${name} restored, revision ${revision}`)
  })
  const chosen = event => event.target.closest('[data-tab]')?.dataset.tab
  const sayTab = tab => say(tab === 'draft' ? 'Draft open' : `${nameOf(tab)} open, draft kept`)
  $('#hero-stage .journal-tabs').addEventListener('click', event => {
    if (chosen(event)) sayTab(chosen(event))
  })
  macro.addEventListener('click', event => {
    const tab = chosen(event)
    if (!tab) return
    hero.go(tab)
    sayTab(tab)
  })

  const demo = await createShell($('#demo .journal'), lightFooter)
  const check = $('#demo-check'), status = $('#demo-status')
  const cases = {
    async restart() {
      const { epoch, name, revision } = await demo.restart()
      return [`${epoch} loaded the ${name.toLowerCase()}, revision ${revision}`, 'The page lost its text. The app gave it back.']
    },
    tabs() {
      demo.go(tabs[(tabs.indexOf(demo.tab) + 1) % tabs.length])
      return [`${demo.tab}: known tab, opened`, 'The page changed. The tab bar did not move.']
    },
    foreign() {
      const url = 'https://other.example'
      return demo.follow(`${url}/`)
        ? [`${url}: allowed`, 'The link opened.']
        : [`${url}: blocked`, `Only ${origin} can open here. The page stays.`]
    },
    async late() {
      const { from, accepted } = await demo.late()
      return [`Message from ${from}: ${accepted ? 'followed' : 'ignored'}`, 'It came from the page before the restart. The tab stays.']
    },
  }
  let turn = 0
  $('#demo [data-index]').addEventListener('index:change', async ({ detail: { value } }) => {
    const mine = ++turn
    $('#demo-copy').dataset.copy = examples[value]
    status.textContent = ''
    const [line, meaning] = await cases[value]()
    if (mine !== turn) return
    check.textContent = line
    status.textContent = meaning
  })
} catch {
  // The markup already shows the finished state. Say plainly that nothing runs.
  $('#hero-status').textContent = $('#demo-status').textContent = 'The demo did not load. This is a still picture.'
  for (const button of document.querySelectorAll('#hero-run, .journal-tabs button, .macro button, .demo-index button')) button.disabled = true
}

const loadTrack = () => {
  const mod = './' + 'track.js'
  import(mod).then(m => m.initTracking?.()).catch(() => {})
}
if (document.readyState === 'complete') loadTrack()
else addEventListener('load', loadTrack, { once: true })
