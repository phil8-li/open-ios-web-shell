// Zero-dependency local server for Example/web on 127.0.0.1, mapping /lib/ to dist/.
// Usage:
//   node Example/serve.mjs
//   node Example/serve.mjs --port 8080
import http from "node:http"
import { existsSync, readFileSync, statSync } from "node:fs"
import { dirname, extname, join, resolve, sep } from "node:path"
import { fileURLToPath } from "node:url"
import { parseArgs } from "node:util"

const HERE = dirname(fileURLToPath(import.meta.url))
const WEB_ROOT = resolve(HERE, "web")
const DIST_ROOT = resolve(HERE, "..", "dist")

const { values } = parseArgs({
  options: {
    port: { type: "string", default: process.env.PORT ?? "8080" },
  },
})

const port = Number.parseInt(values.port, 10)
if (!Number.isInteger(port) || port < 0 || port > 65535) {
  console.error(`Invalid port: ${values.port}`)
  process.exit(2)
}

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".svg": "image/svg+xml",
  ".txt": "text/plain; charset=utf-8",
  ".ts": "text/plain; charset=utf-8",
}

function safeResolve(root, relativePath) {
  let decoded
  try {
    decoded = decodeURIComponent(relativePath)
  } catch {
    return null
  }
  if (decoded.includes("\0") || decoded.includes("\\")) return null
  const candidate = resolve(root, "." + decoded)
  if (candidate !== root && !candidate.startsWith(root + sep)) return null
  return candidate
}

let noContentCount = 0
const maxPendingResponses = 64
const pendingTimers = new Map()

const server = http.createServer((req, res) => {
  if (req.method !== "GET" && req.method !== "HEAD") {
    res.writeHead(405, { "content-type": "text/plain; charset=utf-8", allow: "GET, HEAD" })
    res.end("Method Not Allowed\n")
    return
  }

  let url
  try {
    url = new URL(req.url ?? "/", "http://127.0.0.1")
  } catch {
    res.writeHead(400, { "content-type": "text/plain; charset=utf-8" })
    res.end("Bad Request\n")
    return
  }
  const pathname = url.pathname

  if (pathname === "/no-content") {
    if (pendingTimers.size >= maxPendingResponses) {
      res.writeHead(503)
      res.end()
      return
    }
    const rawDelay = Number.parseInt(url.searchParams.get("delay") ?? "500", 10)
    const delayMs = Number.isFinite(rawDelay) ? Math.min(Math.max(rawDelay, 0), 5000) : 500
    const headers = { "cache-control": "no-store" }
    if (url.searchParams.get("type") === "html") {
      headers["content-type"] = "text/html; charset=utf-8"
    }
    const timer = setTimeout(() => {
      pendingTimers.delete(timer)
      if (res.writableEnded || res.destroyed) return
      res.writeHead(204, headers)
      res.end(() => {
        noContentCount += 1
      })
    }, delayMs)
    pendingTimers.set(timer, res)
    res.on("close", () => {
      if (!res.writableEnded) {
        clearTimeout(timer)
        pendingTimers.delete(timer)
      }
    })
    return
  }

  if (pathname === "/no-content/count") {
    const body = `${noContentCount}\n`
    res.writeHead(200, {
      "content-type": "text/plain; charset=utf-8",
      "content-length": String(Buffer.byteLength(body)),
      "cache-control": "no-store",
    })
    res.end(req.method === "HEAD" ? undefined : body)
    return
  }

  let filePath = null
  if (pathname.startsWith("/lib/")) {
    filePath = safeResolve(DIST_ROOT, pathname.slice(4))
  } else {
    const mapped = pathname === "/" ? "/index.html" : pathname
    filePath = safeResolve(WEB_ROOT, mapped)
  }

  if (!filePath || !existsSync(filePath)) {
    res.writeHead(404, { "content-type": "text/plain; charset=utf-8" })
    res.end("Not Found\n")
    return
  }

  const stat = statSync(filePath)
  if (stat.isDirectory()) {
    const index = join(filePath, "index.html")
    if (!existsSync(index)) {
      res.writeHead(404, { "content-type": "text/plain; charset=utf-8" })
      res.end("Not Found\n")
      return
    }
    filePath = index
  }

  const ext = extname(filePath).toLowerCase()
  const contentType = MIME[ext] ?? "application/octet-stream"
  const body = readFileSync(filePath)
  res.writeHead(200, {
    "content-type": contentType,
    "content-length": String(body.length),
    "cache-control": "no-store",
  })
  if (req.method === "HEAD") {
    res.end()
  } else {
    res.end(body)
  }
})

function shutdown() {
  for (const [timer, res] of pendingTimers) {
    clearTimeout(timer)
    if (!res.writableEnded && !res.destroyed) {
      res.writeHead(503, { connection: "close" })
      res.end()
    }
  }
  pendingTimers.clear()
  server.close(() => process.exit(0))
  server.closeIdleConnections()
}
process.on("SIGINT", shutdown)
process.on("SIGTERM", shutdown)

server.listen(port, "127.0.0.1", () => {
  const addr = server.address()
  console.log(`Example server listening at http://127.0.0.1:${addr.port} (web=${WEB_ROOT}, /lib=${DIST_ROOT})`)
})
