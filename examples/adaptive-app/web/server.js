// What the page asks the server. Reading goes over the web. Saving goes through the app when there is one.
import { ShellRequestError } from "/lib/shell/client.js"
import { client } from "./shell.js"

async function read(path, signal = AbortSignal.timeout(10_000)) {
  const answer = await fetch(path, { signal, cache: "no-store" })
  if (!answer.ok) throw new Error(`The server answered ${answer.status}.`)
  return answer.json()
}

export const server = {
  list: () => read("/api/notes"),
  read: (id, signal) => read(`/api/notes/${id}`, signal),

  /** Resolves with { outcome: "saved" | "changed" | "not-sent", version }. Rejects when nobody knows. */
  async save(save, signal) {
    await client.ready
    if (client.info?.methods.includes("note.save")) {
      return client.request("note.save", save, { signal, timeoutMs: 20_000 })
    }
    try {
      const answer = await fetch(`/api/notes/${save.note}`, { method: "POST", signal, body: JSON.stringify(save) })
      if (answer.ok) return await answer.json()
    } catch {}
    throw new ShellRequestError("failed", "The server did not confirm the note.")
  },
}
