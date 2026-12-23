import {
  createNavigationEventReader,
  createTabGuard,
  readIOSBridge,
  type BridgeEvent,
  type BridgeProtocolVersion,
  type IOSBridge,
} from "./index.ts"

/** "connecting": no answer yet. "web": work as a plain web page. A late answer from the app still changes "web" to "native". */
export type ShellMode = "connecting" | "native" | "web"

export type ShellErrorCode =
  // From the app.
  | "stale-document" | "not-connected" | "unsupported" | "invalid" | "too-large" | "busy" | "inactive"
  | "cancelled" | "timeout" | "failed" | "closed"
  // From this library. "no-shell": no app, or an app without requests. "left-page": the user left the page before the answer came.
  | "no-shell" | "left-page"

/** What the app told this document when it connected. */
export type ShellInfo = {
  readonly methods: readonly string[]
  readonly lifecycle: "active" | "inactive" | "background"
  readonly visible: boolean
  readonly limits: { readonly messageBytes: number; readonly draftBytes: number; readonly concurrentRequests: number }
}

/** The app refused a message that has no reply of its own. `ref` is the `seq` of that message. */
export type RejectedMessage = { readonly of: string; readonly reason: string; readonly ref?: number }

export type ShellClientOptions<T extends string = string> = {
  /** Tabs that `onNavigate` accepts. Needed for a shared web view. */
  tabs?: readonly T[]
  /** Show the tab, then resolve. The client then answers the app, so the answer cannot be forgotten or sent early. */
  onNavigate?: (tab: T) => void | Promise<void>
  onEvent?: (event: BridgeEvent<T>) => void
  onMode?: (mode: ShellMode) => void
  onRejected?: (message: RejectedMessage) => void
  /** How long the page waits before it works without the app. Default 1500. */
  timeoutMs?: number
  /** Default 30000. */
  requestTimeoutMs?: number
  /** For tests. Default: `() => globalThis.__webShellBridge` and `globalThis`. */
  bridge?: () => unknown
  target?: Pick<EventTarget, "addEventListener" | "removeEventListener">
}

export type RequestOptions = { signal?: AbortSignal; timeoutMs?: number }

export type ShellClient = {
  /** Resolves once, with the first answer or after `timeoutMs`. It never rejects. */
  readonly ready: Promise<Exclude<ShellMode, "connecting">>
  readonly mode: ShellMode
  readonly info: ShellInfo | null
  /** Calls a method of the app. Rejects with `ShellRequestError`. The library never repeats a request on its own. */
  request<R = unknown>(method: string, params?: Record<string, unknown>, options?: RequestOptions): Promise<R>
  draft(key?: string, options?: DraftOptions): DraftEditor
  dispose(): void
}

export type StoredDraft = { readonly text: string; readonly revision: number; readonly savedAt: string }

/**
 * "memory": the app holds this exact text, and it survives the end of the page. "disk": it also survives the end of the app.
 * "unsaved": no app, or an app without drafts. "conflict" and "refused": the stored text did not change; see `detail`.
 */
export type DraftStatus = "idle" | "waiting" | "saving" | "memory" | "disk" | "unsaved" | "conflict" | "refused" | "failed"

export type DraftOptions = {
  /** The tab that owns the draft in a shared web view. Default: the tab on screen. */
  tab?: string
  /** Set this only if the user can type nowhere else on this page. The app may then release the page to free memory. */
  coversPage?: boolean
  /** Wait after the last change. Default 250. The client saves at once when the page is hidden or left. */
  delayMs?: number
  onStatus?: (status: DraftStatus, detail: DraftDetail) => void
}

export type DraftDetail = {
  readonly revision: number
  /** After "conflict": the stored draft, or null if it was removed. */
  readonly current?: StoredDraft | null
  /** After "refused": which limit, and how far over it. Sizes are UTF-8 bytes. */
  readonly limit?: "entry-bytes" | "total-bytes" | "entries"
  readonly size?: number
  readonly max?: number
  readonly error?: ShellErrorCode
}

export type DraftEditor = {
  readonly key: string
  readonly status: DraftStatus
  /** The stored draft, or null. Show it and let the user decide. Never send it by itself. */
  load(): Promise<StoredDraft | null>
  /** Remembers the newest text and saves it after `delayMs`. One save is in flight at a time. */
  update(text: string): void
  /** Saves now. Resolves with the final status of the newest text. It never rejects. */
  flush(): Promise<DraftStatus>
  /** After "conflict": replace the stored draft with this text. */
  overwrite(text: string): Promise<DraftStatus>
  /** Call this after the text was really sent. A late save cannot bring the draft back. */
  clear(): Promise<void>
}

