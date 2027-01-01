import assert from 'node:assert/strict'
import test from 'node:test'
import worker from './site.mjs'

const origin = 'https://demo.account.chatgpt.site'
const fake = { OPENAI_API_KEY: 'sk-' + 'synthetic'.repeat(4) }
const call = (path, env, init) => worker.fetch(new Request(origin + path, init), env)

test('key absent means no processing, including during installation', async () => {
  const status = await call('/v1/waxjot', {})
  assert.deepEqual(await status.json(), { service: 'WaxJot', astraOnly: true, astraAudio: false, version: 1 })
  assert.equal((await call('/v1/responses', {}, { method: 'POST', body: 'fake' })).status, 503)
  assert.equal((await call('/v1/audio/transcriptions', fake, { method: 'POST' })).status, 404)
})

test('site only accepts requests from its private service channel', async () => {
  const status = await call('/v1/waxjot', fake)
  assert.deepEqual(await status.json(), { service: 'WaxJot', astraOnly: true, astraAudio: true, version: 1 })
  for (const headers of [{ origin }, { authorization: 'Bearer placeholder' },
    { 'oai-authenticated-user-id': 'one' }, { 'oai-authenticated-user-email': 'example' }]) {
    assert.equal((await call('/v1/waxjot', fake, { headers })).status, 403)
  }
  assert.equal((await call('/v1/waxjot?echo=on', fake)).status, 403)
  assert.equal((await call('/v1/chat/completions', fake)).status, 404)
})

test('upgraded iPhone can discover the audio options without spending credits', async () => {
  const headers = { 'WaxJot-Audio-Options': '1' }
  for (const env of [fake, {}]) {
    const result = await call('/v1/waxjot', env, { headers })
    assert.deepEqual(await result.json(), {
      service: 'WaxJot', version: 1, astraOnly: false, audioOnly: true,
      audioModels: ['gpt-6.3-astra', 'gpt-transcribe'], astraAudio: env === fake,
      reasoningEfforts: ['low', 'medium', 'high', 'xhigh', 'max']
    })
    const response = await call('/v1/audio/transcriptions', env, {
      headers: { ...headers, 'content-type': 'application/json' }, method: 'POST', body: '{"text":"no audio"}'
    })
    assert.equal(response.status, env === fake ? 400 : 503)
  }
})

test('a plan note or Ask request cannot be charged to the private project', async () => {
  const saved = globalThis.fetch
  let attempts = 0
  globalThis.fetch = async () => { attempts++; throw new Error('Network disabled') }
  try {
    const result = await call('/v1/responses', { ...fake }, { method: 'POST',
      headers: { 'content-type': 'application/json' }, body: JSON.stringify({
        model: 'gpt-6.3-astra', store: false, stream: true, instructions: 'write notes',
        prompt_cache_options: { mode: 'explicit' },
        input: [{ role: 'user', content: [{ type: 'input_text', text: 'original transcript' }] }]
      }) })
    assert.equal(result.status, 403)
    assert.equal(attempts, 0)
    assert.ok(!(await result.text()).includes('original transcript'))
  } finally { globalThis.fetch = saved }
})

test('status page cannot record or expose settings', async () => {
  for (const env of [fake, {}]) {
    const result = await call('/', env)
    assert.equal(result.status, 200)
    assert.match(result.headers.get('cache-control'), /no-store/)
    assert.match(result.headers.get('permissions-policy'), /microphone=\(\)/)
    const html = await result.text()
    assert.ok(!html.includes(fake.OPENAI_API_KEY))
    assert.ok(!/<script|<input|<form/i.test(html))
  }
})
