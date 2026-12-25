/**
 * One open note. Its text can be in three places, and this file decides between them:
 * the field on the page, the draft in the app, and the copy on the server.
 *
 * Rules: the draft is written before anything is sent. Only `save()` sends, and only a person calls it.
 * Each save has an id of its own. The draft keeps that id, so the same save has the same id after a restart.
 * The draft also keeps the version of the server that its text began with. A save names that version, so a text of
 * another person is never replaced without a question, also when the draft waited for a week.
 */
import { ShellRequestError } from "/lib/shell/client.js"

// The first line of a draft: the version, and the id or as many dashes. So a save does not make a draft longer.
const NO_ID = "-".repeat(32)
const pack = (base, saveId, text) => `${base ?? 0} ${saveId ?? NO_ID}\n${text}`
export function unpack(packed) {
  const [head, base, id] = packed.match(/^(\d+) ([a-f0-9]{32}|-{32})\n/) ?? [""] // Without it, nobody knows the version.
  return { base: Number(base) || null, saveId: id === NO_ID ? null : id ?? null, text: packed.slice(head.length) }
}
/** The server already has this draft: the app ended after the save and before the draft was cleared. */
export const isSaved = (draft, note) => draft.text === note.text

const newId = () =>
  Array.from(crypto.getRandomValues(new Uint8Array(16)), (byte) => byte.toString(16).padStart(2, "0")).join("")

export function openNote({ client, server, id, field, onChange }) {
  /**
   * keep: where the text is, a `DraftStatus` of the client, or "unread" when the app could not read its copy.
   * send: none, sending, saved, offline or large (nothing was sent), unknown (no answer), changed (the server has
   * another text, and the next save replaces it), unloaded (that other text did not load).
   */
  const state = { isReady: false, isMissing: false, keep: "idle", detail: {}, send: "none" }
  let note = null // The newest copy of the server that this page knows: { version, text, savedBy }.
  let base = null // The version that the text in the field began with. Null when nobody knows.
  let saveId = null // The save that the person asked for, while the field still has exactly its text.
  let unanswered = null // The id of the last save that got no answer.
  let abort = null
  let edits = 0

  const set = (change) => { Object.assign(state, change); onChange(state) }
  const draft = client.draft(id, { coversPage: true, onStatus: (keep, detail) => set({ keep, detail }) })
  const show = (text) => { if (field.value !== text) field.value = text }

  /** Shows the draft, or the copy of the server when there is no draft with another text. */
  async function choose(kept, keep) {
    if (kept && !(note && isSaved(kept, note))) {
      const isChanged = note !== null && kept.base !== note.version
      show(kept.text)
      base = kept.base
      saveId = unanswered = isChanged ? null : kept.saveId
      return set({ isReady: true, isMissing: false, keep, send: isChanged ? "changed" : saveId ? "unknown" : "none" })
    }
    show(note.text)
    base = note.version
    saveId = unanswered = null
    set({ isReady: true, isMissing: false, keep: kept ? "idle" : keep, send: "none" })
    if (kept) await draft.clear()
  }

  /** Reads both copies. Also called when Back shows this page again, because a newer page may have written. */
  async function load() {
    const before = edits
    const [stored, copy] = await Promise.allSettled([draft.load(), server.read(id)])
    const isNew = copy.status === "fulfilled" && !(note?.version > copy.value.version) // Never back to an older one.
    if (isNew) note = copy.value
    const kept = stored.value ? unpack(stored.value.text) : null
    // What the person sees stays when it is newer, on its way, or nowhere else: a browser, or a text over the limit.
    const isBusy = edits !== before || state.send === "sending" || draft.status !== "idle"
    if (state.isReady && (isBusy || stored.reason || (!kept && !isNew))) return set({})
    if (!note && !kept) return set({ isMissing: true })
    const isWeb = ["no-shell", "unsupported"].includes(stored.reason?.code)
    await choose(kept, stored.value?.stored ?? (stored.reason && !isWeb ? "unread" : "idle"))
  }

  function edit() {
    edits += 1
    saveId = null
    draft.update(pack(base, null, field.value))
    if (!["sending", "changed"].includes(state.send)) set({ send: "none" })
  }

  async function save() {
    if (state.send === "sending" || state.keep === "conflict") return
    const text = field.value
    if (state.send === "changed") base = note.version // The person saw the warning, and wants to replace that text.
    abort = new AbortController()
    set({ send: "sending" })

    // An earlier save got no answer and the text is another one now. Look what the server has. This sends nothing.
    if (!note || (unanswered && !saveId)) {
      const newest = await server.read(id, abort.signal).catch(() => null)
      if (!newest) return set({ send: abort.signal.aborted ? "none" : "offline" })
      note = newest
      if (unanswered && newest.savedBy === unanswered) base = newest.version // It arrived.
      else if (base !== newest.version) return warn(newest)
      if (!saveId) unanswered = null
    }

    const mine = saveId ?? newId()
    if (field.value === text) {
      saveId = mine
      draft.update(pack(base, mine, text))
      // The id must be kept before the server can know it. After a conflict the person has to choose first.
      if ((await draft.flush()) === "conflict") return set({ send: "none" })
    }
    /** Nothing was sent. Forget the id, except when an earlier try with it may have arrived. */
    const giveUp = (send) => { if (unanswered !== mine) edit(); set({ send }) }
    try {
      const answer = await server.save({ id: mine, note: id, base, text }, abort.signal)
      if (answer.outcome === "not-sent") return giveUp("offline")
      // An answer to an earlier try can be older than what the server has now.
      if (answer.outcome === "changed" || answer.version < note.version) {
        return warn({ version: Math.max(answer.version, note.version), text: null })
      }
      if (answer.outcome !== "saved") throw new ShellRequestError("failed", "The server gave an unknown answer.")
      note = { version: answer.version, text, savedBy: mine }
      base = note.version
      unanswered = null
      const isWhole = field.value === text
      if (isWhole) { saveId = null; await draft.clear() } else draft.update(pack(base, null, field.value))
      set({ send: isWhole ? "saved" : "none" })
    } catch (error) {
      if (error.code === "too-large") return giveUp("large")
      if (!(error instanceof ShellRequestError)) queueMicrotask(() => { throw error })
      unanswered = mine // It may have arrived. The same id makes a second try safe.
      set({ send: "unknown" })
    }
  }

  /** The server has a text that this one does not come from. The draft stays, and the next save is a new one. */
  function warn(newest) {
    note = newest
    saveId = unanswered = null
    set({ send: "changed" })
  }

  return {
    load, edit, save,
    cancel: () => abort?.abort(),
    /** After "conflict": which of the two drafts stays. */
    keepMine: () => draft.overwrite(pack(base, saveId, field.value)),
    /** After "conflict" or "changed": the other draft, or the text of the server as it is now. */
    async useOther() {
      set({ isReady: false }) // Nobody can type into the text that is about to go.
      try {
        const newest = await server.read(id)
        const stored = state.keep === "conflict" ? await draft.load() : null
        note = newest
        await choose(stored && unpack(stored.text), stored?.stored ?? "idle")
        if (!stored) await draft.clear()
      } catch { set({ isReady: true, send: "unloaded" }) }
    },
    /** Something here is not on the server. */
    get isUnsaved() { return state.isReady && field.value !== note?.text },
  }
}
