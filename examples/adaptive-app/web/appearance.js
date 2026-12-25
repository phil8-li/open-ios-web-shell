// Runs before the first paint, so the page never shows the wrong colors or text size first.

/**
 * A person can leave a page before its scripts are there. WebKit then stops reading them but keeps the page, and Back
 * shows it again: complete, and dead. Nobody hears of it. `shell.js` calls this function when the scripts run. Until
 * then, look twice a second, and load the page again, three times at most. No text is lost: the field is read-only
 * until the scripts run.
 */
globalThis.isRunning = (() => {
  const watch = setInterval(() => {
    if (document.readyState !== "complete") return
    try {
      const tries = Number(sessionStorage.getItem("repairs"))
      if (tries >= 3) return clearInterval(watch)
      sessionStorage.setItem("repairs", tries + 1)
      location.reload()
    } catch { clearInterval(watch) } // Without a counter this could go on for ever.
  }, 500)
  return () => {
    clearInterval(watch)
    try { sessionStorage.removeItem("repairs") } catch {}
  }
})()

;(() => {
  const root = document.documentElement
  const wantsDark = matchMedia("(prefers-color-scheme: dark)")

  const read = () => {
    try { return { theme: "device", scale: "device", ...JSON.parse(localStorage.getItem("appearance")) } }
    catch { return { theme: "device", scale: "device" } }
  }

  /** iOS tells a page the text size of the person only through this font. Its normal size is 17 px. */
  function deviceScale() {
    const isPhone = matchMedia("(hover: none) and (pointer: coarse)").matches
    if (!isPhone || !CSS.supports("font", "-apple-system-body")) return 1
    const probe = document.createElement("span")
    probe.style.font = "-apple-system-body"
    root.append(probe)
    const size = parseFloat(getComputedStyle(probe).fontSize)
    probe.remove()
    return Math.min(2, Math.max(0.8, size / 17))
  }

  function apply() {
    const { theme, scale } = read()
    root.classList.toggle("dark", theme === "dark" || (theme === "device" && wantsDark.matches))
    // Every --type-* token of the design system multiplies by this one.
    root.style.setProperty("--native-text-scale", scale === "device" ? deviceScale() : scale)
  }

  function write(change) {
    try { localStorage.setItem("appearance", JSON.stringify({ ...read(), ...change })) } catch {}
    apply()
  }

  // The other tab has its own page. It hears of a change here, or when it comes back.
  addEventListener("storage", apply)
  addEventListener("pageshow", apply)
  document.addEventListener("visibilitychange", apply)
  wantsDark.addEventListener("change", apply)

  root.dataset.page = location.pathname.startsWith("/notes/") ? "note" : location.pathname.slice(1)
  apply()
  globalThis.appearance = { read, write }
})()
