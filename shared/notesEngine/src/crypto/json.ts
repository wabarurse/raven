/**
 * Strict JSON (SPEC.md §1): RFC 8259 grammar, every code point in strings
 * kept exactly (a leading U+FEFF included), and a member name repeated in one
 * object refused, compared after unescaping ("a" and "\u0061" are the same
 * name). `JSON.parse` keeps the last duplicate and Apple's JSONDecoder the
 * first, so a duplicated "state" or "activeKid" would read differently per
 * port; refusing it makes every port read a keyset, file meta or ledger the
 * same way. The error code depends on what is parsed (`bad_keyset` for a
 * keyset, `malformed` otherwise).
 */
import { fail, type CryptoErrorCode } from './errors'

export function parseStrictJson(text: string, code: CryptoErrorCode): unknown {
  let i = 0
  const bad = (why: string): never => fail(code, `JSON: ${why} at ${i}`)
  const ws = () => {
    while (i < text.length && (text[i] === ' ' || text[i] === '\t' || text[i] === '\n' || text[i] === '\r')) i++
  }
  const str = (): string => {
    if (text[i] !== '"') bad('expected a string')
    i++
    let out = ''
    for (;;) {
      if (i >= text.length) bad('unterminated string')
      const c = text[i]
      const cc = text.charCodeAt(i)
      if (c === '"') {
        i++
        // §1: a lone surrogate (from a \u escape or raw) is refused; a proper \uD83D\uDC26 pair is one code point
        if (/\p{Cs}/u.test(out)) bad('lone surrogate in string')
        return out
      }
      if (cc < 0x20) bad('control character in string')
      if (c !== '\\') {
        out += c
        i++
        continue
      }
      const e = text[i + 1]
      i += 2
      if (e === 'u') {
        const h = text.slice(i, i + 4)
        if (!/^[0-9A-Fa-f]{4}$/.test(h)) bad('bad \\u escape')
        out += String.fromCharCode(parseInt(h, 16))
        i += 4
      } else {
        const map: Record<string, string> = { '"': '"', '\\': '\\', '/': '/', b: '\b', f: '\f', n: '\n', r: '\r', t: '\t' }
        if (!(e in map)) bad('bad escape')
        out += map[e]
      }
    }
  }
  /**
   * §1: a number written with a fraction or exponent is never an integer, even
   * when its value is (650000.0, 6.5e5). It comes back as a boxed Number, so
   * every `Number.isInteger` check refuses it while `JSON.stringify` still
   * writes it back unchanged if it sits in a member we carry over.
   */
  const num = (): number => {
    const m = /^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/.exec(text.slice(i))
    if (!m) bad('bad number')
    i += m![0].length
    const v = Number(m![0])
    return m![2] || m![3] ? (new Number(v) as unknown as number) : v
  }
  const value = (depth: number): unknown => {
    if (depth > 64) bad('nested too deep')
    ws()
    const c = text[i]
    if (c === '{') {
      i++
      const obj: Record<string, unknown> = Object.create(null)
      const seen = new Set<string>()
      ws()
      if (text[i] === '}') {
        i++
        return { ...obj }
      }
      for (;;) {
        ws()
        const k = str()
        if (seen.has(k)) bad(`duplicate member "${k}"`)
        seen.add(k)
        ws()
        if (text[i] !== ':') bad('expected :')
        i++
        obj[k] = value(depth + 1)
        ws()
        if (text[i] === ',') {
          i++
          continue
        }
        if (text[i] === '}') {
          i++
          return { ...obj }
        }
        bad('expected , or }')
      }
    }
    if (c === '[') {
      i++
      const arr: unknown[] = []
      ws()
      if (text[i] === ']') {
        i++
        return arr
      }
      for (;;) {
        arr.push(value(depth + 1))
        ws()
        if (text[i] === ',') {
          i++
          continue
        }
        if (text[i] === ']') {
          i++
          return arr
        }
        bad('expected , or ]')
      }
    }
    if (c === '"') return str()
    if (text.startsWith('true', i)) return (i += 4), true
    if (text.startsWith('false', i)) return (i += 5), false
    if (text.startsWith('null', i)) return (i += 4), null
    return num()
  }
  const v = value(0)
  ws()
  if (i !== text.length) bad('trailing characters')
  return v
}
