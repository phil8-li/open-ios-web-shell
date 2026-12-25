// The connection to the app, for both pages. In a browser `client.mode` is "web" and nothing here runs.
import { createShellClient } from "/lib/shell/client.js"

globalThis.isRunning()
const root = document.documentElement
const SPACE = { top: "safe-area-top", right: "safe-area-right", bottom: "safe-area-bottom", left: "safe-area-left", keyboard: "keyboard-inset" }

export const client = createShellClient({
  timeoutMs: 10_000, // The bridge is there, so wait for a slow start in place of a page without drafts.
  onEvent(event) {
    // What covers the page. The layout tokens of the design system take it from here.
    if (event.type === "viewport") {
      for (const [side, name] of Object.entries(SPACE)) root.style.setProperty(`--mobile-${name}`, `${event[side]}px`)
    }
    // The links between the two places stay until the app says that its own tab bar is on screen.
    if (event.type === "chrome") root.toggleAttribute("data-native-tabs", event.status === "confirmed")
  },
})
