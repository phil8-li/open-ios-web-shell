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
  server.close(() => process.exit(0))
}
process.on("SIGINT", shutdown)
process.on("SIGTERM", shutdown)

server.listen(port, "127.0.0.1", () => {
  const addr = server.address()
  console.log(`Example server listening at http://127.0.0.1:${addr.port} (web=${WEB_ROOT}, /lib=${DIST_ROOT})`)
})
