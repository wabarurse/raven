# goodnotes backfill

one-time script: point it at a folder of `.goodnotes` files and it puts them in raven ink, through the private api (the same calls ravenink's sync makes). draft pr, not for merging.

## usage

run from the repo root. every command starts as a dry run (nothing is written).

```
bun mobile/ink/scripts/goodnotes-backfill/src/main.ts /Users/you/Downloads/math117
bun mobile/ink/scripts/goodnotes-backfill/src/main.ts /Users/you/Downloads/math117 --apply
bun mobile/ink/scripts/goodnotes-backfill/src/main.ts /Users/you/Downloads/math117 --apply --update
```

`--server <url>` picks the api (default is the tailnet address, `https://0x2e82a.tailc92ff8.ts.net:8443`, no key). first run builds the swift converter (`swift build -c release`).
all flags: `--help`.

## what it does

1. finds every `.goodnotes` under the folder (subfolders too, hidden files skipped).
2. converts each one with `ravenink-goodnotes-import` (the swift converter, same code as the in-app import) into a temp package.
3. reads the server (`GET /api/inknotes/sync/pull`, read-only) and decides per notebook: new, exists (identical), exists (different), deleted on the server.
4. `--apply` only: uploads the files (`PUT .../blobs/...`) first, then pushes the notebook row (`POST .../sync/push`), exactly the order the app's sync uses, then reads the server back and checks every pushed notebook.

a dry run does 1 to 3 and prints what 4 would do. one failing notebook never stops the others; the exit code is 1 if anything failed, 0 otherwise.

## notebook title = folder path + name

`notebookTitle` in `src/title.ts` is the only place the rule lives:

- the title is the folder names from the export's root down, then the file name without `.goodnotes`, joined with ` / ` (space slash space). e.g. `math117 / Problems Sets / Problem Set 8`.
- the root is the folder that holds `.goodnotesmeta` (the export root; the script looks in the folder you gave and its parents). no `.goodnotesmeta`: the folder you gave counts as the root and its own name is the first part.
- each part is unicode-normalised (NFC), whitespace collapsed and trimmed, empty parts dropped, and a `/` inside a part becomes `-`, so ` / ` only ever means "next folder level". a folders feature can split a title on ` / ` and take everything but the last part as the folder path (`folderPathOfTitle`).
- titles are limited to 500 characters by the server.

the name is the file name, not the title inside the file (goodnotes exports say "Untitled").

## re-running

the notebook id comes from the goodnotes document id (v5 uuid), same as the in-app import, so a rerun finds the same notebook and skips it. `--update` replaces notebooks that are on the server but different (a new title, a newer conversion) and brings back one deleted on the server. a notebook edited on a device after the goodnotes file is kept unless `--overwrite-device-edits` is also given.

a request that gets no answer or a 5xx is tried 5 times (waits 1, 2, 4, 8 s). a push whose answer got lost but which the server did take counts as written. stopped half way (ctrl-c, a crash, the network): the notebook in hand has some files up and no row, so nobody sees it; a rerun uploads the same files under the same names (no leftovers) and adds it. only a `kill -9` leaves the temp packages in `$TMPDIR/goodnotes-backfill-*`.

## the view

on a terminal: an overall bar, a bar per notebook (convert, then upload), each finished notebook as a line above, failures in red as they happen and again in the final summary. piped or `--plain`: one line per notebook, no bars. the same events always go to the log file (`--log`, default `goodnotes-backfill-<time>.log`, the converter's full report included). records the converter could not read are counted per notebook and their bytes are kept in `<log>.left-out/`.

## tests

```
cd mobile/ink/scripts/goodnotes-backfill
bun install --frozen-lockfile
bun run check
```

`check` = tsc, eslint, bun test. the tests use a fake converter and an in-process fake of the inknotes api; `test/golden` is a package the real swift converter wrote (`GOODNOTES_WRITE_GOLDEN=1 swift test --filter testTheGoldenPackageForTheBackfillScript` in `mobile/ink` rewrites it).
