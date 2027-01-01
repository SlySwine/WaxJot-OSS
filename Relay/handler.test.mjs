import assert from 'node:assert/strict'
import { Readable, Writable } from 'node:stream'
import test from 'node:test'
import { createRelay, transcriptionInstructions } from './handler.mjs'
import { listener, listenerSettings } from './server.mjs'

// No requests to real services, sockets, credentials, files or recordings.
globalThis.fetch = async () => { throw new Error('Offline test') }
const apiKey = 'sk-' + 'synthetic'.repeat(3)
const pairingToken = 'wj_' + 'A'.repeat(43)
const authorization = 'Bearer ' + pairingToken
const json = 'application/json'
const sse = 'text/event-stream'
const path = '/v1/responses'
const transcribe = '/v1/audio/transcriptions'
const handshake = '/v1/waxjot'

// Synthetic M4A outer boxes with WaxJot's movie timescale and four placeholder bytes.
function audio(seconds = 32) {
  function box(name, ...parts) {
    const data = Buffer.concat([Buffer.alloc(8), ...parts])
    data.writeUInt32BE(data.length)
    data.write(name, 4)
    return data
  }
  const header = Buffer.alloc(100)
  header.writeUInt32BE(32_000, 12)
  header.writeUInt32BE(seconds * 32_000, 16)
  return Buffer.concat([
    box('ftyp', Buffer.from('M4A mp42')),
    box('moov', box('mvhd', header), box('trak', Buffer.alloc(4))),
    box('mdat', Buffer.from([0, 1, 2, 3]))
  ])
}
const dataURL = data => 'data:audio/mp4;base64,' + data.toString('base64')
const speech = () => ({ model: 'gpt-transcribe', audio_url: dataURL(audio()) })

function astra(withAudio = true, part = 1, milliseconds = 32_000) {
  const prompt = 'Part ' + part + '. Duration ' + (milliseconds / 1000).toFixed(3) +
    ' seconds. Return all speech in this clip.'
  const content = [{ type: 'input_text', text: withAudio ? prompt : 'Use English.' }]
  if (withAudio) content.unshift({ type: 'input_audio', audio_url: dataURL(audio(milliseconds / 1000)) })
  return {
    model: 'gpt-6.3-astra', instructions: withAudio ? transcriptionInstructions : 'Extract the decisions.',
    stream: true, store: false,
    prompt_cache_options: { mode: 'explicit' }, input: [{ role: 'user', content }]
  }
}

function incoming(route, body, headers = {}, signal) {
  return new Request('https://relay.example' + route, {
    method: body === undefined ? 'GET' : 'POST',
    headers: { authorization, 'content-type': json, ...headers },
    body: typeof body === 'string' ? body : JSON.stringify(body), signal
  })
}

function fixture(reply, opts = {}) {
  const calls = []
  const relay = createRelay({
    apiKey, pairingToken, ...opts,
    fetchImpl(url, options) {
      calls.push({ url, ...options })
      return reply?.(options) ?? Response.json({ error: { message: 'private' } }, { status: 500 })
    }
  })
  return { calls, relay }
}

const event = data => 'data: ' + JSON.stringify(data) + '\r\n\r\n'
const completed = (text = 'Petak. ¡Sí!', usage) => event({
  type: 'response.completed',
  response: {
    status: 'completed', instructions: 'private', usage,
    output: [
      { type: 'reasoning', summary: 'private' },
      { type: 'message', role: 'assistant', phase: 'commentary', content: [{ type: 'output_text', text: 'private' }] },
      { type: 'message', role: 'assistant', phase: 'partial_answer', content: [{ type: 'output_text', text: 'private' }] },
      { type: 'message', role: 'assistant', phase: 'final_answer', status: 'completed',
        content: [{ type: 'output_text', text, annotations: ['private'] }] }
    ]
  }
})
function stream(body = completed()) {
  return new Response(body, { headers: { 'content-type': sse + '; charset=UTF-8', 'set-cookie': 'private' } })
}

