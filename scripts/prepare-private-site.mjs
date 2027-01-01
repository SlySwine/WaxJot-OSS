import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

// Reproducible, dependency-free Worker assembly. No credentials or Site IDs
// in this repository. Never publish this service to an anonymous audience.
const root = fileURLToPath(new URL('../Relay/', import.meta.url))
const destination = resolve(process.argv[2] || '.build/PrivateWaxJotSite', 'worker/index.js')
const parts = await Promise.all(['events', 'handler', 'status', 'site'].map(async name => {
  const source = await readFile(resolve(root, name + '.mjs'), 'utf8')
  return source.replace(/^import \{ (?:completionStream|createRelay, audioEfforts|statusPage) \} from '\.\/\w+\.mjs'\n/gm, '')
    .replace(/^export function /gm, 'function ')
    .replace(/^export const /gm, 'const ')
}))
await mkdir(dirname(destination), { recursive: true })
await writeFile(destination, parts.join('\n'))