export type TextMetrics = {
  /** What the draft limit counts. */
  readonly utf8Bytes: number
  /** `string.length` in JavaScript. */
  readonly utf16Units: number
  readonly codePoints: number
  /** What a reader calls a character. */
  readonly graphemes: number
}

export class ShellRequestError extends Error {
  readonly code: ShellErrorCode
  constructor(code: ShellErrorCode, message: string) {
    super(message); this.name = "ShellRequestError"; this.code = code
  }
}

type Bridge = IOSBridge<BridgeProtocolVersion> & { request?: (m: Record<string, unknown>) => Promise<unknown> }
type Target = Pick<EventTarget, "addEventListener" | "removeEventListener"> & { visibilityState?: string }
type Timer = ReturnType<typeof setTimeout> | undefined
type EdOpt = [boolean, number, DraftOptions["onStatus"]]
type EdTuple = [DraftEditor, EdOpt, (re?: boolean) => void, () => void]

const MSG: Record<ShellErrorCode, string> = {
  "stale-document": "", "not-connected": "", busy: "", inactive: "", cancelled: "", timeout: "", "left-page": "", failed: "",
  closed: "Closed; recreate.", "no-shell": "No bridge; use web.",
  "too-large": "Too large; trim.", invalid: "Invalid; fix.", unsupported: "Drafts off; enable.",
}
let seq = 0, enc: TextEncoder | undefined, seg: Intl.Segmenter | undefined

const isObj = (v: unknown): v is Record<string, unknown> => Boolean(v) && typeof v === "object" && !Array.isArray(v)
const isStr = (v: unknown): v is string => typeof v === "string"
const isInt = (v: unknown): v is number => Number.isSafeInteger(v) && (v as number) >= 0
const isCode = (v: unknown): v is ShellErrorCode => isStr(v) && Object.hasOwn(MSG, v)
const ms = (v: unknown, d: number) => Number.isFinite(v) && (v as number) >= 0 ? (v as number) : d
const err = (c: ShellErrorCode, m?: string) => new ShellRequestError(c, m || MSG[c] || `${c}; retry.`)
const report = (e: unknown) => queueMicrotask(() => { throw e })
const call = <A extends unknown[]>(fn: ((...a: A) => void) | undefined, ...a: A) => { if (fn) try { fn(...a) } catch (e) { report(e) } }
const utf8Len = (s: string) => (enc ??= new TextEncoder()).encode(s).byteLength
const parseDraft = (v: unknown): StoredDraft | null =>
  isObj(v) && isStr(v.text) && isInt(v.revision) && isStr(v.savedAt) ? { text: v.text, revision: v.revision, savedAt: v.savedAt } : null

function measure(v: unknown, max: number, d = 0, n = 0): number {
  if (d > 32) return -2
  if (v == null) return n
  if (isStr(v)) return v.length > max - n || (n += utf8Len(v)) > max ? -1 : n
  if (typeof v === "boolean" || Number.isFinite(v)) return (n += 8) > max ? -1 : n
  if (typeof v !== "object") return -2
  for (const [k, val] of Array.isArray(v) ? v.entries() : Object.entries(v as Record<string, unknown>)) {
    if (val !== undefined && ((isStr(k) && (n = measure(k, max, d + 1, n)) < 0) || (n = measure(val, max, d + 1, n)) < 0)) return n
  }
  return n
}

export function textMetrics(text: string): TextMetrics {
  if (!seg) {
    if (!globalThis.Intl?.Segmenter) throw new Error("No Intl.Segmenter")
    seg = new Intl.Segmenter(undefined, { granularity: "grapheme" })
  }
  let codePoints = 0, graphemes = 0
  for (const _ of text) codePoints++
  for (const _ of seg.segment(text)) graphemes++
  return { utf8Bytes: utf8Len(text), utf16Units: text.length, codePoints, graphemes }
}