test('pairing checks both TLS and authentication without contacting OpenAI', async () => {
  const { calls, relay } = fixture(undefined, { astraOnly: true })
  const reply = await relay(incoming(handshake))
  assert.deepEqual(await reply.json(), { service: 'WaxJot', version: 1, astraAudio: true, astraOnly: true })
  assert.equal(reply.headers.get('cache-control'), 'no-store')
  for (const value of ['', apiKey, 'Bearer ' + apiKey, 'Bearer wj_' + 'B'.repeat(43)]) {
    assert.equal((await relay(incoming(handshake, undefined, { authorization: value }))).status, 401)
  }
  for (const request of [
    new Request('http://example.test/v1/waxjot', { headers: { authorization } }),
    incoming(handshake + '?token=private'), incoming(handshake + '#x'), incoming('/v1/models'),
    incoming(path), incoming('/v1/files', {}), incoming(handshake, {}), incoming(path, astra(), { origin: 'https://x' })
  ]) assert.ok((await relay(request)).status >= 400)
  assert.equal(calls.length, 0)
})

test('Astra-only mode blocks all other inference, including valid text and Transcribe requests', async () => {
  const { calls, relay } = fixture(undefined, { astraOnly: true })
  assert.equal((await relay(incoming(path, astra(false)))).status, 403)
  assert.equal((await relay(incoming(transcribe, speech()))).status, 403)
  const altered = astra()
  altered.input[0].content[1].text += ' Also write the notes.'
  for (const body of [altered, { ...astra(), instructions: 'Summarize' }, astra(true, 0)]) {
    assert.equal((await relay(incoming(path, body))).status, 400)
  }
  assert.equal(calls.length, 0)
  assert.throws(() => fixture(undefined, { astraOnly: true, allowAstraAudio: false }))
  assert.throws(() => fixture(undefined, { pairingToken: apiKey }))
  assert.throws(() => fixture(undefined, { apiKey: pairingToken }))
})

test('new audio options restrict both routes to transcription and validated effort', async () => {
  const { calls, relay } = fixture(({ body }) => body instanceof FormData ? Response.json({ text: 'Verified' }) : stream(),
                                  { audioOptions: true })
  for (const effort of ['low', 'medium', 'high', 'xhigh', 'max']) {
    const result = await relay(incoming(path, { ...astra(), reasoning: { effort } }))
    assert.equal(result.status, 200)
    await result.text()
    assert.deepEqual(JSON.parse(calls.at(-1).body), { ...astra(), reasoning: { effort }, max_output_tokens: 16_384 })
  }
  const result = await relay(incoming(transcribe, speech()))
  assert.equal(result.status, 200)
  assert.deepEqual(await result.json(), { text: 'Verified' })
  assert.equal(calls.at(-1).body.get('model'), 'gpt-transcribe')
  assert.deepEqual([...calls.at(-1).body.keys()], ['model', 'file'])
  for (const reasoning of [null, true, 'max', [], { effort: 'medium', tools: [] },
                           { effort: 'auto' }, { effort: 'none' }, { effort: 'minimal' }]) {
    assert.equal((await relay(incoming(path, { ...astra(), reasoning }))).status, 400)
  }
  for (const extra of [{ instructions: 'Summarize' }, { reasoning: { effort: 'max' } }, { model: 'gpt-6.3-astra' }]) {
    assert.equal((await relay(incoming(transcribe, { ...speech(), ...extra }))).status, 400)
  }
  assert.equal((await relay(incoming(path, { ...astra(false), reasoning: { effort: 'high' } }))).status, 403)
  assert.equal((await relay(incoming(path, { ...astra(), instructions: 'Summarize', reasoning: { effort: 'high' } }))).status, 400)
  assert.equal(calls.length, 6)
})

test('Astra-only envelopes match exact movie milliseconds, including shifted tails and later parts', async () => {
  const { relay, calls } = fixture(() => stream(), { astraOnly: true })
  const lengths = [32, 96, 100 * 32, 469 * 32, 7031 * 32, 7499 * 32, 7500 * 32]
  for (const [i, duration] of lengths.entries()) {
    const body = astra(true, i + 1, duration)
    const status = await relay(incoming(path, body))
    assert.equal(status.status, 200)
    await status.text()
    const text = body.input[0].content[1]
    text.text = text.text.replace((duration / 1000).toFixed(3), ((duration + 1) / 1000).toFixed(3))
    assert.equal((await relay(incoming(path, body))).status, 400)
  }
  assert.equal(calls.length, lengths.length)
})

