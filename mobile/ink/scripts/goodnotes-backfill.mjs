#!/usr/bin/env node
// The one-time Goodnotes backfill as three plain commands (run from anywhere; paths are resolved from the repository):
//
//   node mobile/ink/scripts/goodnotes-backfill.mjs convert <file.goodnotes | folder> <out dir>
//       the Swift converter: every .goodnotes becomes <out>/<title>.inkbook plus <title>.backfill.json. Writes only under <out>. No network.
//   node mobile/ink/scripts/goodnotes-backfill.mjs dry-run <out dir>
//       backend/cmd/inkbackfill, a dry run: prints per notebook and page what it would insert. Reads the database; writes nothing.
//   node mobile/ink/scripts/goodnotes-backfill.mjs apply <out dir>
//       the same with --apply: writes the notebooks into Postgres (ink_notebooks) and the object store through the inknotes service. Run it again and
//       nothing changes (the notebook id comes from the Goodnotes document id).
//
// The two backfill steps read the API's own environment: DATABASE_URL, S3_ENDPOINT, S3_ACCESS_KEY, S3_SECRET_KEY, S3_BUCKET (nothing is read from a .env file).
// `--update` (after the directory) replaces a notebook the server already has with different content; `--allow-remote` is needed for a database that is not on
// this machine. See .claude/plans/2026-12-14-ink-goodnotes-import.md.
import { spawnSync } from 'node:child_process'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const ink = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const backend = resolve(ink, '..', '..', 'backend')
const [command, ...rest] = process.argv.slice(2)

function run(cmd, args, cwd) {
  const result = spawnSync(cmd, args, { cwd, stdio: 'inherit' })
  process.exit(result.status ?? 1)
}

const usage = () => {
  console.error('usage: goodnotes-backfill.mjs convert <file|folder> <out dir> | dry-run <out dir> [flags] | apply <out dir> [flags]')
  process.exit(2)
}

switch (command) {
  case 'convert': {
    const [input, out, ...flags] = rest
    if (!input || !out) usage()
    run('swift', ['run', '-c', 'release', '--package-path', ink, 'ravenink-goodnotes-import', resolve(input), '--out', resolve(out), '--overwrite', ...flags], process.cwd())
    break
  }
  case 'dry-run':
  case 'apply': {
    const [dir, ...flags] = rest
    if (!dir) usage()
    run('go', ['run', './cmd/inkbackfill', '--from', resolve(dir), ...(command === 'apply' ? ['--apply'] : []), ...flags], backend)
    break
  }
  default:
    usage()
}
