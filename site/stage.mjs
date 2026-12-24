import { copyFileSync, mkdirSync, writeFileSync, readdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

export const files = [
  'index.html', 'styles.css', 'app.js', 'simulator.js', 'family-shader.js', 'glass.js', 'track.js',
  'lake.svg', 'favicon.ico', 'favicon.svg', 'og.jpg', 'index.md', 'setup.md', 'llms.txt', 'llms-full.txt',
  'robots.txt', 'sitemap.xml', 'compare/index.html', 'compare/index.md',
  'fonts/InstrumentSans-latin.woff2', 'fonts/InterVariable-latin.woff2',
  'fonts/LICENSE-OFL.txt', 'fonts/LICENSE-Inter.txt', 'dist/index.js', 'dist/index.d.ts', 'LICENSE',
]
export function source(file) {
  const folder = file.startsWith('dist/') || file === 'LICENSE' ? '..' : '.'
  return join(import.meta.dirname, folder, file)
}
if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const out = resolve(process.argv[2] || '_site')
  mkdirSync(out, { recursive: true })
  if (readdirSync(out).length) throw Error('Choose an empty staging directory')
  for (const file of files) {
    mkdirSync(dirname(join(out, file)), { recursive: true })
    copyFileSync(source(file), join(out, file))
  }
  writeFileSync(join(out, '.nojekyll'), '')
  console.log(`Staged ${files.length} files and .nojekyll in ${out}`)
}