test('Astra uses fixed low effort, sends only approved fields and streams only confirmed text', async () => {
  const content = ': ping\r\n\r\n' + event({ type: 'response.output_text.delta', delta: 'private' }) +
    'event: response.completed\r\n' + completed() + 'data: [DONE]\n\n'
  const bytes = new TextEncoder().encode(content)
  const { calls, relay } = fixture(() => stream(new ReadableStream({
    start(destination) {
      for (const value of bytes) destination.enqueue(Uint8Array.of(value))
      destination.close()
    }
  })), { astraOnly: true })
  const reply = await relay(incoming(path, astra(), { 'oai-sites-authorization': 'private', cookie: 'private' }))
  assert.equal(reply.status, 200)
  assert.equal(reply.headers.get('content-type'), sse)
  assert.equal(reply.headers.get('set-cookie'), null)
  const text = await reply.text()
  assert.match(text, /response.completed/)
  assert.match(text, /Petak. ¡Sí!/)
  assert.ok(!text.includes('private'))
  assert.equal(calls.length, 1)
  const sent = calls[0]
  assert.equal(sent.url, 'https://api.openai.com/v1/responses')
  assert.equal(sent.method, 'POST')
  assert.equal(sent.redirect, 'manual')
  assert.equal(sent.cache, 'no-store')
  assert.deepEqual(sent.headers, { authorization: 'Bearer ' + apiKey, 'content-type': json, accept: sse })
  assert.deepEqual(JSON.parse(sent.body), { ...astra(), reasoning: { effort: 'low' }, max_output_tokens: 16_384 })
})

test('only the two bounded token counts survive from final Astra usage', async () => {
  const provisional = event({ type: 'response.in_progress',
    response: { usage: { input_tokens: 88, output_tokens: 99 } } })
  const cases = [
    { input_tokens: 5400, output_tokens: 812 },
    { input_tokens: 0, output_tokens: 0 },
    { input_tokens: 922_000, output_tokens: 16_384 }
  ]
  for (const counts of cases) {
    const usage = {
      ...counts, total_tokens: 73, id: 'private', input_tokens_details: { cached_tokens: 3 },
      output_tokens_details: { reasoning_tokens: 31 }, metadata: { source: 'private' }
    }
    const { relay } = fixture(() => stream(provisional + completed('Petak.', usage)), { astraOnly: true })
    const raw = await (await relay(incoming(path, astra()))).text()
    assert.ok(!raw.includes('private'))
    const frames = raw.split('\n').filter(line => line.startsWith('data: '))
    assert.equal(frames.length, 1)
    const result = JSON.parse(frames[0].slice(6))
    assert.equal(result.type, 'response.completed')
    assert.deepEqual(result.response.usage, counts)
  }
})

test('missing or malformed optional usage never invalidates valid transcript text', async () => {
  const cases = [
    undefined, null, false, [], 'private', {}, { input_tokens: 2 },
    { input_tokens: true, output_tokens: 1 }, { input_tokens: 1, output_tokens: '3' },
    { input_tokens: 1.5, output_tokens: 1 }, { input_tokens: 2, output_tokens: -1 },
    { input_tokens: 922_001, output_tokens: 1 }, { input_tokens: 1, output_tokens: 16_385 }
  ]
  for (const usage of cases) {
    const { relay, calls } = fixture(() => stream(completed('Petak.', usage)), { astraOnly: true })
    const raw = await (await relay(incoming(path, astra()))).text()
    assert.match(raw, /response.completed/)
    assert.match(raw, /Petak\./)
    assert.ok(!raw.includes('usage') && !raw.includes('private'))
    assert.equal(calls.length, 1)
  }
})

test('generic relay defaults to Transcribe and text with an explicit Astra audio opt-in', async () => {
  const { calls, relay } = fixture(({ body }) => body instanceof FormData ?
    Response.json({ text: 'Dobar dan.', languages: ['bs'], usage: { private: 'detail' } }) : stream())
  assert.equal((await relay(incoming(path, astra()))).status, 403)
  const response = await relay(incoming(transcribe, speech()))
  assert.deepEqual(await response.json(), { text: 'Dobar dan.' })
  assert.equal(calls[0].url, 'https://api.openai.com/v1/audio/transcriptions')
  assert.deepEqual(calls[0].headers, { authorization: 'Bearer ' + apiKey })
  const body = calls[0].body
  assert.deepEqual([...body.keys()], ['model', 'file'])
  assert.equal(body.get('model'), 'gpt-transcribe')
  assert.equal(body.get('file').name, 'clip.m4a')
  assert.equal(body.get('file').type, 'audio/mp4')
  assert.deepEqual(Buffer.from(await body.get('file').arrayBuffer()), audio())
  assert.match(await (await relay(incoming(path, astra(false)))).text(), /response.completed/)
  assert.equal(calls.length, 2)
  const enabled = fixture(() => stream(), { allowAstraAudio: true })
  assert.match(await (await enabled.relay(incoming(path, astra()))).text(), /response.completed/)
})

