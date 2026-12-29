import { initFamily } from './family-motion.js'

const $ = selector => document.querySelector(selector)
initFamily()

const order = ['draft', 'guide', 'notes']
const footer = $('#footer')
const horizon = $('.horizon')
const shore = $('.shore')

function lightFooter(tab) {
  const index = order.indexOf(tab)
  if (index < 0 || !horizon) return
  footer?.style.setProperty('--lit', index)
  horizon.dataset.tab = tab
  for (const item of horizon.querySelectorAll('[data-tab]')) {
    item.classList.toggle('is-lit', item.dataset.tab === tab)
  }
}

function lightShore(tab) {
  const index = order.indexOf(tab)
  if (index < 0 || !shore) return
  shore.style.setProperty('--lit', index)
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

  const hero = await createShell($('#hero-stage .journal'), tab => {
    lightShore(tab)
    lightFooter(tab)
  })
  const say = message => { $('#hero-status').textContent = `Simulated in your browser\u00a0· ${message}` }
  $('#hero-run').addEventListener('click', async () => {
    say('Page ended, text cleared')
    const { name, revision } = await hero.restart()
    say(`${name} restored, revision ${revision}`)
  })
  const chosen = event => event.target.closest('[data-tab]')?.dataset.tab
  const sayTab = tab => say(tab === 'draft' ? 'Draft open' : `${nameOf(tab)} open, draft kept`)
  $('#hero-stage .journal-tabs').addEventListener('click', event => {
    const tab = chosen(event)
    if (tab) sayTab(tab)
  })

  const demo = await createShell($('#demo .journal'), lightFooter)
  const check = $('#demo-check'), status = $('#demo-status')
  const cases = {
    async restart() {
      const { epoch, name, revision } = await demo.restart()
      return [`${epoch} loaded the ${name.toLowerCase()}, revision ${revision}`, 'The page lost its text. The stand-in app gave the saved draft back.']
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
  $('#demo [data-tabs]').addEventListener('tabs:change', async ({ detail: { value } }) => {
    const mine = ++turn
    $('#demo-copy').dataset.copy = examples[value]
    status.textContent = ''
    const [line, meaning] = await cases[value]()
    if (mine !== turn) return
    check.textContent = line
    status.textContent = meaning
  })

  for (const button of document.querySelectorAll('#hero-run, .journal-tabs button, #demo [data-tabs] button, #demo-copy')) {
    button.disabled = false
  }
} catch {
  // The markup already shows the finished state. Say plainly that nothing runs.
  $('#hero-status').textContent = $('#demo-status').textContent = 'The demo did not load. This is a still picture.'
  for (const button of document.querySelectorAll('#hero-run, .journal-tabs button, #demo [data-tabs] button')) {
    button.disabled = true
  }
}

const loadTrack = () => {
  const mod = './' + 'track.js'
  import(mod).then(m => m.initTracking?.()).catch(() => {})
}
if (document.readyState === 'complete') loadTrack()
else addEventListener('load', loadTrack, { once: true })
