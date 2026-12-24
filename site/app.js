const $ = selector => document.querySelector(selector)
const html = document.documentElement
const reduce = matchMedia('(prefers-reduced-motion: reduce)')
const nav = $('.nav')
const hero = $('.hero')
const footer = $('footer')
const toggle = $('#theme-toggle')
const lights = []

function updateStage() {
  const rect = footer.getBoundingClientRect()
  const visible = hero.getBoundingClientRect().bottom <= 1 && rect.top > 64 && rect.bottom > innerHeight + 1
  if (visible === nav.inert) {
    nav.dataset.visible = String(visible)
    nav.inert = !visible
  }
  const distance = Math.max(0, rect.bottom - innerHeight)
  footer.style.setProperty('--shift', `${reduce.matches ? 0 : Math.min(36, distance * .05)}px`)
}
for (const name of ['scroll', 'resize', 'pageshow']) addEventListener(name, updateStage, { passive: true })
reduce.addEventListener('change', updateStage)
new ResizeObserver(updateStage).observe(document.body)
updateStage()
$('.nav .brand').onclick = () => $('#title').focus({ preventScroll: true })
addEventListener('keydown', event => {
  if (event.key === 'Tab') html.style.scrollBehavior = 'auto'
})
for (const name of ['pointerdown', 'wheel']) addEventListener(name, () => html.style.removeProperty('scroll-behavior'), { passive: true })

function palette() {
  const css = getComputedStyle(html)
  const token = name => css.getPropertyValue(`--${name}`).trim()
  const isDark = html.dataset.theme === 'dark'
  toggle.setAttribute('aria-pressed', isDark)
  toggle.querySelector('use').setAttribute('href', isDark ? '#sun' : '#moon')
  return { colorA: token('accent'), colorB: token('sky'), bg: token('bg'), isDark }
}
function recolor() {
  html.classList.add('theme-switching')
  const colors = palette()
  lights.forEach(light => light.setPalette(colors))
  requestAnimationFrame(() => requestAnimationFrame(() => html.classList.remove('theme-switching')))
}
toggle.onclick = () => {
  html.dataset.theme = html.dataset.theme === 'dark' ? 'light' : 'dark'
  try { localStorage.setItem('shell-theme', html.dataset.theme) } catch {}
  recolor()
}
$('.swatches').onchange = event => {
  html.dataset.accent = event.target.value
  recolor()
}
async function illuminate() {
  const [{ mountShader }, { horizon, spotlight }] = await Promise.all([import('./family-shader.js'), import('./glass.js')])
  const colors = palette()
  lights.push(mountShader({ host: $('.hero-shader'), fragment: horizon, stillTime: 0, defer: false, ...colors }))
  lights.push(mountShader({ host: $('.footer-shader'), fragment: spotlight, defer: true, pointerTarget: footer, ...colors }))
  await lights[0].ready
}
const fontsReady = document.fonts.ready
const visualReady = illuminate().catch(() => false)
Promise.all([fontsReady, visualReady]).finally(() => html.classList.add('settled'))

let copyTimer
for (const button of document.querySelectorAll('[data-copy]')) {
  button.onclick = async () => {
    const command = [...button.parentNode.querySelectorAll('code')].map(line => line.textContent).join('\n')
    try {
      await navigator.clipboard.writeText(command)
      button.querySelector('use').setAttribute('href', '#icon-check')
      $('#copy-result').textContent = 'Commands copied.'
    } catch {
      $('#copy-result').textContent = 'Clipboard unavailable. Select the commands to copy them.'
    }
    clearTimeout(copyTimer)
    copyTimer = setTimeout(() => {
      $('#copy-result').textContent = ''
      document.querySelectorAll('[data-copy] use').forEach(icon => icon.setAttribute('href', '#icon-copy'))
    }, 2400)
  }
}

try {
  const { start } = await import('./simulator.js')
  await start()
  html.dataset.loaded = 'true'
  $('#failure').hidden = true
} catch {
  $('#failure').hidden = false
}

const loadTrack = () => {
  const mod = './' + 'track.js'
  import(mod).then(m => m.initTracking?.()).catch(() => {})
}
if (document.readyState === 'complete') loadTrack()
else addEventListener('load', loadTrack, { once: true })
