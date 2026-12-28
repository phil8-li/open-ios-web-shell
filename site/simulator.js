// A browser simulation. The page side runs the shipped client. The app side is a small stand-in: no UIKit, no WKWebView.
import { createOriginMatcher, createTabGuard } from './dist/index.js'
import { createShellClient } from './dist/client.js'

export const origin = 'https://example.org'
export const tabs = ['draft', 'guide', 'notes']
const permits = createOriginMatcher(origin)
const isTab = createTabGuard(tabs)
const limits = { messageBytes: 1_114_112, draftBytes: 65_536, concurrentRequests: 16 }
const blankMs = 400
const pages = {
  draft: { title: 'Lake overlook', label: 'Field journal' },
  guide: { title: 'Ridge trail', label: 'Trail guide', text: 'Follow the blue markers. The overlook is just past the footbridge.' },
  notes: { title: 'Packing list', label: 'Notes' },
}
export const nameOf = tab => tab[0].toUpperCase() + tab.slice(1)

/** The app side. It keeps drafts outside the page, so they outlive it. */
function createApp(drafts) {
  let epoch = '', serial = 0
  const fail = (code, message) => ({ ok: false, error: { code, message } })
  function answer({ epoch: from, type, method, params = {} }) {
    if (from !== epoch) return fail('stale-document', 'This page was replaced.')
    if (type === 'cancel') return { ok: true, value: { cancelled: false } }
    if (method === 'shell.hello') return { ok: true, value: { version: 2, lifecycle: 'active', visible: true, methods: [], limits } }
    const { tab, text, base } = params
    const stored = drafts.get(tab)
    if (!stored) return fail('invalid', 'This tab has no draft.')
    if (method === 'draft.load') return { ok: true, value: { found: true, ...stored } }
    if (method !== 'draft.save') return fail('unsupported', 'The simulation only loads and saves drafts.')
    const { revision } = stored
    if (base !== revision) return { ok: true, value: { status: 'conflict', revision, current: stored } }
    const size = new TextEncoder().encode(text).byteLength
    if (size > limits.draftBytes) return { ok: true, value: { status: 'refused', revision, limit: 'entry-bytes', size, max: limits.draftBytes } }
    drafts.set(tab, { text, revision: revision + 1, savedAt: new Date().toISOString(), stored: 'memory' })
    return { ok: true, value: { status: 'saved', revision: revision + 1, stored: 'memory' } }
  }
  /** Each loaded page gets its own identifier. */
  return function open() {
    epoch = `doc-${++serial}`
    let seq = 0
    const target = new EventTarget()
    const bridge = {
      platform: 'ios', epoch, version: 2, supportedVersions: [1, 2], capabilities: ['navigation', 'requests', 'drafts'],
      postMessage() {}, request: async message => answer(message),
    }
    const navigate = (tab, from = bridge.epoch) => target.dispatchEvent(new CustomEvent('webshell:message', {
      detail: { version: 2, epoch: from, seq: ++seq, type: 'navigate', tab },
    }))
    return { epoch, target, bridge, navigate }
  }
}

/** Connects one journal in the markup to its own simulated app. */
export async function createShell(root, onTab = () => {}) {
  const find = selector => root.querySelector(selector)
  const field = find('textarea'), copy = find('.journal-read'), page = find('.journal-page')
  const savedAt = new Date().toISOString()
  const open = createApp(new Map([
    ['draft', { text: field.defaultValue, revision: 4, savedAt, stored: 'memory' }],
    ['notes', { text: 'Trail map, sketchbook, two pencils and a rain jacket.', revision: 2, savedAt, stored: 'memory' }],
  ]))
  let tab = 'draft', doc, client, editors = {}, text = {}, revision = {}, restarting = null

  function show(next) {
    tab = next
    const { title, label, text: read } = pages[tab]
    root.dataset.tab = tab
    find('.journal-title').textContent = title
    find('label').textContent = label
    find('.journal-saved').textContent = read ? 'Read only' : `Saved, revision ${revision[tab]}`
    field.hidden = Boolean(read)
    copy.hidden = !read
    copy.textContent = read ?? ''
    field.value = text[tab] ?? ''
  }
  function light(next) {
    for (const button of root.querySelectorAll('[data-tab]')) button.setAttribute('aria-pressed', String(button.dataset.tab === next))
    onTab(next)
  }
  async function load() {
    doc = open()
    client = createShellClient({ bridge: () => doc.bridge, target: doc.target, tabs, onNavigate: show })
    editors = {}
    for (const name of ['draft', 'notes']) {
      editors[name] = client.draft('journal', {
        tab: name,
        onStatus(status, detail) {
          revision[name] = detail.revision
          if (tab !== name) return
          find('.journal-saved').textContent = {
            waiting: 'Editing', saving: 'Saving', memory: `Saved, revision ${detail.revision}`, refused: 'Too long to save', idle: `Saved, revision ${detail.revision}`,
          }[status] ?? 'Not saved'
        },
      })
      const stored = await editors[name].load()
      text[name] = stored.text
      revision[name] = stored.revision
    }
  }

  field.addEventListener('input', () => {
    text[tab] = field.value
    editors[tab]?.update(field.value)
  })
  function go(next) {
    if (!isTab(next)) return
    light(next)
    if (restarting) tab = next // the new page opens on the tab that the visitor chose last
    else doc.navigate(next)
  }
  find('.journal-tabs').addEventListener('click', event => {
    const button = event.target.closest('[data-tab]')
    if (button) go(button.dataset.tab)
  })

  /** Ends the page as a process kill does: nothing is saved on the way out. The bar stays. */
  async function end() {
    client.dispose()
    text = {}
    field.value = ''
    field.readOnly = true
    root.classList.add('is-ended')
    page.setAttribute('aria-busy', 'true')
    await new Promise(resolve => setTimeout(resolve, blankMs))
    await load()
    doc.navigate(tab)
    field.readOnly = false
    root.classList.remove('is-ended')
    page.removeAttribute('aria-busy')
    const from = tab === 'notes' ? 'notes' : 'draft'
    return { epoch: doc.epoch, name: nameOf(from), revision: revision[from] }
  }
  const restart = () => restarting ??= end().finally(() => { restarting = null })

  // Text typed before this module arrived stays.
  const early = field.value
  await load()
  if (early !== field.defaultValue) {
    text.draft = early
    editors.draft.update(early)
  }
  show(tab)

  return {
    go, restart,
    get tab() { return tab },
    /** What the package's origin check says about a link. */
    follow: url => permits(url),
    /** A message from the page before the restart. Returns true if the client followed it. */
    async late() {
      const old = doc.epoch
      await restart()
      const before = tab
      doc.navigate(tabs.find(name => name !== before), old)
      return { from: old, accepted: tab !== before }
    },
  }
}
