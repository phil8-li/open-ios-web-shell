import { createServer } from 'node:http'
import { readFile, realpath } from 'node:fs/promises'
import { extname, sep } from 'node:path'
import { files, source } from './stage.mjs'
const root = await realpath(source('..'))
const base = '/open-ios-web-shell/'
const mime = {
  '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript',
  '.md': 'text/markdown', '.svg': 'image/svg+xml', '.ico': 'image/x-icon', '.woff2': 'font/woff2', '.jpg': 'image/jpeg',
  '.xml': 'application/xml', '.json': 'application/json', '.vtt': 'text/vtt', '.wav': 'audio/wav',
}
const port = Number(process.env.PORT || 8080)
createServer(async (req, res) => {
  res.setHeader('Cache-Control', 'no-store')
  if (!['GET', 'HEAD'].includes(req.method)) return res.writeHead(405).end()
  try {
    const path = new URL(req.url, 'http://127.0.0.1').pathname
    if (path === '/' || path === base.slice(0, -1)) return res.writeHead(302, { location: base }).end()
    if (!path.startsWith(base)) return res.writeHead(404).end()
    const file = path.slice(base.length) + (path.endsWith('/') ? 'index.html' : '')
    if (!files.includes(file)) return res.writeHead(404).end()
    const full = await realpath(source(file))
    if (!full.startsWith(root + sep)) return res.writeHead(403).end()
    const type = mime[extname(file)] || 'text/plain'
    const body = await readFile(full)
    res.setHeader('Content-Type', type + (type.startsWith('text/') ? '; charset=utf-8' : ''))
    res.end(body)
  } catch { res.writeHead(404).end() }
}).listen(port, '127.0.0.1', () => console.log(`http://127.0.0.1:${port}${base}`))