test('handles decoded provider responses even if fetch retains compressed wire length', async () => {
  const { relay } = fixture(() => Response.json({ text: 'Dobar dan.' }, {
    headers: { 'content-encoding': 'gzip', 'content-length': '3' }
  }))
  const response = await relay(incoming(transcribe, speech()))
  assert.deepEqual(await response.json(), { text: 'Dobar dan.' })
})

test('reject unsupported fields, remote references, malformed envelopes and oversized input before billing', async () => {
  const { calls, relay } = fixture(undefined, { allowAstraAudio: true })
  for (const extra of [
    { model: 'other' }, { store: true }, { stream: false }, { previous_response_id: 'keep' },
    { reasoning: { effort: 'max' } }, { max_output_tokens: 99999 }, { tools: [] }, { background: true },
    { prompt_cache_options: { mode: 'implicit' } }, { service_tier: 'priority' }
  ]) {
    assert.equal((await relay(incoming(path, { ...astra(), ...extra }))).status, 400)
  }
  for (const adjust of [
    input => { input.role = 'developer' },
    input => { input.content[1].prompt_cache_breakpoint = { mode: 'explicit' } },
    input => { input.content[0].file_id = 'file_1' },
    input => { input.content[0].audio_url = 'https://outside.example/private' },
    input => { input.content[0].audio_url = 'data:audio/aac;base64,AAECAw==' },
    input => { input.content[0].audio_url = 'data:audio/mp4;base64,AAECAw==' },
    input => { input.content[0].audio_url += '!!!!' },
    input => { input.content[0].audio_url = dataURL(audio(256)) }
  ]) {
    const body = astra()
    adjust(body.input[0])
    assert.equal((await relay(incoming(path, body))).status, 400)
  }
  const large = astra(false)
  large.input[0].content[0].text = 'x'.repeat(2 * 1024 * 1024)
  assert.equal((await relay(incoming(path, large))).status, 413)
  assert.equal((await relay(incoming(path, astra(), { 'content-length': '99999999' }))).status, 413)
  assert.equal((await relay(incoming(path, astra(), { 'content-encoding': 'gzip' }))).status, 415)
  assert.equal((await relay(incoming(path, '{'))).status, 400)
  for (const extra of [{ language: 'en' }, { model: 'other' }, { file: 'private' }, { audio_url: dataURL(audio(64)) }]) {
    assert.equal((await relay(incoming(transcribe, { ...speech(), ...extra }))).status, 400)
  }
  assert.equal(calls.length, 0)
})

test('refusal, truncated stream, malformed events and provider errors never commit partial text', async () => {
  for (const suffix of ['data: [DONE]\n\n', 'data: {...}\n\n', '', 'event: error\n' + completed(),
    event({ type: 'response.refusal.delta', delta: 'private' }),
    event({ type: 'response.incomplete' }), event({ type: 'error', message: 'private' }),
    event({ type: 'response.failed', response: { error: { message: 'private' } } })]) {
    const { relay } = fixture(() => stream(event({ type: 'response.output_text.done', text: 'private' }) + suffix))
    const text = await (await relay(incoming(path, astra(false)))).text()
    assert.doesNotMatch(text, /response.completed|private/)
    assert.match(text, /response\.(refusal|incomplete|failed)/)
  }
  for (const invalid of [{}, { text: 'partial', error: {} }, { text: 5 }]) {
    const { relay } = fixture(() => Response.json(invalid))
    assert.equal((await relay(incoming(transcribe, speech()))).status, 502)
  }
})