export function createShellClient<T extends string = string>(options?: ShellClientOptions<T>): ShellClient {
  const o = options ?? {}, tm0 = ms(o.timeoutMs, 1500), rtm = ms(o.requestTimeoutMs, 30000)

  let raw: unknown
  try { raw = o.bridge ? o.bridge() : (globalThis as Record<string, unknown>).__webShellBridge } catch {}
  const reqFn = isObj(raw) && typeof raw.request === "function" ? raw.request as NonNullable<Bridge["request"]> : null
  const b = readIOSBridge(raw, { supportedVersions: [1, 2], requiredCapabilities: reqFn ? [] : ["navigation"] }) as Bridge | null
  const req = b && reqFn, ep = b?.epoch ?? ""
  const ver: BridgeProtocolVersion = req || b?.supportedVersions?.includes(2) || b?.version === 2 ? 2 : 1
  const wire = (type: string, extra: Record<string, unknown>, v: BridgeProtocolVersion = 2) => ({ version: v, epoch: ep, type, ...extra })
  const callReq = (m: Record<string, unknown>) => { try { return Promise.resolve(req!.call(b, m)) } catch (e) { return Promise.reject(e) } }

  let mode: ShellMode = b ? (req ? "connecting" : "native") : "web", info: ShellInfo | null = null, dead = false, ng = 0, ct: Timer, reconn: Promise<void> | null = null, resReady: ((m: Exclude<ShellMode, "connecting">) => void) | undefined

  const open = new Set<() => void>(), eds = new Map<string, EdTuple>(), offs: Array<[Target, string, EventListener]> = []
  const doc = (globalThis as { document?: Target }).document, src = (o.target ?? globalThis) as Target, vis = (o.target as Target | undefined) ?? doc
  const hid = () => (vis?.visibilityState ?? doc?.visibilityState) === "hidden"
  const kickAll = (re?: boolean) => { if (!dead) eds.forEach((e) => e[2](re)) }
  const setMode = (next: Exclude<ShellMode, "connecting">) => { const prev = mode; mode = next; resReady?.(next); resReady = undefined; if (prev !== next && !dead) call(o.onMode, next) }
  const drop = () => { clearTimeout(ct); info = null; setMode("web") }

  const hello = (re: boolean) => {
    const task = callReq(wire("request", { id: `c-${++seq}`, method: "shell.hello" })).then((r) => {
      if (dead) return
      clearTimeout(ct)
      const v = isObj(r) && r.ok === true && isObj(r.value) ? r.value : null, l = v && isObj(v.limits) ? v.limits : null
      const lim = l && { messageBytes: l.messageBytes as number, draftBytes: l.draftBytes as number, concurrentRequests: l.concurrentRequests as number }
      if (!lim || v!.version !== 2 || typeof v!.visible !== "boolean" || !Array.isArray(v!.methods) || !v!.methods.every(isStr) ||
        !["active", "inactive", "background"].includes(v!.lifecycle as string) || !Object.values(lim).every(isInt) || !lim.messageBytes) return drop()
      const kick = re || mode === "web"
      info = { methods: [...v!.methods], lifecycle: v!.lifecycle as ShellInfo["lifecycle"], visible: v!.visible, limits: lim }
      setMode("native")
      if (kick) kickAll(true)
    }, () => { if (!dead) drop() })
    if (re) { const p = task.finally(() => { if (reconn === p) reconn = null }); reconn = p }
  }

  if (b) {
    const reader = createNavigationEventReader<T>(ep, o.tabs ? createTabGuard(o.tabs) : (t: unknown): t is T => isStr(t) && t.length > 0, { structured: true, version: [1, 2], capabilities: b.capabilities })
    const on = (el: Target | null | undefined, type: string, fn: EventListener) => { if (el?.addEventListener) { el.addEventListener(type, fn); offs.push([el, type, fn]) } }
    on(src, "webshell:message", (ev) => {
      if (dead) return
      const d = (ev as CustomEvent).detail
      if (isObj(d) && d.type === "rejected") {
        if (d.version === 2 && d.epoch === ep && [d.of, d.reason].every((s) => isStr(s) && s && s.length <= 64) && (d.ref === undefined || isInt(d.ref))) {
          call(o.onRejected, { of: d.of as string, reason: d.reason as string, ...(d.ref !== undefined && { ref: d.ref }) })
        }
        return
      }
      const event = reader(d)
      if (!event) return
      if (event.type !== "navigate") return call(o.onEvent, event)
      const gen = ++ng
      if (!o.onNavigate) return
      try { Promise.resolve(o.onNavigate(event.tab)).then(() => { if (!dead && gen === ng) try { b.postMessage(wire("navigated", { tab: event.tab, ...(event.seq != null && { seq: event.seq }) }, ver)) } catch {} }, report) }
      catch (e) { report(e) }
    })
    on(src, "pagehide", () => kickAll())
    on(src, "pageshow", (ev) => { if (!dead && (ev as PageTransitionEvent).persisted === true && req) hello(true) })
    on(vis, "visibilitychange", () => { if (hid()) kickAll() })
    if (!req) try { b.postMessage(wire("handshake", { supportedVersions: [1, 2] }, ver)) } catch { mode = "web" }
  }

  const ready: Promise<Exclude<ShellMode, "connecting">> = mode === "connecting" ? new Promise((r) => { resReady = r }) : Promise.resolve(mode)
  if (req) { ct = setTimeout(() => { if (!dead && mode === "connecting") setMode("web") }, tm0); hello(false) }

  const wait = async () => { if (!dead && mode === "connecting") await ready; if (!dead && reconn) await reconn }
  const blk = (): ShellErrorCode | null => dead ? "closed" : !req || mode !== "native" || !info ? "no-shell" : !info.limits.draftBytes ? "unsupported" : null

  const request = <R = unknown>(method: string, params?: Record<string, unknown>, ro?: RequestOptions): Promise<R> => {
    const sig = ro?.signal
    if (dead || sig?.aborted || !req) return Promise.reject(err(dead ? "closed" : sig?.aborted ? "cancelled" : "no-shell"))
    const id = `c-${++seq}`
    return new Promise<R>((resolve, reject) => {
      let done = false, sent = false
      const off = () => { done = true; clearTimeout(tm); sig?.removeEventListener("abort", abort); open.delete(close) }
      const end = (c: ShellErrorCode, cancel = false, m = "") => {
        if (done) return
        off()
        if (cancel && sent) callReq(wire("cancel", { id })).catch(() => {})
        reject(err(c, m))
      }
      const abort = () => end("cancelled", true), close = () => end("closed", true)
      open.add(close); sig?.addEventListener("abort", abort, { once: true })
      const tm = setTimeout(() => end("timeout", true), ms(ro?.timeoutMs, rtm))

      const go = () => {
        if (done) return
        if (dead || mode !== "native" || !info) return end(dead ? "closed" : "no-shell")
        const msg = wire("request", params ? { id, method, params } : { id, method }), sz = measure(msg, info.limits.messageBytes)
        if (sz < 0) return end(sz === -1 ? "too-large" : "invalid")
        sent = true
        callReq(msg).then((r) => {
          if (done) return
          if (isObj(r) && r.ok === true) { off(); return resolve(r.value as R) }
          const e = isObj(r) && r.ok === false && isObj(r.error) ? r.error : null, c = e && isCode(e.code) ? e.code : "failed"
          end(c === "cancelled" ? "left-page" : c, false, c === "cancelled" || !isStr(e?.message) ? "" : e.message)
        }, () => end("closed"))
      }
      mode === "connecting" || reconn ? wait().then(go, go) : go()
    })
  }

  const draft = (key = "", opts?: DraftOptions): DraftEditor => {
    const tab = opts?.tab, cov = opts?.coversPage ?? false, delay = ms(opts?.delayMs, 250), cb = opts?.onStatus, opt: EdOpt = [cov, delay, cb]
    const id = `${tab == null ? "" : `t:${tab}`}\0${key}`, prev = eds.get(id)
    if (prev) {
      if (opts && Object.keys(opts).length > (+("tab" in opts)) && prev[1].some((v, i) => v !== opt[i])) throw new TypeError("Draft options")
      return prev[0]
    }

    let st: DraftStatus = "idle", text: string | null = null, ver = 0, saved = 0, base = 0
    let cf = false, cl = false, rt = false, fl: Promise<void> | null = null
    const ts: Timer[] = [], sent = new Set<string>(), ws: Array<(s: DraftStatus) => void> = []

    const stop = () => { ts.forEach(clearTimeout); ts.length = 0 }
    const set = (next: DraftStatus, extra?: Omit<DraftDetail, "revision">) => { if (st !== next && !dead) call(cb, (st = next), { revision: base, ...extra }); else st = next }
    const un = (e?: ShellErrorCode) => set("unsaved", e && { error: e })
    const settle = () => ws.splice(0).forEach((r) => r(st))
    const active = () => !dead && !cf && !cl && text !== null
    const op = (m: string, extra?: Record<string, unknown>) => request(`draft.${m}`, { key, ...(tab != null && { tab }), ...extra })

    const run = async () => {
      while (active()) {
        stop()
        if (mode === "connecting" || reconn) await wait()
        if (!active()) return
        const bl = blk()
        if (bl) return un(bl === "unsupported" ? undefined : bl)

        const sVer = ver, sText = text!, sBase = base
        if (sent.size >= 16) sent.delete(sent.values().next().value!)
        sent.add(sText); set("saving")

        let r: unknown, c: ShellErrorCode = "failed"
        try { r = await op("save", { text: sText, base: sBase, ...(cov && { clean: true }) }) }
        catch (e) { c = e instanceof ShellRequestError ? e.code : "failed" }
        if (dead) return un("closed")
        const d = isObj(r) ? r : null, k = d?.status
        if (d && isInt(d.revision) && (k === "saved" || k === "conflict" || k === "refused")) base = d.revision
        if (cl) return
        if (k === "saved") {
          sent.clear(); rt = false
          if (ver !== sVer) continue
          saved = sVer
          const e = isCode(d!.storageError) ? d!.storageError : undefined
          return set(d!.stored === "disk" && !e ? "disk" : "memory", e && { error: e })
        }
        if (k === "conflict") {
          const cur = d!.current === null ? null : parseDraft(d!.current), own = cur && sent.has(cur.text) && base !== sBase
          sent.clear()
          if (own) continue
          cf = true; return set("conflict", { current: cur })
        }
        if (k === "refused") {
          if (ver !== sVer) continue
          const { limit: lm, size, max } = d!, x: { limit?: DraftDetail["limit"]; size?: number; max?: number } = {}
          if (lm === "entry-bytes" || lm === "total-bytes" || lm === "entries") x.limit = lm
          if (isInt(size)) x.size = size
          if (isInt(max)) x.max = max
          return set("refused", x)
        }
        if (/no-shell|left-page|closed|stale/.test(c)) return un(c)
        if (ver !== sVer) continue
        set("failed", { error: c })
        if (!rt) { rt = true; ts[2] = setTimeout(save, 2000) }
        return
      }
    }

    const save = () => {
      stop()
      if (fl) return
      if (!active()) return settle()
      fl = run().finally(() => { fl = null; active() && ver !== saved && !ts[0] && !ts[2] && st === "waiting" ? save() : settle() })
    }

    const ed: DraftEditor = {
      key,
      get status() { return st },
      async load() {
        await wait()
        const bl = blk()
        if (bl) throw err(bl)
        const r = await op("load")
        if (!isObj(r)) throw err("failed")
        base = isInt(r.revision) ? r.revision : 0; cf = false; sent.clear()
        if (st === "conflict") { stop(); text = null; saved = ver; set("idle") }
        return r.found === true ? parseDraft(r) : null
      },
      update(next) {
        text = next; ver++
        if (cf) return
        rt = false; clearTimeout(ts[2]); ts[2] = undefined
        if (dead) return un("closed")
        set("waiting")
        if (hid()) return save()
        clearTimeout(ts[0]); ts[0] = setTimeout(save, delay)
        ts[1] ??= setTimeout(save, 1000)
      },
      flush() {
        stop(); rt = false
        if (dead && text !== null && ver !== saved) un("closed")
        return !active() || (!fl && saved === ver && (st === "memory" || st === "disk")) ? Promise.resolve(st) : new Promise<DraftStatus>((r) => { ws.push(r); save() })
      },
      overwrite(next) { cf = false; sent.clear(); text = next; ver++; return ed.flush() },
      async clear() {
        stop(); cf = rt = false; cl = true; text = null
        const cv = ++ver
        if (fl) await fl
        try { await wait(); if (!blk()) { const r = await op("remove", cov && ver === cv ? { clean: true } : undefined); if (isObj(r) && isInt(r.revision)) base = r.revision } }
        catch {} finally { sent.clear(); cl = false }
        ver === cv ? ((saved = cv), set("idle")) : active() && save()
      },
    }

    eds.set(id, [ed, opt, (re) => { if (active() && (re || ver !== saved)) { if (re) rt = false; save() } }, () => { stop(); settle() }])
    return ed
  }

  const dispose = () => {
    if (dead) return
    dead = true; clearTimeout(ct); resReady?.("web")
    offs.splice(0).forEach(([el, t, fn]) => el.removeEventListener(t, fn))
    open.forEach((f) => f())
    eds.forEach((e) => e[3]())
  }

  return { ready, get mode() { return mode }, get info() { return info }, request, draft, dispose }
}
