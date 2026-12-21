# goodnotes backfill

one-time script: point it at a folder of `.goodnotes` files and it puts them in raven ink, folders included, through the private api (the same calls ravenink's sync makes). draft pr, not for merging.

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
2. works out the folder tree (below) and reads the server (`GET /api/inknotes/sync/pull`, read-only): which folders and notebooks are already there.
3. converts each notebook with `ravenink-goodnotes-import` (the swift converter, same code as the in-app import) into a temp package.
4. `--apply` only: creates the missing folders (parents first, one push), then for each notebook uploads its files (`PUT .../blobs/...`) and pushes the notebook row into its folder (`POST .../sync/push`), the order the app's sync uses. at the end it reads the server back and checks every folder and notebook it wrote.

a dry run does 1 to 3 and prints what 4 would do, folder tree first. one failing notebook never stops the others; the exit code is 1 if anything failed, 0 otherwise.

## folders and titles

the path rule lives in `src/paths.ts` (names) and `src/folders.ts` (the tree):

- the folders are the folder names from the export's root down to the file. every level is a folder: `math117`, `math117 / Problems Sets`, `math117 / Problems Sets / Midterm`.
- the root is the folder that holds `.goodnotesmeta` (the export root; the script looks in the folder you gave and its parents). no `.goodnotesmeta`: the folder you gave is the first folder.
- the folders listed in `.goodnotesmeta` are created too, so empty ones exist (math117 has `Problems Sets/Midterm` and `Midterm/Past Exams`). if you give a subfolder of an export, only the listed folders under it (and their parents) are made.
- the notebook title is the file name only, without `.goodnotes`: `Problem Set 8`. not the title inside the file (goodnotes exports say "Untitled").
- every name is unicode-normalised (NFC), whitespace collapsed and trimmed, empty parts dropped, and a `/` inside a name becomes `-`. a folder name is 1 to 200 characters, no control characters (the server's rule); a name that breaks it stops the run before anything is sent.
- folder ids are v5 uuids of the folder's path (case-insensitive: `Midterm` and `midterm` under one parent are one folder). notebook ids are v5 uuids of the goodnotes ids, same as the in-app import.

## re-running, and what you changed since

- folders: if the server already has the folder id, it is reused as it is (so a folder you renamed or moved in the app is kept, nothing is pushed). else, if a live folder with the same name is under the same parent (one you made by hand), that one is reused and new folders go inside it. a folder you deleted is not brought back: its notebooks go in the folder above.
- folder `editedAt` is a fixed value from the script (`FOLDER_EDITED_AT`, never the clock) and a notebook's is the goodnotes file's own time, the same on every run. so a rerun can never overwrite a rename or a move: an unchanged folder is a no-op on the server, a changed one wins over our older timestamp.
- a notebook already on the server and identical (title, folder, files) is skipped. one that differs is reported as "exists, different: title, folder" and skipped, unless `--update`: then it gets the new title, folder and files. that is how a notebook from the earlier path-title run (`math117 / Problems Sets / Problem Set 8`, no folder) is moved into its folder and renamed. one you edited or moved in the app since is kept unless `--overwrite-device-edits` is also given. a notebook deleted on the server comes back only with `--update`.

## the view

on a terminal: the folder tree (new / already there, notebooks per folder), an overall bar, a bar for the folders being created, a bar per notebook (convert, then upload), each finished notebook as a line above, failures in red as they happen and again in the final summary (with folder counts). piped or `--plain`: one line per notebook, no bars. the same events always go to the log file (`--log`, default `goodnotes-backfill-<time>.log`, the converter's full report included). records the converter could not read are counted per notebook and their bytes are kept in `<log>.left-out/`.

## tests

```
cd mobile/ink/scripts/goodnotes-backfill
bun install --frozen-lockfile
bun run check
```

`check` = tsc, eslint, bun test. the tests use a fake converter and an in-process fake of the inknotes api with folders (it follows `docs/ink-folders.md`); `test/golden` is a package the real swift converter wrote (`GOODNOTES_WRITE_GOLDEN=1 swift test --filter testTheGoldenPackageForTheBackfillScript` in `mobile/ink` rewrites it).
