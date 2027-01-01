// Optional single-owner Node binding. Importing this module opens no sockets
// and reads no files. Only the explicitly enabled CLI starts a listener.
import { lstatSync, readFileSync, realpathSync } from 'node:fs'
import { createServer } from 'node:https'
import { isIPv4 } from 'node:net'
import { homedir } from 'node:os'
import { isAbsolute, join, relative } from 'node:path'
import { Readable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { createRelay } from './handler.mjs'

function check(value) {
  if (!value) throw new Error('Invalid private listener settings.')
}

export function listenerSettings(env) {
  check(env.WAXJOT_ENABLE === '1' && env.NODE_TLS_REJECT_UNAUTHORIZED !== '0')
  check(!env.NODE_DEBUG && !env.SSLKEYLOGFILE && !env.NODE_OPTIONS?.includes('--tls-keylog'))
  const host = env.WAXJOT_BIND ?? '127.0.0.1'
  const port = env.WAXJOT_PORT ?? '8443'
  check(isIPv4(host) && /^\d{4,5}$/.test(port) && Number(port) >= 1024 && Number(port) <= 65535)
  const [a, b] = host.split('.').map(Number)
  check(a === 127 || a === 10 || a === 192 && b === 168 ||
    a === 172 && b >= 16 && b <= 31 || a === 100 && b >= 64 && b <= 127)
  const astraOnly = env.WAXJOT_ASTRA_ONLY === '1'
  check(!(astraOnly && env.WAXJOT_ALLOW_ASTRA_AUDIO === '0'))
  const allowAstraAudio = astraOnly || env.WAXJOT_ALLOW_ASTRA_AUDIO === '1'
  for (const option of [env.WAXJOT_ASTRA_ONLY, env.WAXJOT_ALLOW_ASTRA_AUDIO]) {
    check(option === undefined || option === '0' || option === '1')
  }
  return { host, port: Number(port), astraOnly, allowAstraAudio }
}

const routes = new Set(['GET /v1/waxjot', 'POST /v1/responses', 'POST /v1/audio/transcriptions'])
const incomingHeaders = ['authorization', 'content-type', 'content-length', 'content-encoding', 'origin']

function stop(response, status) {
  if (response.headersSent || response.destroyed) return response.destroy()
  response.writeHead(status, { 'cache-control': 'no-store', connection: 'close' })
  response.end()
}

export function listener(relay) {
  return async (incoming, outgoing) => {
    const controller = new AbortController()
    const signal = controller.signal
    outgoing.once('close', () => {
      if (!outgoing.writableFinished) controller.abort()
    })
    incoming.once('error', () => controller.abort())
    try {
      if (!incoming.socket.encrypted || !routes.has(incoming.method + ' ' + incoming.url)) return stop(outgoing, 404)
      const headers = new Headers()
      for (const name of incomingHeaders) {
        const values = incoming.headersDistinct[name]
        if (values?.length > 1) return stop(outgoing, 400)
        if (values?.length === 1) headers.set(name, values[0])
      }
      // Never let an untrusted Host or forwarded header select a destination.
      const options = { method: incoming.method, headers, signal }
      if (incoming.method === 'POST') {
        options.body = Readable.toWeb(incoming, { strategy: { highWaterMark: 0 } })
        options.duplex = 'half'
      }
      const result = await relay(new Request('https://waxjot.invalid' + incoming.url, options))
      if (signal.aborted || outgoing.destroyed) return await result.body?.cancel()
      outgoing.writeHead(result.status, { ...Object.fromEntries(result.headers), connection: 'close' })
      if (!result.body) return outgoing.end()
      await pipeline(Readable.fromWeb(result.body), outgoing, { signal })
    } catch {
      controller.abort()
      stop(outgoing, 502)
    }
  }
}

function privateFiles() {
  const directory = realpathSync(join(homedir(), '.config', 'waxjot'))
  const root = realpathSync(fileURLToPath(new URL('../', import.meta.url)))
  const path = relative(root, directory)
  check(isAbsolute(path) || path.startsWith('../'))
  function owned(name, folder = false) {
    const file = join(directory, name)
    const stat = lstatSync(file)
    check(stat.uid === process.getuid() && (stat.mode & 0o077) === 0)
    check(folder ? stat.isDirectory() : stat.isFile() && stat.nlink === 1 && stat.size <= 64 * 1024)
    return file
  }
  owned('.', true)
  return {
    apiKey: readFileSync(owned('project.key'), 'utf8').trim(),
    pairingToken: readFileSync(owned('pairing.token'), 'utf8').trim(),
    key: readFileSync(owned('key.pem')),
    cert: readFileSync(owned('cert.pem'))
  }
}

function run() {
  check(Number(process.versions.node.split('.')[0]) >= 22 && !process.execArgv.some(a => a.startsWith('--tls-keylog')))
  const { host, port, astraOnly, allowAstraAudio } = listenerSettings(process.env)
  const { apiKey, pairingToken, key, cert } = privateFiles()
  const relay = createRelay({ apiKey, pairingToken, astraOnly, allowAstraAudio })
  const server = createServer({
    cert, key, minVersion: 'TLSv1.2', maxHeaderSize: 8192, headersTimeout: 10_000,
    requestTimeout: 120_000, handshakeTimeout: 10_000
  }, listener(relay))
  server.maxConnections = 16
  server.maxRequestsPerSocket = 1
  server.setTimeout(130_000)
  server.on('clientError', (_, socket) => socket.destroy())
  server.on('error', startupFailed)
  server.listen({ host, port, exclusive: true })
}

function startupFailed() {
  process.stderr.write('WaxJot relay unavailable. Check enablement, private files, TLS and bind settings.\n')
  process.exitCode = 1
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try { run() } catch { startupFailed() }
}
