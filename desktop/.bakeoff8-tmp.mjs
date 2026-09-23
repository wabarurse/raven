import { chromium } from 'playwright'
import { appendFileSync } from 'fs'
const ctx = await chromium.launchPersistentContext('/private/tmp/claude-501/-Users-wabarurse-Documents-github-twozero2--worktrees-Feat-refine-button/7574732b-78c4-44a2-a3a5-5d153eaee19e/scratchpad/proto/../chrome-profile', { channel: 'chrome', args: ['--enable-unsafe-webgpu'] })
const p = await ctx.newPage()
p.on('console', m => { const t = m.text(); if (t.startsWith('RESULT ')) appendFileSync('/private/tmp/claude-501/-Users-wabarurse-Documents-github-twozero2--worktrees-Feat-refine-button/7574732b-78c4-44a2-a3a5-5d153eaee19e/scratchpad/proto/bakeoff8.jsonl', t.slice(7) + '\n'); if (/^(LOADFAIL|DONE)/.test(t)) console.log(t.slice(0, 120)) })
p.on('pageerror', e => console.log('PAGEERR', e.message))
await p.goto('http://localhost:4849/bakeoff8.html?models=' + process.argv[2])
await p.waitForEvent('console', { predicate: m => m.text() === 'DONE', timeout: 0 })
await ctx.close()
