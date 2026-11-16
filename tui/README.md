# raven-tui — quick start

raven in a terminal: vim keys, one page at a time (list → note / graph / attachment viewer).
It syncs with the same raven server as the desktop and iPhone apps and keeps its own copy of
your notes in `~/.raven`.

## Install

```sh
make install-tui                 # release build → ~/.local/bin/raven-tui  (BINDIR=/elsewhere make install-tui)
raven-tui                        # make sure ~/.local/bin is on your PATH
```

`make install-tui` copies one file and never touches your data or settings. `make tui` runs a
development build against a local server (`IS_DEV=true`, data in `~/.raven/dev/`).

## First launch

If you used the first terminal app (data in `~/Library/Application Support/com.twozero.tui`), the
first normal launch **moves it into `~/.raven`**: the database is copied and checked, files are
linked, your server address and api token go into `~/.raven/settings.toml`. The old folder is
kept, renamed `com.twozero.tui.migrated-<date>`. The old Anthropic key is not carried over —
refine now uses OpenAI.

`~/.raven` holds `settings.toml` (yours to edit), `raven.db`, `blobs/`, `state.json`, `undo/`, and
`logs/raven-tui.log`, where anything printed to stderr while raven runs goes (system and library
messages never land on the screen).

## Settings

Paste secrets through stdin so they never land in your shell history:

```sh
raven-tui settings set api_token -          # the server's RAVEN_API_TOKEN; paste, then Ctrl-D
raven-tui settings set openai_api_key -     # for refine (Shift+R); paste, then Ctrl-D
raven-tui settings check                    # what is in use; checks the token and the key
raven-tui settings                          # edit settings.toml in $VISUAL / $EDITOR / vi
```

Inside the app `:settings` opens the same file; saving applies it without a restart. Refine uses
`gpt-6-luna` (`[refine] model` / `effort`). `RAVEN_API_URL`, `RAVEN_API_TOKEN` and
`OPENAI_API_KEY` override the file for one run and are never written.

## Terminals

Use a terminal that draws real pixels for pictures, PDF pages and handwritten notes:
**Ghostty**, **kitty**, **WezTerm** or **iTerm2** (kitty / iTerm2 graphics; the kitty keyboard
protocol in the first three also enables `Ctrl-I` italic and `Ctrl-Shift-H` highlight). Apple
Terminal works as a fallback: pictures become coloured blocks, Enter on an attachment opens Quick
Look, and Option must be "Use Option as Meta key" for `Alt-` chords. Inside tmux, turn on
`set -g allow-passthrough on` to keep pixels. `[display] images` in settings.toml forces a mode.

raven uses your terminal's own background everywhere. Headings: where the terminal can draw
larger text (the kitty text-sizing protocol — **kitty 0.40 or newer**; raven asks the terminal
once and remembers the answer) `#` is three times the normal size and `##` twice; everywhere
else (Ghostty, WezTerm, iTerm2, Apple Terminal today) the levels are told apart by colour, all
bold: `#` the strong accent purple `#a88bfa` (underlined), `##` a lighter purple `#bfa6fd`, `###`
a light purple `#d4c2ff`; `####` and deeper are bold grey. Sized headings use the same colours.
On a light terminal (one that sets `COLORFGBG`) they turn round to `#6d28d9`, `#7c3aed`,
`#9d74f7`. `RAVEN_TUI_TEXT_SIZING=on|off` overrides the answer for one run.

## Icons