test('a refusal or cancellation cannot be reversed by a later success', async () => {
  const refused = { type: 'refusal', refusal: 'private reason' }
  for (const [first, expected] of [
    [{ type: 'response.cancelled' }, 'incomplete'],
    [{ type: 'response.canceled' }, 'incomplete'],
    [{ type: 'response.output_item.done', item: { type: 'message', content: [refused] } }, 'refusal'],
    [{ type: 'response.output_item.added', item: { type: 'message', content: [refused] } }, 'refusal'],
    [{ type: 'response.completed', response: { status: 'completed', end_turn: false, output: [] } }, 'incomplete']
  ]) {
    const { relay } = fixture(() => stream(event(first) + completed('private text')))
    const result = await (await relay(incoming(path, astra(false)))).text()
    assert.doesNotMatch(result, /response.completed|private/)
    assert.ok(result.includes('response.' + expected))
  }
})

test('upstream status and retry hints survive while errors, redirects and secrets stay private', async () => {
  for (const status of [307, 401, 429, 503]) {
    const { calls, relay } = fixture(() => Response.json({
      error: { message: 'private', code: status === 429 ? 'project_spend_limit_exceeded' : 'private' }
    }, { status, headers: { location: 'https://outside.example/private', 'retry-after': '12', 'x-request-id': 'req_id' } }))
    const response = await relay(incoming(path, astra(false)))
    assert.equal(calls.length, 1)
    assert.equal(response.status, status === 307 || status === 401 ? 502 : status)
    assert.equal(response.headers.get('location'), null)
    const text = await response.text()
    assert.ok(!text.includes('private'))
    if (status === 429) {
      assert.match(text, /project_spend_limit_exceeded/)
      assert.equal(response.headers.get('retry-after'), '12')
      assert.equal(response.headers.get('x-request-id'), 'req_id')
    }
  }
  const { relay } = fixture(() => { throw new Error('private') })
  const interrupted = await relay(incoming(path, astra(false)))
  assert.equal(interrupted.status, 502)
  assert.doesNotMatch(await interrupted.text(), /private/)
})

test('cancellation closes a stalled upstream stream and releases concurrency slots', { timeout: 3000 }, async () => {
  let stopped = 0
  const { relay, calls } = fixture(() => stream(new ReadableStream({ cancel() { stopped++ } })))
  const first = new AbortController()
  const a = await relay(incoming(path, astra(false), {}, first.signal))
  const b = await relay(incoming(path, astra(false)))
  const reader = b.body.getReader()
  assert.match(new TextDecoder().decode((await reader.read()).value), /processing/)
  assert.equal((await relay(incoming(path, astra(false)))).status, 429)
  first.abort()
  await assert.rejects(a.text())
  await reader.cancel()
  await new Promise(resolve => setImmediate(resolve))
  assert.ok(calls[0].signal.aborted && calls[1].signal.aborted)
  assert.equal(stopped, 2)
  const c = await relay(incoming(path, astra(false)))
  assert.equal(c.status, 200)
  await c.body.cancel()
  assert.equal((await relay(incoming(path, astra(false), {}, first.signal))).status, 504)
  assert.equal(calls.length, 3)
})

test('daily limits block new calls in this instance without automatic retry', async () => {
  const { calls, relay } = fixture(() => stream())
  for (let i = 0; i < 32; i++) await (await relay(incoming(path, astra(false)))).text()
  const reply = await relay(incoming(path, astra(false)))
  assert.equal(calls.length, 32)
  assert.equal(reply.status, 429)
  assert.equal(reply.headers.get('x-should-retry'), 'false')
})

test('Astra pauses before sending section 121 and accepts it after the 24-hour window', async t => {
  const start = Date.UTC(2026, 11, 28, 9)
  let now = start
  t.mock.method(Date, 'now', () => now)
  const { calls, relay } = fixture(() => stream(), { astraOnly: true })
  const post = (index, ms) => relay(incoming(path, astra(true, index, ms)))
  // Eight hours plus three 32 ms AAC packets. AstraAudio shifts 469 packets
  // from the preceding section so the final request never holds padding alone.
  for (let i = 1; i <= 120; i++) {
    const reply = await post(i, i === 120 ? 224_992 : 240_000)
    assert.equal(reply.status, 200)
    await reply.text()
    now += 15_000 // Do not exercise the unrelated per-minute throttle.
  }
  assert.equal(calls.length, 120)
  now = start + 86_400_000 - 1
  const denied = await post(121, 15_104)
  assert.equal(denied.status, 429)
  assert.equal((await denied.json()).error.code, 'relay_daily_limit')
  assert.equal(denied.headers.get('x-should-retry'), 'false')
  assert.equal(calls.length, 120)
  now += 1
  const resumed = await post(121, 15_104)
  assert.equal(resumed.status, 200)
  await resumed.text()
  assert.equal(calls.length, 121)
})

