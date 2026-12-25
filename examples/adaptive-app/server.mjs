// The pages and the notes on 127.0.0.1:5184, with everything in memory. The Swift tests have the same routes.
import { createServer } from "node:http"
import { readFile } from "node:fs/promises"
import { fileURLToPath } from "node:url"

const local = (path) => fileURLToPath(new URL(path, import.meta.url))
const design = (name) => fileURLToPath(import.meta.resolve(`@phil8-li/open-design-system/css/${name}`))
const shell = { "client.js": "@phil8-li/open-ios-web-shell/client", "index.js": "@phil8-li/open-ios-web-shell" }
const TYPES = { html: "text/html; charset=utf-8", css: "text/css", js: "text/javascript" }
const MAX_BODY = 1_200_000

/** The file for a path, or null. Every name comes from a list or matches a strict pattern. */
function fileFor(path) {
  if (path === "/notes" || /^\/notes\/[a-z0-9-]+$/.test(path)) return local("web/notes.html")
  if (path === "/settings") return local("web/settings.html")
  const [, folder, name] = path.match(/^\/(app|lib\/shell|lib\/design)\/([a-z-]+\.(?:js|css))$/) ?? []
  if (folder === "app") return local(`web/${name}`)
  if (folder === "lib/design") return design(name)
  if (folder === "lib/shell" && Object.hasOwn(shell, name)) return fileURLToPath(import.meta.resolve(shell[name]))
  return null
}

/**
 * The saved notes. A save names an id and the version that its text began with. The same save again changes nothing:
 * it is "saved" while the note still has its text, and "changed" when another save replaced that text since then.
 */
export function createStore(seed) {
  const notes = new Map(seed.map((note) => [note.id, { ...note, version: 1, savedBy: null }]))
  return {
    list: () => [...notes.values()],
    read: (id) => notes.get(id) ?? null,
    save(id, { id: saveId, base, text }) {
      const note = notes.get(id)
      if (!note) return null
      if (note.savedBy !== saveId) {
        if (base !== note.version) return { outcome: "changed", version: note.version }
        Object.assign(note, { text, version: note.version + 1, savedBy: saveId })
      }
      return { outcome: "saved", version: note.version }
    },
  }
}

async function body(request) {
  const parts = []
  let size = 0
  for await (const part of request) {
    size += part.length
    if (size > MAX_BODY) return null
    parts.push(part)
  }
  try {
    const save = JSON.parse(Buffer.concat(parts).toString("utf8"))
    const isValid = typeof save?.id === "string" && /^[a-f0-9]{32}$/.test(save.id)
      && Number.isSafeInteger(save.base) && typeof save.text === "string"
    return isValid ? save : null
  } catch { return null }
}

export async function createApp() {
  const store = createStore(JSON.parse(await readFile(local("web/notes.json"), "utf8")))
  return createServer(async (request, response) => {
    const send = (status, type, content) => {
      response.writeHead(status, { "content-type": type, "cache-control": "no-store", "x-content-type-options": "nosniff" })
      response.end(content)
    }
    const json = (value) => (value ? send(200, "application/json", JSON.stringify(value)) : send(404, "text/plain", "Not found"))
    try {
      const path = new URL(request.url, "http://127.0.0.1").pathname
      const id = path.match(/^\/api\/notes\/([a-z0-9-]+)$/)?.[1]
      if (request.method === "POST" && id) {
        // A page of another web site can send this too. Its browser then names that site here.
        const { origin, host } = request.headers
        if (origin !== undefined && origin !== `http://${host}`) return send(403, "text/plain", "Forbidden")
        const save = await body(request)
        return save ? json(store.save(id, save)) : send(400, "text/plain", "Not a note")
      }
      if (request.method !== "GET") return send(405, "text/plain", "Not allowed")
      if (path === "/") return response.writeHead(302, { location: "/notes" }).end()
      if (path === "/api/notes") return json(store.list())
      if (id) return json(store.read(id))
      const file = fileFor(path)
      if (!file) return send(404, "text/plain", "Not found")
      send(200, TYPES[file.slice(file.lastIndexOf(".") + 1)], await readFile(file))
    } catch {
      if (!response.headersSent) send(500, "text/plain", "Failed")
    }
  })
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const app = await createApp()
  app.listen(5184, "127.0.0.1", () => console.log("Open http://127.0.0.1:5184/"))
}
