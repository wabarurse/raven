#!/usr/bin/env node
// `node tui/scripts/pdf-lines.mjs <file.pdf>` — the text of a PDF as its visual lines, as JSON.
// The same reading as `pdfLines` in desktop/e2e/export-pdf-newlines.spec.ts: pdf.js text items
// carry their baseline y in `transform[5]`; items sharing a baseline are one printed line.
// Used by the terminal app's export test (`npm run test:tui:pdf`).
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const repo = join(dirname(fileURLToPath(import.meta.url)), '..', '..')
// pdf.js comes from the desktop's node_modules (`npm run link:deps` in a worktree).
const require = createRequire(join(repo, 'desktop', 'package.json'))
const pdfjs = await import(pathToFileURL(require.resolve('pdfjs-dist/legacy/build/pdf.mjs')).href)

const path = process.argv[2]
if (!path) {
  console.error('usage: pdf-lines.mjs <file.pdf>')
  process.exit(2)
}
const task = pdfjs.getDocument({ data: new Uint8Array(readFileSync(path)) })
const doc = await task.promise
const lines = []
for (let p = 1; p <= doc.numPages; p++) {
  const content = await (await doc.getPage(p)).getTextContent()
  const byY = new Map()
  for (const item of content.items) {
    if (!('str' in item) || !item.str.trim()) continue
    const y = Math.round(item.transform[5])
    byY.set(y, [...(byY.get(y) ?? []), item.str])
  }
  for (const y of [...byY.keys()].sort((a, b) => b - a)) lines.push(byY.get(y).join('').replace(/\s+/g, ' ').trim())
}
await task.destroy()
console.log(JSON.stringify(lines))
