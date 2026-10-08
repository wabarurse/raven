import { describe, expect, it } from 'vitest'
import { CLAUDE_MODEL_ID, requestBody } from './claudeRefine'

describe('requestBody', () => {
  it('sends the rules as the system prompt, the turns as messages, and streams at low effort', () => {
    const body = requestBody([
      { role: 'system', content: 'Rules.' },
      { role: 'user', content: 'Notes:\nmilk eggs' },
    ])
    expect(body).toEqual({
      model: CLAUDE_MODEL_ID,
      max_tokens: 16_000,
      stream: true,
      system: 'Rules.',
      messages: [{ role: 'user', content: 'Notes:\nmilk eggs' }],
      output_config: { effort: 'low' },
    })
    // Haiku 5.5 rejects a temperature; nothing else sneaks in either.
    expect(Object.keys(body).sort()).toEqual(['max_tokens', 'messages', 'model', 'output_config', 'stream', 'system'])
  })

  it('leaves `system` out when there is no system message', () => {
    expect(requestBody([{ role: 'user', content: 'x' }])).not.toHaveProperty('system')
  })
})
