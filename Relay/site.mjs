import { createRelay, audioEfforts } from './handler.mjs'
import { statusPage } from './status.mjs'

// Deploy only to an OWNER-PRIVATE ChatGPT Site. Dispatch rejects anonymous
// requests and consumes OAI-Sites-Authorization before calling this handler.
// Changing the audience breaks this boundary. Use server.mjs elsewhere.
const siteHeaders = {
  'cache-control': 'private, no-store',
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'no-referrer',
  'permissions-policy': 'microphone=(), camera=(), geolocation=()',
  'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"
}

function privateJSON(value, status = 200) {
  return Response.json(value, { status, headers: siteHeaders })
}

function internalBearer() {
  const bytes = crypto.getRandomValues(new Uint8Array(32))
  return 'wj_' + btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '')
}

let instance

function configured(env) {
  if (!env?.OPENAI_API_KEY) return null
  if (instance && instance.env === env) return instance
  try {
    const pairingToken = internalBearer()
    const relay = createRelay({ apiKey: env.OPENAI_API_KEY, pairingToken, audioOptions: true })
    instance = { env, relay, pairingToken }
    return instance
  } catch {
    return null
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url)
    const client = configured(env)
    if (url.pathname === '/' && request.method === 'GET') {
      return new Response(statusPage(Boolean(client)), {
        headers: { ...siteHeaders, 'content-type': 'text/html; charset=utf-8' }
      })
    }
    if (url.protocol !== 'https:' || url.href !== url.origin + url.pathname ||
        request.headers.has('origin') || request.headers.has('authorization') ||
        request.headers.has('oai-authenticated-user-id') || request.headers.has('oai-authenticated-user-email')) {
      return privateJSON({ error: { code: 'forbidden' } }, 403)
    }
    // Old installations keep their original handshake until they update.
    const options = request.headers.get('waxjot-audio-options') === '1'
    if (url.pathname === '/v1/waxjot' && request.method === 'GET') {
      if (options) {
        return privateJSON({
          service: 'WaxJot', version: 1, audioOnly: true, astraOnly: false, astraAudio: Boolean(client),
          audioModels: ['gpt-6.3-astra', 'gpt-transcribe'], reasoningEfforts: audioEfforts
        })
      }
      return privateJSON({ service: 'WaxJot', version: 1, astraOnly: true, astraAudio: Boolean(client) })
    }
    const file = options && url.pathname === '/v1/audio/transcriptions'
    if ((!file && url.pathname !== '/v1/responses') || request.method !== 'POST') {
      return privateJSON({ error: { code: 'not_found' } }, 404)
    }
    if (!client) return privateJSON({ error: { code: 'relay_project_credentials' } }, 503)
    // Never forward browser credentials or site-specific headers to the provider.
    // Authorization below is generated entirely within this Worker isolate.
    const headers = new Headers({ authorization: 'Bearer ' + client.pairingToken })
    for (const field of ['content-type', 'content-length', 'content-encoding']) {
      if (request.headers.has(field)) headers.set(field, request.headers.get(field))
    }
    try {
      return await client.relay(new Request(request, { headers }))
    } catch {
      return privateJSON({ error: { code: 'relay_unavailable' } }, 503)
    }
  }
}