raven draws its icons with **[Nerd Font](https://www.nerdfonts.com) symbols**, never emoji: a
lock / globe for a private / public note (in the note page's header only), a pencil for a handwritten note, a picture / PDF /
video file for an attachment, a sparkle for refine, and the callout icons. All of them are
monochrome, take one cell and follow your text colour. **Ghostty, kitty and WezTerm ship these
symbols built in**, so they work without installing anything. In iTerm2, Apple Terminal and
other terminals, either install a Nerd Font (or "Symbols Nerd Font Mono" as a fallback font)
or switch to plain ASCII:

```sh
raven-tui settings set icons ascii          # - private, @ public, ~ handwritten, # picture, = pdf, > video, * refine
raven-tui settings set icons nerd           # back to the symbols (the default)
```

That is `[display] icons` in settings.toml. It applies at the next launch, or straight away when
you change it through `:settings` inside the app. If you see
empty boxes or question marks where the lock should be, your terminal font lacks the symbols.
raven can't ask a terminal which glyphs its font has, so it doesn't guess: `nerd` is the default.
The codepoints come from the upstream Nerd Fonts set (`raven-core/src/icons.rs` lists each one
by its Nerd Fonts name).

## Several windows

Open raven-tui in as many terminals as you like; they share `~/.raven`. A note open in one
window's editor is that window's: another window shows it **read-only** ("note open in another
raven-tui (read-only)" at the bottom), follows its saves, and can edit it a second after the
first window leaves it, quits or crashes. Only one window syncs with the server at a time; the
others show its status, marked "(other raven-tui)", and take over when it quits.

## Copy and paste

In a note: **drag over the text, then Cmd-C** (Cmd-X cuts), or use vim's `y` (`yy` copies the line,
`v`/`V` then `y` a selection). Every copy lands on the macOS clipboard through `pbcopy`
("copied" shows at the bottom; "couldn't copy" if nothing took it); raven also sends it as
OSC 52, so it works over ssh. `p` reads the clipboard with `pbpaste`. **Cmd-V** pastes, and so does `p`.
raven keeps the mouse for scrolling, so Ghostty has no selection of its own while you drag. Hold
**Shift** while dragging to use Ghostty's own selection instead (Ghostty's `mouse-shift-capture`,
default off), then Cmd-C as usual.

## Keys (`?` on any page shows that page's keys)

| page | keys |
|---|---|
| **everywhere** | `/` search (the list: all notes, as you type) · `?` keys · `:` command (`:sync` `:settings` `:trash` `:help` `:q`) · the mouse wheel scrolls exactly like `Ctrl-E` / `Ctrl-Y` (3 lines; 3 rows in the viewer) |
| **list** | grouped by date like the desktop (today, yesterday, this week, …) · `j k` `gg G` `Ctrl-d Ctrl-u` move (open groups' headers are skipped) · date groups fold like vim folds: `za` toggle, `zc` / `zo` fold / unfold, `zM` / `zR` all; Enter on a folded header or a click on any header toggles it; folds are remembered; `/` shows matches inside folded groups · `Enter` open · `Tab` notes ↔ handwritten · `/` filter (`n N`, `Esc` clears) · `A` new note · `dd` trash, `u` restore · `yy` copy `[[link]]` · `S` share · `M` graph · `Space` Quick Look (handwritten) · `q` quit |
| **note** (vim) | everything vim: `i a o` insert, `Esc` normal, `j k` / `↓ ↑` (and `gj gk`, insert mode's arrows) move one screen row through a wrapped paragraph keeping the column, while a count or an operator (`5j`, `dj`, `yk`) goes by line as in vim; `0 $` stay on the whole line, `v V Ctrl-V` visual, `u` / `Ctrl-R` undo / redo (kept across relaunches), `/` search, `q` `@` macros, `"+` clipboard · `gd` / `Enter` follow link · `gr` backlinks · `gx` open URL · `K` peek · `Ctrl-L` task · `za zo zc` folds · `Ctrl-O Ctrl-I` jump back / forward across notes · `R` refine (in visual: the selection), `u` reverts it · `gR` vim Replace · `S` share (vim's `S` is `cc`) · `Q` / `-` / `:q` back · `:w` `:e title` `:rename` `:attach path` `:set raw` `:export` `:share` `:link` · room under the text: 5 lines stay below the cursor (`:set so=N`, `:set so?`), and the view scrolls past the end until the last line is halfway up (`Ctrl-E`, `zt`, the wheel) |
| **share** (`S` on a note row or in a note, `:share`) | `p` make public / make private · `o` open in browser (public notes only) · `e` export as pdf · `j k` + `Enter` · `Esc` close. The note page's header shows a lock (private) or a globe (public) before the title; the notes list shows neither. `:link` copies the public link |
| **note, insert** | `Ctrl-B` bold · `Ctrl-K` link · `Ctrl-I` / `Alt-i` italic · `Ctrl-/` comment · `[[` link completion (`Ctrl-N Ctrl-P`, `Enter`) · `Tab` nest / next cell · macOS text keys: `Option-Delete` deletes the word before the cursor, `Option-←` / `Option-→` move a word, `Cmd-Delete` deletes to the line start (also on the `:` and `/` lines; in normal mode `Option-←` / `→` are `b` / `w`) |
| **graph** | `h j k l` pan (`H J K L` faster) · `+ -` zoom · `0` recentre · `Tab` / `n N` next node · `/` filter · `Enter` open · `q` back |
| **viewer** (picture, PDF, handwritten) | `j k` scroll · `] [` page · `+ - 0 w` zoom, fit, fit width · `h l` pan · `/ n N` find in PDF · `yy` copy · `Space` Quick Look · `o` open · `F` reveal in Finder · `q` back |

The full tables are in `.claude/plans/2026-11-15-raven-tui-v2.md` §1.2–§1.5.