test('GPT-Transcribe accepts the full Swift pause range and rejects the next packet', async () => {
  const { calls, relay } = fixture(() => Response.json({ text: 'Verified' }), { audioOptions: true })
  const post = packets => relay(incoming(transcribe, {
    model: 'gpt-transcribe', audio_url: dataURL(audio(packets * 1024 / 32_000))
  }))
  for (const count of [1875, 1876, 1935, 1995]) {
    const response = await post(count)
    assert.equal(response.status, 200, String(count))
    assert.equal((await response.json()).text, 'Verified')
  }
  assert.equal((await post(1996)).status, 400)
  assert.equal((await post(7500)).status, 400)
  assert.equal(calls.length, 4)
})

test('GPT-Transcribe holds the last padded eight-hour section for a later explicit retry', async t => {
  const start = Date.UTC(2026, 11, 31, 9)
  let now = start
  t.mock.method(Date, 'now', () => now)
  const { calls, relay } = fixture(() => Response.json({ text: 'Petak.' }), { audioOptions: true })
  const post = seconds => relay(incoming(transcribe, {
    model: 'gpt-transcribe', audio_url: dataURL(audio(seconds))
  }))
  // 28,800.096 seconds, with the same 469-packet shift as the Swift splitter.
  for (let i = 1; i <= 480; i++) {
    const reply = await post(i === 480 ? 44.992 : 60)
    assert.equal(reply.status, 200)
    assert.equal((await reply.json()).text, 'Petak.')
    now += 2_000
  }
  now = start + 86_400_000 - 1
  const denied = await post(15.104)
  assert.equal(denied.status, 429)
  assert.equal((await denied.json()).error.code, 'relay_daily_limit')
  assert.equal(denied.headers.get('x-should-retry'), 'false')
  assert.equal(calls.length, 480)
  now += 1
  const resumed = await post(15.104)
  assert.equal(resumed.status, 200)
  assert.equal((await resumed.json()).text, 'Petak.')
  assert.equal(calls.length, 481)
  assert.equal(calls.every(call => call.body.get('model') === 'gpt-transcribe'), true)
})

test('Node listener is disabled by default and rejects wildcard, public and insecure bindings', () => {
  assert.throws(() => listenerSettings({}))
  const env = { WAXJOT_ENABLE: '1' }
  assert.equal(listenerSettings(env).host, '127.0.0.1')
  for (const host of ['192.168.1.2', '10.0.0.2', '172.16.3.4', '100.70.1.2']) {
    assert.equal(listenerSettings({ ...env, WAXJOT_BIND: host }).host, host)
  }
  for (const host of ['0.0.0.0', '::', '172.32.0.1', '100.128.0.1', '192.167.1.1', 'example.org', '']) {
    assert.throws(() => listenerSettings({ ...env, WAXJOT_BIND: host }))
  }
  assert.throws(() => listenerSettings({ ...env, NODE_TLS_REJECT_UNAUTHORIZED: '0' }))
  assert.throws(() => listenerSettings({ ...env, WAXJOT_ASTRA_ONLY: 'yes' }))
  assert.throws(() => listenerSettings({ ...env, WAXJOT_ASTRA_ONLY: '1', WAXJOT_ALLOW_ASTRA_AUDIO: '0' }))
})

test('Node binding bridges a synthetic HTTPS request through the same handler without a socket', async () => {
  const { relay } = fixture(() => stream(), { astraOnly: true })
  const body = Buffer.from(JSON.stringify(astra()))
  const request = Object.assign(Readable.from([body], { objectMode: false }), {
    socket: { encrypted: true }, url: path, method: 'POST',
    headersDistinct: { authorization: [authorization], 'content-type': [json], 'content-length': [String(body.length)] }
  })
  const chunks = []
  const response = new Writable({ write(chunk, _, callback) { chunks.push(chunk); callback() } })
  response.writeHead = status => { response.status = status }
  await listener(relay)(request, response)
  assert.equal(response.status, 200)
  assert.match(Buffer.concat(chunks).toString(), /response.completed/)
})
