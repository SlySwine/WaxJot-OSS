// Stream heartbeats while waiting for a confirmed terminal Responses event.
// Never proxy raw input, reasoning, user-supplied instructions or upstream errors.
const failed = { type: 'response.failed', response: { error: { code: 'upstream_error' } } }
const refused = { type: 'response.refusal.done' }
const incomplete = { type: 'response.incomplete' }

// Mirror Astra's input limit and our request's output cap. Rebuild only the
// two counters. Missing or unusable metadata must never invalidate the text.
function counts(usage) {
  const input = usage?.input_tokens
  const output = usage?.output_tokens
  if (Number.isSafeInteger(input) && input >= 0 && input <= 922_000 &&
      Number.isSafeInteger(output) && output >= 0 && output <= 16_384) {
    return { input_tokens: input, output_tokens: output }
  }
}

function terminal(event) {
  if (!event || typeof event.type !== 'string') return failed
  if (['response.failed', 'response.error', 'error'].includes(event.type)) return failed
  if (['response.incomplete', 'response.cancelled', 'response.canceled'].includes(event.type)) return incomplete
  if (event.type.startsWith('response.refusal.') || event.part?.type === 'refusal' ||
      (Array.isArray(event.item?.content) && event.item.content.some(part => part?.type === 'refusal'))) return refused
  if (event.type !== 'response.completed') return null
  const response = event.response
  if (event.end_turn === false || response?.end_turn === false) return incomplete
  if (response?.status !== 'completed' || event.error || response.error || !Array.isArray(response.output)) return failed

  const content = []
  let size = 0
  for (const message of response.output) {
    if (message.type !== 'message') continue
    if (Array.isArray(message.content) && message.content.some(part => part?.type === 'refusal')) return refused
    if (message.phase === 'commentary' || message.phase === 'partial_answer') continue
    if (message.role !== 'assistant' || message.status && message.status !== 'completed' ||
        message.phase && message.phase !== 'final_answer' || !Array.isArray(message.content)) return failed
    for (const part of message.content) {
      if (part.type !== 'output_text' || typeof part.text !== 'string') return failed
      size += new TextEncoder().encode(part.text).length
      if (size > 1024 * 1024) return failed
      content.push({ type: 'output_text', text: part.text })
    }
  }
  if (!content.length || size === 0) return failed
  return {
    type: 'response.completed',
    response: {
      status: 'completed', usage: counts(response.usage),
      output: [{ type: 'message', role: 'assistant', status: 'completed', content }]
    }
  }
}

async function readCompletion(body, signal) {
  const reader = body.getReader()
  const cancel = () => reader.cancel().catch(() => {})
  signal.addEventListener('abort', cancel, { once: true })
  const decode = new TextDecoder('utf-8', { fatal: true })
  let total = 0
  let line = ''
  let type = ''
  let data = ''
  let afterCR = false
  try {
    while (true) {
      if (signal.aborted) return incomplete
      const { value, done } = await reader.read()
      if (done) return incomplete
      total += value.length
      if (total > 32 * 1024 * 1024) return failed
      let chunk = decode.decode(value, { stream: true })
      if (!chunk) continue
      if (afterCR && chunk.startsWith('\n')) chunk = chunk.slice(1)
      afterCR = chunk.endsWith('\r')
      let start = 0
      for (const end of chunk.matchAll(/\r\n?|\n/g)) {
        line += chunk.slice(start, end.index)
        start = end.index + end[0].length
        if (line === '') {
          if (data) {
            if (data.trim() === '[DONE]') return incomplete
            const event = JSON.parse(data)
            if (type && type !== 'message' && type !== event.type) return failed
            const result = terminal(event)
            if (result) return result
          }
          type = data = ''
        } else if (line.startsWith('data:')) {
          data += (data ? '\n' : '') + line.slice(line.startsWith('data: ') ? 6 : 5)
        } else if (line.startsWith('event:')) {
          type = line.slice(6).trim()
        }
        line = ''
        if (data.length > 4 * 1024 * 1024 || type.length > 128) return failed
      }
      line += chunk.slice(start)
      if (line.length > 4 * 1024 * 1024) return failed
    }
  } finally {
    signal.removeEventListener('abort', cancel)
    cancel()
    reader.releaseLock()
  }
}

export function completionStream(body, controller, finish, headers) {
  const encoder = new TextEncoder()
  return new Response(new ReadableStream({
    async start(destination) {
      const keepAlive = () => {
        if (destination.desiredSize > 0) destination.enqueue(encoder.encode(': processing\n\n'))
      }
      keepAlive()
      const timer = setInterval(keepAlive, 15_000)
      try {
        const result = await readCompletion(body, controller.signal).catch(() => failed)
        if (!controller.signal.aborted) {
          destination.enqueue(encoder.encode('data: ' + JSON.stringify(result) + '\n\n'))
          destination.close()
        } else {
          destination.error(new Error('Relay interrupted.'))
        }
      } finally {
        clearInterval(timer)
        finish()
      }
    },
    cancel() { controller.abort() }
  }), { headers })
}
