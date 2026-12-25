import { client } from "./shell.js"
import { server } from "./server.js"
import { isSaved, openNote, unpack } from "./note.js"

const $ = (id) => document.getElementById(id)
const field = $("text")
const openId = location.pathname.match(/^\/notes\/([a-z0-9-]+)$/)?.[1] ?? null

// Where the text is. "Save" always means the server, "keep a copy" always means this device.
const KEEP = {
  idle: "Saved",
  waiting: "Not saved yet. Keeping a copy…",
  saving: "Not saved yet. Keeping a copy…",
  disk: "Not saved yet. A copy is kept on this device",
  memory: "Not saved yet. A copy is kept until the app closes",
  unsaved: "Not saved yet. No copy is kept, so closing this page loses the text",
  conflict: "Not saved yet",
  unread: "The copy on this device could not be read",
  failed: "Not saved yet. The copy could not be kept. The app tries again",
}
const SEND = {
  offline: "No connection. Nothing was sent. Save the note again when you are online",
  unknown: "The server did not confirm the note. Save it again to be sure. It is stored only once",
  changed: "This note changed on the server. Save your text to replace that one, or use the other copy",
  large: "The note is too long. Nothing was sent. Make it shorter, then save it again",
  unloaded: "The other copy did not load. Check your connection, then try again",
}
const tooLong = ({ size, max }) =>
  `Not saved yet. The text is ${Math.ceil((size - max) / 1000)} KB too long to keep a copy`

function row(entry) {
  const item = document.createElement("li")
  const link = document.createElement("a")
  link.dataset.row = ""
  link.href = `/notes/${entry.id}`
  if (entry.id === openId) link.ariaCurrent = "page"
  const title = document.createElement("span")
  title.className = "type-body-strong"
  title.dir = "auto"
  title.textContent = entry.title
  const badge = document.createElement("span")
  badge.className = "badge type-caption"
  badge.textContent = "Not saved"
  badge.hidden = true
  link.append(title, badge)
  item.append(link)
  return { item, badge }
}

const badges = new Map()

async function showList() {
  try {
    const entries = await server.list()
    // Rows that are there stay, so a second call does not take the focus away.
    for (const entry of entries.filter(({ id }) => !badges.has(id))) {
      const { item, badge } = row(entry)
      $("list").append(item)
      badges.set(entry.id, badge)
      if (entry.id === openId) document.title = $("note-title").textContent = entry.title
    }
    $("list-problem").textContent = ""
    markOpenNote()
    for (const entry of entries.filter(({ id }) => id !== openId)) {
      const stored = await client.draft(entry.id).load().catch(() => null)
      badges.get(entry.id).hidden = !stored || isSaved(unpack(stored.text), entry)
    }
  } catch {
    $("list-problem").textContent = "The list did not load. Check your connection, then open this page again"
  }
}

function markOpenNote() {
  const badge = badges.get(openId)
  if (badge) badge.hidden = !note?.isUnsaved
}

function render(state) {
  const isSending = state.send === "sending"
  const isConflict = state.keep === "conflict"
  const isUnsaved = note?.isUnsaved ?? false
  // Until the client has tried, a browser would promise a copy that never comes.
  const keep = !["idle", "waiting"].includes(state.keep) ? state.keep : client.mode === "web" ? "unsaved" : "waiting"
  field.readOnly = !state.isReady
  $("kept").textContent = state.isMissing ? "The note did not load. Check your connection, then open it again"
    : !state.isReady ? "Opening the note…"
    : isSending ? "Saving the note…"
    : state.keep === "refused" ? tooLong(state.detail)
    : isUnsaved || ["unread", "conflict"].includes(state.keep) ? KEEP[keep]
    : KEEP.idle
  const isUnloaded = state.send === "unloaded"
  const problem = isConflict && !isUnloaded ? "This device has another copy of this note" : SEND[state.send] ?? ""
  $("problem").hidden = !problem
  if ($("problem-text").textContent !== problem) $("problem-text").textContent = problem
  $("mine").hidden = !isConflict
  $("other").hidden = !(isConflict || isUnloaded || state.send === "changed")
  $("cancel").hidden = !isSending
  // Not `disabled`: a keyboard would lose its place while the note is on its way.
  $("save").ariaDisabled = !state.isReady || isSending || isConflict || !isUnsaved
  markOpenNote()
}

let note = null
if (openId) {
  note = openNote({ client, server, id: openId, field, onChange: render })
  field.addEventListener("input", note.edit)
  $("save").onclick = () => { if ($("save").ariaDisabled !== "true") note.save() }
  $("cancel").onclick = note.cancel
  // These buttons go away, so the keyboard goes on in the text.
  $("mine").onclick = () => { field.focus(); note.keepMine() }
  $("other").onclick = () => { field.focus(); note.useOther() }
  keepPlace(field)
}
showList()
note?.load()
// Back can show this page from memory, after a newer page changed the same note.
addEventListener("pageshow", (event) => { if (event.persisted) { showList(); note?.load() } })

/** The lines break in other places after a change of the width or the text size. Stay at the same part of the text. */
function keepPlace(area) {
  const measure = () => `${area.clientWidth} ${getComputedStyle(area).fontSize}`
  let part = 0
  let shape = measure() // A person can scroll before the observer says something.
  const stay = () => { shape = measure(); area.scrollTop = part * area.scrollHeight }
  // New line breaks move the text too. That is not the person who scrolls.
  const follow = () => { if (measure() === shape) part = area.scrollTop / area.scrollHeight; else stay() }
  area.addEventListener("scroll", follow)
  area.addEventListener("input", follow)
  new ResizeObserver(stay).observe(area)
}
