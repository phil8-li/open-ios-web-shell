// A text field without a browser, for the tests of web/place.js. It breaks lines, keeps the scroll position in its
// limits and sends its events in the order of a real frame: first the scroll, then the new size.
globalThis.getComputedStyle ??= (area) => ({ fontSize: `${area.font}px` })

export class Area extends EventTarget {
  #top = 0
  #moved = false
  #seen = "" // What the observer saw last. Empty until its first call, which comes after the first frame.
  #observer = () => {}
  time = 1_000
  /** For the second argument of `keepPlace`. */
  options

  constructor({ length = 9_000, width = 390, height = 400, font = 16, bar = 0 } = {}) {
    super()
    Object.assign(this, { length, width, height, font, bar })
    const area = this
    this.options = {
      now: () => area.time,
      Observer: class { constructor(call) { area.#observer = call } observe() {} },
    }
  }

  get clientHeight() { return this.height }
  get offsetWidth() { return this.width }
  /** `bar` is the width of a scroll bar that takes room from the text, as on a Mac with a mouse. */
  get clientWidth() { return this.width - (this.bar && this.#lines(this.width) > this.height ? this.bar : 0) }
  get scrollHeight() { return this.height && Math.max(this.height, this.#lines(this.clientWidth)) }
  #lines(width) { return Math.ceil((this.length * this.font * 0.5) / width) * this.font * 1.5 }

  get scrollTop() {
    const end = this.scrollHeight - this.height
    if (this.#top > end) { this.#top = end; this.#moved = true }
    return this.#top
  }
  set scrollTop(top) {
    const before = this.scrollTop
    this.#top = Math.max(0, Math.min(Math.round(top), this.scrollHeight - this.height))
    if (this.#top !== before) this.#moved = true
  }
  /** Which part of the text is at the top. */
  get place() { return this.scrollTop / this.scrollHeight }

  frame(ms = 16) {
    this.time += ms
    if (this.#moved) { this.#moved = false; this.dispatchEvent(new Event("scroll")) }
    void this.scrollTop // The layout.
    const box = `${this.clientWidth} ${this.height}`
    if (box !== this.#seen) { this.#seen = box; this.#observer() }
  }
  /** Long enough for every event, and for `keepPlace` to forget the last touch. */
  rest() { for (let frame = 0; frame < 20; frame++) this.frame() }
  act(name) { this.dispatchEvent(new Event(name)) }
}
