import {
  createNavigationEventReader, createOriginMatcher, createTabGuard, createWarmTabStateStore,
  isValidOrigin, negotiateIOSBridge, postNativeRequest, syncViewportCSS, waitForBridgeHandshake,
} from './dist/index.js'

const $ = selector => document.querySelector(selector)
const trusted = 'https://example.org'
const permits = createOriginMatcher(trusted)
const tabs = ['draft', 'guide', 'notes']
const accepts = createTabGuard(tabs)
const versions = max => max === 2 ? [1, 2] : [1]
const grants = ['navigation', 'insets', 'viewport', 'haptics', 'sheet']
let serial = 0

// A synthetic iOS peer. No WebKit or device APIs run on this page.
function peer(version, postMessage = () => {}) {
  return { platform: 'ios', epoch: `doc-${++serial}`, version, supportedVersions: versions(version), capabilities: grants, postMessage }
}
function reader(session) {
  return createNavigationEventReader(session.epoch, accepts, {
    structured: true, requireSeq: true, version: session.version, capabilities: session.capabilities,
  })
}
const initial = {
  draft: ['Lake overlook', $('.journal textarea').value],
  guide: ['Ridge trail', 'Follow the blue markers. The overlook is just past the footbridge.'],
  notes: ['Packing list', 'Trail map, sketchbook, two pencils and a rain jacket.'],
}
function journal() {
  const store = createWarmTabStateStore({ maxTabs: tabs.length })
  for (const tab of tabs) store.set(tab, { draft: initial[tab][1] })
  return store
}
function showTab(device, store, tab) {
  device.querySelector('.address span').textContent = `example.org/${tab}`
  device.querySelector('.journal strong').textContent = initial[tab][0]
  device.querySelector('.journal label').textContent = tab === 'guide' ? 'Trail guide · Read only' : `Field journal · Edit ${tab}`
  const field = device.querySelector('textarea')
  device.querySelector('label').htmlFor = field.id
  field.readOnly = tab === 'guide'
  field.setAttribute('aria-label', tab[0].toUpperCase() + tab.slice(1))
  field.value = store.get(tab).draft
  device.querySelectorAll('[data-tab]').forEach(button => button.setAttribute('aria-pressed', button.dataset.tab === tab))
}

function shell(pair, store) {
  const find = selector => pair.querySelector(selector)
  const device = find('.device')
  const field = find('textarea')
  let tab = 'draft'
  let current = `${trusted}/${tab}`
  let session = peer(2)
  const read = reader(session)
  const trace = find('.trace ol')
  let seq = 0
  const display = message => {
    find('.epoch').textContent = read.getEpoch() || 'Invalidated'
    find('.result').textContent = message
    if (trace) {
      const item = document.createElement('li')
      item.textContent = message.split('\n')[0]
      if (item.textContent === trace.lastChild?.textContent) return
      trace.append(item)
      if (trace.childElementCount > 4) trace.firstChild.remove()
    }
  }
  function load(url) {
    if (!isValidOrigin(url, trusted) || !permits(url)) return
    const target = new URL(url).pathname.slice(1)
    const event = read({ type: 'navigate', tab: target, epoch: session.epoch, version: 2, seq: ++seq })
    if (!event) return
    tab = event.tab
    current = url
    showTab(device, store, tab)
    display(`navigate → /${tab} · seq ${event.seq}\n${tab === 'draft' ? 'Edit the draft, then switch tabs.' : 'Draft kept in memory.'}`)
  }
  load(current)
  field.oninput = () => {
    if (store.set(tab, { draft: field.value })) {
      display(`${tab} → memory\n${field.value.length} characters saved on this page.`)
      for (const other of document.querySelectorAll('.pair textarea')) {
        if (other !== field && other.getAttribute('aria-label') === field.getAttribute('aria-label')) other.value = store.get(tab).draft
      }
    }
  }
  find('.tabs').onclick = event => {
    const button = event.target.closest('[data-tab]')
    if (button) load(`${trusted}/${button.dataset.tab}`)
  }
  find('.block').onclick = () => {
    const urls = [`${trusted}:443/${tab}`, 'https://@evil.example', 'http://example.org', 'https://evil.example']
    display(urls.map(url => `${permits(url) ? 'Allow' : 'Block'} ${url}`).join('\n'))
  }
  const end = find('.terminate')
  end.onclick = () => {
    if (read.getEpoch()) {
      read.reset('')
      device.inert = true
      find('.notice').hidden = false
      field.value = ''
      const late = read({ version: 2, epoch: session.epoch, seq: ++seq, type: 'navigate', tab: 'guide' })
      display(`${session.epoch} ended · late message ${late ? 'accepted' : 'rejected'}\ndroppedStaleEpoch: ${read.stats().droppedStaleEpoch}`)
      end.textContent = 'Retry'
    } else if (permits(current)) {
      session = peer(2)
      read.reset(session.epoch)
      seq = 0
      load(current)
      device.inert = false
      find('.notice').hidden = true
      display(`Reloaded ${current}\nRestored ${tab} from memory.`)
      end.textContent = 'Simulate Web Process Termination'
    }
  }
}

