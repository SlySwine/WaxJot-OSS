// Optional Mac fixture. Run from any working directory. All HTTP is mocked.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../../', import.meta.url))
const scratch = mkdtempSync(join(tmpdir(), 'waxjot-roundtrip-'))
const fixture = join(scratch, 'fixture')
const env = { OPENAI_API_KEY: 'sk-' + 'synthetic'.repeat(4) }
const pairingToken = 'wj_' + 'A'.repeat(43)
const text = 'Petak. ¡Sí!'
let calls = 0
let expectedEffort = 'low'

globalThis.fetch = async (url, options) => {
  calls++
  if (options.body instanceof FormData) {
    assert.equal(url, 'https://api.openai.com/v1/audio/transcriptions')
    assert.equal(options.body.get('model'), 'gpt-transcribe')
    return Response.json({ text })
  }
  assert.equal(url, 'https://api.openai.com/v1/responses')
  const request = JSON.parse(options.body)
  assert.equal(request.model, 'gpt-6.3-astra')
  assert.equal(request.store, false)
  assert.equal(request.reasoning.effort, expectedEffort)
  assert.equal(request.prompt_cache_options.mode, 'explicit')
  const part = Number(/^Part (\d+)\./.exec(request.input[0].content[1].text)[1])
  const result = { part, complete: true, silent: false, lines: [{ start: 0.001, voice: 1, text }] }
  const output = [{ type: 'message', role: 'assistant', phase: 'final_answer', status: 'completed',
    content: [{ type: 'output_text', text: JSON.stringify(result) }] }]
  const usage = { input_tokens: 300 + part, output_tokens: 120, output_tokens_details: { reasoning_tokens: 10 } }
  const event = { type: 'response.completed', response: { status: 'completed', output, usage } }
  return new Response('data: ' + JSON.stringify(event) + '\n\n', { headers: { 'content-type': 'text/event-stream' } })
}

try {
  const { createRelay } = await import('../handler.mjs')
  const { default: site } = await import('../site.mjs')
  const generic = createRelay({ apiKey: env.OPENAI_API_KEY, pairingToken })
  execFileSync('xcrun', ['swiftc', '-parse-as-library', '-swift-version', '6', '-module-cache-path', join(scratch, 'cache'),
    'Shared/AstraTransport.swift', 'Processing/AstraAudio.swift', 'Shared/AstraOutput.swift',
    'Shared/MeetingEvidence.swift', 'Shared/Models.swift', 'Relay/Tests/Fixture.swift', '-o', fixture], { cwd: root })

  // Packet count, last part start in ms, last part duration in ms, last part number.
  const cases = [
    ['astra', 1, 0, 32, 1],
    ['astra', 7500, 0, 240000, 1],
    ['astra', 7501, 224992, 15040, 2],
    ['astra', 15000, 240000, 240000, 2],
    ['transcribe', 1875, 0, 60000, 1],
    ['transcribe', 1876, 44992, 15040, 2],
    ['siteTranscribe', 1875, 0, 60000, 1],
    ['siteTranscribe', 1876, 44992, 15040, 2],
    ['max', 7501, 224992, 15040, 2],
    ['quietSite', 0, 0, 0, 2],
    ['quietRelay', 0, 0, 0, 2]
  ]
  for (const row of cases) {
    const args = row.map(String)
    const body = execFileSync(fixture, ['build', ...args], { maxBuffer: 12 * 1024 * 1024 })
    const headers = { 'content-type': 'application/json', 'content-length': String(body.length) }
    expectedEffort = row[0] === 'max' ? 'max' : 'low'
    const siteSpeech = ['siteTranscribe', 'quietSite'].includes(row[0])
    const route = siteSpeech ? '/v1/audio/transcriptions' : '/v1/responses'
    if (siteSpeech || row[0] === 'max') headers['WaxJot-Audio-Options'] = '1'
    const response = !['transcribe', 'quietRelay'].includes(row[0])
      ? await site.fetch(new Request('https://demo.owner.chatgpt.site' + route, { method: 'POST', headers, body }), env)
      : await generic(new Request('https://relay.example/v1/audio/transcriptions', {
        method: 'POST', headers: { ...headers, authorization: 'Bearer ' + pairingToken }, body
      }))
    assert.equal(response.status, 200, row[0])
    execFileSync(fixture, ['check', ...args], { input: await response.text() })
  }
  assert.equal(calls, cases.length)
  process.stdout.write('All ' + cases.length + ' offline Swift and relay round trips passed.\n')
} finally {
  rmSync(scratch, { recursive: true, force: true })
}
