#!/usr/bin/env node
// The vim engine's contract (plan 2026-11-15-raven-tui-v2.md, V4): every case of golden/cases/vim.json
// is typed into the real vim (`/usr/bin/vim -u NONE -i NONE -N -n -es`, one fresh process per case)
// and the buffer, the cursor and the registers it ends with are written to <out>/vim.json, which
// `raven-core/src/vim/golden.rs` replays through the Rust engine.
//
// Keys go in through `feedkeys(…, 'xt')` rather than `:normal`: `:normal` runs all of its keys as ONE
// undo block and does not record macros (`qa…q` leaves "a empty), so neither undo grouping nor
// macros could be checked with it. With the `t` flag the keys count as typed: every command is its
// own undo step, `q` records, and an insert ends at its `<Esc>` exactly as at a keyboard.
//
// A case: { name, text, keys, vimKeys?, differs?, ours? }. `text` is the buffer with `¦` at the
// cursor; `keys` use vim's notation (`<Esc>`, `<CR>`, `<C-r>`, `<lt>`). `vimKeys` types other keys
// into vim for a key raven moved (gR for vim's R). A case with `differs` (the reason) is an
// intentional difference: the Rust test checks `ours` instead and vim's answer is kept beside it.
//
// usage: node vim.mjs <cases dir> <out dir>
import { execFile } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync, mkdirSync } from 'node:fs'
import { tmpdir, cpus } from 'node:os'
import { join } from 'node:path'

export const VIM = '/usr/bin/vim'
// The options raven's engine runs with (raven-core/src/vim/options.rs `Options::default`); the rest
// are vim's own defaults under -u NONE -N.
export const OPTIONS = [
  'set undolevels=1000',
  'set shiftwidth=4 softtabstop=0 expandtab autoindent',
  'set ignorecase smartcase',
  'set nojoinspaces',
  'set nrformats=bin,hex',
  'set backspace=indent,eol,start',
]
const REGISTERS = '"0123456789abcdefghijklmnopqrstuvwxyz-/'

const [casesDir, outDir] = process.argv.slice(2)
if (!casesDir || !outDir) throw new Error('usage: vim.mjs <cases dir> <out dir>')

if (!existsSync(VIM)) {
  console.error(`golden: ${VIM} not found — the vim golden needs the system vim (macOS ships vim 9.1)`)
  process.exit(1)
}
const cases = JSON.parse(readFileSync(join(casesDir, 'vim.json'), 'utf8'))
const work = mkdtempSync(join(tmpdir(), 'raven-vim-golden-'))

// A vim double-quoted string for keys in <> notation: "\<Esc>" is the Esc key.
const vimString = keys => '"' + keys.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/<([A-Za-z][-A-Za-z0-9]*)>/g, '\\<$1>') + '"'
const vimList = values => '[' + values.map(v => "'" + v.replace(/'/g, "''") + "'").join(', ') + ']'

function script(c, index, outFile) {
  const marked = c.text
  const at = marked.indexOf('¦')
  if (at < 0) throw new Error(`${c.name}: no ¦ in text`)
  const before = marked.slice(0, at)
  const lines = marked.replace('¦', '').split('\n')
  const line = before.split('\n').length
  const col = [...before.split('\n').pop()].length
  const keys = c.vimKeys ?? c.keys
  return [
    ...OPTIONS,
    ...(c.setup ?? []),
    `call setline(1, ${vimList(lines)})`,
    // The setup is not undoable by the case: with 'undolevels' -1 a change clears the history.
    'set undolevels=-1',
    'exe "normal! a \\<BS>\\<Esc>"',
    'set undolevels=1000',
    `call setcursorcharpos(${line}, ${col + 1})`,
    `call feedkeys(${vimString(keys)}, 'xt')`,
    `let s:regs = {}`,
    `for s:r in split('${REGISTERS}', '\\zs')`,
    `  let s:t = getreg(s:r)`,
    `  if s:t !=# '' | let s:regs[s:r] = [s:t, getregtype(s:r)] | endif`,
    `endfor`,
    `call writefile([json_encode({'lines': getline(1, '$'), 'line': line('.'), 'col': charcol('.') - 1, 'mode': mode(), 'regs': s:regs})], '${outFile}')`,
    'qa!',
  ].join('\n')
}

function run(c, index) {
  const file = join(work, `case${index}.vim`)
  const outFile = join(work, `case${index}.json`)
  writeFileSync(file, script(c, index, outFile))
  return new Promise((resolve, reject) => {
    execFile(VIM, ['-u', 'NONE', '-i', 'NONE', '-N', '-n', '-es', '-S', file], { timeout: 20000 }, () => {
      let raw
      try {
        raw = JSON.parse(readFileSync(outFile, 'utf8'))
      } catch {
        reject(new Error(`vim gave no answer for case ${c.name}`))
        return
      }
      const lines = raw.lines
      const line = raw.line - 1
      const text = lines.map((l, i) => (i === line ? [...l].slice(0, raw.col).join('') + '¦' + [...l].slice(raw.col).join('') : l)).join('\n')
      const regs = {}
      for (const [name, [value, type]] of Object.entries(raw.regs)) {
        regs[name] = [value, type.startsWith('\x16') ? 'b' + type.slice(1) : type]
      }
      resolve({ name: c.name, text, mode: raw.mode, regs })
    })
  })
}

try {
  const names = new Set()
  for (const c of cases.cases) {
    if (names.has(c.name)) throw new Error(`duplicate case name ${c.name}`)
    names.add(c.name)
  }
  const results = new Array(cases.cases.length)
  let next = 0
  const lanes = Math.max(2, Math.min(8, cpus().length))
  await Promise.all(
    Array.from({ length: lanes }, async () => {
      while (next < cases.cases.length) {
        const i = next++
        results[i] = await run(cases.cases[i], i)
      }
    }),
  )
  mkdirSync(outDir, { recursive: true })
  writeFileSync(join(outDir, 'vim.json'), `${JSON.stringify({ options: OPTIONS, cases: results }, null, 2)}\n`)
} finally {
  rmSync(work, { recursive: true, force: true })
}