async function laboratory() {
  let read, session, seq, received
  const events = $('.experiments')
  const output = $('#verdict')
  const state = $('#connection')
  const timeout = $('#timeout')
  function counters() {
    const rows = Object.entries(read.stats()).map(([name, count]) => {
      const row = document.createElement('div')
      row.append(document.createElement('dt'), document.createElement('dd'))
      row.firstChild.textContent = name
      row.lastChild.textContent = count
      return row
    })
    $('#stats').replaceChildren(...rows)
  }
  async function connect(withhold = false) {
    const web = $('#web'), native = $('#native')
    web.disabled = native.disabled = timeout.disabled = events.inert = true
    state.textContent = 'Waiting for the native reply…'
    output.textContent = ''
    const host = peer(Number(native.value[1]), msg => { received = msg })
    const options = { supportedVersions: versions(Number(web.value[1])), timeoutMs: 450 }
    const agreement = negotiateIOSBridge(host, options)
    session = await waitForBridgeHandshake(withhold ? () => undefined : host, options)
    web.disabled = native.disabled = timeout.disabled = false
    if (session.mode === 'web') {
      state.textContent = `Web fallback · ${session.reason}. Native messages paused.`
      timeout.textContent = 'Reconnect'
      return
    }
    state.textContent = `Connected · v${agreement.version} · ${session.epoch}`
    timeout.textContent = 'Test handshake timeout'
    read = reader(session)
    seq = 0
    events.inert = false
    counters()
  }
  $('#web').onchange = $('#native').onchange = () => connect()
  timeout.onclick = () => connect(session.mode === 'native')
  const envelope = payload => ({ version: session.version, epoch: session.epoch, seq: ++seq, ...payload })
  const inset = bottom => envelope({ type: 'insets', top: 0, left: 0, right: 0, bottom })
  events.onclick = event => {
    const action = event.target.dataset.event
    if (!action || session.mode !== 'native') return
    let result
    switch (action) {
      case 'batch': {
        const batch = read.readBatch([inset(10), inset(20), inset(34)], { coalesceInsets: true })
        output.textContent = `3 insets → ${batch.length} delivered · ${batch.at(-1)?.bottom} px`
        counters()
        return
      }
      case 'epoch': result = read(envelope({ type: 'navigate', epoch: 'retired', tab: 'notes' })); break
      case 'seq': {
        const value = inset(24)
        read(value)
        result = read(value)
        break
      }
      case 'nan': result = read(inset(NaN)); break
      case 'menu': result = read(envelope({ type: 'menu' })); break
      case 'haptic': case 'sheet': {
        const payload = action === 'haptic' ? { style: 'light' } : { id: 'map', detents: ['medium'] }
        result = postNativeRequest(session, { type: action, ...payload, seq: ++seq }) && read(received)
      }
    }
    const reason = { menu: 'no menu grant', epoch: 'old document', seq: 'duplicate sequence', nan: 'non-finite inset' }
    output.textContent = result ? `Accepted ${result.type} · seq ${result.seq}` : `Rejected · ${reason[action] || `${action} requires v2`}`
    counters()
  }
  await connect()
}

