// The place in a long text. It has no connection to the app, so a test can run it alone.

/** After a touch, a key or a wheel the text belongs to the person for this long. A scroll that goes on makes it longer. */
const HOLD_MS = 200
/** With new lines WebKit can put the text one pixel lower. That is not the person. */
const ROUNDING_PX = 2
const ACTS = ["wheel", "touchstart", "touchmove", "touchend", "pointerdown", "keydown", "input"]

/**
 * The lines break in other places after a change of the width or the text size. Stay at the same part of the text.
 *
 * A person goes first. Nothing moves the text while someone scrolls or types, and a new height alone moves nothing
 * either: the keyboard changes it, and WebKit then shows the line with the cursor.
 */
export function keepPlace(area, { now = () => performance.now(), Observer = ResizeObserver } = {}) {
  // The outer width: a scroll bar that comes with a keyboard is no reason to move the text.
  const measure = () => `${area.offsetWidth} ${getComputedStyle(area).fontSize}`
  let shape = measure()
  let top = area.scrollTop // Where the text was when this function last looked.
  let part = 0
  let heldUntil = 0

  const look = (event) => {
    if (!area.scrollHeight) return // Not on screen. A part of nothing is not a number.
    const isHeld = now() < heldUntil
    const isNew = measure() !== shape
    const place = area.scrollTop
    // Lines that got longer make the text shorter, and WebKit then moves it up to the new end. It never moves it down
    // by more than it rounds.
    if (isNew && !isHeld && place <= top + ROUNDING_PX) area.scrollTop = part * area.scrollHeight
    // The place that this function set itself says nothing new. To read it again would add up what the rounding lost.
    else if (isNew || place !== top || event?.type === "input") part = place / area.scrollHeight
    // A finger can be gone while the text still rolls.
    if (isHeld && event?.type === "scroll") heldUntil = now() + HOLD_MS
    shape = measure()
    top = area.scrollTop
  }
  for (const name of ACTS) area.addEventListener(name, () => { heldUntil = now() + HOLD_MS }, { passive: true })
  area.addEventListener("scroll", look)
  area.addEventListener("input", look)
  new Observer(() => look()).observe(area)
}