// The package exposes syncViewportCSS. Model the host keyboard offset separately on v1.
function applyViewportInsets(screen, event) {
  return syncViewportCSS(screen.style, event)
}
function specimen() {
  const device = $('.specimen .device')
  const screen = device.querySelector('.screen')
  const range = $('#keyboard')
  const store = journal()
  for (const keys of ['QWERTYUIOP', 'ASDFGHJKL', 'ZXCVBNM', ' ']) {
    const row = document.createElement('div')
    for (const key of keys) {
      const cap = document.createElement('span')
      cap.textContent = key === ' ' ? 'space' : key
      row.append(cap)
    }
    screen.querySelector('.keyboard').append(row)
  }
  let tab = 'draft', version = 2, shared = false, views
  function configure() {
    version = Number($('[name=version]:checked').value)
    shared = $('[name=mode]:checked').value === 'shared'
    views = Array.from({ length: shared ? 1 : tabs.length }, () => {
      const host = peer(version)
      return { host, read: reader(host), seq: 0 }
    })
    $('.tag').textContent = `WebShell · v${version}`
    navigate(tab)
  }
  const current = destination => views[shared ? 0 : tabs.indexOf(destination)]
  function send(destination, payload) {
    const view = current(destination)
    return view.read({ version, epoch: view.host.epoch, seq: ++view.seq, ...payload })
  }
  function resize() {
    const value = Number(range.value)
    const geometry = { width: screen.clientWidth, height: screen.clientHeight, top: 0, bottom: 0, right: 0, left: 0 }
    const event = send(tab, version === 2 ? { type: 'viewport', ...geometry, keyboard: value } : { type: 'insets', ...geometry, bottom: value })
    if (!event) return
    if (version === 2) applyViewportInsets(screen, event)
    else screen.style.setProperty('--webshell-keyboard', `${event.bottom}px`)
    range.style.setProperty('--level', `calc(16px + (100% - 32px) * ${value / 340})`)
    $('.inset output').value = `${value} px`
    range.setAttribute('aria-valuetext', `${value} pixels`)
  }
  function navigate(destination) {
    const event = send(destination, { type: 'navigate', tab: destination })
    if (!event) return
    tab = event.tab
    showTab(device, store, tab)
    $('#effect').textContent = `${views.length} simulated ${shared ? 'view' : 'views'} · ${current(tab).host.epoch}`
    resize()
  }
  device.querySelector('textarea').oninput = event => store.set(tab, { draft: event.target.value })
  device.querySelector('.tabs').onclick = event => {
    const button = event.target.closest('[data-tab]')
    if (button) navigate(button.dataset.tab)
  }
  document.querySelectorAll('.segments').forEach(group => group.onchange = configure)
  range.oninput = resize
  $('#pulse').onclick = () => {
    const event = send(tab, { type: 'haptic', style: 'selection' })
    $('#effect').textContent = event ? `Simulated pulse · seq ${event.seq}` : 'Haptic rejected · requires v2'
    if (event && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
      device.animate([0, -3, 3, -2, 2, 0].map(x => ({ transform: `translateX(${x}px)` })), 200)
    }
  }
  configure()
  new ResizeObserver(resize).observe(screen)
}

export async function start() {
  const hero = $('.hero .pair')
  const demo = $('.demo-pair')
  demo.replaceChildren(...hero.cloneNode(true).children)
  demo.querySelector('.bridge').append($('#trace-template').content.cloneNode(true))
  $('.specimen').append($('.device').cloneNode(true))
  document.querySelectorAll('.journal textarea').forEach((field, i) => field.id = `entry-${i}`)
  const memory = journal()
  shell(hero, memory)
  shell(demo, memory)
  specimen()
  await laboratory()
}
